---
id: DEC-0015
status: accepted
date: 2026-09-28
---

# DEC-0015 — Selective sync is the default on every platform

> [DEC-0032](DEC-0032-online-only-again-and-item-states.md) builds "online only
> again" and clarifies the first invariant for choosing a removed file again in a
> Send & Receive folder.
> [DEC-0060](DEC-0060-selective-sync-for-any-folder.md) lets a folder added from this
> device's disk turn selective sync on too.

## Context

Selective sync (see a folder's full contents, download only what you want) is
Resilio's strongest feature, but Resilio charges for it on desktop and offers it
free only on mobile. Storage is not only a phone problem: the owner's MacBook
Air (256 GB) has less space than their iPhone (512 GB). Syncthing has no
placeholder files; it syncs everything that is not ignored.

## Decision

- When a device accepts or joins a folder, it defaults to **selective**: the
  whole folder can be browsed, and file contents are downloaded only on demand
  or when the user marks an item to keep offline. "Keep everything" is an
  explicit per-folder opt-in on every platform, free.
- A folder that was added from this device's own disk always keeps its full
  contents; selective applies to data arriving from peers.
- Users can prioritise a folder or file so it downloads ahead of the rest.
- Mississipeer implements selective sync on top of Syncthing: it owns the
  folder's ignore patterns (unselected items are ignored locally) and uses
  Syncthing's download-priority REST call for "prioritise". The user never edits
  ignore patterns directly.

## Invariants

- **Removing a local copy is never a deletion.** Dropping an item back to
  "online only" must never be announced to peers as a delete, and must never
  delete the file on any other device ([DEC-0011](DEC-0011-non-destructive-sync.md)).
- Selective state is independent of the folder mode (Send Only, Receive Only,
  Two-Way) in [DEC-0012](DEC-0012-conservative-mode-defaults.md), and neither
  may silently change the other.
- The app must show a clear state for every item: on this device, online only,
  downloading, or waiting for a device.

## Open points to verify before building

- Browsing needs the peers' view of files this device ignores. Verify that
  Syncthing v2.1.2's REST API exposes that listing for locally ignored paths.
  If it does not, a Mississipeer-level catalogue is needed. Carrying file names
  in signed manifests would break [DEC-0006](DEC-0006-manifest-privacy.md) and
  would need its own decision.
- Confirm that Syncthing's download-priority call behaves well for a whole
  folder, not just a single file.
- The first Mac implementation shows placeholders inside the app only. System
  placeholders in Finder or Files (File Provider) are a later step.

## Consequences

- Today's accept flow (a Receive Only folder that downloads everything) becomes
  the "Keep everything" option rather than the default.
- The Library must list online-only items and show that they are not on this
  device, and playing one must fetch it first.
- Tests must cover that an ignore-pattern change never deletes remote data.
