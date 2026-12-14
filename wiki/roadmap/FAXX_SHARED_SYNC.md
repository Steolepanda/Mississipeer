# Faxx shared-sync agreement

> Status: **extraction's source work done (2026-12-09); Faxx pins PeerSyncKit `0297c17` in its Xcode project
> (its N8), which has no sync yet.** Owner decision: Faxx — a
> separate family photo and gazette app — will run on Mississipeer's sync technology. This
> page is what both projects agree to; the design is
> [DEC-0041](../decisions/DEC-0041-peersynckit-shared-sync-package.md).
> The Faxx side is `Faxx/wiki/roadmap/apple-apps-plan.md`.
>
> On 2026-12-04 the owner allowed the extraction to start before Mississipeer's V1 sync track
> (Mac dogfood, iOS peer) is done. The track's physical checks are still open and are not
> described as passed. Nothing here changes Mississipeer's V1 priorities.

## What Faxx needs from Mississipeer

Faxx reuses the sync engine, not the media library or the player:

- the pinned Syncthing `v2.1.2` bootstrap and verification ([DEC-0003](../decisions/DEC-0003-pinned-syncthing.md), [DEC-0018](../decisions/DEC-0018-ios-syncthing-source-and-harness.md));
- the macOS login-item helper and supervisor, the REST client and event coordinator;
- the embedded iPhone/iPad engine and its lifecycle ([DEC-0014](../decisions/DEC-0014-ios-embedded-syncthing-peer.md), [DEC-0020](../decisions/DEC-0020-ios-runtime-ownership-and-storage.md), [DEC-0021](../decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md));
- the signed invite / join-proof admission of an unknown device to one folder
  ([trust and manifests](../systems/trust-and-manifests.md)).

Faxx keeps its own encryption, membership and authorization (its Vault v1 format) on top:
Syncthing only moves Faxx's already-encrypted folder.

## The shared package

The code above is extracted into a Swift package, **`PeerSyncKit`**, in its own repository
next to this one (`../PeerSyncKit`). Mississipeer and Faxx both depend on
it at a pinned revision. The two app repositories stay separate.

`PeerSyncKit` must provide, without changing Mississipeer's behaviour:

| Need | Why | Mississipeer today |
| --- | --- | --- |
| **Connectivity policy parameter**: Mississipeer's current mode, and a *family-only* mode with global discovery, relays, local discovery, STUN, usage/crash reporting and auto-upgrade off | Faxx traffic must reach only the family's own Macs, never a public relay or discovery server | `ConnectivityPolicy.relayAndDiscovery` in PeerSyncKit forces discovery and relays on (written to `config.xml`, then over REST) and holds the public relay pool; the iOS bridge keeps the engine's defaults. Since step 7 PeerSyncKit also has `familyOnly(.hub/.spoke)`, written and read back on every start on the Mac helper and the iOS bridge (evidence) |
| **Static device addresses**, and **incoming-only** devices | Faxx phones dial the family Macs' home and public addresses directly; a Mac has no address for a phone and never dials it | devices are added with `dynamic` addresses. PeerSyncKit's `PeerAddress` (step 7) holds fixed `tcp`/`quic` addresses or incoming-only (`tcp://127.0.0.1:0`) |
| **A fixed sync port** on family Macs | the router forwards one port | the helper takes another port when its own is busy. Under the family policy a hub keeps its port and reports a busy one (step 7) |
| **An always-running Mac mode** | family Macs receive while Faxx is closed | the app session, plus an optional login item |
| **Delivery answers, folder options per folder, connection audit** | *Envoyé*, conflict copies, and proof that every peer is family | partly in the REST client; folder writes reset options they do not know. PeerSyncKit's `PeerSyncEngine` (step 8) has read-modify-write device and folder lists that keep unknown keys, `deliveredPaths` and `audit` (evidence) |
| **Per-app namespacing**: Syncthing home, ports, Keychain service and access group, helper bundle id | both apps can run on one Mac without touching each other ([DEC-0004](../decisions/DEC-0004-private-daemon-home.md)) | names are Mississipeer-specific |
| **Admission to one temporary folder** from a signed join proof, removable after 15 minutes | Faxx runs its own membership ceremony through that folder before sharing anything else | share invite + join proof in a pending-folder label; both formats are in PeerSyncKit since step 5, with the link scheme and label prefix taken from each app's `PeerSyncNames`. Since step 9, `PeerSyncEngine.openAdmission` / `join` add the ticket, one device per admission, and the deadline (evidence) |
| **Folder events** (item finished, local index updated) exposed to the host app | Faxx validates each new file as it arrives | coordinator snapshots. `PeerSyncEngine.events()` (step 8) reports them on a subscription of its own |

## Rules both projects keep

- A change to `PeerSyncKit` keeps both apps' test suites green at the new revision.
- Mississipeer's relay mode and Faxx's family-only mode are both covered by tests on the
  generated Syncthing configuration.
- Neither app reads, modifies or stops the other's Syncthing, nor a standalone Syncthing.
- Signed payloads used by Faxx through `PeerSyncKit` are compatibility surfaces for both
  projects; changing them needs a decision record in each.

## What Faxx must change

Faxx's repository is not edited from here. DEC-0041 is accepted, so these need a change there:

1. **Plan §4, item 1** (Mississipeer proven on two Macs and an iPhone before N6): the owner
   waived this for the extraction only. Faxx decides whether N6 code may start before it. Real
   family photos should wait. On 2026-12-10 two Macs, an iPhone and an iPad passed one Read &
   Write folder on home Wi-Fi, including sleep mid-transfer and relaunches
   (evidence). Still open: away from home through relays,
   and an unattended reboot with automatic login.
2. **DEC-0007 A3, "static addresses only":** true for hubs. Phones are *incoming only*.
3. **DEC-0007 A6 and N6:** the joining device also shows an admission ticket, made from the
   invite in the QR code. The invite's secret must therefore be in the QR code.
4. **N6 needs N8's Xcode project** to hold the helper, so N8 comes first. Faxx also adds its own
   helper target, engine build phase, iOS framework link and small connecting file. Since step 6
   these are concrete: run PeerSyncKit's `Scripts/bootstrap-syncthing.sh` into Faxx's own ignored
   `Vendor/Syncthing`; build the iOS framework with PeerSyncKit's
   `EmbeddedSyncthingHarness/scripts/build-xcframework.sh` and copy it into Faxx's build folder;
   connect it with `extension IosbridgeEngine: @retroactive SyncthingBridgeEngine {}` and a
   `SyncthingBridgeEngineDriver` with Faxx's own queue label; give `EmbeddedSyncthingRuntimeManager`
   Faxx's `PeerSyncNames`, API Keychain service, Keychain group and shutdown task name.
5. **N6 and N8:** the app and helper share files through an app group, because of App Sandbox.
   Synced folders must be inside it. The engine is signed with `app-sandbox` and `inherit` only,
   and macOS starts the helper, not the app
   (step 0).
6. **Delivery answers** cover connected devices only. Faxx saves the positive ones.
7. **Receipts** are signed only while the Faxx app runs, unless Faxx adds its own helper pass.
8. **iPhone and iPad** do not listen for connections and never use port 22000.
9. **CURRENT_STATE #43** (deletions and replaced files) was measured in step 10
   (evidence) and decided on 2026-12-09
   (DEC-0041, "Decided by the owner, 2026-12-09"). **N6's "versioning off" changes:** the hub
   uses `PeerFolder.familyHub` (the last 5 old copies of each file, outside the folder, inside
   Faxx's container or app group), phones use `PeerFolder.familySpoke`, and both keep every
   conflict copy. Faxx must clean up old copies itself, or accept that the hub's disk use grows.
10. **Names** (done in Faxx's N8, `apple/Shared/FaxxSyncNames.swift` and `FaxxSyncNamesTests`): Faxx's `PeerSyncNames` must share nothing with Mississipeer's. Faxx adds a test
    that copies Mississipeer's names as literals (from `Shared/MississipeerNames.swift`) and
    expects `collisions(with:)` to be empty. Its hub and phones share one set of names.
11. **Start from the sample:** `swift run PeerSyncSample /path/to/syncthing` in PeerSyncKit
    shows the whole flow (helper, `EngineHost` on `SyncthingServiceManager`, admission, keeping
    the device, a family folder, delivery answers, old copies). The revision for Faxx is the one
    Mississipeer pins after step 11 (`PeerSyncKit.revision`).
