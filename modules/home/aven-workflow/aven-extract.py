"""Extract the ready items of a started project epic's plan into tasks.

The mechanical half of just-in-time extraction (see working-agreement.md): a
POC goes out together with its checkpoints, a unit on its own, a checkpoint
added to a POC that is already a task on its own. A group is ready when every
`Depends on:` outside it is done. Each item becomes a task with its kind
metadata, its `####` sections as `##` sections and its prerequisites as
dependencies; it then leaves `## Plan`, and labels naming it there become its
ref. A POC or checkpoint without Acceptance and Verification is created as a
backlog draft: those are written with the user before it goes todo.
"""

import argparse
import hashlib
import re
import runpy
import subprocess
import sys
import tempfile
from pathlib import Path

# Substituted with the store path at build time; next to this file otherwise.
AVEN_LINT = "@avenLint@"
_lint = runpy.run_path(
    str(Path(__file__).with_name("aven-lint.py")) if AVEN_LINT.startswith("@") else AVEN_LINT
)
TASK_REF = _lint["TASK_REF"]
PLAN_ITEM = _lint["PLAN_ITEM"]
CLOSED_STATUSES = _lint["CLOSED_STATUSES"]
STRUCTURED_KINDS = _lint["STRUCTURED_KINDS"]
parse_plan = _lint["parse_plan"]
task_label = _lint["task_label"]
run_aven = _lint["run_aven"]
load = _lint["load"]
lint = _lint["lint"]

TODO_SECTIONS = {"poc": ["Acceptance", "Verification"], "checkpoint": ["Acceptance", "Verification"]}
FIELD_LINE = re.compile(r"^(POC|Depends on):.*$")
PLAN_SECTION = re.compile(r"^##\s+Plan\s*$\n(?P<body>.*?)(?=^##\s|\Z)", re.MULTILINE | re.DOTALL)


def structured_children(parent_id, tasks, contexts):
    """An epic's POC, checkpoint and unit tasks, by their plan label."""
    found = {}
    for task in tasks:
        context = contexts.get(task["id"])
        if context and (context.get("epic_parent") or {}).get("id") == parent_id \
                and context["metadata"].get("kind") in STRUCTURED_KINDS:
            found[task_label(context)] = task
    return found


def plan_spans(description):
    """(label, start, end) of each plan item, as offsets into the description."""
    match = PLAN_SECTION.search(description or "")
    if not match:
        return []
    offset, body = match.start("body"), match.group("body")
    items = list(PLAN_ITEM.finditer(body))
    return [
        (item.group("label"), offset + item.start(), offset + (items[i + 1].start() if i + 1 < len(items) else len(body)))
        for i, item in enumerate(items)
    ]


def item_description(item_text):
    """A plan item's body as a task description: field lines dropped, the
    `####` sections (and anything deeper) raised two levels; code untouched."""
    lines, fenced = [], False
    for line in item_text.splitlines()[1:]:
        if line.lstrip().startswith(("```", "~~~")):
            fenced = not fenced
        elif not fenced:
            if FIELD_LINE.match(line):
                continue
            if re.match(r"^#{4,}\s", line):
                line = line[2:]
        lines.append(line)
    return "\n".join(lines).strip() + "\n"


def item_metadata(label, kind, poc):
    if kind == "unit":
        topic, _, unit = label.rpartition("/")
        return {"kind": "unit", "unit": unit, **({"topic": topic} if topic else {})}
    if kind == "poc":
        return {"kind": "poc", "poc": label}
    return {"kind": "checkpoint", "cp": label, "poc": poc}


def plan(epic_context, tasks, contexts):
    """The groups to extract and the items held back, without writing.

    Returns (groups, held): each group a list of plan items (POC first) plus
    the existing POC task a lone checkpoint joins; each hold a (label, reason).
    """
    epic_id = epic_context["task"]["id"]
    items, errors = parse_plan(epic_context["task"]["description"])
    if errors:
        raise SystemExit("plan does not parse; run aven-lint:\n" + "\n".join(errors))
    tasks_by_ref = {t["ref"]: t for t in tasks}
    own_tasks = structured_children(epic_id, tasks, contexts)
    planned = {item["label"]: item for item in items}

    def blocker(token, group_labels):
        """Why a `Depends on:` token is not satisfied, or None."""
        if token in group_labels:
            return None
        if token in own_tasks:
            task = own_tasks[token]
            return None if task["status"] == "done" else f"{token} ({task['ref']}) is {task['status']}"
        if token in planned:
            return f"{token} is not done (planned)"
        parts = token.split()
        if len(parts) == 1 and TASK_REF.match(parts[0]):
            task = tasks_by_ref.get(parts[0])
            if task is None:
                return f"{token} is not a known task"
            return None if task["status"] == "done" else f"{token} is {task['status']}"
        if len(parts) == 2 and TASK_REF.match(parts[0]) and parts[0] in tasks_by_ref:
            other = structured_children(tasks_by_ref[parts[0]]["id"], tasks, contexts).get(parts[1])
            if other is None:
                return f"{token} is not done (planned in {parts[0]})"
            return None if other["status"] == "done" else f"{token} ({other['ref']}) is {other['status']}"
        return f"{token} resolves to nothing"

    groups, held = [], []
    for item in items:
        label, kind = item["label"], item["kind"]
        if kind == "checkpoint" and item["poc"] in planned:
            continue  # goes out with its POC
        if kind == "checkpoint":
            poc_task = own_tasks.get(item["poc"])
            if poc_task is None:
                held.append((label, f"its POC {item['poc']} is neither planned nor a task"))
                continue
            if poc_task["status"] in CLOSED_STATUSES:
                held.append((label, f"its POC {item['poc']} ({poc_task['ref']}) is {poc_task['status']}"))
                continue
            members, joins = [item], poc_task
        elif kind == "poc":
            members = [item] + [i for i in items if i["kind"] == "checkpoint" and i["poc"] == label]
            joins = None
            if len(members) == 1:
                held.append((label, "the POC has no checkpoints in the plan"))
                continue
        else:
            members, joins = [item], None
        group_labels = {m["label"] for m in members}
        reasons = [r for m in members for r in (blocker(t, group_labels) for t in m["depends"]) if r]
        if reasons:
            held.append((label, "; ".join(dict.fromkeys(reasons))))
        else:
            groups.append((members, joins))
    return groups, held


def resolve(token, created, own_tasks, tasks_by_ref, tasks, contexts):
    """The task ref a `Depends on:` token names, once its group is created."""
    if token in created:
        return created[token]
    if token in own_tasks:
        return own_tasks[token]["ref"]
    parts = token.split()
    if len(parts) == 1:
        return parts[0]
    return structured_children(tasks_by_ref[parts[0]]["id"], tasks, contexts)[parts[1]]["ref"]


def rewrite_plan(description, extracted):
    """The description without the extracted items, and with every remaining
    `Depends on:` label that named one replaced by its task ref."""
    for label, start, end in sorted(plan_spans(description), key=lambda span: -span[1]):
        if label in extracted:
            description = description[:start] + description[end:]

    def rewrite(match):
        tokens = [t.strip() for t in match.group(1).split(",") if t.strip()]
        return "Depends on: " + ", ".join(extracted.get(t, t) for t in tokens)

    plan_match = PLAN_SECTION.search(description)
    if plan_match:
        body = re.sub(r"^Depends on:[ \t]*(.*)$", rewrite, plan_match.group("body"), flags=re.MULTILINE)
        description = description[:plan_match.start("body")] + body + description[plan_match.end("body"):]
    return description


def run(global_args, *args):
    result = subprocess.run(["aven", *global_args, *args], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(f"aven {' '.join(args)} failed:\n{result.stderr.strip()}")
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--epic", required=True, help="the started project epic")
    parser.add_argument("--db", help="aven database path")
    parser.add_argument("-n", "--dry-run", action="store_true", help="show what would be extracted")
    args = parser.parse_args()
    global_args = ["--db", args.db] if args.db else []

    tasks, contexts = load(global_args, ["list", "--all", "--json", "--all-projects"])
    epic_context = run_aven(global_args, "context", args.epic, "--json")
    epic_id, epic_ref = epic_context["task"]["id"], epic_context["task"]["display_ref"]
    if epic_context["metadata"].get("kind") != "project":
        parser.error(f"{epic_ref} is not a kind=project epic")
    if epic_context["task"]["status"] != "active":
        parser.error(f"{epic_ref} is {epic_context['task']['status']}; only a started (active) epic is extracted from")

    groups, held = plan(epic_context, tasks, contexts)
    tasks_by_ref = {t["ref"]: t for t in tasks}
    own_tasks = structured_children(epic_id, tasks, contexts)
    description = epic_context["task"]["description"]
    spans = {label: (start, end) for label, start, end in plan_spans(description)}
    project = epic_context["project"]["key"]

    created, drafts = {}, []
    for members, joins in groups:
        for item in members:
            start, end = spans[item["label"]]
            metadata = item_metadata(item["label"], item["kind"], item["poc"])
            missing = [s for s in TODO_SECTIONS.get(item["kind"], []) if s not in item["sections"]]
            status = "backlog" if missing else "todo"
            if missing:
                drafts.append((item["label"], missing))
            if args.dry_run:
                created[item["label"]] = f"<{item['label']}>"
                print(f"would add  {item['label']:<8} {status:<8} {item['title']}")
                continue
            with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False) as body:
                body.write(item_description(description[start:end]))
            output = run(global_args, "add", item["title"], "--project", project, "--status", status,
                         "--description-file", body.name,
                         *(flag for key, value in metadata.items() for flag in ("--metadata", f"{key}={value}")))
            Path(body.name).unlink()
            ref = re.match(r"created (\S+)", output).group(1)
            created[item["label"]] = ref
            run(global_args, "epic", "add", ref, epic_ref)
            print(f"added      {item['label']:<8} {status:<8} {ref} {item['title']}")
        if args.dry_run:
            continue
        for item in members:
            for token in item["depends"]:
                run(global_args, "dep", "add", created[item["label"]],
                    resolve(token, created, own_tasks, tasks_by_ref, tasks, contexts))
        poc_ref = joins["ref"] if joins else created[members[0]["label"]]
        for item in members:
            if item["kind"] == "checkpoint":
                run(global_args, "dep", "add", poc_ref, created[item["label"]])

    for label, reason in held:
        print(f"held       {label:<8} {reason}")
    for label, missing in drafts:
        print(f"draft      {label:<8} backlog until written with the user: {', '.join(missing)}")
    if not created:
        print("nothing ready to extract")
        return 0
    if args.dry_run:
        return 0

    # Re-read right before writing: tasks are already created, so only the
    # plan edit is guarded, against changes made while they were.
    current = run_aven(global_args, "context", epic_ref, "--json")["task"]["description"]
    with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False) as body:
        body.write(rewrite_plan(current, created))
    run(global_args, "text", "set", epic_ref, "description", "--file", body.name,
        "--if-sha256", hashlib.sha256(current.encode()).hexdigest())
    Path(body.name).unlink()

    tasks, contexts = load(global_args, ["list", "--all", "--json", "--all-projects"])
    epic_ids = {epic_id, *(c["id"] for c in run_aven(global_args, "show", epic_ref, "--json")["epic_children"])}
    errors, warnings = lint([t for t in tasks if t["id"] in epic_ids], contexts)
    for error in errors:
        print(f"ERROR  {error}")
    for warning in warnings:
        print(f"warn   {warning}")
    if not errors:
        print("lint ok")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
