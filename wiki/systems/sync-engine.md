# System: Sync Engine

> Last reviewed: 2026-12-05 (iOS runtime moved to PeerSyncKit; earlier: project folders and agent holds; earlier: USB cable transport label; earlier: join-order race, whole-second share dates, recipient labels)

The app-side control plane for the bundled Syncthing daemon. It turns persisted
app intent plus live daemon state into one immutable `SyncSnapshot` that every
screen observes.

## Key files

| File | Role |
| --- | --- |
| `Mississipeer/Sync/Syncthing/SyncthingCoordinator.swift` | Actor implementing `SyncEngineProtocol`, `SyncthingControlling`, `DeviceManaging`: state, start-up, scene changes, event handling, snapshot publication |
| `SyncthingCoordinator+Refresh.swift` | `refresh`, folder health, download rate, scan progress, cached conflict count, per-file `downloadProgress()` |
| `Sync/Syncthing/DownloadProgressEvents.swift`, `Shared/SyncFolderConflictCounts.swift` | `DownloadProgress` event parsing and `FileTransferProgress`; background conflict counts shared with the helper ([DEC-0044](../decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)) |
| `SyncthingCoordinator+Activity.swift`, `EngineOldVersions.swift`, `Core/Models/SyncChange.swift` | Recent changes, old versions, drives that come and go (DEC-0054, DEC-0056, DEC-0057) |
| `SyncthingCoordinator+Reconcile.swift` | Devices, folders and folder records against the engine; library bindings; control folder |
| `SyncthingCoordinator+Folders.swift` | Add, remove, accept, share, mode, pause, rescan, project settings |
| `SyncthingCoordinator+Sharing.swift` | Share keys, joining, pending operations, iOS enrollment loop |
| `SyncthingCoordinator+Devices.swift` | Pairing, accepting, forgetting and pausing devices |
| `SyncthingCoordinator+Selective.swift` | Browsing, downloads, Remove Download |
| `SyncthingCoordinator+FolderCopies.swift` | Turning selective sync on, full-copy announcements ([DEC-0060](../decisions/DEC-0060-selective-sync-for-any-folder.md)) |
| `SyncthingCoordinator+Privacy.swift` | Private folder moves and recovery |
| `SyncthingCoordinator+Traffic.swift` | `transferTotals()`: bytes per connected device, read without a refresh, for the Dock icon (DEC-0052) |
| `Mississipeer/Shared/FinderTagSync.swift`, `Sync/Syncthing/FinderTagMirror.swift` | Finder tag folder options; iPhone/iPad tag copy from the engine's record ([DEC-0045](../decisions/DEC-0045-finder-tags-between-devices.md)) |
| PeerSyncKit `SyncthingRESTClient.swift` | Typed Syncthing REST client and DTOs ([DEC-0041](../decisions/DEC-0041-peersynckit-shared-sync-package.md)) |
| PeerSyncKit `EngineEventSource.swift` | Event loop: cursor, engine-restart detection, retry delay, start and stop |
| `Mississipeer/Core/Services/SyncProtocols.swift` | Protocol surface |
| `Mississipeer/Core/Models/SyncDomain.swift` | `SyncSnapshot`, folders, devices, manifests, pairing envelope |
| `Mississipeer/Core/Models/SyncStatus.swift` | Overall status enum |
| `Mississipeer/Sync/Syncthing/MockSyncthingServices.swift` | Preview/test mocks (not shipping) |

## Authority split

The daemon is authoritative only for **observed runtime state** (folder health,
completion, connections, pending offers). Persisted `configuration.json` is
authoritative for **app intent** (which folders exist, their mode, pause state,
sharing). The coordinator reconciles intent onto the daemon and never treats a
daemon response as a new intention.

## Refresh pipeline

1. `ensureStarted()` creates the control folder when an app-session runtime
   exists, runs one `refresh()`, and then starts the
   `EngineEventSource`, a single long-poll task that calls the coordinator's `handle`. The loop also starts while the app-session helper is
   still `.starting`; its failure backoff refreshes until the daemon answers.
2. `refresh()` loads `SyncConfiguration`; on failure it publishes an error
   snapshot and stops.
3. `ensureLibraryBindings` starts the media indexer and repairs each non-control
   folder's `libraryID` by canonical root URL. While the media index is still loading it
   does neither, so the snapshot is not held up; one more refresh follows the load
   ([DEC-0053](../decisions/DEC-0053-media-index-read-once.md)).
4. On macOS, `ensureAppSessionRuntime()` relaunches the app-session helper if
   it exited ([DEC-0023](../decisions/DEC-0023-mac-sync-runs-while-app-is-open.md)).
   If no daemon is running yet, an offline snapshot is built from config alone
   (`unavailable` health, zero progress). Login-item approval is reported
   separately as `backgroundApprovalRequired`.
5. Otherwise seven REST reads run concurrently: system status, version, devices,
   folders, connections, pending devices, pending folders.
6. `noteDaemonInstance` resets the event cursor if the daemon device ID changed
   or uptime went backwards.
7. A non-home-hub may adopt a paired peer's newer control-folder invitation,
   deleting the superseded control folder.
8. Paired devices and drifted folders are pushed to the daemon (`PUT`).
9. Connections overlay device state (paused / online / offline, transport, local
   vs relay, last seen). A connection whose remote address is loopback shows
   **USB cable**, and one on `169.254` shows **Thunderbolt Bridge**
   (`cableTransport`, [DEC-0037](../decisions/DEC-0037-usb-cable-sync.md)). Each
   connected peer is also classified as `PeerTransport` (cable, local network,
   internet; relays count as internet). Each folder's `peerCounts.transports` holds
   the kinds used by its online peers. The connection icon reads
   `SyncSnapshot.connectionTransports`, the union over the snapshot's folders, so a
   private folder hidden by `PrivacyFilteredSyncEngine` contributes nothing.
   The folder **peer list** is not part of the snapshot: `folderPeers(folderID:)` on
   `SyncthingControlling` reads it when the list is open, once per published snapshot.
   It reads `/rest/system/connections` and, for each connected, unpaused peer,
   `/rest/db/completion` for that folder and device; `FolderPeerStatus.list` turns that
   into sending (`needItems`/`needBytes` the peer still lacks), synced, not sharing
   (`remoteState == "notSharing"`), paused or offline. Names come from paired devices,
   then key-joined devices, then the engine's device name; device IDs are never shown.
   The list opens only for folders the view already shows, so private mode still applies.
10. Per folder: status, errors, progress, item counts (`needFiles` and `needBytes` too), the
    last conflict count (counted in the background, never on this path, DEC-0044), sharing, and
    `activity` from `SyncFolderActivityTracker`: `indexing(fraction:)`,
    `receivingFileList(items:)` (no percentage; the engine knows no total),
    `downloading(fraction:)` measured from the start of the current run, or `idle`
    ([DEC-0038](../decisions/DEC-0038-folder-row-progress-and-browser-coalescing.md)).
    The event loop also subscribes to `FolderScanProgress` and `RemoteIndexUpdated`.
    A batch with only those events skips this refresh: scan progress is written into
    the published snapshot in place.
    For a selective folder one more `/rest/db/status` read gives `localBytes`, the size on this
    device: `inSyncBytes` also counts online-only files.
11. Signed manifests are read from disk; a manifest under 180 s old may fill an
    **empty** device key, and remote-only folders appear as rows.
12. Pending offers whose label decodes as a share-join proof are routed to the
    share bootstrap instead of the generic pending list.
13. `SyncStatusReducer` computes the overall status; disabled discovery forces
    `.failed`.
14. The new snapshot is assigned and published to all `AsyncStream` subscribers.

## Public surface

- Read: `status()`, `snapshot()`, `updates()`, `synchronize()`.
- Folders: `addFolder`, `stopSyncing`, `setFolderMode`, `setFolderPaused`,
  `rescanFolder`, `acceptFolder`, `rejectPendingFolder`.
- Devices: `pair`, `acceptPendingDevice`, `rejectPendingDevice`, `forgetDevice`,
  `setDevicePaused`, `devices`, `device(id:)`, `update`.
- Shares: `shareFolder`, `listShares`, `createOrReuseShare`,
  `validateShareInvite` (nonisolated), `joinShare`, `activateReadWriteShare`,
  `setShareAcceptingNewRecipients`, `stopAcceptingShareRecipients`,
  `revokeShareRecipient`, `rotateShareKeys`.
- Selective: `makeOnlineOnly` keeps any file that is open, unsynced or not on a
  device with the whole folder, chooses it again with a deeper rule, and removes the rest; it throws
  `keptSome` afterwards, or the first reason when nothing could go
  ([DEC-0034](../decisions/DEC-0034-remove-all-downloads.md)). Remove All Downloads
  passes every chosen path (`SyncViewModel.downloadedPaths`).
- Privacy: `setFolderPrivate` ([DEC-0033](../decisions/DEC-0033-private-mode.md)).
  Device-local; never sent to peers or into the engine's sharing or ignore
  patterns. On iPhone/iPad it moves the folder by rename between
  `Documents/Mississipeer` and `Library/Mississipeer Private`: pending URL saved,
  engine folder paused, rename, new path and flag saved, engine re-pointed with the
  folder's own pause state, media library relocated. Bootstrap finishes or abandons
  an interrupted move before anything else. `stopSyncing` moves a private folder
  back into the visible root.
- Color groups: `setFolderGroup`, `setFolderGroups`
  ([DEC-0042](../decisions/DEC-0042-folder-color-groups.md)). They write only
  `configuration.json`, patch and publish the snapshot at once, then refresh. The refresh
  first saves newer colors from peers (`adoptAnnouncedColors`), then keeps one paused,
  empty announcement folder per colored, shared folder (`announceColors`,
  `FolderColorAnnouncement`,
  [DEC-0043](../decisions/DEC-0043-folder-colors-between-devices.md)). Only one call at a
  time changes announcements, and they are left out of `pendingFolders`. Removing a group clears it from its folders in the same save.
  `SyncSnapshot.folderGroups` and `SyncFolder.groupID` carry them to the UI, also while
  the engine is stopped. `SyncFolderSection` builds the headings.
- Queue: `resumePendingShareOperations`, `pendingShareOperationSummaries`,
  `cancelPendingShareOperation`, `retryPendingShareOperation`.
  `resumePendingShareOperations` runs whenever the service becomes running.
  It refreshes the snapshot only after it has processed a queued operation.
  With an empty queue it returns at once, so each foreground activation
  costs one REST refresh, not two.

The protocol extension supplies defaults for the optional queue APIs so older
mocks and previews stay source-compatible; the coordinator is the only
production implementation.

On macOS, several folders, a folder of projects, or a drop on a group heading open
`FolderImportView`; `FolderImportScan` prepares its rows and only reads. `addFolders` and
`acceptFolders` register each folder on its own and return the ones that failed. `acceptFolders`
uses or creates the directory `FolderAcceptPlan` chose, and removes one it created only if it is
empty. `joinShare(_:at:usingExistingFiles:)` joins a directory with files as a whole folder
([DEC-0048](../decisions/DEC-0048-several-folders-at-once.md)).

`exportFolders` writes one signed key per folder into a `FolderExportFile` and `importFolders`
joins from one ([DEC-0051](../decisions/DEC-0051-export-a-group-to-a-file.md)). Export creates or
opens the shares in one configuration save, then lets the refresh repair the engine. Import calls
the same `join` as `joinShare`, with the color in the same save, never queues, and refreshes once
at the end. A file's contents are input from another device.

The Folders screen routes Add a Folder (from the sidebar + panel or
Command-O), share-key destination, and pending folder
destination requests through one folder importer. **Pause All** in its status
bar calls `setFolderPaused` once per local synced folder whose state differs.
There is no global pause flag, so per-folder resume afterwards works as usual
([DEC-0022](../decisions/DEC-0022-resilio-style-app-shell.md)). Add a Folder persists a
managed Send Only folder before indexing; it can register while the daemon is
off, and refresh reconciles it when the daemon runs. Share keys are created
separately. Accept also commits registration before ingestion. Library and Player
show only registered roots; disconnect retains historical index/resume data. A request tag selects
the operation after the user chooses a folder.

## Project folders and holds (DEC-0040)

`ProjectFolderRules` builds the skip rules of a folder whose record has `project` set.
`addFolder` detects a project and writes the block to `.stignore` before the record is
saved, so the first scan already skips Git data. `reconcileProjectIgnores` restores the
block on every refresh and keeps the owner's other lines. `setProjectSettings` changes or
removes it, and refuses a selective folder. `folderDTO` sends the longer watcher delay.
Accepted folders and joins into existing files get the same block first (DEC-0048).

`GitHistoryStore` saves each repository as Git bundles below `.mississipeer-git/<short device
ID>/` and restores them; `GitHistoryQueue` runs one job at a time. The coordinator's
`gitHistoryTask` saves for records whose `project.savesGitHistory` is true, unless Git data
syncs or the folder is Receive Only. A hold does not stop it
([DEC-0049](../decisions/DEC-0049-git-history-copies.md)).

`folderDTO` and `setFolderPaused` treat a folder as paused when `isPaused` **or**
`SyncConfigurationStore.holds` says an agent holds it. Resuming from the app ends the
holds. `SyncFolder.agentHold` carries the agents' names and whether the owner also paused
the folder. See [agent-sync.md](agent-sync.md) and
[DEC-0040](../decisions/DEC-0040-project-folders-and-agent-holds.md).

## Finder tags (DEC-0045)

`applyFinderTagSync` gives every managed folder record except the control folder one
attribute filter (permit `com.apple.metadata:_kMDItemUserTags`, deny `*`, 4,096 bytes). On
macOS a Send & Receive or Send Only folder also gets `sendXattrs` and `syncXattrs`; Receive
Only folders, and every folder on iOS, get neither. `folderConfigurationNeedsUpdate`
compares the three fields. The helper's share enrollment writes the same values from
`FinderTagSync.engineFields`.

The iOS engine cannot carry attributes (`GOOS=ios`: it keeps none from a scan, applies none,
and with `syncXattrs` would remove the local tag list). On iOS `handle` therefore calls
`mirrorFinderTags`: `FinderTagMirrorQueue` reads `ItemFinished` on its own subscription
(`timeout=0`, so the main subscription still leaves those events out), and for each finished
file or folder looks up `/rest/db/file` on its own queue. A newest version with `Darwin`
attributes sets or removes the copy's tag list; one without leaves it alone. Only the tag
attribute is written, validated, without following links, inside the folder.

## Concurrency model

- The coordinator, REST client, service manager, and manifest repository are
  actors. Coordinator state is actor-isolated.
- `updates()` yields the current snapshot immediately, then every change;
  continuations are removed on stream termination.
- Exactly one long-poll task exists (`eventTask == nil` guard).
- Cross-process config access is serialized by the file lock in
  `SyncConfigurationStore` (see [persistence.md](persistence.md)); each
  read-modify-write runs validation inside the locked update closure.
- REST calls suspend on `URLSession` and permit actor reentrancy; no in-process
  mutex is used.
- Publication is not de-duplicated: a refresh that changed nothing still yields.
  View models drop equal snapshots (`SyncViewModel`) or snapshots that do not change
  library registration (`LibraryViewModel`), so a sync does not redraw the app
  several times a second
  ([DEC-0039](../decisions/DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md)).
  The iPhone/iPad folder browser merges, filters and sorts off the main thread
  (`FolderBrowserListing.arrangement`), and builds item paths from names instead of
  resolving them on disk while drawing ([DEC-0044](../decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)).
- Per-file progress is not in the snapshot. `downloadProgress()` reads the engine's
  `DownloadProgress` events on their own subscription without waiting; the UI's
  `TransferProgressModel` polls it only while a folder still needs bytes and keeps only
  folders in the privacy-filtered snapshot (DEC-0044).

## Timing constants

| Constant | Value | Source |
| --- | --- | --- |
| Event backoff | `min(30, 2^min(failure,5) + jitter)`, jitter ≤ 0.5 s → 1+j, 2+j, 4+j, 8+j, 16+j, then 30 s | PeerSyncKit `SyncthingRetryPolicy.delay` |
| Long-poll timeout | 60 s default; HTTP timeout 75 s | PeerSyncKit `SyncthingRESTClient.events` |
| Default REST timeout | 30 s | PeerSyncKit `SyncthingRESTClient.request` |
| Manifest freshness | 180 s | `SyncthingCoordinator.refresh` |
| Folder rescan interval / watcher | 3600 s, `fsWatcherEnabled = true` | PeerSyncKit `SyncthingFolderConfigurationDTO` |
| Project folder watcher | 120 s quiet, 1,800 s limit (engine default 10 s) | `ProjectFolderRules.watcherDelay`, `.watcherTimeout` ([DEC-0040](../decisions/DEC-0040-project-folders-and-agent-holds.md)) |
| Git history copy | first look 60 s after start, then every 900 s; new first bundle after 100 bundles or when additions pass 50 MB and the first bundle; 2 GB kept free | `GitHistoryStore` ([DEC-0049](../decisions/DEC-0049-git-history-copies.md)) |
| Group export | waits ≤ 30 s for the engine, every 0.5 s; keys with < 7 days left are replaced | `SyncthingCoordinator.waitUntilRunning`, `FolderExportFile.minimumKeyLifetime` ([DEC-0051](../decisions/DEC-0051-export-a-group-to-a-file.md)) |
| Conflict count | background walk at most every 600 s per folder, ≤ 50,000 items, stops at 100 conflicts; Check for Changes recounts | `SyncFolderConflictCounts` ([DEC-0044](../decisions/DEC-0044-download-progress-and-off-path-folder-walks.md)) |
| Per-file download progress | engine `DownloadProgress` every 5 s (`progressUpdateIntervalS` left at its default); UI reads it every 2 s while a folder needs bytes; cursor restarts after 20 s with no event | `SyncthingCoordinator.downloadProgress`, `TransferProgressModel.pollInterval` (DEC-0044) |
| User-facing sync errors | fixed messages; raw error text is never shown | `SyncDiagnosticRedactor` |
| Download-rate sample | ≥ 0.5 s apart, smoothed `0.5 × old + 0.5 × new`; no estimate below 1 KiB/s | `SyncthingCoordinator.noteInboundBytes`, `TransferEstimate.minimumRate` ([DEC-0031](../decisions/DEC-0031-add-only-selective-sync-and-priority.md)) |
| Dock icon | speeds every 2 s while the option is on, 30 samples; sending from 100 KiB/s over 3 samples; engine down > 60 s is a problem | `DockIconController`, `TransferRateHistory`, `DockIconStatus` ([DEC-0052](../decisions/DEC-0052-dock-icon-status.md)) |
| Recent changes | own 60 s long poll; newest 500, saved ≤ every 10 s; open lists read every 2 s | `SyncChangeLog`, `RecentChangesView` ([DEC-0057](../decisions/DEC-0057-recent-changes.md)) |
| Old versions | 30 days by default (Mac), set once per engine start | `OldVersionsSetting`, `EngineOldVersions` ([DEC-0056](../decisions/DEC-0056-keep-old-versions.md)) |
| Notifications | problem lasts 60 s, checked every 30 s; download ≥ 500 MB | `SyncNotificationRules`, `SyncNotifier` ([DEC-0058](../decisions/DEC-0058-notifications.md)) |
| Prioritise expansion | ≤ 10 need pages of 200, ≤ 500 files; one retry after a scan and 1 s | `SyncthingCoordinator.downloadItems` / `prioritizeQueued` (DEC-0031) |
| Wait after turning selective sync on | 30 s after the full-copy promise is withdrawn | `SyncthingCoordinator.selectiveSettlingMilliseconds` ([DEC-0060](../decisions/DEC-0060-selective-sync-for-any-folder.md)) |
| Remove Download | ≤ 10,000 local files per request; ignore confirmed by polling every 0.5 s for ≤ 30 s; modification time match within 1 s | `SelectiveEviction` ([DEC-0032](../decisions/DEC-0032-online-only-again-and-item-states.md)) |
| Item download states | ≤ 5 need pages of 200; holder lookups for ≤ 40 queued files per listing | `SyncthingCoordinator.addTransferStates` (DEC-0032) |
| Scan progress events | Syncthing default, every 2 s (`scanProgressIntervalS` left unset) | engine default (DEC-0038) |
| Browser reload coalescing | 1 s after the last change while the same folder syncs; the first listing is immediate | `FolderBrowserListing.refreshCoalescing` (DEC-0038) |
| Browser refresh key (iPhone/iPad) | tenths of progress, activity phase, needs-anything, chosen/online-only counts | `IOSFolderBrowserView.refreshKey` ([DEC-0039](../decisions/DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md)) |

## Invariants and rejection rules

- A project's skip rules never use `(?d)`, so a peer's deletion never removes a skipped
  file, and they are on disk before the engine first scans a new folder (DEC-0040).
- Restoring Git history never replaces existing Git data or changes a working file, and
  nothing in another device's `index.json` is used before `Index.isValid` (DEC-0049).
- Folder URLs are compared through `SyncPathValidator.canonical`, which gives one folder one
  form (DEC-0048).
- Ending an agent's hold never resumes a folder the owner paused (DEC-0040).
- Pairing rejects a bad version, a non-32-byte key, an invalid Syncthing ID,
  self-pairing, and a different key for an already-trusted identity
  (`identityConflict`) — a code cannot silently evict a trusted Mac.
- Manifest trust matches only the daemon-enforced Syncthing device ID, fills a
  key only when empty, refuses an installation ID already represented by another
  record, and ignores manifests ≥180 s old.
- The event cursor is discarded when the daemon process changes, so a restart
  cannot freeze the UI on a stale event ID.
- Duplicate and nested/overlapping folder roots are rejected; share destinations
  must be existing, dedicated, and effectively empty; a Syncthing folder ID that
  is already managed cannot be claimed.
- A read-only share cannot become read-write without explicit confirmation;
  recipient-side shares refuse `activateReadWriteShare` and `rotateShareKeys`.
- `setFolderPaused` persists the record **before** pushing to the daemon because
  the reconciler treats stored config as authoritative and would otherwise resume
  the folder.
- A device is deleted from the daemon only when no paired record or other share
  still uses it.
- Create/join share operations require a running service; otherwise they are
  queued and reported as not running.
- Folder-management operations exclude the hidden control folder.
- The UI never reads the coordinator directly for folders: every view model gets
  `PrivacyFilteredSyncEngine`, which drops private folders from each snapshot while
  private mode is locked and starts locked (DEC-0033). The coordinator's own
  snapshot still contains them. Every `SyncFolder` built from a local record must carry
  `isPrivate`, including the ones published while the engine is stopped, which happens
  each time an iPhone or iPad leaves the app. The filter's actor sends its own results,
  so a snapshot filtered before a lock cannot arrive after it.

## iOS foreground runtime

On iPhone and iPad, `SyncServiceManagerFactory` injects
`EmbeddedSyncthingRuntimeManager` (DEC-0020). The manager, its storage, its Keychain API key
and the bridge driver are PeerSyncKit's since DEC-0041 step 6;
`Sync/Syncthing/EmbeddedSyncthingRuntime.swift` gives them Mississipeer's names, the error text
and the gomobile framework, and keeps `SyncDiagnosticRedactor`. It runs only while sync is enabled
and the app is in the foreground. The iOS Folders screen enables it with
**Turn On Sync** or when a key is joined. The aggregated scene phase maps to the foreground intent
through `ApplicationScenePolicy`
([DEC-0021](../decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md)):
`.active` starts or resumes, `.background` drains the event source and stops
the engine, and `.inactive` keeps the current intent. Control Center, the app
switcher, call banners, and system prompts such as the Local Network alert
therefore no longer tear the engine down. The UIKit shutdown lease's expiration
handler ends its background task synchronously on the main thread.

The iOS coordinator rescans a managed folder's library when an event reports
that folder's `StateChanged` from `syncing` to `idle`
(`SyncthingLibraryRescanTrigger`), because iOS has no FSEvents. On iOS,
`ManagedSyncFolderRecord.localURL` values saved inside an earlier app container
are rebased onto the current one when `SyncConfigurationStore` reads the file.
Reconciliation then pushes the corrected path to the engine.

`joinShare` runs on iOS only into a directory strictly inside
`ManagedFolderRoot` (`Documents/Mississipeer/`); anything else throws
`unmanagedDestination`. `ManagedFolderRoot.makeDestination` always creates a
new, empty, sanitized directory. Joined folders are excluded from backup
([DEC-0025](../decisions/DEC-0025-ios-join-by-key-managed-storage.md)); folders shared
from the device are backed up (DEC-0029).
`createOrReuseShare` runs on iOS only inside the same root, and the coordinator runs
`ShareEnrollmentEngine` every 5 s while its event source runs (DEC-0029). `acceptFolder`
still throws `macOnly` on iOS.

Folder reconciliation ignores the local device ID when comparing device sets
(Syncthing always lists it), and keeps an existing pending join-proof label
instead of replacing it with the folder name, so the source helper can admit
the joiner. `joinShare` PUTs the source device and the proof-labelled folder to
the daemon **before** it saves the folder and share records, and deletes that
daemon folder if the save fails. `refresh` loads the configuration before it
lists the daemon's folders, so a refresh that sees the new record always sees
the proof label too. Saving first let an interleaved refresh re-PUT the folder
with its plain name (observed on the iOS Simulator, 2026-10-15).

Share keys and join proofs are signed with `issuedAt`/`expiresAt` rounded down
to whole seconds, because `configuration.json` stores dates as ISO-8601 whole
seconds and a reloaded key must still match its signature
([DEC-0026](../decisions/DEC-0026-whole-second-share-timestamps.md)).
Verification checks the payload's dates exactly, so older millisecond keys
still verify when delivered intact.

The source helper labels a share recipient from its Syncthing hello name
(pending entry, then configured device name, then provisional record) through
`ShareRecipientName.displayName`, which strips hostname domains and rejects
`localhost`, addresses and the source's own name as **Unnamed device**.
`DeviceConnected` hello names refresh labels; legacy "Shared Mac" rows are
repaired from Syncthing's configured name. The sheet adds
`ShareEnrollment.recipientShortDeviceID` (seven characters). On iOS, `refresh`
renames the local Syncthing device from `localhost` to "iPhone"/"iPad" with a
name-only `PATCH /rest/config/devices/{id}`
([DEC-0027](../decisions/DEC-0027-share-recipient-labels.md)). Pairing envelopes
report `iPadOS` with "My iPad" on iPad and `iOS` with "My iPhone" on iPhone.

A joined folder's `sharedWithSyncthingDeviceIDs` holds the source and, from its signed member
list, the other members (DEC-0047). Member lists share the color announcements' ID prefix;
the color pass leaves them alone. On iOS, **Waiting for** the source shows only while no other
member is connected either.

## Health and status reduction

`folderHealth` precedence: unmounted → paused → daemon error (low storage, else
generic) → daemon state in {error, unknown, stopped} → paused sharing peer →
offline sharing peer → pending bytes/files → healthy.

Daemon error text only selects a fixed message in
`SyncDiagnosticRedactor.folderIssueMessage`; it never reaches the UI, because it
contains paths and folder IDs. Syncthing v2.1.2 has no error code for low storage,
so two exact wordings are matched at the start of the text:

| Source | Wording | Syncthing behaviour |
| --- | --- | --- |
| `rest/db/status` `error` | `insufficient space on disk for database (…)` | Folder stopped, state `error` |
| `rest/folder/errors` entry | `syncing: insufficient space in folder …` | That file's download blocked |

Matching the start keeps a path or label containing those words from triggering
it. A different folder-level error outranks the per-file list, which can hold stale
entries. Check these wordings when upgrading the engine: a changed wording falls
back to the generic message. Mississipeer does not change Syncthing's disk limits
(1% free by default for `minHomeDiskFree` and `minDiskFree`). An operating-system
"no space left" error during a write is not matched and shows the generic message.

`SyncStatusReducer` skips folders on a drive that is not connected (`DriveConnection`, DEC-0054):
needs-attention, unavailable, stale, or any conflict →
`.failed`; unfinished progress while unpaused → `.syncing`; any offline device →
`.waitingForDevice`; else `.ready`.

## Known limits

The macOS [agent CLI](agent-sync.md) observes this same managed engine with
version-specific peer receipt checks and explicit pause/resume intent. It
shares the locked configuration and typed REST actors, while UI continues to
observe only coordinator snapshots.

- Selective sync ([DEC-0031](../decisions/DEC-0031-add-only-selective-sync-and-priority.md),
  [DEC-0032](../decisions/DEC-0032-online-only-again-and-item-states.md)).
  Joins write an ignore-all `.stignore` before the first folder PUT and set the
  same patterns over REST. A selective folder has `selectedPaths` and
  `onlineOnlyPaths`; the deepest rule wins and `SelectiveIgnorePatterns.patterns`
  writes them deepest first, then `*`. `downloadItems` chooses paths;
  `turnOnSelectiveSync` starts from the rule `/`, everything, which drops the final `*`
  ([DEC-0060](../decisions/DEC-0060-selective-sync-for-any-folder.md));
  `downloadEverything` clears the patterns and turns the folder non-selective;
  `refresh()` first re-chooses any `pendingOnlineOnlyPaths` left by an interrupted
  removal, then re-applies each selective folder's patterns when the daemon's
  differ. Folders with a removal in flight are skipped.
- `makeOnlineOnly` removes local copies in this order: check each file
  (`SelectiveEviction.verify`: live, scanned record equal to the global version,
  size and time matching disk, and a trusted holder connected and holding that
  version), save the rules and pending paths, set patterns, wait until each file
  is recorded ignored and not deleted, mark the rows online only in Media, remove
  files whose fingerprint is unchanged, remove emptied directories, clear pending.
  Any check failure refuses with nothing changed; a confirmation timeout chooses
  the paths again. Trusted are the share source, unless it announces a partial copy, and devices
  that announce a full one (`FolderCopyAnnouncement`), because the engine's
  `availability` also lists devices that keep the file online only (measured
  against the pinned daemon). Removal leases block a file open in the player.
- `remoteEntries` lists one level of the global tree for the browsers and fills
  each wanted, not-yet-local item's `transfer`: downloading (in the need list's
  progress section), queued (a connected holder), or waiting for a device. The
  snapshot carries each folder's `needBytes` and the smoothed download rate for
  time estimates.
- The catalogue, ignore, file-state, need, and file-priority REST surfaces were
  first exercised by selective-sync feasibility tests. The pinned browse endpoint limits recursion depth but walks
  the global set without breadth pagination. Directory priority returned success
  without reordering queued descendants in the private probe. Public raw unignore
  and whole-folder reset failed the eviction safety gate; see
  the measured evidence.
  A private stopped-engine per-file metadata prototype passed across all three
  modes, preserving retained local/peer history and remote source data. Its
  synthetic journal/restart probes do not provide production recovery or file
  safety; those remain to be implemented. Test acquisition readiness checks
  matching bytes and the exact completed local index row, and bounded async
  cleanup confirms owned-process termination before deleting scratch homes.
- `SyncthingRESTClient.completion(folderID:deviceID:)` supplies the local agent
  CLI's informational peer progress and active-sharing gate; completion
  percentage alone is never an exact-revision acknowledgement. `health()`,
  `options()`, and `patchOptions()` are used only by tests.
- `SyncthingRuntimeInfo.processIdentifier`/`syncPort` and
  `SyncthingVersionDTO.arch`/`os` are decoded but unread app-side.
- `SignedManifestRepository.write` is test-only; production manifests come from
  the helper. `readValidManifests(now:)` accepts `now` but never uses it.
- `BackgroundServiceState.stopping`, `SyncFolder.isLocalOnly`, and
  `HostingStatus` are not produced or consumed here.
- A REST failure inside `refresh()` downgrades the published service state to
  `.starting` even when the service is running.

## Tests

- `Mississipeer/Tests/MediaExperienceTests.swift` — registration before indexing
  with a disabled daemon, registered-only visibility, retained history on
  disconnect/re-add, and playback position preservation.

- `Mississipeer/Tests/Phase2SyncTests.swift` — envelope version, manifest
  tamper/replay/staleness, cursor gap/reset, REST auth, reconciliation drift,
  pause persistence, folder-ID validation, status reduction.
- `Mississipeer/Tests/FolderGroupTests.swift` — color-group storage, removal, headings
  and filters.
- `Mississipeer/Tests/FolderExportTests.swift` — export file, passwords, export and import.
- `Mississipeer/Tests/MississipeerTests.swift` — pairing refusal, queued share
  summaries, navigation.
- `Mississipeer/Tests/SelectiveSyncthingIntegrationTests.swift` — private
  catalogue/priority/pause probes, public-policy negative witnesses, and the
  three-mode per-file metadata feasibility gate, and Finder tags between a Mac
  and a phone-configured peer and between two Macs (DEC-0045).
- `Mississipeer/Tests/FinderTagSyncTests.swift` — tag folder options, reconcile
  comparison, event parsing, record decisions, attribute writes and path safety.
- `Mississipeer/Tests/FinderTagSimulatorLoopbackTests.swift` — the iOS engine in the
  Simulator with a private Mac engine (`Scripts/test-finder-tags-simulator.sh`).

## Related

- [`../decisions/DEC-0005-shared-identity-signed-manifests.md`](../decisions/DEC-0005-shared-identity-signed-manifests.md)
- [`../decisions/DEC-0010-pairing-eviction-and-first-claim.md`](../decisions/DEC-0010-pairing-eviction-and-first-claim.md)
- [`../decisions/DEC-0011-non-destructive-sync.md`](../decisions/DEC-0011-non-destructive-sync.md)
- [`../decisions/DEC-0012-conservative-mode-defaults.md`](../decisions/DEC-0012-conservative-mode-defaults.md)
