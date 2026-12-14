# Daily-driver implementation plan (for delegated coding agents)

> Drafted: 2026-10-07. Progress updated 2026-10-15 (section 0 and section 9).
> A package counts as done only when its exit check passes and is recorded in
> `../evidence/`.
> Audience: a coding agent (for example DeepSeek or Luna) working one work
> package per session, with the owner reviewing each result.

This plan gets Mississipeer to a build the owner can use every day on Mac,
iPhone and iPad. It does not replace the [V1 roadmap](ROADMAP.md) or the
[iPhone/iPad plan](IOS_IMPLEMENTATION_PLAN.md). It puts their remaining work in
an order that produces something usable early, and breaks it into packages
small enough to hand to an agent.

## 0. Update, 2026-10-15

The route to the alpha changed after this plan was drafted. Section 1 below
is the 2026-10-07 snapshot, kept for history; section 9 has the current
status of each package.

- **The phone joins by share key instead of pairing first.** iPhone/iPad
  Folders has **Turn On Sync**, **Enter a Key or Link**, a folder list with
  progress, swipe Pause/Resume/Disconnect, and the note "Syncs while
  Mississipeer is open". Joined folders land in `Documents/Mississipeer/<name>`
  and download whole ([DEC-0025](../decisions/DEC-0025-ios-join-by-key-managed-storage.md)).
  The Mac source still runs enrollment, so WP2.3 is not needed for the alpha.
  The storage decision WP3.1 asked for became DEC-0025, because DEC-0022 was
  used for the app shell.
- **Proven on hardware:** a MacBook Air joined a Read Only share and an iPhone
  XS Max joined one on the LAN, both hash-identical
  (two-Mac,
  iPhone). The production
  engine therefore runs in the real iOS app. Getting there fixed a config-save
  loop, the join proof-label race, broken reloaded keys
  ([DEC-0026](../decisions/DEC-0026-whole-second-share-timestamps.md)) and
  "Shared Mac" recipient labels ([DEC-0027](../decisions/DEC-0027-share-recipient-labels.md)).
- **Still not on iOS:** pairing (WP3.2), accepting a paired device's folder
  offer (`acceptFolder` is still Mac-only), sharing from the phone, and
  selective sync. None blocks a whole-folder alpha.
- **What is left before daily use** is mostly physical testing, not building:
  the [real-conditions checklist](REAL_CONDITIONS_CHECKLIST.md) merges the rest
  of WP1.2 and WP3.7 into one pass. Each defect it finds becomes a WP1.3-style
  fix package.

## 1. Where things stand (verified 2026-10-07 against source)

| Area | State |
| --- | --- |
| Mac sync | Works in source: helper + pinned Syncthing v2.1.2, folders, pairing, share keys, modes, pause, conflicts, manifests. **Not yet dogfooded on two physical Macs.** |
| Mac player | Works in source: library, queue, resume, playlists, chapters, sleep timer, PiP/AirPlay wiring. Physical acceptance pending. |
| iOS engine | `SyncServiceManagerFactory.makeProduction()` already returns `EmbeddedSyncthingRuntimeManager` on iOS, and the app's scene phase drives it. It has not been confirmed running inside the real app (only in the isolated harness). |
| iOS sync UI | **Missing.** `IOSSyncFoldersView` in `App/RootView.swift` says "Folder sync is managed on Mac". Every add/join action shows an "Available on Mac" alert. |
| iOS sync operations | `acceptFolder`, `createOrReuseShare` and `joinShare` in `SyncthingCoordinator.swift` throw `SyncConfigurationError.macOnly` on iOS. `pair(using:)` and `pairingEnvelope()` have no guard, but no iOS UI reaches them (DEC-0020 hides them). |
| iOS peer duties | Manifest publication and share enrollment exist only in the Mac helper (`SyncAgent/SyncAgentMain.swift`). |
| Selective sync | Foundation only (`Sync/SelectiveSync/`). No production adapter, catalogue, or UI. |
| Tests | When drafted: macOS 143 executed, 7 skipped, **7 failing**. Stage 0 fixed all 7 (see section 9). |
| Uncommitted work | When drafted: about 105 files since `a4edcac`. Committed since (D2). |

The short version: **the Mac is close, and the iPhone/iPad app cannot sync yet.**
The engine is in place, but nothing in the iOS UI lets you pair, accept a
folder, or see sync progress.

## 2. What "usable daily" means here

**Daily-driver alpha (stages 0–3 below).**

- The Mac mini and the MacBook keep chosen folders in sync, survive reboots,
  and show truthful status.
- iPhone and iPad pair with the Mac mini, accept a shared folder, and download
  it **completely** while the app is open. Read-write folders send local edits
  back. Files stay after relaunch and play offline in the built-in player.
- Sync on iOS happens **while the app is open**. Leaving the app allows only the
  short shutdown time iOS grants. The app says this plainly.

**Not in the alpha** (stage 4 onward): selective sync and download-on-demand,
online-only previews, phone-originated shares, a codec engine for MKV/VP9,
TestFlight/App Store, and Developer ID notarisation.

## 3. Owner decisions and prerequisites (before handing work to an agent)

These are the owner's calls. An agent must stop and ask rather than guess.

| # | Decision / prerequisite | Recommendation |
| --- | --- | --- |
| D1 | **Interim whole-folder sync on iOS.** [DEC-0015](../decisions/DEC-0015-selective-sync-default.md) makes selective the default. Until selective sync exists, the alpha accepts folders as "Keep everything" only, as the Mac already does. | **Approved by the owner 2026-10-07.** WP3.1 still records it as a decision. Choose small folders on the phone until stage 4. |
| D2 | **Commit the current working tree as the baseline.** About 105 files are uncommitted. Agents work far better from a clean `git diff`. | Review and commit it yourself (or ask Claude to prepare the commit) before WP0.1. |
| D3 | **Apple Developer Program membership** (paid). A free Apple ID can install to your own iPhone from Xcode, but the profile expires after 7 days. A free account also cannot request the multicast entitlement, and TestFlight requires a paid account. | **Settled 2026-10-07:** the owner has a paid membership. |
| D4 | **How iOS finds the Mac mini.** iOS UDP broadcast/multicast local discovery needs a special Apple entitlement (D3). Syncthing's global discovery and relays work without it, and global discovery also announces LAN addresses. | Start with global discovery + relays. Optionally add a fixed address for the Mac mini. Request the multicast entitlement from Apple early, because approval is not immediate. |
| D5 | **Where synced files live on iOS**, and whether they appear in the Files app. | `Documents/Mississipeer/<folder>`, visible in Files (WP3.1 records it). |
| D6 | **Test data.** Use non-sensitive test folders. Never point Mississipeer and Resilio at the same folder. | As in the [current state](../CURRENT_STATE.md#next-actions). |
| D7 | **Hardware.** A physical iPhone and iPad are required from stage 3 onward. The Simulator does not exercise local-network privacy, backgrounding, or real networking. | — |

## 4. Rules for the agent (paste these into every session)

1. Read [`../../AGENTS.md`](../../AGENTS.md), then
   [`../CURRENT_STATE.md`](../CURRENT_STATE.md),
   [`../PROJECT_MAP.md`](../PROJECT_MAP.md), this plan, and the system page
   named in the work package. `AGENTS.md` wins over this plan.
2. Run `git status` first. **Never** reset, stash, checkout, or delete
   pre-existing changes. Commit only when the owner asks; one commit per work
   package.
3. Do exactly one work package. Before editing, state: in scope, deferred, and
   how it will be verified. If the work turns out larger than the package, stop
   and report. Do not expand scope.
4. Do not change: timing constants, signed payload formats (pairing envelope,
   share invite, join proof, manifest), rejection paths, fixtures under
   `Mississipeer/Tests/Fixtures/`, the Syncthing pin, or the arm64-only rule
   ([DEC-0002](../decisions/DEC-0002-macos-arm64-only.md)). If a package seems
   to need one of these, stop and ask. Any such change needs a decision record.
5. Do not delete or weaken a test to make it pass. A test may be skipped only
   with `XCTSkip("<reason + DEC/WP reference>")`, and the evidence page must
   list every skip.
6. **Never** describe iOS sync as background or continuous. Never show a
   control that does not work on the current platform.
7. Removing or ignoring a local copy must never become a deletion on another
   device ([DEC-0011](../decisions/DEC-0011-non-destructive-sync.md),
   [DEC-0015](../decisions/DEC-0015-selective-sync-default.md)).
8. Finish by updating the paired docs (section 8) and running section 7's
   checks. Report exact commands and results, and say what was **not**
   checked.
9. A package marked **⚠ review** touches sync safety, trust, or persistence.
   Its diff must be reviewed by the owner or a second, stronger model before
   it is committed.

## 5. Work packages

Size: S ≈ one short session, M ≈ one full session, L ≈ split further if it
runs long. Packages in the same stage may run in parallel unless a dependency
is listed.

### Stage 0 — Green baseline

**WP0.1 Fix the 5 `SelectiveSyncFoundationTests` failures (M, ⚠ review)**
- Files: `Sync/SelectiveSync/SelectiveStateStore.swift`,
  `SelectiveCacheFileSafety.swift`, `Tests/SelectiveSyncFoundationTests.swift`.
- First find out whether each test is wrong or the code is unfinished.
  `no such column: intent` suggests the store schema is missing a column the
  test expects. `unsafeQuarantine` suggests the quarantine safety check rejects
  the test's fixture layout.
- If the code is unfinished and finishing it is more than the schema/check
  fix, skip the test with `XCTSkip` that names DEC-0015 and WP4.x, and say so.
- Any schema change follows [DEC-0007](../decisions/DEC-0007-database-migration.md):
  migration, version bump, refuse newer versions.
- Exit: these 5 tests pass, or are skipped with a recorded reason. No other
  test changes.

**WP0.2 Fix the 2 `EmbeddedSyncthingRuntimeTests` failures (M, ⚠ review)**
- `testConcurrentCoordinatorSubscribersShareOneRefreshAndEventLoop` sees 2
  event loops where 1 is expected (line ~545).
  `testCancelledEventResponseCannotAdvanceCursorAfterReactivation` times out
  waiting for the replacement poll (line ~598).
- Decide whether the coordinator really starts duplicate loops (a real bug: it
  would double-poll Syncthing on iOS) or the tests' timing is wrong. Fix the
  real cause in `SyncthingCoordinator.swift` (`ensureStarted`,
  `startEventSourceIfNeeded`, `stopEventSourceAndWait`). Do not loosen the
  tests' assertions or timeouts to make them pass.
- Exit: 0 failures in the macOS suite; the change is described in
  `systems/sync-engine.md`.

**WP0.3 iOS Simulator test run and docs gate (S)**
- Run the suite on an iPhone Simulator and an iPad Simulator (section 7).
- `chmod +x scripts/verify-docs` only if the owner agrees (it is a
  pre-existing permission). Otherwise use `python3 scripts/verify-docs --strict`.
- Exit: an evidence page with exact counts for macOS, iPhone Simulator, and
  iPad Simulator.

### Stage 1 — Mac daily driver (owner-led; the agent supports)

**WP1.1 Build and install the Local Test package (S)**
- Run `Mississipeer/Scripts/build-local-test-zip.sh` from a clean build. Follow
  [`../manual/local-test-installation.md`](../manual/local-test-installation.md).
  Delete nothing at the repository root; tell the owner that the stale zip and
  app there predate the fixes.
- Exit: SHA-256 of the new zip recorded as **LOCAL TEST — NOT RELEASE EVIDENCE**
  ([DEC-0009](../decisions/DEC-0009-local-test-not-release.md)).

**WP1.2 Two-Mac dogfood checklist (owner, physical)**
- Mac mini ↔ MacBook. Pair, share a read-only and a read-write test folder,
  edit on both sides, make a conflict, pause/resume, reboot the Mac mini,
  sleep and wake the MacBook, and take the MacBook off the LAN (relay).
- The helper is a login item, so it runs only after a user logs in. For an
  always-on Mac mini, the owner chose automatic login (2026-10-07). Confirm
  that the helper comes back after an unattended reboot.
- Use `Mississipeer/Scripts/phase2-physical-validation-checklist.md` as the
  base. The agent turns the owner's notes into an evidence page.

**WP1.3 Fix dogfood defects (repeat, S–M each)**
- One defect per package. Reproduce it in a test first where possible.

### Stage 2 — iOS engine and peer duties (Simulator)

**WP2.1 Confirm the production engine runs in the real app (M)**
- Depends on WP0.2.
- On an iPhone Simulator, launch the real app (not the harness) and confirm:
  the engine starts when the app is active, `SyncSnapshot` reports running, a
  local device ID exists, REST rejects requests without the API key, the
  engine stops on `.background` and not on `.inactive`, and relaunch keeps the
  same device ID ([DEC-0020](../decisions/DEC-0020-ios-runtime-ownership-and-storage.md),
  [DEC-0021](../decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md)).
- Add a **debug-only** line in Preferences showing engine state, so later
  physical checks can read it. Use redacted values only.
- Exit: an evidence page with the Simulator checks; no user-facing sync
  controls yet.

**WP2.2 Move manifest publication to `Shared/` (L, ⚠ review)**
- Extract `publishManifest` and the sequence/replay state from
  `SyncAgent/SyncAgentMain.swift` into a reusable actor in
  `Mississipeer/Shared/`. The Mac helper keeps calling it, unchanged in
  behaviour. On iOS, the coordinator calls it while the engine runs, with the
  same trigger: relevant events or 60 s.
- The manifest format, signature, and sequence rules must not change
  ([DEC-0005](../decisions/DEC-0005-shared-identity-signed-manifests.md),
  [DEC-0006](../decisions/DEC-0006-manifest-privacy.md)). Existing manifest
  tamper/replay/staleness tests must pass unmodified.
- Keep the helper's `NSLock` child-process discipline and its preservation of
  unmodelled configuration keys.
- Exit: Mac regression suite green; a new test proves iOS publishes a manifest
  the Mac's `SignedManifestRepository` accepts.

**WP2.3 Move share enrollment to `Shared/` (L, ⚠ review; may follow the alpha)**
Built under [DEC-0029](../decisions/DEC-0029-ios-share-source-and-proof-refresh.md);
Simulator-verified, physical acceptance pending.
- Same approach for `processPendingShareEnrollments`, `admitProvisionalShareDevices`
  and revocation. This lets a phone act as a share *source*. The alpha only
  needs the phone as a *recipient* (the Mac mini processes enrollment), so the
  owner may defer this until stage 5.

### Stage 3 — iOS folder workflows (the alpha)

**WP3.1 Decision record: iOS storage and interim whole-folder mode (S)**
- Write `DEC-0022`: incoming folders live under a managed root (D5). Paths are
  rebased via `ApplicationContainerPath` and never shown to the user. Folders
  are backup-eligible except the private engine home (DEC-0020). Until stage 4
  ships, accepted folders are "Keep everything", labelled as such, which
  amends DEC-0015's default for the interim. Add it to the decision registry.
- Exit: `verify-docs --strict` passes. Do not start WP3.3 before the owner
  approves this record.

**WP3.2 Pairing on iPhone/iPad (M)**
- Show this device's pairing code (and QR) and accept a pasted code or a
  `mississipeer://pair` link, using the existing `PairingEnvelope` validation
  and `pair(using:)`. Show pending device requests with Accept/Reject.
- Camera QR scanning with `DataScannerViewController` (or
  `AVCaptureMetadataOutput`). Handle camera denied or unavailable without a
  dead end; pasting a code always works. `NSCameraUsageDescription` already
  exists.
- Keep every pairing rejection path (self-pairing, conflicting identity,
  eviction refusal: [DEC-0010](../decisions/DEC-0010-pairing-eviction-and-first-claim.md)).
  Do not call peer identity "authenticated".
- Remove the corresponding DEC-0020 "hidden on iOS" guard only for pairing.
- Exit: `FolderSharingTests` and pairing tests pass; Simulator pairing with a
  disposable Mac peer recorded.

**WP3.3 Accept and join folders on iOS (L, ⚠ review)**
- Depends on WP3.1 and WP3.2.
- In `SyncthingCoordinator.swift`, replace the `#if !os(macOS) throw .macOnly`
  in `acceptFolder` and `joinShare` with an iOS path whose destination is a
  managed root from DEC-0022, never an arbitrary user path. Keep
  `createOrReuseShare` Mac-only for now.
- Keep folder-ID and path validation (`SyncthingFolderIDValidator`,
  `validateNewFolder`), library registration before indexing, and
  disconnect-keeps-history.
- Accepted folders default to Receive Only; the user may change the mode
  explicitly ([DEC-0012](../decisions/DEC-0012-conservative-mode-defaults.md)).
- Tests: accept/join on an iOS destination with a mocked client; unsafe
  folder IDs and paths rejected; reconnect reuses index and resume history.
- Exit: unit tests green on macOS and the iOS Simulator.

**WP3.4 Real iOS Sync screen (M)**
- Depends on WP3.3.
- Replace `IOSSyncFoldersView` ("Folder sync is managed on Mac") with: pending
  folder offers (Accept → Keep everything / Decline), folder list with
  progress and health, pause/resume, rescan, mode change, disconnect, and
  conflicts. Add a Devices list with pending requests.
- Replace the "Available on Mac" alerts in `RootView.swift` only for actions
  that now work. "Add folder from this device" stays unavailable and is not
  shown.
- Add a persistent, plain note: "Syncs while Mississipeer is open."
- Use the compact (tabs) and regular (sidebar) layouts that already exist.
- Exit: Simulator screenshots at iPhone and iPad sizes in the evidence page;
  `manual/sync-and-devices.md` updated.

**WP3.5 Index arriving files on iOS (M)**
- Depends on WP3.3. The iOS filesystem monitor is a no-op; the coordinator
  already rescans a library when a folder finishes pulling. Confirm that
  accepted iOS folders register as libraries, that partial and temporary
  Syncthing files are never indexed, and that a foreground rescan runs once
  per activation, not once per event.
- Exit: a test proving files that finish pulling appear in the Library and
  play; resume data survives a rescan.

**WP3.6 Networking settings for real devices (S–M)**
- Confirm the embedded configuration has global discovery and relays
  enabled, and that local discovery failure does not block startup (D4).
  Optionally add a "Mac mini address" field that writes a static device
  address through the coordinator, never by hand-editing configuration.
- Note in the evidence page that the multicast entitlement is absent, and what
  that means for local discovery.

**WP3.7 Physical alpha acceptance (owner + agent, physical)**
- Depends on WP3.2–3.6 and D3.
- iPhone and iPad, from Xcode, with development signing. Pair with the Mac
  mini; accept read-only and read-write test folders; transfer both ways on
  LAN and on cellular (relay); background → foreground; force quit → relaunch;
  play audio with the screen locked; open PDF, image, and video; check the
  Local Network permission prompt, denial, and later approval.
- Exit: an evidence page with each result, kept separate from Simulator
  results. Then update the [roadmap](ROADMAP.md) rows that genuinely passed.

**🎯 After WP3.7 the owner can use Mississipeer daily on Mac, iPhone and iPad,
with whole-folder sync.**

### Stage 4 — Selective sync (V1 proper; ⚠ review throughout)

This is the riskiest part of the project. The safety requirements are in
[the iOS plan §3](IOS_IMPLEMENTATION_PLAN.md#3-storage-selective-sync-and-the-online-catalogue)
and the feasibility evidence.
Raw unignore and whole-folder reset are **rejected**. Only the per-file
metadata approach passed feasibility. Assign these packages to the strongest
model available and review every diff.

- **WP4.1** Production selection journal: durable intent, crash recovery, and
  the operation fence wired to the coordinator.
- **WP4.2** Packaging of the per-file metadata helper from authenticated source
  (`Scripts/build-selective-metadata-prototype.sh` is the private recipe).
  May need a decision record.
- **WP4.3** Fail-closed "Remove local copy": apply and confirm the exclusion
  before deleting, respect file-use leases, and test a two-peer zero-deletion
  case across all three folder modes.
- **WP4.4** Catalogue from `/rest/db/browse`: bounded, cached, cancellable,
  measured on a large folder.
- **WP4.5** Item states (on device / online only / downloading / waiting) in
  the Library, Download / Keep Offline / Remove Local Copy actions, and
  per-file priority. Playing an online-only item downloads it first.
- **WP4.6** Make selective the default for newly accepted folders and retire
  the DEC-0022 interim.

### Stage 5 — Rest of V1

- Physical acceptance of WP2.3 (phone as share source, DEC-0029).
- Online-only video previews ([DEC-0016](../decisions/DEC-0016-optional-video-previews.md)).
- Codec decision for MKV/VP9, once the owner supplies their format list.
- Physical player acceptance: AirPlay, PiP, tracks, AR, VoiceOver, Dynamic Type.
- iOS archive validator update, TestFlight, and Mac Developer ID +
  notarisation ([`../../RELEASE-RUNBOOK.md`](../../RELEASE-RUNBOOK.md)).

## 6. Prompt template for each session

```text
You are working on Mississipeer (repo root: this directory).
Work package: <WP id and title from wiki/roadmap/DAILY_DRIVER_PLAN.md>.

1. Read AGENTS.md, wiki/CURRENT_STATE.md, wiki/PROJECT_MAP.md,
   wiki/roadmap/DAILY_DRIVER_PLAN.md (sections 4, 5 and 7) and
   <system page named in the package>.
2. Run git status. Preserve every existing change. Do not commit.
3. Before editing, write: in scope / deferred / verification plan.
4. Implement only this package. If it needs a change listed in rule 4 of
   section 4, stop and ask me.
5. Run the checks in section 7 and update the docs in section 8.
6. Report: files changed, exact commands and results (test counts), docs
   updated, what was NOT checked, and any follow-up package needed.
```

## 7. Verification commands

Run the Xcode commands from `Mississipeer/` and the docs check from the
repository root. iOS builds need the gitignored
`.build/ios-embedded-syncthing/output/SyncthingBridge.xcframework`. If it is
missing, run `EmbeddedSyncthingHarness/scripts/build-xcframework.sh` first.

```sh
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer -showdestinations
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=iOS Simulator,id=<iPhone id>' CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=iOS Simulator,id=<iPad id>' CODE_SIGNING_ALLOWED=NO test
Scripts/test-real-syncthing.sh        # sync-engine packages only (Mac)
python3 scripts/verify-docs --strict  # from the repository root
```

The baseline on 2026-10-07 was macOS 143 executed, 7 skipped, 7 failed. Stage 0
brought it to 0 failed (macOS 143/7 skipped; iPhone and iPad Simulators
130/1 skipped). Any package that raises the failure
count is not done.

## 8. Documentation each package must update

Follow the table in [`../../AGENTS.md`](../../AGENTS.md#documentation-obligations)
and the ownership map in [`../PROJECT_MAP.md`](../PROJECT_MAP.md). At minimum:

- [`../changelog/CHANGELOG.md`](../changelog/CHANGELOG.md): one entry per package.
- `../evidence/YYYY-MM-DD-<topic>.md`: commands, counts, skips, and what was
  not checked.
- [`../CURRENT_STATE.md`](../CURRENT_STATE.md): only if status, next action, or
  risks changed. Keep it short.
- The affected `../systems/` and `../manual/` pages, and a decision record for
  any lasting choice.
- This plan: tick the package in the table below. Do not edit package scope;
  propose changes to the owner instead.

## 9. Progress

| WP | Status | Evidence |
| --- | --- | --- |
| 0.1 Selective foundation tests | ✅ | 2026-10-07 |
| 0.2 Embedded runtime tests | ✅ | 2026-10-07 |
| 0.3 iOS Simulator suite + docs gate | ✅ | 2026-10-07 |
| 1.1 Local Test package | ✅ | 2026-10-07 |
| 1.2 Two-Mac dogfood | 🟡 Read Only, Read & Write, conflicts, app restart, keep-syncing, Pause All, Rotate Keys, Revoke and sleep mid-transfer pass on LAN; relay (away) and unattended reboot remain ([checklist](REAL_CONDITIONS_CHECKLIST.md)) | 2026-10-15, 2026-11-05, 2026-12-10 |
| 1.3 Dogfood fixes | 🟡 Config-save loop, join proof label, reloaded-key signatures, recipient labels fixed; "0 of 0 peers online" on a joined Mac open | 2026-10-15, labels |
| 2.1 Engine in real app | 🟡 Engine ran and synced in the real app on Simulator and iPhone; the debug engine-state line was not added | 2026-10-15 |
| 2.2 Shared manifest publication | ⬜ Not needed: share recipients do not use the control folder | |
| 2.3 Shared enrollment, phone as source | 🟡 Built and passed on two Simulators; physical iPhone and iPad pending | 2026-11-05 |
| 3.1 Storage + interim mode | ✅ As [DEC-0025](../decisions/DEC-0025-ios-join-by-key-managed-storage.md) (whole-folder joins into managed storage) | 2026-10-15 |
| 3.2 iOS pairing | ⬜ Deferred: join by key replaces it for the alpha | |
| 3.3 iOS accept/join | 🟡 `joinShare` done and verified on iPhone; `acceptFolder` still Mac-only | 2026-10-15 |
| 3.4 iOS Sync screen | 🟡 Join, progress, pause/resume, disconnect, open-app note; no pending offers, devices list, mode change or conflicts | |
| 3.5 iOS indexing of arrivals | 🟡 Joined folders bind as libraries in source; playback on the phone not checked | |
| 3.6 Device networking | ⬜ Unverified: the iPhone used LAN and Tailscale, never relay | |
| 3.7 Physical alpha acceptance | 🟡 iPhone transfer, hashes and Media index checked; iPhone and iPad join, download, upload, edit and relaunch on one Read & Write folder with the Macs (2026-12-10); playback, cellular, relay and Local Network denied remain ([checklist](REAL_CONDITIONS_CHECKLIST.md)) | 2026-11-05, 2026-12-10 |
