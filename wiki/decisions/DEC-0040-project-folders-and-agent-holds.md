---
id: DEC-0040
status: accepted
date: 2026-12-04
---

# DEC-0040 — Project folders skip generated files; agents hold a folder while they work

> Amended by [DEC-0048](DEC-0048-several-folders-at-once.md) (more skip rules, also for accepted
> folders) and [DEC-0049](DEC-0049-git-history-copies.md) (copies of the Git history).

## Context

The owner wants to sync folders that are work in progress, often edited by coding
agents, without half-finished changes going out or incoming changes landing under
the agent. [DEC-0024](DEC-0024-local-agent-sync-coordination.md) gave agents an
explicit pause, but an agent that crashed left the folder paused for good, and two
agents could not share a folder. The owner also asked that Git data, caches and
similar files not sync by default.

## Decision

### Project folders

- `ManagedSyncFolderRecord.project` (`ProjectFolderSettings`) marks one. It is
  device-local and macOS-only, and an optional key: no schema bump.
- Adding a folder on the Mac marks it automatically when its top level holds a Git
  repository, an Xcode project or a common package manifest, or a repository lies
  within three levels (at most 2,000 entries looked at).
- **Always skipped, at any depth:** `node_modules`, `.build`, `DerivedData`, `.next`,
  `.venv`, `__pycache__`, `xcuserdata`, `.claude/worktrees`. **Skipped unless turned
  on:** `.git`. Names that can hold real work (`build`, `dist`, test output, plain
  `.gitignore` entries) are only suggested; the owner ticks them.
- The rules are a marked block at the top of `.stignore`. Other lines are the owner's
  and are kept. For a new folder the block is written to disk **before** the folder is
  registered; if that fails the folder is not added. Every refresh repairs the block.
- No rule uses Syncthing's `(?d)`: a skipped item is never deleted because another
  device deleted its parent. The engine then reports that it could not remove the folder.
- A selective folder cannot be a project folder, because selective sync owns its whole
  pattern list (DEC-0031).
- The engine's watcher waits for 120 s of quiet (`fsWatcherDelayS`) with a 1,800 s limit
  for a file that never stops changing (`fsWatcherTimeoutS`). Both are now modelled, and
  the helper's folder rewrites carry them over.
- The media scanner skips the same generated directories in every library.

### Holds

- `mississipeerctl hold`, `renew` and `release` keep a whole folder paused while at
  least one agent holds it. `Sync/agent-holds.json` (version 1, `0600`, own `flock`)
  lists them, apart from `configuration.json` because holds are renewed often.
- The engine is paused when `isPaused` **or** a hold is set. A hold never changes
  `isPaused`, so a release never resumes a folder the owner paused.
- A hold not renewed for 1,800 s expires. The folder resumes once no file outside the
  skipped items has changed for 120 s.
- The helper enforces this on each 5 s pass: it pauses held folders, retires expired
  holds, and finishes a release that was interrupted (`resuming` in the file).
- **Sync Now** in the app ends every hold on a folder. The overridden sessions cannot
  hold it again until they get a new prompt.
- `mississipeerctl resume` refuses while another agent holds the folder (`folderHeld`).
- `claude-hook` handles Claude Code's `UserPromptSubmit`, `PreToolUse`, `Stop` and
  `SessionEnd`. It renews at most every 60 s, prints nothing and always exits 0, because
  Claude Code treats some exit codes as "block" and adds printed text to the conversation.
- `AGENT-SYNC.md` is generated for other agents to read. Mississipeer never reads it:
  free text is easy to misread, and the file can arrive from a peer.

## Alternatives rejected

- **Holding one subfolder with ignore rules.** In v2.1.2 a file that stops being ignored
  gets a version without the other devices' history (`lib/scanner/walk.go`,
  `ShouldConflict` and `DropOthers`), so edits made during the hold would produce
  conflict copies. Pausing the folder does not.
- **Following `.gitignore` automatically.** It often lists things worth syncing, such as
  local settings or media.
- **Only waiting for quiet.** It cannot tell a thinking agent from a finished one, and it
  does not stop incoming changes. It stays as the fallback.

## Limits

- A hold covers the whole synced folder, so each project is best added on its own.
- A hold pauses sync on this Mac; it is not a lock against other programs, and edits made
  to the same file on another device meanwhile still produce a conflict copy.
- The hourly rescan can send changes before two quiet minutes when no agent holds the folder.
- Skipping something that already synced leaves the other devices' copies in place.
  Syncing it again later can produce two versions; the settings sheet warns first.
- iPhone and iPad have no project settings or holds.

## Verification

`ProjectFolderTests`, `ProjectFolderCoordinatorTests`, the hold tests in `AgentSyncTests`,
and `Scripts/test-agent-cli.py` against two pinned engines. Results:
evidence.
