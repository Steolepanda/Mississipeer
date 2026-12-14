---
id: DEC-0017
status: accepted
date: 2026-10-02
---

# DEC-0017 — Synced libraries, file types, and native media controls

## Context

The owner clarified that Mississipeer must not offer local-only media libraries:
adding a folder registers it with sync, and its media becomes browsable. The
owner also requested working player controls, repeatable setup, better status
feedback, and filters for video, image, PDF, 3D, and other media.

## Decision

- Add Library persists a managed Send Only folder before indexing. Registration
  works with background sync disabled; enabling transfers remains explicit.
  A registered folder with no recipients transfers nothing until a device is
  selected or its share key is used. Creating keys is a separate folder action.
- The production indexer shares the coordinator's configuration-store actor and
  only monitors, scans, publishes, and generates previews for registered roots.
  Library and Player additionally filter by the coordinator snapshot.
- Disconnect hides the library and releases monitoring. Historical database
  rows, bookmarks, playback positions, and last-played times are retained.
  Re-adding the same root reuses its library and media IDs. No source file is
  deleted and no peer deletion is introduced.
- Onboarding offers Add Library, Join with a Share Key, and Set Up Later.
  Preferences can rerun setup and add another library. Existing Home Hub intent
  is preserved; setup no longer asks users to choose that role.
- UTType identifies images, PDFs, 3D content, and text/spreadsheet/presentation
  documents. AVFoundation track layout identifies playable audio/video.
  Filename substrings no longer determine newly indexed media kinds. Historical
  category enum values remain decodable. Reused items adopt the type-based kind.
- SQLite `user_version` is now 2 because payloads can contain new media enum
  values. Version 1 upgrades in place without rewriting media/checkpoint rows;
  versions above 2 are refused. An older v1 app therefore refuses a v2 database
  instead of attempting to decode unfamiliar payloads.
- Type and availability are independent selectors; On This Device retains the
  downloaded-only behavior from DEC-0016 without contradictory availability
  selectors. Neither filter changes sync or storage policy.
- The session queue contains the registered playable audio/video catalogue.
  Sequential playback advances on completion, shuffle visits each item once
  per cycle, repeat-one restarts a naturally completed item, and repeat-all
  wraps the queue. Explicit Next advances even in repeat-one. Documents are
  opened explicitly and are excluded from automatic playback.
- Use AVPlayerView on Mac and AVPlayerViewController on iOS for native video,
  fullscreen, and PiP. AVRoutePickerView controls AirPlay. AVPlayerItem media
  selection groups drive embedded subtitle and audio-track menus. Quick Look
  handles images, PDF, supported 3D, and other documents. No codec engine,
  external subtitle importer, or signed peer format is added.
- iOS uses the playback audio-session category, activates it for timed media,
  checkpoints on interruption, and declares the audio background mode needed
  for native PiP/audio. This is media playback, not background synchronization.

## Verification and limits

Queue, classification, filter composition, registration ordering, database
upgrade/refusal, and resume preservation have automated coverage. Native
AirPlay destinations, PiP transitions, alternate tracks, Quick Look 3D/AR,
VoiceOver, and real multi-peer transfers require physical acceptance. See
the evidence page.

The embedded iOS Syncthing peer remains the separate DEC-0014 milestone. No
continuous background iOS sync, selective sync, remote catalogue/preview
transport, persistent playlists, or cross-device resume is claimed here.
