# AGENTS.md — Operating Context for Mississipeer

This file sets the engineering constraints and the per-session workflow. Read it
first; it is the contract for how code, tests, and documentation move together.

## The handoff loop

1. **Read the operating context.** This file, then
   [`wiki/CURRENT_STATE.md`](wiki/CURRENT_STATE.md),
   [`wiki/PROJECT_MAP.md`](wiki/PROJECT_MAP.md),
   [`wiki/architecture/overview.md`](wiki/architecture/overview.md), and the
   relevant [`wiki/systems/`](wiki/systems/) page and roadmap.
2. **Make a bounded change.** Work within the concurrency, timing, platform, and
   persistence rules below. Keep implemented scope distinct from work that is
   deferred or still needs physical-device checks.
3. **Update the paired records.** Refresh current state and changelog, the
   affected system and manual pages, decisions for non-obvious choices, and the
   project map when the structure moved.
4. **Verify and report limits.** Run the checks in
   [`docs/verification/README.md`](docs/verification/README.md), record exact
   results, and separate automated checks from physical-device acceptance.

Before editing files: check `git status`, preserve all pre-existing edits, and
state what is in scope, what is deferred, and how the change will be verified. Do
not stop with code implemented while required documentation is stale, or with
documentation describing behaviour the code does not provide.

## Product scope

V1 is Resilio Sync parity on Mac, iPhone, and iPad, plus a full media player
(`DEC-0013`). Judge priorities by whether the owner can stop using Resilio Sync.
The checklist and work order are in
[`wiki/roadmap/ROADMAP.md`](wiki/roadmap/ROADMAP.md). A V1 feature may be
described as existing only once it is built and verified.

## Sources of truth

| Question | Source |
| --- | --- |
| Engineering rules | this file |
| Current state and next action | `wiki/CURRENT_STATE.md` |
| Source map and change-review checklist | `wiki/PROJECT_MAP.md` |
| Subsystem behaviour | `wiki/systems/` |
| User-facing behaviour | `wiki/manual/` |
| Why a lasting choice was made | `wiki/decisions/` |
| What was verified | `wiki/evidence/` |
| Release procedure | `RELEASE-RUNBOOK.md` |

When a document and the source disagree, the source wins and the document is a
defect. Verify against code, not against a previous summary.

## Engineering constraints

### Concurrency

- Long-lived state is actor-isolated. The sync coordinator, REST client, service
  manager, manifest repository, SQLite database, media indexer, and library
  access are actors; do not add an unguarded shared mutable global.
- The coordinator publishes one immutable `SyncSnapshot` through
  `AsyncStream`; UI observes snapshots and never calls the daemon directly.
- `SyncConfigurationStore` is the only path to `configuration.json`, and every
  load/save/update takes the cross-process `flock`. Do not hand-edit the file
  from a new call site.
- The helper guards its child-process handle with an `NSLock` because its signal
  source runs on the main queue while supervision runs in an async context.
  Preserve that discipline if you touch signals or process state.
- Audio and UI work stays off blocking paths; never block the main actor on
  filesystem or network I/O while holding actor state.

### Timing and retry

- Sync event loop backoff: `min(30, 2^min(failure,5) + jitter)`, jitter ≤ 0.5 s.
- Long-poll timeout 60 s (HTTP timeout 75 s); default REST timeout 30 s.
- Manifest freshness/staleness: 180 s. Helper heartbeat gate: 20 s.
- Helper supervision: 5 s loop; crash backoff 2/4/8/16/30 s; crash counter
  resets only after a run that returned cleanly and lasted >120 s.
- Media: player observer 0.5 s, checkpoint delta 5 s, FSEvents latency and
  debounce 1.0 s, 4 concurrent metadata extractions.
- Project folders: engine watcher 120 s quiet, 1,800 s limit. Agent holds: 1,800 s without
  a renewal, 120 s quiet after expiry, hook renewal at most every 60 s (`DEC-0040`). Git
  history copies: first look after 60 s, then every 900 s (`DEC-0049`).
- App update check: every 86,400 s (`DEC-0050`).
- Dock icon: speeds every 2 s, only while the option is on; engine down for 60 s is a problem (`DEC-0052`).
- Selective sync turned on: 30 s after withdrawing the full-copy promise before a removal (`DEC-0060`).
- Recent changes: own 60 s long poll, 500 kept, saved at most every 10 s, read every 2 s while shown
  (`DEC-0057`). Notifications: a problem after 60 s, checked every 30 s (`DEC-0058`).
- SQLite `busy_timeout` 5000 ms.

Do not invent new intervals or loosen a timeout without a decision record and a
test.

### Audio and media

- Playback is bounded by AVPlayer and the `MediaPlaybackManaging` protocol. Keep
  local-file preference, the `.invalid` host rejection for demo/remote URLs, and
  the checkpoint triggers intact.
- Resume/position is user data. A change to scanning, indexing, or playback must
  preserve position and last-played time and must not delete user files.
- Media kinds come from UTType and AVFoundation track layout (DEC-0017), not
  content analysis. Historical filename-based category values remain decodable.
- The session queue, shuffle/repeat, native AVKit controls, and Quick Look
  viewers are implemented under DEC-0017. Keep automated verification separate
  from physical AirPlay/PiP/track/background-audio acceptance. Do not claim
  physical acceptance from source checks. Device-local mixed playlists and
  chapter/sleep/slideshow/Now Playing controls are implemented under DEC-0019;
  cross-device resume and playlist sync remain V2.
- All user-added libraries must be registered with sync before indexing. No
  local-only ingestion UI is offered. Disconnect retains historical index and
  playback data without exposing that folder for browsing or playback.

### Platform

- macOS 13+, Apple silicon **arm64 only** (`DEC-0002`). Any new macOS binary
  must build arm64-only; a universal slice fails the release validator.
- iOS/iPadOS 17+ stays App Store-distributed and never embeds the macOS helper
  or an `SMAppService` login item. Under `DEC-0014` it will run Syncthing
  in-process as a full peer. iOS can scan share-key QR codes (`DEC-0030`), but
  it has no arbitrary local-folder ingestion or pairing yet — do not present a
  control that cannot work. Never describe iOS sync as continuous background sync.
- Shared rules belong in `Mississipeer/Shared/` so the app and helper compile the
  same code. Platform splits use `#if os(...)`.

### Persistence and data formats

- `configuration.json` is versioned and atomic, written `0600`, backed up before
  overwrite, and recovered only from a backup that is not newer than the
  supported schema (`DEC-0007`). Never restore a newer schema over an older app.
- The helper rewrite must preserve unmodelled keys so app-only fields survive.
- SQLite schema changes require a migration path and a version bump; a version
  above the supported one is refused, not opened.
- Selective sync (`DEC-0015`, `DEC-0032`): removing a local copy or changing
  Mississipeer's ignore patterns must never be announced to peers as a deletion,
  and must never delete a file on another device. A file is removed only after the
  engine records it as ignored, and only when a device known to keep the whole folder holds the
  current version (the share source unless it is selective, or a full-copy announcement, `DEC-0060`). The one deletion record allowed is the engine's empty-version record
  when a removed file is chosen again in a Send & Receive folder; it can never win
  over a real version. Test this for every change to that path.
- Project folders and agent holds (`DEC-0040`): skip rules go to disk before a new folder is
  registered, never use `(?d)`, and keep the owner's `.stignore` lines. A hold never
  changes `isPaused`, and holding a subfolder through ignore rules is not allowed, because
  un-ignoring edited files creates conflict copies. `AGENT-SYNC.md` is written, never read.
- Git history copies (`DEC-0049`): a device writes only below its own ID, a restore never
  replaces Git data or changes a working file, and another device's list is untrusted input.
- Settling two versions (`DEC-0055`) moves the other file to the Trash or changes nothing; it never
  deletes, never overwrites, and first checks that both files are as shown. Old versions
  (`DEC-0056`) are the engine's; a restore never overwrites.
- The menu bar, Dock icon and notifications read `alwaysLockedSyncEngine`: they never show a private
  folder, also while unlocked (`DEC-0058`, `DEC-0059`).
- Export files (`DEC-0051`) carry only ordinary signed share keys, never the identity or the
  private flag. Treat an opened file as input from another device.
- Default group colors (`DEC-0048`) are only ever appended: the position makes the group's ID.
- Color announcements (`DEC-0043`) are paused, empty engine folders whose label is the
  message. Never accept, unpause or list one as an offer, and treat the label as input from
  another device.
- Historical fixtures under `Mississipeer/Tests/Fixtures/` are hash-guarded in
  [`docs/verification/fixtures.json`](docs/verification/fixtures.json). Changing
  one requires a decision record.
- Signed payload formats (pairing envelope, share invite, join proof, manifest)
  are compatibility surfaces. Changing fields, MAC/signature construction, or
  sequence/timestamp rules requires a decision record (`DEC-0006`).

### Security and secrets

- Private mode (`DEC-0033`) hides folders; it never encrypts them, and the
  interface must not say otherwise. The flag is device-local: never put it in a
  manifest, share payload, ignore pattern or engine setting. View models read
  sync state only through `PrivacyFilteredSyncEngine`, which starts locked. On
  iOS a privacy change moves the folder only by rename, with the engine folder
  paused and a pending URL saved first; keep that order.

- The Ed25519 identity lives in the app/helper Keychain group (`DEC-0005`). Never
  log, export, or attach it; a Local Test build's identity file is `0600` and
  never evidence.
- Keep the redaction rules in `SyncDiagnosticsReport` and the coordinator: no
  raw errors, peer addresses, credentials, filesystem paths, public keys, or full
  device IDs in user-facing reports.
- Do not weaken a rejection path (pairing eviction, manifest key overwrite,
  folder-ID repointing, replayed nonce, stale/tampered manifest) without a
  decision record.
- The first-claim window is a known, documented residual risk (`DEC-0010`). Do
  not describe peer identity as authenticated.

### PeerSyncKit

- The sync package shared with Faxx is the sibling folder `../PeerSyncKit`, its own Git
  repository, pinned by `PeerSyncKit.revision` (`DEC-0041`). A package change needs both
  apps' tests, a commit there, then a new pin here. Never weaken the revision check.
- Names that separate Mississipeer from another app live in `Shared/MississipeerNames.swift`
  and never change. `MississipeerNamesTests` pins them as literals.

### Third-party and release

- Syncthing is pinned to `v2.1.2` and bootstrapped only from the official signed
  archive with the release-key fingerprint check (`DEC-0003`). Its self-updater
  stays disabled; upgrades ship in a new signed release. The iOS build must
  come from the official release source archive authenticated by that same
  release key (`DEC-0018` clarifies DEC-0014 because the Git tag is unsigned).
  The isolated harness passed source/build/host/Simulator checks and private
  bidirectional iPhone/iPad Simulator transfers with process relaunch. Physical
  acceptance and production runtime integration remain pending.
- FFmpeg is pinned to `9.1`, built LGPL-only from the official release tarball
  after its signature verifies against the pinned release key and its SHA-256
  matches (`DEC-0036`), and ships as the separate dynamic
  `MississipeerFFmpeg.framework` exporting only the `mpf_` shim. Enable a new
  FFmpeg component only for a handler that needs it; files come from peers and
  every parser is attack surface.
- Sparkle is pinned to `2.11.1` by SHA-256, macOS only (`DEC-0050`). Only the packaged beta
  carries an update feed. Never give a build the feed or key of another signing channel: the
  Mac would become a new device to its peers.
- New media formats are added as handlers in `MediaFormatRegistry`
  (`DEC-0036`), not by special-casing the indexer, player or browser.
- Mississipeer must never read, modify, stop, or share a standalone Syncthing
  (`DEC-0004`).
- The Local Test package is ad-hoc and never release evidence (`DEC-0009`).
- Release validation must keep enforcing arm64, Developer ID, Hardened Runtime,
  notarization, stapling, and Gatekeeper.

## Documentation obligations

| Change | Also update |
| --- | --- |
| Any user-visible behaviour | relevant `wiki/manual/` page |
| Subsystem behaviour, invariants, or constants | relevant `wiki/systems/` page |
| Architecture, process topology, stores, concurrency | `wiki/architecture/overview.md` |
| New/moved/deleted source dir or maintained doc | `wiki/PROJECT_MAP.md` |
| Architectural, format, security, platform, or lasting convention choice | a `wiki/decisions/DEC-NNNN-*.md` record + registry row |
| Completed work | `wiki/changelog/CHANGELOG.md` and an evidence page when verified |
| Current status, next action, blockers, risks | `wiki/CURRENT_STATE.md` — keep it short |

## Verification

Run at minimum:

```sh
scripts/verify-docs
```

and, for code changes, the relevant `xcodebuild` unit tests and platform builds
listed in [`wiki/manual/release-and-testing.md`](wiki/manual/release-and-testing.md).

Report exact commands and results, and state what was **not** checked — which
platform, device, network, or credential. An automated pass never substitutes
for a physical or release-authority check. Evidence pages live in
`wiki/evidence/`.
