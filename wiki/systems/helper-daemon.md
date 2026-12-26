# System: Helper and Login Item

> Last reviewed: 2026-12-04 (agent holds; earlier: cable bridge and cable priority)

`MississipeerSyncAgent` is a macOS-only, UI-less helper whose only job is to
own the pinned Syncthing daemon for the logged-in user. It runs in two modes
([DEC-0023](../decisions/DEC-0023-mac-sync-runs-while-app-is-open.md)):

- **App session.** The app launches it as a child with
  `--app-session-parent <app pid>` whenever the app is open. It ignores the
  background-sync preference and stops when the app exits.
- **Login item.** `SMAppService` launches it, and it runs only while
  `backgroundSyncEnabled` is true. This is what lets sync continue after the
  app quits.

Both may be alive at once; the supervisor lock lets exactly one own the daemon.
The app talks REST to the published daemon and never launches Syncthing itself.

## Key files

| File | Role |
| --- | --- |
| `PeerSyncKit/Sources/PeerSyncHelper/` | `HelperSupervisor`: lock, launch, ports, engine settings, `config.xml`, health, runtime file and heartbeat, the 5 s pass, crash backoff (DEC-0041) |
| `Mississipeer/SyncAgent/SyncAgentMain.swift` | `@main` and `MississipeerHelperHost`: Mississipeer's passes, in order holds, cable, revoked shares, enrollment, recipient proofs, events and labels, manifest |
| `Mississipeer/SyncAgent/AgentConfiguration.swift`, `AgentIdentity.swift`, `AgentManifestPublisher.swift` | Configuration mirror and its lock, identity access, manifest publisher |
| `Mississipeer/Shared/ShareEnrollmentEngine.swift` | Enrollment, provisional admission, revocation, recipient labels and proof refresh, shared with iPhone and iPad (DEC-0029) |
| `PeerSyncKit/Sources/PeerSyncKit/SyncthingServiceManager.swift` | App-side login-item registration and runtime/heartbeat gate; Mississipeer builds it in `Sync/Syncthing/SyncServiceManagerFactory.swift` |
| `PeerSyncKit/Sources/PeerSyncKit/ConnectivityPolicy.swift` | Relay/listen-address policy and the engine options the helper sets |
| `Mississipeer/Shared/AgentHold.swift` | `AgentHoldEnforcer`, run first on each 5 s pass: pauses held folders, retires expired holds, finishes interrupted releases (DEC-0040) |
| `Mississipeer/Shared/USBCable/` | usbmuxd codec, cable bridge to cabled iPhones/iPads, TLS 1.3 identity probe, and the cable-priority planner (DEC-0037) |
| `PeerSyncKit/Sources/PeerSyncKit/SyncthingRelease.swift` | The pinned version and exact `--version` parsing |
| `Mississipeer/Scripts/test-sync-agent.py` | Runs the built helper against a recording stand-in engine and the real one, and writes a comparable trace |
| `Mississipeer/Core/Persistence/SyncConfigurationStore.swift` | `SyncPaths` (shared path constants) |

## Lifecycle

1. `run()` installs `SIGTERM`/`SIGINT` handlers and, in app-session mode, a
   process-exit source on the parent. `shouldSupervise()` is false once a stop
   is requested. Otherwise it requires `getppid()` to equal the app pid in
   app-session mode, or `backgroundSyncEnabled` in login-item mode.
   It then takes a non-blocking `flock` on `agent.lock`, retrying every 5 s
   while `shouldSupervise()` holds. If it gets the lock but a heartbeat younger
   than 20 s keeps advancing for up to 20 s, a pre-DEC-0023 helper is still
   supervising without the lock: this helper releases the lock and keeps
   waiting. A helper that never held the lock exits without touching the daemon
   or its files. The supervision loop then runs while `shouldSupervise()`
   holds.
2. Per iteration it resolves the bundled `Syncthing/syncthing`, requires it to be
   executable, parses `--version`, and requires **exact** equality with the
   pinned `v2.1.2`.
3. It shuts down any previously owned daemon, loads or creates
   `daemon-settings.json` (generating a random API key and GUI password),
   generates `config.xml` if absent, and launches `syncthing serve` on loopback
   with `--no-browser --no-port-probing --no-restart --no-upgrade`.
4. It polls health, forces managed connectivity options, and writes
   `runtime.json` containing the **measured** version.
5. Every 5 s it writes `heartbeat.json` and reconciles share enrollments,
   revocations, provisional-device admission/sweep, recipient proof refresh, and manifest publication
   (on a relevant event or after 60 s since the previous publication attempt).
6. On exit it terminates the child, waits, removes `runtime.json` and
   `heartbeat.json`, and only then releases the lock, so the next supervisor's
   files are never deleted.

Crash backoff is `min(30, 1 << min(crashCount, 5))` seconds → 2, 4, 8, 16, 30.
`crashCount` resets only after a run that returned without throwing **and**
lasted more than 120 s; a clean daemon exit that is still allowed to sync is
backed off like a crash.

Signals and the parent-exit source set a `stopRequested` flag under an `NSLock`
and terminate the child. Otherwise the supervision loop would immediately
relaunch it and outlive `launchctl bootout` or the app.

## App-side gate

`SyncthingServiceManager.runtime()` accepts a published runtime only when it is
`http` on `127.0.0.1`/`localhost`, has a port, reports exactly `v2.1.2`, and has
a heartbeat younger than 20 s. `state()` returns `.running` for any valid
runtime, whichever helper published it, and `.starting` while the app-session
child is alive without one. Otherwise the registration state decides:
notRegistered → disabled, enabled → starting, requiresApproval →
requiresApproval, notFound → unavailable. `ensureAppSessionRuntime()` launches
the child when none is alive. The production factory passes no helper URL under
XCTest, because tests are hosted in the app.
`backgroundRegistrationRequiresApproval()` feeds the snapshot's approval flag.
Disabling only unregisters the login item. It does not delete `runtime.json`,
which belongs to the lock holder.

## Files the helper owns

All under `~/Library/Application Support/Mississipeer/Sync/`:
`configuration.json` (+`.backup`,`.lock`), `agent.lock` (supervisor lock, empty), `agent-holds.json` (+`.lock`),
`runtime.json`, `heartbeat.json`,
`daemon-settings.json`, `manifest-sequence.txt`, `agent-error.log`,
`syncthing.log`, `Syncthing/` (private home), `Control/manifests/`, and the
Local Test-only `local-test-identity.json`.

`daemon-settings.json`, `config.xml`, and `runtime.json` are written atomically
with POSIX `0600`. `agent-error.log` is overwritten, not appended.

## Version pinning

The pin is enforced in three independent places. The Swift literal is one value,
`SyncthingRelease.version` in PeerSyncKit, which `MississipeerNamesTests` pins:

1. the helper compares the parsed executable version exactly before launch;
2. the app compares `runtime.version`, which the helper wrote from the measured
   value, against `v2.1.2`;
3. `Scripts/bootstrap-syncthing.sh` verifies the official signed archive, the
   arm64-only executable, the version, and the MPL-2.0 licence, and
   `Vendor/Syncthing/VERSION` records the pin.

This exactness is deliberate: a substring check would accept `v2.1.20`, and
publishing the pinned constant instead of the measured version would make the
app's check unfalsifiable. See
[`../decisions/DEC-0003-pinned-syncthing.md`](../decisions/DEC-0003-pinned-syncthing.md).

## Connectivity

The helper forces `local`/`global` announce, relays, and NAT on, dynamic
upgrades off, usage reporting off, browser launch off, and installs the listen
addresses `tcp://0.0.0.0:<syncPort>`, `quic://0.0.0.0:<syncPort>`, and the
dynamic relay pool. GUI/REST ports come from `8385...8585`; the sync port from
`22001...22999`.

### Cables take priority (DEC-0037)

The supervising helper runs `USBCableBridge`. It holds a `Listen` connection to
`/var/run/usbmuxd`. For each device attached by USB (never Wi-Fi sync) it listens
on a system-chosen `127.0.0.1` port and forwards each connection, through a new
`usbmuxd` `Connect`, to the device's TCP port 22000, where iOS Syncthing listens.

Each supervision pass, while a cable is attached or this Mac has a Thunderbolt
Bridge (`bridge*` interface with a `169.254` address), `reconcile`:

1. reads `/rest/system/status`, `/rest/config/devices` and
   `/rest/system/connections`, plus `/rest/system/discovery` for Thunderbolt Bridge;
2. learns who is behind each cable. A device already connected through it is kept.
   Otherwise `TLS13CertificateProbe` reads and verifies the peer's certificate
   through the cable and derives its device ID. Thunderbolt candidates are the
   device's discovered `169.254` addresses;
3. for each verified link, sets the device's `allowedNetworks` to the cable network
   alone (`127.0.0.0/8`, `169.254.0.0/16`) and adds the cable address. If the device is
   connected another way, it PATCHes `paused` true then false to drop that connection,
   and the daemon redials over the cable;
4. for a device with no link, removes cable addresses and cable-only
   `allowedNetworks`. If it is not connected, it pauses and resumes it so the daemon
   redials over the other networks at once.

Only `addresses`, `allowedNetworks` and `paused` are written, and a user-paused device
is never resumed. A restriction made of other networks is left alone. With no cable,
no bridge interface and nothing to clean up, a pass makes no REST call. The bridge
stops before the daemon on shutdown. Every socket is `SO_NOSIGPIPE`. A usbmuxd frame
over 1 MiB or with a foreign header ends that connection; a TLS record over
16 KiB + 256 bytes ends the probe.

Known discrepancy: `preferences.remoteConnectivityEnabled` exists in both models
and defaults to true, but no code reads its value — relay/global-announce/NAT are
unconditionally enabled. Treat it as an unimplemented preference.

## Timing constants

| Constant | Value |
| --- | --- |
| Supervision loop | 5 s |
| Supervisor-lock retry | 5 s (supervision interval) |
| Legacy-helper heartbeat check | up to 4 × 5 s, against the 20 s gate |
| Heartbeat staleness gate (app side) | 20 s |
| Periodic manifest publication | 60 s; relevant events may trigger an earlier attempt |
| Manifest conflict counts | last background count; each folder walked at most every 600 s, ≤ 50,000 items, off the supervision loop ([DEC-0044](../decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)) |
| Crash backoff | 2, 4, 8, 16, 30 s (cap) |
| Uptime before crash counter reset | 120 s |
| Health-check polling | 120 attempts × 250 ms |
| Portable-device sweep timeout | 15 min |
| Forced folder rescan / watcher | 3600 s, watcher on |
| GUI port range | 8385–8585 |
| Sync port range | 22001–22999 |
| Agent shutdown port-release wait | 20 × 100 ms |
| Cable reconcile | each supervision pass (5 s); usbmuxd reconnect after loss 5 s |
| Cable identity probe | 5 s connect/read/write timeout |
| iOS sync port reached over the cable | TCP 22000 (iOS Syncthing default) |

## Known limits

- After an app update the login-item helper still runs from the replaced bundle. The first launch
  of a different `CFBundleVersion` registers it again, once
  ([DEC-0050](../decisions/DEC-0050-mac-app-updates.md)). An update installed while quitting
  leaves the old helper running until the app is opened.
- The helper's only argument is `--app-session-parent <pid>`
  (`SyncAgentSession` in PeerSyncKit). Beyond that, its interface is its bundle
  identity, signals, files, and child processes.
- A helper built before DEC-0023 takes no lock. The heartbeat-advance check
  keeps a new helper from fighting it, but quitting the old app and turning off
  the old login item before an upgrade avoids the up-to-20 s wait.
- The helper's config rewrite preserves unmodelled top-level keys and per-folder
  keys (matched by folder `id`) through `ConfigurationDocumentMerge`. Before
  2026-11-05 it dropped per-folder `isPaused`, which silently undid every pause. The app's `SyncPaths` and the helper's
  `AgentPaths` both start from `PeerSyncNames.mississipeer`; the file names
  under it still agree only by convention.
- Local Test `state()` uses the same strict `runtime()` endpoint/version/
  heartbeat validation. Without a valid runtime or live app-session child it
  returns `.disabled` when the Local Test LaunchAgent is absent, otherwise
  `.starting`.

## Tests

- `Phase2SyncTests.testLoginItemProductStateTransitions`
- `AppSessionSyncTests` (argument parsing, supervisor lock, app-session launch
  and relaunch, coordinator bootstrap); isolated end-to-end handover checks are
  in the evidence page
- `Phase2SyncTests.testRuntimeRejectsVersionMismatchUnsafeEndpointAndStaleHeartbeat`
- `Phase2SyncTests.testManagedDaemonHealthFolderEventsRestartAndShutdownWhenEnabled`
  (needs the pinned daemon; run via `Scripts/test-real-syncthing.sh`)
- `Phase2SyncTests.testTwoDaemonShareBootstrapPublishesProofBearingPendingFolder`
- `Phase2SyncTests.testSyncthingVersionParsingIsExact`
- `AppUpdateTests` (helper restart after an app update)
- `USBCableBridgeTests` (usbmux codec, cable-priority planner, TLS probe parsing/keys/records, device-ID derivation, labels, forwarder against a fake usbmuxd)

## Related

- [`../decisions/DEC-0003-pinned-syncthing.md`](../decisions/DEC-0003-pinned-syncthing.md)
- [`../decisions/DEC-0004-private-daemon-home.md`](../decisions/DEC-0004-private-daemon-home.md)
- [`platform-and-release.md`](platform-and-release.md)
