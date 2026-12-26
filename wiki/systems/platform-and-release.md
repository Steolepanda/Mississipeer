# System: Platform and Release

> Last reviewed: 2026-12-05 (PeerSyncKit step 6: engine scripts and the Go bridge moved; earlier: bridge checksum-list extraction)

How the pinned daemon is bootstrapped, how releases are validated and notarized,
and how the explicitly non-release Local Test package is built. The end-to-end
procedure is [`../../RELEASE-RUNBOOK.md`](../../RELEASE-RUNBOOK.md); this page
is the reference for what each script does.

## Distribution boundary

- macOS 13+, Apple silicon only, distributed directly with Developer ID signing,
  Hardened Runtime, notarization, and stapling (`DEC-0002`).
- iOS/iPadOS 17+, App Store. The production target embeds no helper and no
  standalone Syncthing executable; its archive validator rejects both by name.
  It statically links the authenticated `SyncthingBridge.xcframework` (DEC-0020),
  so no Syncthing-named file enters the bundle. The separate feasibility
  harness links its own private library under DEC-0018.
- **Build prerequisite:** the app target references
  `.build/ios-embedded-syncthing/output/SyncthingBridge.xcframework`, a
  gitignored build output. Run `sh Mississipeer/Scripts/build-syncthing-bridge.sh`
  once on a fresh checkout before any iOS build; otherwise Xcode reports that no
  XCFramework exists at that path. It checks the PeerSyncKit pin, runs PeerSyncKit's
  `EmbeddedSyncthingHarness/scripts/build-xcframework.sh`, and copies the framework
  here (DEC-0041 step 6).
- That script authenticates its input with a fresh keyring holding only
  `syncthing.net/release-key.txt`, the DEC-0003 fingerprint, a `VALIDSIG` from
  that fingerprint on both `sha256sum.txt.asc` and the detached source-archive
  signature, and the pinned archive SHA-256. Upstream also signs both files
  with the 2014 key it rotated out in November 2024 (`37C8…4A3E`), which is
  deliberately not imported, so gpg always reports one unverifiable signature
  and exits non-zero. The checksum list is therefore read from
  `gpg --decrypt` standard output (an `--output` file is deleted on that exit),
  and the same invocation's status must show exactly one plaintext, a
  `VALIDSIG` from the pinned key, no bad/expired/revoked signature, and no
  signature error other than a missing public key.
- The framework has arm64 device and arm64 Simulator slices only, so the app and
  test targets set `ARCHS[sdk=iphonesimulator*] = arm64`. A generic Simulator
  build no longer tries to link an x86_64 slice. Intel and Rosetta Simulators are
  unsupported, consistent with DEC-0002.
- The app target uses `GENERATE_INFOPLIST_FILE = NO`, so `INFOPLIST_KEY_*` build
  settings have no effect and are not used on that target. Its static
  `Info.plist` (`Mississipeer/ShareInfo.plist`) carries every key:
  `UILaunchScreen`, `UIApplicationSceneManifest` (multiple windows on iPad),
  `MississipeerLocalTestBuild` (false; the Local Test script patches it), and
  `MississipeerKeychainGroup` = `$(MISSISSIPEER_KEYCHAIN_GROUP)`. That build
  setting is `$(AppIdentifierPrefix)com.steolepanda.mississipeer.shared`;
  `KeychainAccessGroup` accepts it only with an expanded team prefix. Unsigned
  and Local Test builds fall back to the entitlement-derived group or the
  default group, as before.
- The Local Test package is ad-hoc signed and never release evidence
  (`DEC-0009`).

## Scripts (`Mississipeer/Scripts/`)

### `bootstrap-syncthing.sh`

A wrapper since DEC-0041 step 6: it checks the PeerSyncKit pin, then runs PeerSyncKit's
`Scripts/bootstrap-syncthing.sh` with this project's `Vendor/Syncthing` and `.cache/syncthing`.
The package owns the version, the fingerprint and the checks. The script downloads only the official `v2.1.2` macOS arm64 archive and signed checksum
into `.cache/`, imports the release key into an isolated keyring, requires
fingerprint `FBA2 E162 F2F4 4657 B38F 0309 E566 5F9B D597 0C47`, verifies the
GPG signature, checksums the archive, verifies an arm64-only executable, checks
the reported version, and copies the MPL-2.0 licence beside the executable. It
writes `Vendor/Syncthing/{syncthing,MPL-2.0.txt,VERSION}`. Release builds fail
without both binary and licence.

### `build-syncthing-bridge.sh`

Builds the iOS `SyncthingBridge.xcframework` with PeerSyncKit's pipeline, described under
"Isolated embedded-engine harness" below, and copies it to
`.build/ios-embedded-syncthing/output/`, where the app target links it.

### `bootstrap-sparkle.sh`, `sign-sparkle.sh`

The first fetches the pinned Sparkle, checks its SHA-256 and writes an arm64-only
`Sparkle.xcframework` without XPC services, plus Sparkle's signing tools, to
`.build/sparkle/output/`. The second signs the framework's two helper programs and then the
framework; the app target's **Sign Sparkle** phase and `build-local-test-zip.sh` use it.

### `make-update-feed.py`, `test-app-update.sh`

The first writes and signs the beta feed for one package
([DEC-0050](../decisions/DEC-0050-mac-app-updates.md)). The second proves the whole update, and
that changed files are refused, with a throwaway app.

### `check-peersynckit.sh`

The **Check PeerSyncKit** target runs before the app, the helper and the CLI, on every
platform. It stops the build unless the `PeerSyncKit` folder next to this repository is a Git
checkout at exactly the revision in `PeerSyncKit.revision`, with no uncommitted changes
([DEC-0041](../decisions/DEC-0041-peersynckit-shared-sync-package.md)). While the package is
being changed, `PEERSYNCKIT_ALLOW_LOCAL=YES` as a build setting turns this into a warning. A
Release build ignores it. Commit the package, then update the revision.

Both package products are static libraries, so the app, the helper and the CLI each link their
own copy, as each compiled the old `Shared/` sources. Left automatic, Xcode may build a
PeerSyncKit framework into the app that the helper finds only through a build-folder path, so a
copied or packaged helper would not start.

### The `mississipeerctl` target and `test-agent-cli.py`

`mississipeerctl` is a command-line target built from production actors/models and
shared token policy. The Mac app depends on it and copies it into `Contents/Helpers`.
It takes all of `AgentCLI/`, `Shared/` without `USBCable/`, and named files from `Core/`
and `Sync/`. The target is fixed to arm64/macOS 13; no CLI is built or embedded on iOS.
When signing is configured, the tool gets Hardened Runtime and no entitlements, and
Release asks for a secure timestamp. Local Test
packaging signs/checks it ad hoc; release validation requires Developer ID,
arm64, Hardened Runtime, timestamp and no debug entitlement, with the enclosing
app's existing notarization/stapling/Gatekeeper checks retained.

`test-agent-cli.py` builds a standalone Debug CLI unless passed `--cli`, then
runs only private pinned loopback peers with discovery/relay/NAT/updater off.
It verifies real revision receipt, explicit pause/resume, stale bytes/vectors,
deletions, restart and redaction, then stops owned processes and removes scratch.
See [agent-sync.md](agent-sync.md) and
[DEC-0024](../decisions/DEC-0024-local-agent-sync-coordination.md).

### `test-real-syncthing.sh`

Requires the vendored binary, creates the marker
`.build/run-real-syncthing-integration`, and runs only
`MississipeerTests/RealSyncthingIntegrationTests` and
`MississipeerTests/SelectiveSyncthingIntegrationTests` via `xcodebuild` with a
dedicated derived-data path and parallel testing disabled. The tests also accept
`MISSISSIPEER_RUN_SYNCTHING_INTEGRATION=1` directly; the marker exists because
Xcode does not reliably forward environment variables to an app-hosted test.

### `build-local-test-zip.sh`

Produces the ad-hoc three-Mac package and its `.sha256`. It builds Release with
code signing and entitlements disabled, injects the
`MississipeerLocalTestBuild` marker, writes
`LOCAL-TEST-NOT-FOR-RELEASE.txt`, requires the app, helper, CLI and daemon executables to be arm64,
ad-hoc signs with the runtime option, and self-checks the ZIP hash.

### `validate-release.sh`

The full release gate: required bundle layout, arm64-only app/helper/CLI/Syncthing,
MPL-2.0 licence text, exact `syncthing v2.1.2`, Developer ID signatures with
runtime flag and secure timestamp, absence of the debug entitlement, `Accepted`
notarization, a valid staple, and a passing Gatekeeper assessment. It writes
sanitized evidence under `.build/phase2-evidence/<date>/` and refuses to proceed
without notarization credentials.

### `validate-ios-archive.sh`

Requires exactly one `.app` in `Products/Applications`, an arm64-only
`Mississipeer` executable, no `MississipeerSyncAgent`, `mississipeerctl` or `syncthing` path, and a
valid signature. Evidence goes to the same dated directory.

### `generate-app-icon.swift`

Renders the icon set from the owner's logo, `docs/Icon logo/Mississippeer icon.png`
(editable original: the `.pxd` beside it). macOS variants keep the circular logo on
a transparent canvas inside the ~824/1024 grid; the iOS 1024 marketing icon is an
opaque white square with no alpha channel. Run it from `Mississipeer/` with no
arguments after changing the artwork; `Contents.json` is unchanged.

### `phase2-physical-validation-checklist.md`

The manual gate: pairing/trust, transfer and topology, availability and
recovery, process isolation and persistence, and iOS/final acceptance. See
[`../manual/release-and-testing.md`](../manual/release-and-testing.md).

## Version pinning

`Vendor/Syncthing/VERSION` records `v2.1.2`. Three independent checks enforce the
pin (helper executable, app runtime gate, bootstrap script); see
[`helper-daemon.md`](helper-daemon.md) and
[`../decisions/DEC-0003-pinned-syncthing.md`](../decisions/DEC-0003-pinned-syncthing.md).

## Embedded-engine licence preparation

`Resources/ThirdPartyNotices.txt` describes the unmodified Mac daemon and the
source-built iOS/iPadOS development integration. `Resources/MPL-2.0.txt` is the
upstream licence text from the authenticated release source; its SHA-256 is
`3f3d9e0024b1921b067d6f7f88deb4a60cbe7a78e76c64e3f1d7fc3b779b9d04`.
It is an app resource in the synchronized Resources group. Built-bundle
presence is part of the pending production-runtime gate.

The full audit of linked Go dependencies, generated bindings, embedded GUI
assets, notices, and corresponding modified-source packaging remains a
distribution requirement. Bundling the upstream MPL text alone does not
complete that audit.

## Environment overrides

| Variable | Effect |
| --- | --- |
| `MISSISSIPPEER_TEST_SCRATCH_ROOT` | Redirect test scratch (note the triple `P`) |
| `MISSISSIPEER_RUN_SYNCTHING_INTEGRATION` | Enable the opt-in real-daemon suite |
| `MISSISSIPEER_SYNCTHING_BINARY` | Override the daemon path |
| `MISSISSIPEER_REAL_TEST_DERIVED_DATA` | Real-test derived-data path |
| `MISSISSIPEER_LOCAL_TEST_DERIVED_DATA` | Local Test derived-data path |
| `MISSISSIPEER_LOCAL_TEST_ZIP` | Local Test ZIP output path |
| `MISSISSIPEER_UPDATE_CHANNEL` | Replaces `BetaUpdates.plist` in a test package |
| `MISSISSIPEER_AGENT_SYNC_DIRECTORY` | Private state root for Debug agent CLI only; ignored in Release |
| `PHASE2_EVIDENCE_DIR` | Validation evidence directory |
| `NOTARY_KEYCHAIN_PROFILE` | Notary profile (default `MississipeerNotary`) |
| `SYNCTHING_CACHE_DIR` | Bootstrap download cache |
| `TMPDIR` | Base for script temporary files |

## Known issues in the tooling

These were found while writing this page and are recorded rather than silently
fixed. See
`../evidence/2026-09-25-documentation-audit.md`.

1. **Fixed 2026-09-28: `build-local-test-zip.sh` could abort on the Info.plist
   marker.** The script now uses `plutil -replace`, which inserts the key when
   missing and overwrites it when present, so `set -eu` can no longer abort
   there. Whether the old `-insert` ever actually failed was not established.
   A clean package build passed; see
   `../evidence/2026-09-28-v1-rebaseline-and-local-test-build.md`.
2. **Environment-variable spelling is inconsistent.** Test scratch uses the
   triple-`P` `MISSISSIPPEER_TEST_SCRATCH_ROOT`; the real-daemon overrides use
   the double-`P` `MISSISSIPEER_*` spelling. Both are correct as written in
   source; the inconsistency is a usability trap.
3. **`validate-ios-archive.sh` assumes `lipo`/`codesign`/`find` exist** and
   creates its evidence directory only after the signature check, so a signature
   failure leaves no evidence file.
4. **Documentation test count was wrong.** The 2026-09-25 tree contained 64 unit tests and
   2 opt-in real-daemon tests (66 methods total), not "66 unit tests and 2
   real-daemon tests".

## Tests

The scripts are their own evidence; the release and physical gates are manual.
The real-daemon XCTest class is described in
[`../manual/release-and-testing.md`](../manual/release-and-testing.md).

## Isolated embedded-engine harness

`EmbeddedSyncthingHarness/` lives in PeerSyncKit since DEC-0041 step 6, next to this
repository. It holds the Go bridge, the pinned gomobile tools, the source-to-XCFramework and
harness build scripts, and a separate iOS/iPadOS test app, none of them in Mississipeer's
targets. Generated toolchains, source inputs and outputs live in PeerSyncKit's ignored
`.build/ios-embedded-syncthing/`; `Scripts/build-syncthing-bridge.sh` copies the production
framework into this repository's `.build/ios-embedded-syncthing/output/`. The bridge's build
stamp names `peersynckit` as its builder; the measured version stays `v2.1.2`.

The source trust anchor is the official `syncthing-source-v2.1.2.tar.gz`, its
detached signature, and its digest in the signed release checksums. Both
signatures must validate against the DEC-0003 fingerprint. The archive's
`RELEASE` marker must be `v2.1.2`. The Git tag is unsigned and serves only as
correlation metadata; [DEC-0018](../decisions/DEC-0018-ios-syncthing-source-and-harness.md)
records this clarification of DEC-0014.

The harness tests a loopback API protected by a private key, measured engine
version, events, and in-process lifecycle. The opt-in private transfer driver
adds a disposable Mac peer, nested bidirectional hash checks, and full process
relaunch with stable identities on iPhone and iPad Simulators. Its local test configuration disables
discovery, relay, NAT, usage/crash reporting, and upgrades. It cannot establish
LAN/relay or physical suspension acceptance in that configuration. Exact
completed checks and pending gates belong in
the harness evidence.
