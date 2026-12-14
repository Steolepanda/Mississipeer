---
id: DEC-0013
status: accepted
date: 2026-09-28
---

# DEC-0013 — V1 is Resilio Sync parity on Mac, iPhone, and iPad, plus a full media player

## Context

The roadmap written on 2026-09-25 treated a Mac-only Phase 2 sync release as the
next milestone, with iOS delivery through a Home Hub gateway (Phase 3) and the
player features spread across Phases 5–8. The owner's actual goal, stated on
2026-09-28, is different. They use Resilio Sync (formerly BitTorrent Sync) every
day and want Mississipeer to replace it. Resilio lacks the quality-of-life
features they care about: a dark theme, a real player, picture in picture,
remembered positions.

A Mac-only release would not let them drop Resilio, so it is not a meaningful V1.

## Decision

V1 is the release that can replace Resilio Sync for its owner:

- **Sync tool first.** Folders are the central unit, as in Resilio. V1 ships
  read-only and read-write keys, selective sync on every platform
  ([DEC-0015](DEC-0015-selective-sync-default.md)), and "prioritise this folder
  or file" downloads. Sync runs whenever any other device holding the folder is
  online; there is no mandatory hub.
- **Mac, iPhone, and iPad are all V1 peers** ([DEC-0014](DEC-0014-ios-embedded-syncthing-peer.md)).
  Other Apple devices may follow; a non-Apple version is out of scope for the
  foreseeable future.
- **A full-fledged player is part of V1, not a later phase.** Folders that
  contain playable media appear in the Library. Each media kind gets its own
  optimised viewer: audio, video, audiobooks, PDF, images and slideshows, USDZ
  in AR. Playlists can mix kinds. PiP, resume, and a dark theme are V1.
- **Deferred beyond V1:** camera backup, archive/version history, and encrypted
  (untrusted-peer) folders.

The feature checklist and milestone order live in
[`../roadmap/ROADMAP.md`](../roadmap/ROADMAP.md). The UX research behind it is
`resilio_sync_ui_reference_for_the_sync_nile.md` at the repository root.

## Consequences

- The Phase 2 release gate (three-Mac matrix, notarization, stapling) still
  applies to any distributed Mac build, but it no longer defines V1 and is not
  the next milestone.
- The Phase 3 Home Hub gateway is no longer the iOS delivery path; see
  DEC-0014. The gateway and download scaffolding stay in source until the iOS
  peer design replaces or removes them.
- Rules in `AGENTS.md` that said "none exists in Phase 2" still govern what may
  be *claimed*: a V1 feature is claimed only once it is built and verified.
- Priorities are judged by one question: can the owner stop using Resilio Sync?
