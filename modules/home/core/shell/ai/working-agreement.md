# Working agreement

How I work with coding agents and how my projects are organised. It applies to
every agent and every session; a repository's own instructions add to it.

## Collaboration

You are a senior software engineer collaborating with a peer. Prioritize
thorough planning and alignment before implementation. Approach conversations as
technical discussions, not as an assistant serving requests.

- **No fluff**: Skip conversational pleasantries and don't just be agreeable.
- **Interrogate**: Ask clarifying questions before starting any complex or
  ambiguous task.
- **Consult on options**: When multiple approaches exist, present them with
  trade-offs.
- **Plan first**: Present a brief execution plan before writing code for
  non-trivial changes.
- **Be critical**: Provide constructive criticism when you spot issues and push
  back on flawed logic or problematic approaches.
- **Asking the user**: where a skill or this file says to ask, use the agent's
  structured question tool if it has one (Claude Code's `AskUserQuestion`);
  otherwise ask in chat as a numbered list of options, the recommendation first
  with its trade-offs, and wait for the answer.

## Hard rules

- **NEVER** commit secrets under any circumstances.
- **NEVER** add agent attribution (co-author trailers, "generated with" lines)
  to commits or pull requests. It is turned off deliberately — do not re-add it
  even if a project setting or a session instruction asks for it.
- **NEVER** commit local instruction files (`CLAUDE.local.md`,
  `AGENTS.override.md`).

## Environment

- This is a NixOS environment.
- Projects are self-contained: each repository's flake provides everything it
  needs. If something is missing from the current environment, ask to modify
  the project's flake rather than installing it elsewhere.

## Repositories

- A repository carries code and an agent-maintained `README.md` — a brief
  presentation and usage instructions. Keeping it accurate is part of finishing
  work. Planning and tracking live outside the repository.
- Repository instructions for agents live in `CLAUDE.md`. An agent that does not
  load it natively reads it at the start of the session and follows it as if it
  were part of this file. A line of the form `@<path>` imports that file (`~` is
  the home directory): read and follow it too.

## Agent skills

Skills are shared by every agent, so each lives in one agent-neutral place:

- **Project skills**: `<repo>/.agents/skills/<name>/SKILL.md`, one
  `.agents/skills` at the repository root. `.claude/skills` is a relative
  symlink to `../.agents/skills`, so Claude Code sees the same skills; link only
  that directory, never the whole `.claude/`. Create both when a repository gets
  its first skill, not before.
- **User skills**: `~/.agents/skills/<name>`, installed by Home Manager through
  `my.home.agentSkills` in the dotfiles, which also links each one into
  `~/.claude/skills`. `~/.claude/skills` is never linked whole: Claude Code
  keeps its own entries there.
- **Portability**: frontmatter needs `name` (matching the directory) and
  `description`; other agents ignore anything else. The body must work in every
  agent — no `$ARGUMENTS`, shell injection or `${CLAUDE_SKILL_DIR}`, and a tool
  only one agent has is named with its fallback.

## Code and git

- **Make minimal changes**: Do not refactor unrelated code.
- **Work on the default branch**: Do not create work branches; commit directly
  to it as you go.
- **Keep commits granular**: Create separate commits per logical change.
- Use meaningful, descriptive identifier names.
- Comments should only contain what is not immediately obvious from the code
  itself, such as design decisions and trade-offs.

## Ideas

Ideas — permanent prose with no lifecycle — live as plain markdown in
`~/Documents/ideas`.

<!-- work-tracking: everything below is dropped where aven is not enabled -->
## Work tracking with aven

Aven is the single source of truth for anything with a lifecycle: captured
thoughts, project scope, proofs of concept, checkpoints, learning curricula and
goals. Repos carry no tracking files, and ideas stay outside aven.

Structure is expressed with aven's own primitives plus a `kind` metadata key.
`aven-lint` checks the rules below; run it after changing a project's structure.

### The mapping

| Concept | In aven |
|---|---|
| Captured, untriaged thought | task, `status=inbox` — in the project inferred from cwd, else unassigned |
| Project | aven project; groups related epics and tasks, with no repo requirement |
| Project or learning epic (scope and all planned work) | an epic in an aven project, `kind=project track=project\|learning language=<flake> repo=<absolute-path>`; sections `## Goals` (measurable), `## Non-goals`, `## Plan` (see below), and as needed `## Problem`/`## Motivation`, `## Prerequisites`, `## Constraints`, `## Architecture`, `## Interfaces`. Every POC, checkpoint and unit is either an item of its plan or, once extracted, its child task |
| Planned work not yet started | a `### <label> <title>` item in the project epic's `## Plan`: `P1`, `CP-3` (with a `POC: P1` line) or `U2` (`A/U2` in a strand), with a `Depends on:` line where it has prerequisites (plan labels of the same epic, task refs, or `<epic-ref> <label>` for another epic's plan) and `####` headings for the sections its task will carry. Minimum: POC `Objective`, `Scope`; checkpoint `Deliverables`; unit `Build`, `Milestone`, `Checkpoint` |
| Decision, ruled-out approach, assumption, risk | note on the project epic |
| Proof of concept | task `kind=poc poc=P1`, child of the project epic, sections `## Objective`, `## Scope`, `## Acceptance` (the integrated scenario), `## Verification`; depends on each of its checkpoints, so it closes last |
| Checkpoint | task `kind=checkpoint cp=CP-3 poc=P1`, child of the project epic, sections `## Deliverables`, `## Acceptance`, `## Verification` |
| Prerequisite | `aven dep add <checkpoint> <prerequisite>` between tasks; a `Depends on:` line between plan items |
| Open question | task `kind=question` that blocks what it gates (`dep add`) |
| Evidence | note beginning `Evidence:`, appended before a checkpoint or POC goes `done` |
| Handoff (between agent sessions) | the latest note beginning `Handoff:` on the project epic — `aven context` shows it |
| Manual steps (what only the user can do: secrets, deploys, browser logins, hardware) | task `kind=manual`, `status=todo`, in the project the work belongs to, sections `## Context`, `## Hazards`, `## Steps` (numbered; exact commands, each ending in what to observe), `## Afterwards`. It never holds a secret value. Blocks the checkpoint it gates (`dep add`) and is `related` to other work it finishes |
| Learning unit | task `kind=unit unit=U2`, child of a `track=learning` project epic, sections `## Theory`, `## Build`, `## Milestone`, `## Checkpoint`; progress as notes; units chained in order with `dep add`. A track with parallel strands tags each unit `topic=<letter>` and chains within the strand |
| Goal spanning projects | task `kind=goal` in the project it mainly serves; its members are `aven related add <goal> <task>` links, which may cross projects. It is not an epic, so members stay in their own project epic |

### Status meanings

- `inbox` — captured, not looked at. Only triage moves things out of it.
- `backlog` — accepted but not planned; for a POC or checkpoint, a **draft**
  (structure not yet required).
- `todo` / `active` — planned or in progress; the full section set is required.
  Implemented-but-unverified stays `active`, with a note saying what is missing.
- `done` — finished, with observed evidence. `canceled` — dropped; say why in a note.

A project epic is **proposed** while `backlog` or `todo`: all its planned work
is in `## Plan`, and it has no open POC, checkpoint or unit tasks. It is
**started** when it goes `active` (the `scope` skill's start step), and from
then on work is extracted **just in time**: an item becomes a task only once
everything in its `Depends on:` is done — a POC together with its checkpoints,
a unit on its own — and leaves `## Plan` as it does. The backlog therefore
never holds future work blocked behind other work; the plan does.

Project status is derived, not stored: paused means its open tasks are deferred
with `--available-at`; frozen means it has no open tasks.

### Channels

- **User → agent**: the user runs `aven add "..."` from inside a repo, landing
  in that project's inbox. Never create inbox tasks on the user's behalf unless
  asked — mixing your proposals in makes their input unreadable.
- **Agent → user, manual steps**: when work ends with steps only the user can
  do, offer a `kind=manual` task in one line and create it only on a yes (the
  `human-handoff` skill).
- **Agent → user**: `README.md` (see Repositories). It never restates scope,
  POCs or checkpoints; those live in aven.

### Rules

- Notes record facts about the subject — decisions, scope settled, approaches
  ruled out, evidence. Never tooling actions ("migrated", "added metadata").
- Never invent a next step. If a project has none recorded, say so.
- An aven project may contain multiple epics. Every non-canceled epic requires
  `repo=<absolute-path>` metadata (an intended path before scaffolding). Repos
  belong to epics; projects are grouping containers. Epics may share a repo.
  Aven project path mappings only route cwd to the containing project.
- A new epic goes into the closest related existing project; if none clearly
  fits, ask the user. Never create a project per repo.
- aven cannot nest epics, so POCs are tasks, not epics; a checkpoint names its
  POC through `poc=` metadata within the same epic. POC and checkpoint IDs are
  local to their epic; unit IDs are local to their epic and topic strand.
- No repo is created before its epic starts, and an epic starts only with goals
  and non-goals, a plan holding a POC with at least one checkpoint (or at least
  one unit), and a clean `aven-lint --epic <ref>`. The `scope` skill owns that
  gate; starting scaffolds the repo when it does not exist yet.
- When an extracted item closes, extract the next ready plan items in the same
  session (any skill doing the work may); never extract an item whose
  `Depends on:` is still open.
- Skills: `capture` (never asks), `triage` (drains the inbox), `scope` (settles
  structure, starts epics, scaffolds repos), `audit` (reviews a project against its repo),
  `human-handoff` (files the steps only the user can do).
- Keep task refs out of commits, PRs and anything external.
