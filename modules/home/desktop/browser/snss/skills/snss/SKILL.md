---
name: snss
description: Inspect and edit the user's Brave/Chromium browser session (open windows, tabs, history, pinned state) through the snss CLI - list or search open tabs, export URLs, close, move, pin, dedupe or prune tabs, add a tab. Use when the user asks what tabs or windows are open, to find a page they had open, to clean up, reorganise or close tabs, or to change a saved browser session.
---

# snss

`snss` reads and edits Chromium SNSS session files (`Session_*`, `Tabs_*`) in
`~/.config/BraveSoftware/Brave-Browser/Default/Sessions/` (override with
`SNSS_DIR`). A session file is an append-only command log; edits append new
records to a copy of it, never rewrite what is there, so anything the tool does
not understand survives. Output is JSON; `--text` gives a compact table for
`dump`, `urls` and `search`.

## Reading (always safe)

Reading never writes anything and works while the browser runs. The live file
is what the browser last flushed, so very recent tabs can be missing.

```sh
snss files                          # session files, newest last
snss urls --text                    # window, tab id, title, URL of every tab
snss search "<text>" --text         # tabs whose URL or title in any history entry matches
snss urls --all                     # every history entry, not just the current page
snss dump --no-history              # full model: windows, bounds, tabs, pinned, groups
snss dump --raw                     # every record with its id, for debugging
```

- `Session_*` is the open windows. `Tabs_*` is the browser's tab-restore
  store (recently closed tabs, often thousands): read-only, and bulky, so use
  `urls`/`search` on it, not `dump`.
- Pick a file with `-f <path>`; the default is the newest `Session_*`.
- Tab and window ids come from these commands; never invent one.
- Session data is the user's browsing history. Report what the request needs;
  don't paste whole dumps into notes, commits or anything external.

## Editing

Edits: `close-tab <id>...`, `close-window <id>`, `pin <id>`, `unpin <id>`,
`dedupe` (close tabs repeating a URL, pinned first), `prune-history [--tab id]`
(keep only the current page), `add-tab <url> [--window w] [--title t] [--pinned]`,
and for ordering:

- `sort --window <w> --by domain|url|title|last-active [--reverse] [--group-by-domain]`
  sorts one window's tabs in a single edit (`--all-windows` sorts each window
  separately; with several windows one of the two is required). Pinned tabs
  stay first and are sorted among themselves. `--group-by-domain` keeps each
  domain together in order of first appearance instead of alphabetical.
- `reorder --window <w> <id>...` sets the full order from a list of ids (`-`
  reads them from stdin). Use it for any order `sort` cannot express, such as
  grouping by topic: work the order out from `snss urls --text`, then apply it
  once. It must name every tab of the window exactly once, pinned first, or it
  is refused.
- `move-tab <id>... [--match <text>] --window <w> [--index n]` moves several
  tabs at once, in the order given.

Never move or sort tabs one at a time in a loop: each edit is a full
read/preview/write cycle, and `sort`/`reorder` do the same job in one. Sorting
is within a window; tabs do not change window unless `move-tab` is used.

Follow this order every time:

1. Read first (`snss urls --text` or `search`) and resolve the user's words to
   exact tab or window ids. Confirm the list with the user when the match is
   fuzzy or touches many tabs.
2. Preview: add `-n` to see the records that would be appended. Nothing is
   written.
3. Write a copy: without `--in-place` the result goes to `./<name>.edited` (or
   `--out`). Re-read it (`snss urls -f <copy> --text`) and show the user the
   difference.
4. Only on the user's go-ahead apply it for real. `--in-place` is refused while
   the browser runs, so ask the user to quit Brave completely first (all
   windows and the background process) and never use `--force` unprompted: a
   running browser overwrites the file on exit and the edit is lost.
   `--in-place` keeps a timestamped backup in `~/.local/state/snss/backups/`;
   say where it is. Brave restores the edited session on its next start only
   if it is set to continue where it left off.

A clean `Tabs_*` edit is not supported (the command refuses); change the
`Session_*` file.

## Caveats to tell the user

- Closing a tab here drops it from the restored session, not from a running
  browser, and the closed tab does not reappear in recently closed.
- `prune-history`, `add-tab` and pinned placement follow Chromium's record
  layout but were not exercised against a real browser restore: do them on a
  copy first and keep the backup.
- `add-tab` stores no page state; Chromium rebuilds it from the URL on load.
- Version 2 (encrypted) session files are rejected, not guessed at.
