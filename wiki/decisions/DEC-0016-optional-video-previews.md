---
id: DEC-0016
status: accepted
date: 2026-10-01
---

# DEC-0016 — Optional, bounded video previews per folder

## Context

Names such as "Movie 1" do not help the owner identify a video. The Library
needs optional thumbnails and a few representative frames, including previews
before choosing to download an online-only video. Storage use must stay small.

## Decision

- **Only Show Downloaded Media** is an independent Library toggle that combines
  with the existing media-kind picker and search. It uses catalogue local
  availability, excludes demos, and does not change sync policy.
- Thumbnails and frame previews share one **per-library-folder opt-in**, off by
  default. It covers all nested folders and is stored as app-only UUID
  preferences, outside the helper's sync configuration and SQLite records.
- Generate nine JPEGs at 10%, 20%, …, 90% of a video. Avoid the start/end frames;
  the 10% frame also serves as the thumbnail. Use a contact sheet on Mac hover
  or iOS long press; the row's preview action also provides explicit access.
- Each image has a maximum edge of 160 pixels and a maximum of 12 KiB. JPEG
  quality starts at 0.25, with 0.15 and 0.08 fallbacks. An oversized or failed
  preview is refused rather than exceeding its budget.
- A version-1 JSON bundle is at most 160 KiB (including base64 overhead).
  `MediaPreviewCache` is an actor; one worker processes one video at a time.
  Cache identity includes the item ID, source URL hash input, size, modification
  time, duration, and content hash. Disk filenames are opaque SHA-256 hashes.
- Store bundles only under the app's `Caches/Mississipeer/VideoPreviews-v1/`
  directory (`0700`, bundle files `0600`). The cache is capped at 64 MiB with
  oldest-accessed eviction. Nothing is written inside a synced folder.
- Clear Cache cancels pending generation and rejects late results. It removes
  only preview bundles, preserves folder opt-ins, and suppresses immediate
  regeneration of known items. An explicit preview request or re-enabling the
  folder regenerates images. Eviction also suppresses automatic refill loops.
- Preview generation never changes playback positions, last-played timestamps,
  sync selections, ignore patterns, or source files. Failures are per file and
  use generic messages without paths or raw errors.

## Implemented boundary and planned online-only previews

The first implementation generates previews from local, indexed video files
using AVFoundation and the shared security-scoped access actor. It runs for
every local video in an enabled folder independently of visible filters.

**Online-only previews remain required V1 work.** A peer that has the video
must generate the small images, and a device with folder previews enabled must
be able to receive/cache them for unselected files without downloading the
movie or marking it to keep offline. Enabling previews alone must never select
the full video for sync. An offline peer without an already cached preview
must produce an honest unavailable/waiting state.

There is currently no remote per-file catalogue, selective-sync implementation,
or peer preview transport. Do not expose or claim preview-before-download yet.
The future transport must respect folder sharing permissions, scope previews
to authorized content, bound received bytes/dimensions, bind them to a file
version, and keep filenames/images out of status manifests (DEC-0006). Define
its compatibility/security contract in a separate decision before building it.

## Consequences

- Cache loss is harmless and does not require a SQLite schema migration.
- The OS may purge previews. They can be generated again on request.
- AVFoundation codec limits also apply to previews.
- The iOS interaction compiles but awaits real acquired media and device checks;
  iOS peer ingestion remains DEC-0014 work.

## Verification

`MediaPreviewTests` covers filtering, defaults, whole-folder generation, cache
reuse/invalidation, bounds/eviction, corruption retry, clear/disable races,
playback preservation, and real extraction from a generated test video.
Physical hover/long-press acceptance and preview-before-sync remain separate.
