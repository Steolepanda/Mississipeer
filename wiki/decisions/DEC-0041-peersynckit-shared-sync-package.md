---
id: DEC-0041
status: accepted
date: 2026-12-04
---

# DEC-0041 — Extract the sync engine into PeerSyncKit, shared with Faxx

> **Accepted by the owner on 2026-12-04, with the three recommendations at the end. Steps
> 1 and 2 are done, and step 0 except the parts that need the owner's signing.** The owner authorised starting
> before Mississipeer's V1 sync track is finished. That waives the start order in
> [FAXX_SHARED_SYNC.md](../roadmap/FAXX_SHARED_SYNC.md). It does not pass any physical check:
> those stay open, and real family photos should wait for them.

## Context

Faxx, the owner's family photo app, needs this project's sync engine with different rules.
Its traffic may reach only the family's own devices: no discovery server, no relay.
Mississipeer must not change. Today the engine code is spread over the app, the Mac helper
and the Go bridge, with names, addresses and connectivity written into it.

Facts that shaped this record, read in this repository at `c2b1b7b` and in the Syncthing
`v2.1.2` source. Engine behaviour marked † was first read in the source, then confirmed on the
Mac engine in step 0, unless a line says otherwise
(evidence).

| Fact | Consequence |
| --- | --- |
| Mississipeer supports macOS 13; Faxx needs 14 | the package supports macOS 13 and iOS 17 |
| Connectivity is set in three places: twice in `SyncAgentMain.swift` (XML, then REST), and in `GoBridge/bridge.go`, which keeps the engine's defaults on iOS | one policy value must reach all three |
| An empty address list becomes `dynamic` † | a device without an address needs an explicit form |
| `ShareEnrollmentEngine.putFolder` and `SyncthingCoordinator.folderDTO` rebuild the whole folder record | `ignoreDelete`, versioning and `maxConflicts` would be reset |
| The helper picks another sync port when its own is busy | a family Mac behind a port forward would silently become unreachable |
| iOS listens on the engine's default port 22000, and the USB cable bridge connects there | Faxx on iPhone must not listen on 22000 |
| The Mac engine (27 MB) and iOS framework (two 57 MB slices) are not in Git | pinning a package revision does not deliver them |
| `mississipeerctl` is built by a script that compiles source files by path | the script breaks as soon as those files move |
| Faxx plans App Sandbox and TestFlight; Mississipeer is not sandboxed and its helper launches a separate program | sandboxing is the largest unknown, so it is tested first |
| Neither repository has a remote, and this checkout is used by two user accounts | an absolute `file://` package URL would not work for both |

## Decision

### 1. Boundary

**In the package:** engine pin and verification scripts, REST client and its types, event
loop, Mac supervisor and service manager, iOS runtime and lifecycle, Go bridge, signed
invite and join-proof formats, connectivity policy, and the new features in section 5.

**Staying in Mississipeer:** media, player, selective sync, private mode, project folders,
agent holds, the agent CLI, pairing, manifests and the control folder, USB cable sync,
`configuration.json`, snapshots and every user-facing text.

Two choices need a reason:

- **USB cable sync stays.** It relies on `dynamic` addresses and port 22000, and Faxx does
  not need it. It runs as a helper pass (section 4).
- **`ShareEnrollmentEngine` stays.** It is tied to Mississipeer's share records, its limit of
  32 provisional devices and its permanent memberships. Faxx needs the opposite: one device,
  one folder, 15 minutes. Both use the same signed formats from the package. The cost is two
  admission paths. The gain is that Mississipeer's trust code is not rewritten.

### 2. Products

| Product | Platforms | Used by |
| --- | --- | --- |
| `PeerSyncKit` | macOS 13, iOS 17 | apps, helpers, agent CLI |
| `PeerSyncHelper` | macOS 13 | each app's helper target |

Moved types keep their names. Moved code stays in Swift 5 language mode. The public API is
`Sendable`, so Faxx can use it from Swift 6. No dependencies.

### 3. Public API

Shape only; names may change during the work, meaning may not.

```swift
/// Everything that must differ between two apps on one device.
public struct PeerSyncNames: Sendable {
    var syncDirectory: URL          // engine home, runtime, heartbeat, lock and logs are inside
    var embeddedEngineFolders: [String]                     // iOS, in Application Support
    var guiPorts, syncPorts: ClosedRange<Int>
    var guiUserPrefix: String
    var helperBundleIdentifier, helperAppName: String
    var identityKeychainService, apiKeychainService: String
    var keychainGroupSuffix: String
    var inviteURLScheme, proofLabelPrefix: String
}

public enum ConnectivityPolicy: Sendable {
    case relayAndDiscovery                                  // exactly today's Mississipeer
    case familyOnly(role: FamilyRole)
}
public enum FamilyRole: Sendable {
    case hub(syncPort: Int)                                 // fixed: never moves
    case spoke                                              // dials hubs, accepts nothing
}

public enum PeerAddress: Sendable {
    case fixed([StaticAddress])                             // tcp:// or quic://, never empty
    case incomingOnly                                       // a phone, as seen by a hub
}

public actor PeerSyncEngine {
    init(names: PeerSyncNames, policy: ConnectivityPolicy, host: any EngineHost)
    func start() async throws
    func stop() async throws
    func localDeviceID() async throws -> DeviceID
    func setDevices(_ devices: [PeerDevice]) async throws   // the complete approved list
    func setFolders(_ folders: [PeerFolder]) async throws   // the complete list, with options
    func setPortMapping(_ enabled: Bool) async throws       // hubs only, off by default
    func events() -> AsyncStream<EngineEvent>               // hints; may be merged or lost
    func deliveredPaths(_ paths: [String], folder: FolderID, to device: DeviceID)
        async throws -> Set<String>
    func connections() async throws -> [PeerConnection]     // ID, address, type
    func openAdmission(_ request: AdmissionRequest) async throws -> Admission   // hub
    func join(_ invite: ShareInvite, hub: PeerDevice, at: URL) async throws     // new device
    func closeAdmission(_ id: UUID) async throws
}
```

Mississipeer does **not** adopt `PeerSyncEngine`. Its coordinator keeps its own
reconciliation and uses the lower layer: `SyncthingRESTClient`, `EngineEventSource`,
`BackgroundSyncServiceManaging` and the helper supervisor. `PeerSyncEngine` is a second,
smaller user of that layer. This is what keeps Mississipeer's behaviour unchanged.

### 4. One helper target per app

A login item must be inside its app, signed with that app's identifier and team. So the
package contains no app. Each app has its own small target:

```swift
@main struct SyncAgentMain {
    static func main() async {
        await HelperSupervisor(names: .mississipeer, policy: .relayAndDiscovery,
                               runMode: .followsAppOrLoginItem(allowed: …),
                               passes: [ … ]).run()
    }
}
```

- **The policy is compiled into the helper.** It is never read from a file, so a lost,
  damaged or old settings file cannot turn discovery or relays back on. Only port mapping is
  a saved setting, and a missing or unreadable value means off.
- **Passes** are the app's own work in the 5 s loop. Mississipeer registers today's passes in
  today's order: holds, cable, revocation, pending enrollment, proof refresh, *events*,
  relabel, manifest. A test pins that order.
- **Run modes.** Mississipeer keeps [DEC-0023](DEC-0023-mac-sync-runs-while-app-is-open.md):
  app session, plus the optional login item. Faxx uses `alwaysRunning`: registered with
  `SMAppService`, running after login and after the app quits. Step 0 chooses between a login
  item and a launch agent that macOS restarts.
- **The helper moves files, not meaning.** Faxx signs receipts in the app. While Faxx is
  closed on a hub, files keep arriving but *Protégé* waits, unless Faxx adds its own pass.

### 5. New behaviour, all outside Mississipeer's policy

**Family-only configuration.** Written before the engine starts, on every start, on Mac and
iOS. It is then read back; any difference stops the engine.

| Option | Value |
| --- | --- |
| `globalAnnounceEnabled`, `localAnnounceEnabled`, `relaysEnabled`, `crashReportingEnabled` | `false` |
| `announceLANAddresses` | `false` |
| `urAccepted` / `autoUpgradeIntervalH` | `-1` / `0` |
| `stunKeepaliveStartS` | `0`, which disables STUN even when `natEnabled` is on † |
| `natEnabled` | only the port-mapping switch. The mapping service depends on neither relays nor discovery † |
| `listenAddresses` | hub: `tcp` and `quic` on its fixed port. Spoke: loopback only, on a free port |
| per device | `introducer` and `autoAcceptFolders` `false`; no `dynamic`, no `relay://` |

A busy hub port is an error shown to the host, never a reason to move. An engine left behind by
a killed helper also holds that port. So before it starts, the helper must recognise and stop
its **own** leftover engine, and never any other process. Step 7 tests this.

**Incoming-only devices.** A hub lists a phone without ever dialling it over the network. The
stored form is `tcp://127.0.0.1:0`: the engine keeps it, the dial fails at once inside the
Mac, and the phone can still connect in. `dynamic` is not needed.

**Folder and device writes** read the current record, change only what the caller owns, and
write it back. Unknown keys survive. `setFolders` covers ignore patterns, `maxConflicts`
(Faxx: `-1`, because the default removes conflict copies beyond 10; the default was
confirmed, the removal was only read), versioning and
`ignoreDelete`. Patterns go to disk before a new folder is registered, as in
[DEC-0040](DEC-0040-project-folders-and-agent-holds.md).

**Admission of one unknown device to one folder.**

1. The host opens an admission: a new folder, a fresh signed invite, at most 15 minutes. One
   can be open at a time.
2. The new device shows its **ticket** to the hub as its Syncthing device name:
   `HMAC-SHA256(invite capability, context ‖ hub ID ‖ own ID)`. The engine sends its name to a
   hub it already knows, and the hub records it before refusing the unknown device †.
3. The hub configures the device, with no folders, **only if the ticket matches the ID that
   TLS proved**. Every other device stays refused, even while an admission is open. The first
   valid ticket closes the place.
4. The device offers the folder with its join proof in the label, as today. The hub verifies
   it and shares that one folder with that one device.
5. The host is told the ID that is really connected, never one from a message.
6. At the deadline the folder share is removed, and so is the device unless the host has put
   it in its approved list. The deadline is saved. It is applied before the engine starts and
   on every pass. A clock set back by more than 5 minutes also ends the admission.

The ticket is new and adds a step before today's proof. It changes no signed payload. Without
it, as in Mississipeer today, any device reaching the port would be configured before proving
anything. On a port open to the internet, a stranger could also take the only place.

**Delivery answers.** A path is returned only if all of these hold: the file on disk matches
the engine's local record (size, and modification time within 1 s); that record is not
deleted, ignored or invalid; its version equals the global version; the device is connected
and listed as holding that version. Any error or doubt leaves the path out. The engine lists
only connected devices †, so the host keeps the positive answers it received.

**Events.** Item finished, local index updated, device connected or disconnected. These use
their own subscription; Mississipeer's event list is unchanged.

**Deletions and replacements** were measured in step 10 and decided by the owner on 2026-12-09
(see the end of this record): the hub keeps the last 5 old copies of each file outside the
synced folder, and every family device keeps every conflict copy. `ignoreDelete` stays off.

### 6. Engine files

- **Mac.** The package owns `bootstrap-syncthing.sh` and the pin. Each app runs the script
  into its own ignored `Vendor/` folder and copies and signs the engine in its own build
  phase, as today. The helper still compares the measured version with the package's pin.
- **iOS.** The package owns the Go bridge and `build-xcframework.sh`. Each app links the
  framework itself and adds a file of about ten lines that connects it to the package's
  engine protocol. The policy goes through the bridge before the engine starts.
- The `SyncthingBridge.xcframework` put back together from old build output on 2026-12-04 was
  replaced in step 6 by one rebuilt from the verified source through the package's script.

### 7. Pinning

Recommended: a **private Git remote** for PeerSyncKit, referenced by exact revision. Creating
it is the owner's step. Until then both apps use the sibling folder `PeerSyncKit` by relative
path, plus a committed `PeerSyncKit.revision` file. A build check fails when the folder is at
another revision or has uncommitted changes.

### 8. Files

| Today | Goes to |
| --- | --- |
| `Sync/Syncthing/SyncthingRESTClient.swift` | `PeerSyncKit`, whole. `JSONValue` is renamed, because `FaxxCore` has one |
| `Sync/Syncthing/SyncthingServiceManager.swift` | `PeerSyncKit`; names become parameters |
| `Sync/Syncthing/EmbeddedSyncthingRuntime.swift` | `PeerSyncKit`, except `SyncDiagnosticRedactor` (stays) and the gomobile connection (app). Done in step 6; the names, the error text and the `IosbridgeEngine` conformance stay in the app |
| `Shared/SyncAgentSession.swift`, `SyncthingVersionParser.swift`, `KeychainAccessGroup.swift` | `PeerSyncKit`. The first two moved in step 4; `KeychainAccessGroup` moved in step 6 with the iOS runtime, which uses it; the Info.plist key and suffix stay in the app |
| `Shared/SyncthingConnectivityConfiguration.swift` | becomes `ConnectivityPolicy` |
| `Shared/FolderSharing.swift` | split: ID validators, `SharePermission`, `ShareInvite` and `ShareJoinProof` move; share records, pending operations and recipient names stay. Done in step 5; the link scheme, label prefix, `SharePermission.label` and the error text stay in the app |
| `SyncAgent/SyncAgentMain.swift` | split: lock, launch, ports, settings, XML, health, runtime file and heartbeat move to `PeerSyncHelper`; manifests, configuration mirror and enrollment access stay |
| `EmbeddedSyncthingHarness/`, `Scripts/bootstrap-syncthing.sh` | the package repository. Done in step 6; the app keeps a `bootstrap-syncthing.sh` wrapper and adds `build-syncthing-bridge.sh`, both of which check the pin first |
| `Shared/ShareEnrollmentEngine.swift`, `ShareBootstrapState.swift`, `Shared/USBCable/`, `AgentHold.swift`, `ProjectFolderRules.swift`, `AgentSyncRevision.swift`, configuration lock and merge | stay |
| `Scripts/build-agent-cli.sh` | replaced by an Xcode command-line target that links the package; same name and place in the app |

Tests move with the code they test. Mississipeer keeps a copy of each test that pins its own
names, ports, options and formats.

### 9. Splitting the coordinator

`SyncthingCoordinator.swift` (2,482 lines) stays one actor. First it is cut into files in
Mississipeer, moving lines without editing them, except for `private` members that must become
visible to the other files.

| New file | Holds |
| --- | --- |
| `SyncthingCoordinator.swift` | state, init, start-up, scene changes, publishing |
| `+Refresh` | `refresh`, health, rates, scan progress |
| `+Reconcile` | devices, folders, folder records, library bindings, control folder |
| `+Folders` | add, remove, mode, pause, project settings |
| `+Sharing` | shares, joining, pending operations, iOS enrollment loop |
| `+Devices` | pairing, accepting and forgetting devices |
| `+Selective` | browsing, downloads, Remove Download |
| `+Privacy` | private-folder moves and recovery |

Then only the event loop leaves: cursor, daemon-restart detection, retry delay and
start/stop-and-wait become `EngineEventSource` in the package. The coordinator gives it a
handler. Intervals, event names and generation checks stay the same.

### 10. Steps

Each step is one change with Mississipeer's suites green. Each stops for the owner if it would
change a signed payload, a stored format, a Keychain item or a timing constant.

| # | Step | Done when |
| --- | --- | --- |
| 0 | **Experiments, thrown away afterwards.** A sandboxed app and helper that run the pinned engine, share files and a Keychain item, and survive the app quitting. Probe the † facts on disposable engines | each has a written answer; a failed sandbox test stops the work |
| 1 | Split the coordinator into files (done) | no change except file layout and visibility |
| 2 | Create the package, the pin check, `PeerSyncNames`; convert the CLI to a target (done) | both build; every Mississipeer name is pinned by a test |
| 3 | Move the REST client and event source (done) | suites and real-engine tests green |
| 4 | Split the helper in place, then move the supervisor and service manager (done) | generated configuration identical before and after; handover checks pass |
| 5 | Move the signed formats (done) | old and new builds accept each other's invites and proofs |
| 6 | Move the iOS runtime, Go bridge and scripts (done) | framework rebuilt from verified source; iOS suites green |
| — | **Checkpoint: Mississipeer runs on PeerSyncKit, unchanged.** The owner tries it on the Macs and iPhone (automated half) | the owner says go (2026-12-08) |
| 7 | Family-only policy, static and incoming-only addresses, fixed port (done) | configuration tests on first start and restart, Mac and iOS |
| 8 | `PeerSyncEngine`: devices, folders and options, events, delivery answers, audit (done) | real-engine tests on loopback |
| 9 | Temporary admission (done) | stranger refused during an admission; expiry across a restart |
| 10 | Measure deletions and replacements (measured) | table of results; owner decided (2026-12-09) |
| 11 | Sample host, two names on one Mac, README, evidence (done) | revision for Faxx named |

### 11. Tests

- Generated configuration for both policies, first start and restart, XML and REST, Mac and iOS.
- Pinned engine, family-only, static loopback addresses: two devices sync; a stranger is
  refused with and without an open admission; a wrong, reused or copied ticket is refused; the
  temporary folder reaches one device and ends after 15 minutes and after a restart; no
  delivery answer before arrival, before a scan, or after an edit; two versions leave a
  conflict copy; folder options survive an admission.
- Two names side by side: separate homes, ports, locks and Keychain items.
- Mississipeer: macOS and iPhone Simulator suites, real-engine suite, agent CLI checks, iOS
  builds.

Tests use disposable homes and free ports. They never touch the owner's folders or engines.

## Step 0 results, 2026-12-04

Details and limits: evidence.

- **The pinned engine runs inside App Sandbox**, with the app and helper sharing files, and
  keeps running after the app quits. The work can continue.
- **The engine must be signed with `app-sandbox` and `inherit`** in a sandboxed app. A helper the
  app starts itself needs the same two. A helper started by macOS needs its own full set. One
  signed helper cannot serve both ways, so Faxx uses only the macOS-started one.
- **Family folders must be inside the container or app group.** The engine cannot open others.
- **Still open, because it needs the owner's signing:** `SMAppService` registration, the choice
  between login item and launch agent, the shared Keychain item, the app group and TestFlight.
  Steps 1 to 6 do not depend on them. They were to be answered before step 7; on 2026-12-08 the
  owner chose to go on with steps 7 and 8 first. That covers source work and disposable-engine
  tests only. The questions stay open, and Faxx cannot ship before they are answered.

## Step 9 choices, 2026-12-09

Details the admission rules above leave open. The ticket is a format both ends of a family must
agree on; changing it needs a new decision.

- **Ticket.** `HMAC-SHA256(capability, "PeerSyncKit admission ticket v1" ‖ hub ID ‖ own ID)`,
  written as base64url without padding (43 characters). A reference value computed outside Swift
  is pinned by a test. It is compared in constant time.
- **The admitted device** is configured incoming-only, without introducer or auto-accept, under
  a name the host chooses. The engine's other pending devices stay pending.
- **At the end** the admission's folder leaves the engine and its files stay. The device leaves
  too unless the host listed it in `setDevices` while the admission was open.
- **While open**, `setDevices` and `setFolders` leave the admission's device and folder alone, and
  listing the folder is refused.
- **The record** is `admission.json` (mode 0600; it holds the invite and so the capability),
  read and written under a lock file shared by the app and the helper. A waiting writer tries
  every 50 ms for at most 30 s. A record that cannot be read is removed; what it described may
  remain configured, so the host should check `audit()`.
- **Joining.** The new device's engine name becomes the ticket, and its folder's label is the
  join proof until the hub shares it, so the joining host must not relabel the folder before
  then.

## Step 10 results, 2026-12-09

Measured on loopback with the pinned engine, a spoke sending to a hub; details, the full table
and limits are in the evidence. Nothing is
decided here.

- **A deletion** removes the hub's file unless `ignoreDelete` is on. Versioning keeps one copy,
  in `.stversions` or in `versionsDirectory` outside the folder. With `ignoreDelete` the hub keeps
  the file but reports no event, its delivery answer is "no", and a rename leaves both names.
- **A replacement** always arrives. Only versioning keeps the old content: trashcan one copy
  per file, simple the last N, staggered thinned by age (quick successive changes collapse).
- **Both devices editing** while apart: the newer modification time wins, the other becomes a
  conflict copy on both devices; a receive-only hub never wins and keeps its copy to itself.
  `maxConflicts 10` removes the oldest copies on every device; `-1` keeps them all.
- **Edit against deletion:** also the newer one wins, with no preference for edits; a
  deletion is dated when a scan notices it. With `ignoreDelete` on the hub, an older hub edit
  against a later deletion leaves the two devices different without any sign.
- **Options for the owner:** engine defaults; versioning on the hub with copies outside the
  folder; `ignoreDelete` on the hub, alone or with versioning; a receive-only hub. Separately,
  `maxConflicts -1` or the default 10.

## Alternatives considered

- **Copy the code into Faxx.** Quick, but two copies of trust and lifecycle code drift apart.
- **One engine serving both apps.** Contradicts [DEC-0004](DEC-0004-private-daemon-home.md),
  and one engine cannot be both family-only and relay-enabled.
- **Move the whole coordinator.** It would bring selective sync, privacy and media along.
- **Put the engine files in the package's Git.** Over 140 MB for each rebuild, and the
  signature check would no longer happen on the machine that builds.

## Consequences

- Mississipeer gains a dependency it must pin. A change to the package needs both apps' tests.
- Two admission paths exist until Mississipeer chooses to adopt the ticket.
- Faxx must change its plan: see [FAXX_SHARED_SYNC.md](../roadmap/FAXX_SHARED_SYNC.md).
- Existing Mississipeer behaviour stays even where it looks improvable. One case to decide
  separately: its Mac helper never sets `crashReportingEnabled`, whose default is on †. iOS
  turns it off. Whether the Mac engine ever sends a report was not checked.
- Still needing real devices at the end: two Macs, an iPhone, a home router, mobile data, and
  signed and TestFlight builds.

## Decided by the owner, 2026-12-04

1. **Admission ticket** (section 5): yes.
2. **Pinning** (section 7): a private remote, which the owner creates; the sibling folder with a
   revision check until then.
3. **The boundary** (section 1): USB cable sync and Mississipeer's own enrollment stay out.

## Decided by the owner, 2026-12-09

4. **Protection from deletions and replacements** (section 5, "Step 10 results"): versioning on
   the hub, keeping the last N copies, outside the synced folder. Deletions, replacements and
   renames still reach every device, so devices stay identical and delivery answers stay true.
   The owner did not give N; 5, the value step 10 measured, was used and can be changed by a
   new decision. `cleanoutDays` is 0, so copies are never removed by age; the hub's disk use
   grows until the host cleans up. Spokes keep no old copies. `ignoreDelete` stays off.
5. **Conflict copies:** `maxConflicts -1` on every family device, also on a folder created by
   `join`, because the engine's default removes the oldest copies beyond 10 and that removal
   reaches every device as a deletion.

PeerSyncKit carries this as `PeerFolder.familyHub` and `PeerFolder.familySpoke`
(`familyHubVersioning = .simple(keep: 5, cleanoutDays: 0)`, `familyMaxConflicts = -1`). It also
refuses a `versionsDirectory` inside its folder or around it, because those copies would be
sent to every device. A folder of generated pictures then confirmed the limit of 5 per file
(evidence). Known limit, from the engine
source: copies are named to the second, so a second copy of one file archived in the same second
replaces the first. Not yet checked: a `versionsDirectory` inside App Sandbox, and cleanup over
time.

## Decided by the owner, later on 2026-12-09

6. **The helper runs as a login item** (`SMAppService.loginItem`), not a launch agent, as
   Mississipeer's does. Section 4's macOS-started helper is that login item.
7. **TestFlight** is used for testing Faxx builds.
8. The owner will run the real-device checks later.

Still open: the shared Keychain item and the app group (Step 0 results). They need Faxx's team
and bundle identifiers, and Faxx cannot ship before they are set and tried in a signed build.

9. **Faxx's identifiers** (owner, later on 2026-12-09): team `ABCDE12345`, app
   `com.steolepanda.faxx`, helper `com.steolepanda.faxx.sync-agent`, app group
   `ABCDE12345.com.steolepanda.faxx.shared` and Keychain group
   `$(AppIdentifierPrefix)com.steolepanda.faxx.shared`. They are in Faxx's Xcode project (its plan
   N8, its DEC-0007 "N8 settings"), whose test checks that Faxx's `PeerSyncNames` share nothing
   with Mississipeer's. What stays open is trying the app group and the Keychain item in a signed
   build.
