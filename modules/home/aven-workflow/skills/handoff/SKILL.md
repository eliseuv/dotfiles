---
name: handoff
description: Record where a session stopped so a later one can continue - the concrete goal, the verified state and the one next step - as a Handoff note on the repo's project epic (or a fallback task when there is none). Use when the user is leaving, pausing or stopping mid-work, wants to pick this up later, or asks for a handoff of the session's state. Not for steps only the user can do (secrets, deploys, logins): that is human-handoff.
---

# handoff

Leave the next session a snapshot it can act on without this conversation:
what we are trying to achieve, where it stands, and what to do next.
Conventions live in the Work tracking section of the global agent
instructions; the handoff is the latest note beginning `Handoff:` on the
project epic. `pickup` is the skill that reads it.

## 1. Resolve the target

Run from inside the repo.

```sh
aven list --all --json              # the epic whose repo= is this repo
```

Select the `kind=project` epic by its `repo` metadata, not by project
membership; if several share the repo, use the one the session worked on or
ask. Find the current unit or checkpoint: the one `active`, else the one the
session was about. No epic matches: go to step 4.

## 2. Collect, from observation

Re-check the state now; do not write it from memory of the conversation.

```sh
git status --short; git log --oneline -5
aven context <unit-or-checkpoint-ref>
```

Run the repo's build or check if the session touched code, and record the
result as observed.

Then select what goes in. The handoff is about the **goal**, not the
conversation:

- Keep what moved the goal or bears on the next step: what was built, what is
  half-done, what is uncommitted or unpushed, what blocks.
- Drop side conversations that are settled: editor and tooling detours,
  questions answered on the way, anything the next session does not need to
  act on.
- A durable decision taken this session (an approach chosen, one ruled out)
  is its own `Decision:` note on the epic, not a line in the handoff — the
  handoff is replaced by the next one, decisions are not.
- Never invent a next step. If none was agreed, write `Next: none recorded`
  and say so in the report.

## 3. Write

The note has this format, one line each, `Open:` omitted when empty:

```
Handoff: <the concrete outcome being worked toward, naming the unit or checkpoint ref>
Stopped at: <observed state: what exists, check results, committed/pushed or not>
Next: <one executable action>
Open: <half-done work or decisions waiting on the user>
```

```sh
aven note <epic-ref> "Handoff: …"
```

On a `track=learning` epic also leave a progress note on the current unit, as
the repo's assisted-learning rules ask. The two notes split by lifespan: the
progress note holds what stays true (what got built, what was settled, what
tripped the user up, which questions are open); the handoff holds what the
next handoff replaces (observed state, half-done work, the next action). Keep
build results, uncommitted files and the next step out of the progress note;
the handoff names the unit ref, which is the link between them. Never put in
either note a solution that was held back from the user: describe the problem
they are on, not its answer.

## 4. No epic for this repo

Keep one fallback task per repo rather than creating a project or epic:

```sh
aven list -A --metadata kind=handoff --metadata repo=<abs-repo-path> --json
```

- An open one exists: replace its description with the new four lines
  (`aven edit <ref> --description-stdin`).
- None: `aven add "Handoff: <repo name>" --status todo --metadata kind=handoff
  --metadata repo=<abs-repo-path> --description-stdin`. It lands in the
  project cwd infers, else unassigned.

Tell the user that `triage` will move it onto an epic once one exists.

## 5. Report

Show the note as written, and where it went. If work still waits on steps only
the user can do, offer a `human-handoff` in one line.
