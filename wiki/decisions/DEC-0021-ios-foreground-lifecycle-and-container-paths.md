---
id: DEC-0021
status: accepted
date: 2026-10-03
---

# DEC-0021 — iOS foreground intent ignores `.inactive`, and stored container paths are rebased

## Context

A 2026-10-03 review of the iPhone and iPad app found three platform behaviours
that would fail on a real device.

- DEC-0020 stopped the embedded engine whenever the aggregated scene phase left
  `.active`. On iOS, `.inactive` is transient. Pulling down Control Center or
  Notification Center, opening the app switcher, a call banner, Face ID, and the
  Local Network permission alert that Syncthing's own discovery raises all pass
  through it. Each one would drain the event source and stop the Go App, then
  start it again, and a start can take up to the established 30-second REST
  deadline.
- iOS assigns the app a new data container path
  (`…/Containers/Data/Application/<UUID>/`) on updates, reinstalls, and
  restores. `configuration.json`, the SQLite library index, and the engine's
  folder configuration store absolute URLs, so every saved iOS folder and media
  path would break after an App Store update.
- The player activated the shared audio session when an item was merely loaded
  and released it only on stop. Selecting an item interrupted other apps' audio,
  and they were never told to resume when the queue ended.

## Decision

- **Foreground intent.** `ApplicationScenePolicy.foregroundIntent(for:)` maps
  `.active` to start or resume and `.background` to drain and stop. `.inactive`
  keeps the current intent. This replaces DEC-0020's "When inactive or
  disabled" trigger with "When in the background or disabled". All other
  DEC-0020 ownership, reconciliation, and lease rules are unchanged. The UIKit
  shutdown lease's expiration handler ends its background task synchronously on
  the main thread (`MainActor.assumeIsolated`) instead of deferring it to a
  `Task`, as UIKit requires.
- **Container paths.** Stored file URLs are rebased when they are read. A URL
  whose path contains `Containers/Data/Application/<UUID>/` for a different UUID
  than the current home is re-rooted onto the current container, keeping the
  components after the UUID. This applies to `ManagedSyncFolderRecord.localURL`
  in `SyncConfigurationStore`, and to `Library.rootURL` and
  `MediaItem.localURL` in `SQLiteAppDatabase.loadSnapshot()`. The stored bytes
  and schema versions are unchanged. The next normal save persists the rebased
  value, and folder reconciliation pushes the corrected path to the engine.
  macOS paths never match the pattern and are untouched.
- **iOS library access.** A folder inside the app container needs no security
  scope and stores no bookmark. A folder outside it, chosen through the Files
  app, stores an iOS bookmark and is accessed with
  `startAccessingSecurityScopedResource`.
- **Audio session.** Loading a timed item selects the `.playback` category,
  which AVKit needs before it offers Picture in Picture but which does not
  interrupt other audio. The session is activated only when playback starts,
  and is deactivated with `.notifyOthersOnDeactivation` when playback stops or
  the queue ends without a timed item playing.

## Consequences

- Sync keeps running through transient system overlays and prompts. It still
  stops when the app moves to the background; it is not background sync.
- An app update no longer orphans iOS folders, libraries, media items, or
  playback history. A user-visible location label never shows the container
  path ("On this device › Documents/…").
- A selection that is never played leaves other apps' audio alone, and other
  apps can resume when Mississipeer's queue ends.
- Physical acceptance remains separate: scene transitions under real system
  overlays, update and reinstall path migration, Files-app bookmark persistence,
  and audio-session hand-off all need device checks that the Simulator and host
  tests do not close.
