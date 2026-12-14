---
id: DEC-0019
status: accepted
date: 2026-10-02
---

# DEC-0019 — Device-local playlists and media controls

## Context

The player already has an AVPlayer-based session queue and native media
viewers. The remaining player work needs ordered, editable mixed playlists
without changing the engine boundary, losing resume history, or claiming that
the playlists synchronize between devices.

## Decision

- Persist playlists in the existing app-local SQLite `auxiliary_snapshot`.
  Production CRUD uses targeted actor methods in a transaction; it must not call
  `saveSnapshot`, which rewrites media and playback tables. The current encoded
  model already contains playlists, so this adds no database schema version.
- Each playlist occurrence is identified by its `PlaylistItem.id`. Reordering
  preserves that ID; repeated entries may reference the same media UUID and stay
  separate queue occurrences. Unavailable or disconnected references remain in
  the playlist and are skipped during traversal until media is available again.
- Shuffle applies to the active persistent playlist as well as the session
  queue. It visits each available occurrence once per cycle; Previous and the
  next Next reuse the same occurrence history. Shuffle history is bounded to
  one available playlist traversal. Edits and disconnections prune unavailable
  occurrences from the active traversal while retaining their saved playlist
  records; newly available entries join the pending shuffled order. Repeat One
  repeats the current timed item on natural completion, while explicit Next
  still advances and does not wrap at the cycle end.
- Selectable items are resolved through the current registered/acquired media
  catalogue. Timed audio/video stays on AVPlayer; images, PDFs, 3D, and other
  supported documents route to the existing native preview. No new ingestion
  path, network library, playback engine, codec claim, or signed peer format is
  introduced.
- Playlist and resume data remain per-device in V1. Cross-device playlist and
  resume synchronization are V2.
- Audiobook rates are 0.75×, 1×, 1.25×, 1.5×, and 2×, matching the existing
  player rate control and per-item checkpoint. Chapter navigation reads
  AVFoundation chapter metadata. Previous restarts the current chapter only
  after more than three seconds from its start; otherwise it selects the
  preceding chapter.
- Playback checkpoints capture state at each existing trigger and serialize
  writes in trigger order. A delayed restore checkpoint cannot overwrite a
  later seek. Load and stop wait for the selected item's final captured state
  before replacing or clearing it; save errors remain generic.
- One sleep timer is active per player service. The choices are 15, 30, 45, and
  60 minutes. Selecting another replaces the previous timer; expiry pauses and
  checkpoints playback; stopping playback cancels the timer. It is a one-shot
  scheduled task rather than a polling loop.
- Automatic image slides advance every five seconds. The slideshow stops when
  its viewer disappears or its scene becomes inactive, and foregrounding does
  not start it again automatically.
- Now Playing metadata and native remote commands cover timed AVPlayer items.
  Audio interruption pauses and checkpoints. Resume permission is bound to the
  same media item and load generation, and is invalidated by explicit playback
  changes, another load, stop, sleep-timer expiry, or output-route loss. A stale
  interruption-end event is ignored so it cannot pause or start another item.
  Losing the active output route pauses and checkpoints without automatic
  resume. A new load or stop clears stale Now Playing metadata and disables its
  commands before asynchronous work begins.
- A new playlist editor draft keeps one playlist ID and creation time across
  save retries. A successful write followed by a failed refresh remains an
  error in the editor; retry upserts that draft instead of creating a duplicate.

## Consequences

The existing AVPlayer, local-file preference, `.invalid` host rejection,
checkpoint triggers, and native Quick Look/AVKit controls remain the playback
foundation. Automated policy, persistence, and command-action tests do not
prove physical Control Center, lock-screen, interruption, AirPlay, PiP, or
background behavior; those checks remain separate.

See [media system behavior](../systems/media-library.md),
[persistence behavior](../systems/persistence.md), and the
[player manual](../manual/library-and-playback.md).
