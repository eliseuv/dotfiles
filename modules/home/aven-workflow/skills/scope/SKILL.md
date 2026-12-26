---
name: scope
description: Scope a new project or learning track in aven, or revise an existing one - interrogate the user into goals, non-goals and a plan of proofs of concept with demonstrable checkpoints (or a curriculum of units for a learning track), kept in the epic's description until work begins; then start the epic - scaffold its repository and extract the first ready work into tasks. Use when the user wants to start, plan, scope, spec out or iterate on a project or learning track, begin work on one, or create the repo for one.
---

# scope

Settle what a project (or learning track) is before anything gets built, and
record it in aven as structure, not as a document. The
mapping is in the Work tracking section of the global agent instructions; this
skill assumes it.

## 0. New, or a resume?

```sh
aven project list
aven list --project <key> --all --json      # resume: what exists
aven list --project <key> --status inbox    # resume: what the user wrote
```

Read the user's goals list if they have one for context, never as something to
edit. On a resume, **fold the project's inbox in first** — the user's own input
outranks your agenda — then gap-fill rather than re-interview.

A repo maps to an **epic**, never to a project. Place the new epic in the
closest related existing aven project (`aven project list`, then skim each
candidate's epics); when no project clearly fits, or two fit equally, ask the
user. Never create a project just to hold one repo's epic — create one only
when the user asks for it:

```sh
aven project create <name> --prefix <PREFIX>
```

A project may hold several independent epics and needs no repo. The epic owns
its repo through `repo=<absolute-path>` metadata; record the intended path
while scoping, before scaffolding. Epics may share a repo. Aven project path
mappings only provide cwd inference, routing the repo to the containing
project, and are added after the repo exists.

## 1. Critique before capturing

Stress-test the premise before interrogating: the closest existing solution
(including another aven project — `aven search -A`), the hidden hard part, the
failure-prone assumption, and the cheapest experiment that would disprove the
premise. Prefer that experiment, or a small end-to-end slice, as the first
checkpoint. Let the critique change what you ask next.

## 2. Interrogate by uncertainty

Ask (see "Asking the user" in the conventions), at most three meaningful questions per round, each with a
recommendation and real trade-offs. **Write every settled answer into aven
immediately** — no batching behind "shall I apply?"; the answer is the go-ahead.
Keep going until the user is satisfied, checking back in ("does this cover it?").

**The project epic** — one epic for this repo or learning track, holding its
scope and, in its `## Plan`, every POC, checkpoint and unit until work starts
(§4): `aven add "<name>" --epic --metadata
kind=project --metadata track=project|learning --metadata language=<flake>
--metadata repo=<absolute-path> --project <key> --status backlog`,
description sections in this order, as they settle:

- `## Problem` (project) or `## Motivation` (learning)
- `## Goals` — measurable. For learning, a capability ("implement a TLS
  handshake from the RFC and explain each message"), not a topic; offer two or
  three phrasings at different ambition levels.
- `## Non-goals` — push for at least two explicit exclusions.
- `## Prerequisites` (learning) — what the user already knows, so the curriculum
  doesn't start three units too early.
- `## Constraints`, `## Architecture`, `## Interfaces` (project, as needed for
  the current POC — not speculative infrastructure).
- `## Plan` — the POCs and checkpoints, or the units, as items (below). Nothing
  planned becomes a task while the epic is proposed.

`language` names a template in `~/Projects/templates/` (a directory there; `rust` is
a whole workspace, `rust-shell` only its dev shell); a track wanting something
without one is a legitimate answer, but say a template must be written before
scaffolding. Decisions, ruled-out approaches and
assumptions are notes on the project epic.

### Plan items

Each planned POC, checkpoint or unit is a `###` item in `## Plan`, written so
that extracting it later (§4) is mechanical: its `####` headings become the
task's `##` sections, its label its metadata, its `Depends on:` line its
`dep add` links. Prose before the first item is allowed.

```markdown
## Plan

### P1 Parse and echo one message
#### Objective
...
#### Scope
...

### CP-1 Round-trip a fixture
POC: P1
Depends on: CP-2
#### Deliverables
...
```

`Depends on:` takes plan labels of this epic, task refs (`CAR-DD9A`), or
`<epic-ref> <label>` for an item in another epic's plan. Order of listing is not
dependency.

### Project: POCs and checkpoints

aven cannot nest epics, so POCs and checkpoints become plain tasks in the
project epic (`aven epic add <task> <project-epic>`) when extracted.

- **POC** — item `### P<n>`, task `kind=poc poc=P<n>`, sections `Objective`,
  `Scope` (POC-specific exclusions too), and by extraction `Acceptance` (an
  integrated, end-to-end scenario — completing checkpoints does not prove
  integration) and `Verification`. Its task depends on each of its checkpoints
  (`aven dep add <poc> <checkpoint>`), so it closes last, on its own
  `Evidence:` note. Later POCs may carry only objective and scope; don't
  pretend their implementation is decided.
- **Checkpoint** — item `### CP-<n>` with a `POC: P<n>` line, task
  `kind=checkpoint cp=CP-<n> poc=P<n>`, sections `Deliverables`, and by
  extraction `Acceptance` (pass/fail) and `Verification` (reproducible:
  commands, fixtures, expected output). Prefer a narrow vertical slice that
  exposes the architectural risk over a horizontal subsystem checklist.
  `Deliverables` name the dependencies the checkpoint introduces, each in the
  first one that uses it; a setup checkpoint adds none ahead of time.
- **Open question** — task `kind=question` that `dep`-blocks what it gates (the
  epic itself while nothing is extracted). Park remaining uncertainty this way
  rather than expanding interrogation indefinitely.

Never manufacture evidence; it is recorded only after a demonstration runs. If
an answer changes settled scope, cancel the superseded checkpoint with a note
naming its replacement and redirect its dependents.

### Learning: the curriculum

Not before goals, prerequisites and non-goals are settled — units guessed early
get thrown away. Each unit is an item `### U<n>` in `## Plan` (`### A/U<n>` in a
track with independent strands, chained within its strand), sections `Theory`,
`Build`, `Milestone`, `Checkpoint` (a question the user answers without notes),
chained by `Depends on:`. Extracted, it is a task `kind=unit unit=U<n>`
(`topic=<letter>` in a strand) whose deps mirror that line.

- Every unit ends in something built; "understand X" cannot be checked.
- Order by dependency, not by textbook tradition.
- Naive before optimised: the literal implementation comes first and survives
  as a differential-test oracle.
- Safety, security and concurrency invariants belong in the unit that
  introduces the thing, not a cleanup unit at the end.
- Five to eight units for most tracks.

## 3. Finish a scoping pass

```sh
aven-lint --epic <ref>
```

Resolve substantive gaps rather than filling placeholders.

Before asking for sign-off on a new or substantially changed plan, have one
fresh subagent read only the epic and challenge it: untestable acceptance,
missing dependencies, hidden risk, a cheaper first experiment. Bring the user
the findings that hold up, with a recommendation; don't rewrite settled scope.
One round only.

Leave a note on the
project epic beginning `Handoff:`, in the `handoff` skill's format, naming the
current POC and checkpoint (or
unit) — for a proposed epic, the first ready plan item — and an executable next
action; the latest such note is the handoff. Present the acceptance
scenario, first slice, boundaries, decisive choices and open questions, and get
sign-off unless it was already given this session.

## 4. Start the epic — only when asked, and only through the gate

Starting is one act: the epic goes `active`, its repo is scaffolded if it does
not exist yet, and its first ready work is extracted.

**The gate.** Refuse, and say why, unless all hold:

- `aven-lint --epic <ref>` reports no errors;
- the project epic exists with goals and non-goals;
- project: `## Plan` holds a POC with at least one checkpoint; learning: at
  least one unit;
- the repo either exists already or its destination does not.

### Extract the ready items

An item is ready when everything in its `Depends on:` is done. Set the epic
`active`, then run `aven-extract --epic <ref>` (`-n` previews). It extracts
every ready item — a POC together with its checkpoints — with metadata,
sections and dependencies, removes it from `## Plan`, points remaining
`Depends on:` lines at the new refs and lints the epic. Never extract by hand.

A POC or checkpoint without `Acceptance` and `Verification` comes out as a
`backlog` draft: write those with the user, then move it to `todo`. Leave a
`Handoff:` naming the extracted work.

The same extraction runs whenever an extracted item closes and the next plan
items become ready, in whichever session closes it.

### Scaffold the repo

Only when the epic's repo does not exist yet. Destination: the epic's `repo` path, normally
`~/Projects/project/<name>` or `~/Projects/learning/<name>`.
Scope and lint this epic independently of other epics in the same project.
POC, checkpoint and unit IDs are local to the epic (and topic for units).

```sh
REPO=~/Projects/<project|learning>/<name>
FRAGMENTS=<this skill's directory>/assets/gitignore
nix flake new -t ~/Projects/templates#<language> "$REPO"
# Replaces the template's own, which ignores .envrc. For a variant such as
# rust-shell the second is its base language's; omit it if absent.
cat "$FRAGMENTS/base.gitignore" "$FRAGMENTS/<language>.gitignore" >| "$REPO/.gitignore"
git -C "$REPO" init
aven edit <ref> --metadata "repo=$REPO"
aven project path add <key> "$REPO"
```

- **`README.md`** — `# <Title>`, one or two sentences on what it is, then
  installation/usage/prerequisites as warranted. Draw on Problem and
  Interfaces; never restate goals, POCs or checkpoints — they live in aven.
- **`CLAUDE.md`** — learning tracks only: `@~/.claude/includes/assisted-learning.md`,
  added to the template's file if it has one. Project repos need no more than
  the template's; the conventions are global.

**Do not commit.** The initial commit is the user's — say so. Report the repo
path, what was scaffolded, and that `aven list` inside it now resolves to the
project.
