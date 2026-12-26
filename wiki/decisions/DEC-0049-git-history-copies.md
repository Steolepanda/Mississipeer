---
id: DEC-0049
status: accepted
date: 2026-12-25
---

# DEC-0049 — Project folders carry a copy of their Git history

Amends [DEC-0040](DEC-0040-project-folders-and-agent-holds.md), which skips `.git`.

## Context

Syncing a live `.git` can damage it. Skipping it means that the history exists on one Mac
only: 27 of the owner's 36 repositories have no remote.

## Decision

- **Git bundles in the synced folder**, at `.mississipeer-git/<short device ID>/<repository>/`:
  an `index.json` and numbered `.bundle` files. The first holds everything, later ones only
  what is new. Each device writes only below its own ID, so there are no conflicts. A
  `.gitignore` inside keeps the copies out of the repository.
- **Saved by the running app**: 60 s after start, then every 900 s, and with **Save Now**. No
  change costs only a list of references. The references must be the same before and after a
  bundle is made; otherwise it is made again, at most three times.
- **A new first bundle** replaces the rest after 100 bundles, when the additions pass 50 MB
  and the first bundle's size, or when Git no longer has a commit it needs. Old files are
  removed only after the new list is written. Saving needs 2 GB of space to spare.
- **On for projects added on this Mac**; off for folders added before, accepted or joined, and
  for Receive Only folders, whose additions could not be sent.
- **Restore** makes the Git data in a temporary directory, checks it with `git fsck`, and moves
  it in only where there is no `.git`. Working files are never changed.
- **The list comes from other devices and is not trusted**: names, references, object IDs and
  paths are checked, and a link cannot lead a restore out of the folder.
- **Git runs without the owner's settings, hooks or network**, and never through
  `/usr/bin/git`, which opens an install window when the tools are missing. Remote addresses
  are not saved, because they can contain a token.

## Limits

- Uncommitted changes, all but the newest stash, Git LFS objects and a submodule's own data
  are not in the copy. Remotes must be added again. Shallow clones are refused.
- The copy takes about as much space as `.git`, on every device that has the folder.
- Anyone the folder is shared with can read the whole history, including files that were
  deleted later.
- Commits made while the app is closed are saved the next time it runs.
- Restore is for a Mac without the repository. It does not merge new commits into one.
