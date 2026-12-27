---
name: implement
description: Orient in a started project repo and carry a checkpoint (or a POC's integrated demo) from ready to done - surface the handoff, the user's inbox and ready work, build the selected slice, run its verification, record evidence, close it and extract what becomes ready. Use when the user starts or resumes a session in a project repo, asks where things stand, or wants to implement, continue or finish a checkpoint or POC.
---

# implement

Build one demonstrable slice of a started project epic and close it on
observed evidence. Not an audit (that is `audit`), not a scope change (that is
`scope` or `triage`). Conventions live in the Work tracking section of the
global agent instructions. Respect authorization already given in the session
rather than asking for it again.

## 1. Orient

Run from inside the repo; aven infers the project.

```sh
aven list --status inbox            # what the user wrote: outranks your agenda
aven list --all --json              # find the epic whose repo= is this repo
aven context <epic-ref>             # scope, decisions, latest Handoff: note
aven list --ready
aven list --blocked
aven-lint --epic <epic-ref>
```

Select the epic by its `repo` metadata, not by project membership; if several
share the repo, use the one the user named or ask. Stop and say why when:

- the epic is `track=learning` — the repo's CLAUDE.md (assisted-learning)
  governs those sessions, and it does not let you write the user's code;
- the epic is not `active` — starting it is `scope`'s gate;
- lint reports errors in the work you would select.

Report: the active POC and its acceptance scenario, the checkpoint in progress,
the next ready slice, blockers, and inbox lines that bear on them. If the user
only asked where things stand, stop here.

## 2. Select

Use the user's explicit choice. Otherwise ask (see "Asking the user" in the
conventions), recommending in this order:

1. an `active` checkpoint to resume;
2. the first ready `todo` checkpoint of the active POC — listing order is not
   dependency, so check `aven list --ready`;
3. the POC's integrated demo, when every live checkpoint of it is `done` or
   `canceled` and at least one is `done`. An empty checkpoint queue is not a
   finished project.

Never select a `backlog` draft: its Acceptance and Verification are written
with the user first, then it goes `todo`. Never select blocked work. An inbox
line is not work until it is a checkpoint — placing it is a `triage` or
`audit` pass; offer that rather than building against an unwritten acceptance.

A checkpoint too large for one coherent demonstration is split through the
plan: new checkpoint items with the right `POC:` line, the original canceled
with a note naming its replacements and its dependents redirected. Build only
the authorized slice.

## 3. Build

```sh
aven context <checkpoint-ref>       # Deliverables, Acceptance, Verification
aven edit <poc-ref> --status active          # first checkpoint of the POC
aven edit <checkpoint-ref> --status active
```

Check `git status` first and leave unrelated edits alone; stop if they
overlap the slice. Read the code around the change and follow the repo's
conventions. Implement the Deliverables and nothing past them — work no
checkpoint covers is scope drift; say so.

Run the repo's normal checks (its flake devshell and check recipe), then the
checkpoint's `## Verification` exactly as written. Acceptance is established
only by its fixtures and the observed output matching it; compiling, or
passing unrelated tests, is not.

If checks or the demonstration fail and the fix is outside the slice, stop:
leave the checkpoint `active` with a note saying what is missing and the
executable next step. Never weaken acceptance to get a pass.

## 4. Close

```sh
aven note <checkpoint-ref> "Evidence: <what was observed; command, fixture or artifact to reproduce it>"
aven edit <checkpoint-ref> --status done
aven-extract --epic <epic-ref>      # carries out the plan: newly ready items become tasks
aven-lint --epic <epic-ref>
```

Before a POC's final acceptance run, have one fresh subagent critique the
integrated result against its Objective, Scope and Acceptance. Verify each
finding yourself, fix the valid ones inside the slice and report the rest.
One round only. Without subagents, do the critique as a separate pass and say so.

For the POC demo: run its `## Acceptance` scenario end to end; only a passing
run earns the POC its `Evidence:` note and `done`. Do not reopen finished
checkpoints or invent work to finish a POC, and do not start the next POC's
work unprompted — extraction makes it available, the user picks it up.

Extraction may leave new POCs or checkpoints as `backlog` drafts; name them in
the report, since they need Acceptance and Verification from the user.

When the epic has no plan items and no open child tasks left after that,
compare the result with its `## Goals` and offer to close it: ask the user,
and set the epic `done` only on a yes, after an `Evidence:` note on how each
goal was met. A goal not met means the plan is missing work, which is a
`scope` conversation, not a reason to close.

## 5. Commit and hand off

Commit each closed checkpoint on the default branch: its code, tests and any
README change, one commit per checkpoint. Update `README.md` only for
behaviour that is now delivered and verified; never restate scope or plan.
Never commit through failing checks.

Leave a new note on the epic beginning `Handoff:`, in the `handoff` skill's
format — the current POC and checkpoint, what is blocked, and one executable
next action. Report what was
delivered, the evidence, what extraction made ready, and anything left for
the user; if that includes steps only they can do, offer a `human-handoff`
in one line.
