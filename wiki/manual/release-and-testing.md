# Build, Test, and Release

The canonical end-to-end procedure is [`../../RELEASE-RUNBOOK.md`](../../RELEASE-RUNBOOK.md).
This page is the quick reference.

## Automated gates

Run from `Mississipeer/`:

```sh
# Build for testing
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' \
  -derivedDataPath ../.build/DerivedData-verify CODE_SIGNING_ALLOWED=NO build-for-testing

# Unit tests
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' \
  -derivedDataPath ../.build/DerivedData-verify CODE_SIGNING_ALLOWED=NO test

# Opt-in real-daemon integration
Scripts/bootstrap-syncthing.sh
Scripts/test-real-syncthing.sh
# Finder tags from a private Mac engine to the iOS engine in the Simulator (DEC-0045;
# needs the bridge framework; set MISSISSIPEER_SIMULATOR_DESTINATION to pick a device)
Scripts/test-finder-tags-simulator.sh

# Platform compiles (iOS needs the bridge framework first; see below)
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS' \
  -derivedDataPath ../.build/DerivedData-verify CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ../.build/DerivedData-verify CODE_SIGNING_ALLOWED=NO build
```

**Keep verification builds out of Xcode's DerivedData.** These commands build
unsigned (`CODE_SIGNING_ALLOWED=NO`). Without `-derivedDataPath` they write into the
same `DerivedData/…/Debug/Mississipeer.app` that Xcode runs, replacing the
team-signed app with an ad-hoc one. That copy cannot open the device identity in the
Keychain (`-34018`, errSecMissingEntitlement), so sync stops with "Sync needs
attention". If it happens, run the app again from Xcode.

**PeerSyncKit prerequisite (every platform).** The `PeerSyncKit` folder must be next to this
repository, at the revision in `PeerSyncKit.revision` and without uncommitted changes.
Otherwise the build stops and says so. Run the package's own tests from its folder with
`swift test`.

**Mac helper gate.** `Scripts/test-sync-agent.py` builds the helper, or takes one with
`--helper`, and runs it in a disposable home with fake ports, against a recording stand-in
engine and then the real pinned one. It checks first start, restart, a killed helper, busy
ports, crash backoff, a wrong engine version, the login item, an older helper, and the handover
from one helper to the next. `--trace FILE` writes what the helper did, with random values
replaced, so that two builds can be compared with `diff`:

```sh
python3 Mississipeer/Scripts/test-sync-agent.py --trace /tmp/helper-trace.json
```

**FFmpeg prerequisite (every platform).** The app embeds
`.build/ffmpeg/output/MississipeerFFmpeg.xcframework` (DEC-0036), which is
gitignored. On a fresh checkout, build it once before any build or test; it
downloads the pinned FFmpeg release, checks its signature and hash, and takes
about a minute:

```sh
Mississipeer/Scripts/build-ffmpeg.sh
```

**Sparkle prerequisite (Mac).** The Mac app embeds
`.build/sparkle/output/Sparkle.xcframework` (DEC-0050), which is gitignored. On a fresh checkout,
run this once; it takes a few seconds:

```sh
Mississipeer/Scripts/bootstrap-sparkle.sh
```

**App update gate (Mac).** After a change to the updater, the packaging or the feed, run this. It
updates a throwaway app through a local feed in under a minute and never opens Mississipeer:

```sh
Mississipeer/Scripts/test-app-update.sh
```

**iOS build prerequisite.** The app target links
`.build/ios-embedded-syncthing/output/SyncthingBridge.xcframework`, which is
gitignored. On a fresh checkout, build it once from the repository root before
any iOS build or test:

```sh
sh Mississipeer/Scripts/build-syncthing-bridge.sh
```

Simulator builds are arm64-only (`ARCHS[sdk=iphonesimulator*] = arm64`), so the
generic Simulator destination no longer tries to link an x86_64 slice. The unit
suite also runs on an iOS Simulator destination, for example
`-destination 'platform=iOS Simulator,name=iPhone SE (3rd generation)'`.

Test inventory from Xcode runs on 2026-10-19: macOS ran 188 tests (7 skipped,
0 failures); iPhone 17 Simulator ran 147 tests (1 skipped, 0 failures). The
suite counts below are from the macOS run unless the note says otherwise.

| Suite | Tests | Notes |
| --- | --- | --- |
| `MississipeerTests` | 32 | Media, persistence, platform, UI |
| `Phase2SyncTests` | 26 | Sync engine, REST, config |
| `FolderSharingTests` | 17 | Trust, invites, proofs, bootstrap |
| `EmbeddedSyncthingRuntimeTests` | 14 | iOS runtime ownership/reconciliation, coordinator scene lifecycle |
| `MediaPreviewTests` | 12 | Filter, frame extraction, cache lifecycle/bounds/races, resume preservation |
| `PlayerMediaFeatureTests` | 13 | Playlist persistence/occurrences/shuffle/edit recovery, chapters/sleep/slideshow, interruption generations, save retry, Now Playing, delayed checkpoint ordering, file-use leases |
| `MediaExperienceTests` | 10 | Type/filter composition, queue/repeat/shuffle, advancement, registration, retained history, SQLite upgrade/refusal, native layout renders |
| `FolderBrowserAndQRCodeTests` | 7 | Read-only folder listing rules; share key to QR code and back to a valid signed invite |
| `IOSReviewFixTests` | 9 macOS / 10 iOS | Scene intent, Keychain group, container paths, resume clamping, sync-completion rescans, managed-root media indexing, artwork decoding |
| `ManagedFolderRootTests` | 2 | iOS managed storage path policy |
| `SelectiveSyncFoundationTests` | 9 | Selective state store, quarantine/file safety (implementation in progress) |
| `SelectiveTurnOnTests` | 4 | Selective sync on any folder: rules, who counts as a full copy, saved fields |
| `SelectiveSyncRESTTests` | 3 | Selective-sync REST surfaces; since 2026-12-04 `SyncthingRESTClientTests` in PeerSyncKit |
| `AppSessionSyncTests` | 7 | Coordinator bootstrap; since 2026-12-04 the session, lock and launch tests are `SyncthingServiceManagerTests` in PeerSyncKit, and 2 remain |
| `ShareFolderPresentationTests` | 3 | Source/recipient presentation and offscreen renders (Mac) |
| `AgentSyncTests` | 23 | Exact revisions, bytes, peers, token safety, status redaction and pause/deadline behavior (Mac) |
| **Unit subtotal** | **180** | |
| `SelectiveSyncthingIntegrationTests` | 6 | 1 host test; 5 opt-in pinned-daemon tests |
| `RealSyncthingIntegrationTests` | 2 | Opt-in; macOS only |

The original real-daemon tests and selective-sync feasibility suite run only
when `Scripts/test-real-syncthing.sh` creates
the marker (or `MISSISSIPEER_RUN_SYNCTHING_INTEGRATION=1`), and they skip when
the vendored binary is missing.

Tests write scratch under the gitignored `.build/test-scratch/`.
`MISSISSIPPEER_TEST_SCRATCH_ROOT` overrides the location.

## Documentation gate

```sh
scripts/verify-docs
```

Checks all maintained Markdown links and anchors, decision IDs and registry
targets, and fixture hashes. CI runs the same command.

`scripts/verify-docs` is executable; use `scripts/verify-docs --strict` to fail
on warnings as CI does.

## Local agent CLI gate (Mac)

The macOS app build includes arm64-only `Contents/Helpers/mississipeerctl`.
This gate builds the `mississipeerctl` scheme in Debug and tests it against two disposable
v2.1.2 engines:

```sh
# From the repository root; no owner state or standalone daemon is touched.
python3 Mississipeer/Scripts/test-agent-cli.py
```

`python3 Mississipeer/Scripts/test-existing-copy.py` starts two of the same disposable engines
with copies of one folder, Send Only to Receive Only and Two-Way. It checks that matching files
are not sent again, that both versions of a differing file are kept, that no file is removed,
and that skipped items stay apart (DEC-0048).

The script requires the official pinned vendored binary. Debug CLI builds alone
accept `MISSISSIPEER_AGENT_SYNC_DIRECTORY` for isolated test roots. Release
ignores this override. `AgentSyncTests` also runs in the full Mac suite. iOS
builds must contain neither this executable nor the Mac helper. See
[the agent manual](agent-sync-cli.md) and
the evidence.

## Embedded iOS feasibility checks

`EmbeddedSyncthingHarness/` in PeerSyncKit (next to this repository) is an internal
test app, separate from the production app. Its scripts authenticate official v2.1.2 source and build
an arm64 device/Simulator library and harness. Follow
the dated evidence for exact
completed commands and runtime results. Its source and build checks, ten
host tests, and executable iPhone Simulator lifecycle gate passed. The private
bidirectional transfer/process-relaunch probe also passed on iPhone and iPad
Simulators. Run the opt-in probe from the PeerSyncKit folder, after
`sh Scripts/bootstrap-syncthing.sh` there has fetched its own Mac peer:

```sh
python3 EmbeddedSyncthingHarness/scripts/test-bidirectional-transfer.py
```

It uses disposable private roots and the official vendored Mac peer, checks
nested hashes and stable identities, then stops its owned processes before
removing test data. Folder readiness after restart is checked; persistence of
an index record without rescanning is not claimed.

The harness's local test configuration cannot prove LAN, relay, background
suspension, physical permission behavior, or App Store acceptance. Those remain
the separate gates in
[the iPhone/iPad plan](../roadmap/IOS_IMPLEMENTATION_PLAN.md).

## Release validation

```sh
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "$PWD/.build/Mississipeer.xcarchive" archive

NOTARY_KEYCHAIN_PROFILE=MississipeerNotary \
Scripts/validate-release.sh \
  "$PWD/.build/Mississipeer.xcarchive/Products/Applications/Mississipeer.app"
```

The validator requires arm64-only nested executables, Syncthing `v2.1.2`,
Developer ID signatures, Hardened Runtime, secure timestamps, the absence of the
debug entitlement, an `Accepted` notarization, a valid staple, and a passing
Gatekeeper assessment. Evidence lands in `.build/phase2-evidence/<date>/`.

For an early functional pass without Developer ID credentials, build the Local
Test package instead and follow
[`local-test-installation.md`](local-test-installation.md).

## Manual release gates

Before calling Phase 2 released, run
`Mississipeer/Scripts/phase2-physical-validation-checklist.md` on three
Apple-silicon Macs with two independent internet connections:

- QR and local-discovery pairing, including key pinning and rejection paths;
- direct LAN, remote relay, and three-peer mesh transfer;
- background operation after app quit and after login;
- remote-only signed-manifest aggregation and three-minute stale behavior;
- unavailable external volumes and conflict-copy presentation;
- coexistence with a separately installed Syncthing process;
- physical Mac camera permission/scanning and iOS device/App Store builds;
- a signed iOS Release archive that contains neither the helper nor a
  standalone Syncthing executable (the authenticated bridge is linked
  statically under DEC-0020);
- notarized archive verification using `Scripts/validate-release.sh`.

Capture **Copy Redacted Diagnostics** before and after every scenario and mark
Local Test evidence as not release evidence.
