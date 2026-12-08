---
name: resume
description: Pick up where an earlier session stopped - read the latest Handoff note on the repo's project epic (or its fallback task), check it against what changed since, and report the goal, the state and the next step before any work starts. Use when the user starts a new session and wants to continue, resume or pick up previous work, or asks where we left off.
---

# resume

Turn the last handoff into a starting point, checked against the repo as it is
now. This skill orients; it does not build. Conventions live in the Work
tracking section of the global agent instructions; `handoff` is the skill
that writes what this one reads.

## 1. Find the handoff

Run from inside the repo.

```sh
aven list --status inbox            # what the user wrote: outranks the handoff
aven list --all --json              # the epic whose repo= is this repo
aven context <epic-ref>             # its latest note beginning Handoff:
```

Select the `kind=project` epic by its `repo` metadata; if several share the
repo, take the one with the most recent `Handoff:` note or ask. The latest
such note is the handoff; earlier ones are history.

No epic, or no `Handoff:` note on it: look for the fallback task.

```sh
aven list -A --metadata kind=handoff --metadata repo=<abs-repo-path> --json
```

Nothing at all: say there is no handoff recorded and stop. Do not rebuild one
from git history and present it as the handoff.

## 2. Check it against what happened since

The handoff is a snapshot; the repo may have moved.

```sh
git log --oneline --since=<note timestamp>
git status --short
aven context <unit-or-checkpoint-ref>   # its notes and status now
```

Compare each line of the handoff to that:

- `Stopped at` no longer true (committed since, files gone, the unit closed):
  say what changed.
- Inbox entries newer than the note outrank its `Next`; name them.
- A `Next` that is already done is not the next step; say so rather than
  inventing another.

## 3. Report and hand over

Report in four short parts: the goal, where it stopped, what changed since,
and the next step (or that none is recorded). Then follow the repo's own rules
for the session:

- `track=learning`: the repo's CLAUDE.md (assisted-learning) governs; the
  user writes the code, so the next step is theirs to take.
- `track=project`: continue with `implement`, which selects and builds the
  slice.

Do not start the next step unprompted.

## 4. Fallback task

If the handoff came from a `kind=handoff` task and an epic for this repo now
exists, offer to move it: write its content as a `Handoff:` note on the epic,
then close the task with a note naming the epic. Do it only on a yes. With
still no epic, leave the task open.
