# Project Map

> Last reviewed: 2026-12-26

The source map (where code lives) and the **source-to-docs ownership map** (what
a change obliges you to update and re-test). Use the ownership map as the
change-review checklist before opening a pull request or committing.

## Repository layout

```text
AGENTS.md                     Engineering constraints and the handoff loop
README.md                     Project entry point
RELEASE-RUNBOOK.md            Source-to-distributed-build procedure
resilio_sync_ui_reference_for_the_sync_nile.md
                              Resilio Sync UX research (2026-09-08) behind V1
PeerSyncKit.revision          The PeerSyncKit Git revision this app builds with (DEC-0041)
PROJECT_STATUS.md             Deprecated pointer to wiki/CURRENT_STATE.md
local-test-installation.md    Deprecated pointer to the manual page
scripts/verify-docs           Repository-level documentation check
scripts/export-public         Public beta copy without personal data (DEC-0046)
docs/verification/            Verification workflow and fixture-hash registry
docs/release-notes/           Public beta notes: GitHub text and update-window text
docs/Icon logo/               App icon source artwork (PNG + editable .pxd)
.github/workflows/            CI: runs scripts/verify-docs
wiki/                         Durable project memory (this tree)

Mississipeer/                 Xcode project and product source
  App/                        Entry point, composition root, navigation shell
  AgentCLI/                   macOS mississipeerctl entry point (its own Xcode target)
  Core/Models/                Media, sync, device, pairing, manifest models
  Core/Persistence/           SQLite, sync configuration, playback store
  Core/Services/              Protocols, Ed25519 identity, mocks
  Core/Utilities/             Theme, formatters, sample data
  Features/                   SwiftUI screens by area (Privacy/ holds private-mode views)
  Media/                      Indexing, monitoring, playback, playlists, previews
  Shared/                     Code compiled into app and helper
  Shared/USBCable/            usbmuxd codec, cable bridge, TLS 1.3 identity probe, cable-priority planner
  Sync/Syncthing/             REST client, coordinator, manifests, service manager
  Sync/Agents/                Local agent JSON status, checkpoints, revision waits, pause/resume
  Sync/SelectiveSync/         Selection patterns, Remove Download safety, journal/fence foundation
  Sync/Transfers/             Background-download engine (unwired)
  Sync/MediaGateway/          Media-gateway protocol and mock
  SyncAgent/                  macOS daemon supervisor (app session + login item)
  Resources/                  Assets, entitlements, third-party notices
  Scripts/                    Build, bootstrap, validation, packaging
  Tests/                      Unit tests, opt-in real-daemon tests, fixtures
  Vendor/Syncthing/           Pinned daemon version marker
  Vendor/FFmpeg/              Pinned FFmpeg version and the C shim (DEC-0036)
  Vendor/Sparkle/             Pinned Sparkle version (DEC-0050)
  BetaUpdates.plist           Update feed, public key and settings, merged only into the beta
```

`../PeerSyncKit/`, next to this repository, is the sync package shared with Faxx. It is a
separate Git repository ([DEC-0041](decisions/DEC-0041-peersynckit-shared-sync-package.md)).

`scripts/` (repository process tooling) and `Mississipeer/Scripts/` (product
build and release tooling) are deliberately separate. Keep it that way: CI and
documentation checks belong at the root, packaging belongs beside the project.

## Source map

| Area | Path | Responsibility | System page |
| --- | --- | --- | --- |
| App shell | `Mississipeer/App/` | Entry point, `AppContainer` composition, three-section navigation | [architecture/overview.md](architecture/overview.md) |
| Sync engine | `Mississipeer/Sync/Syncthing/SyncthingCoordinator.swift` and its `SyncthingCoordinator+*.swift` extensions; `SyncthingRESTClient` and `EngineEventSource` in `../PeerSyncKit/` | REST + event loop, reconciliation, `SyncSnapshot` | [systems/sync-engine.md](systems/sync-engine.md) |
| Agent CLI | `Mississipeer/AgentCLI/`, `Sync/Agents/`, `Shared/AgentSyncRevision.swift`, `Shared/AgentHold.swift` | Redacted local status, exact revision/byte/peer checks and explicit pause/resume, holds and the Claude Code hook (DEC-0040); private tokens | [systems/agent-sync.md](systems/agent-sync.md) |
| Project folders | `Mississipeer/Shared/ProjectFolderRules.swift`, `Features/Sync/ProjectFolderView.swift` | Skip rules, project detection and suggestions; Project Settings sheet | [systems/sync-engine.md](systems/sync-engine.md) |
| Git history copies | `Mississipeer/Sync/ProjectFolders/GitHistory.swift`, `Sync/Syncthing/SyncthingCoordinator+GitHistory.swift` | Saves and restores repositories as Git bundles, macOS only (DEC-0049) | [systems/sync-engine.md](systems/sync-engine.md) |
| Several folders | `Mississipeer/Core/Models/FolderBatch.swift`, `Features/Sync/FolderImport.swift`, `FolderImportView.swift` | Add Folders and Accept All sheets, drops, existing copies (DEC-0048) | [systems/sync-engine.md](systems/sync-engine.md) |
| Group export | `Mississipeer/Core/Models/FolderExportFile.swift`, `Features/Sync/FolderExportView.swift`, `Sync/Syncthing/SyncthingCoordinator+Export.swift` | `.mississipeer` files: several folders' keys, export and import (DEC-0051) | [systems/sync-engine.md](systems/sync-engine.md) |
| Dock icon | `Mississipeer/Features/Dock/`, `Core/Models/TransferActivity.swift`, `Sync/Syncthing/SyncthingCoordinator+Traffic.swift` | Mac only: status color, speed graph, setting and Dock menu (DEC-0052) | [systems/sync-engine.md](systems/sync-engine.md) |
| Finder tags | `Mississipeer/Shared/FinderTagSync.swift`, `Sync/Syncthing/FinderTagMirror.swift` | Tag folder options on Macs; iPhone/iPad copy tags from the engine's record (DEC-0045) | [systems/sync-engine.md](systems/sync-engine.md) |
| Folder list rules | `Mississipeer/Features/Sync/FolderListRules.swift`, `Sync/Syncthing/SyncthingCoordinator+LocalSize.swift` | Tabs and their numbers, sorting, size text; size of a selective folder on this device | [systems/sync-engine.md](systems/sync-engine.md) |
| Color groups | `Mississipeer/Features/Sync/FolderGroups.swift`, `Sync/Syncthing/SyncthingCoordinator+Groups.swift`, `FolderColorAnnouncement.swift` | Folder groups: headings, filter, menu, editor (DEC-0042); colors between devices (DEC-0043) | [systems/sync-engine.md](systems/sync-engine.md) |
| Sync service | `SyncthingServiceManager` in `../PeerSyncKit/`; `Mississipeer/Sync/Syncthing/SyncServiceManagerFactory.swift` | App-session helper launch, `SMAppService` login item, runtime/heartbeat validation | [systems/helper-daemon.md](systems/helper-daemon.md) |
| Mobile runtime | `EmbeddedEngineRuntime.swift` in `../PeerSyncKit/`; `Mississipeer/Sync/Syncthing/EmbeddedSyncthingRuntime.swift` (names, error text, gomobile connection, `SyncDiagnosticRedactor`) | Actor-owned embedded engine, protected private home, Keychain API credential and bounded shutdown allowance; production verification underway | [systems/sync-engine.md](systems/sync-engine.md) |
| Selective foundation | `Mississipeer/Sync/SelectiveSync/` | Separate selection/operation journal, compact fence policy, file-use leases and quarantine safety; `SelectiveIgnorePatterns` builds the selection patterns and `SelectiveEviction` checks and removes local copies in production (DEC-0031, DEC-0032) | [systems/sync-engine.md](systems/sync-engine.md) |
| Manifest store | `Mississipeer/Sync/Syncthing/SignedManifestRepository.swift` | Read/validate/sequence peer manifests | [systems/trust-and-manifests.md](systems/trust-and-manifests.md) |
| Helper | `Mississipeer/SyncAgent/`, `Shared/USBCable/`; `HelperSupervisor` in `../PeerSyncKit/Sources/PeerSyncHelper/` | The package owns the daemon lifecycle under the supervisor lock; Mississipeer's passes publish manifests, run enrollment and bridge cabled iPhones/iPads (DEC-0037) | [systems/helper-daemon.md](systems/helper-daemon.md) |
| Trust rules | `ShareFormats.swift` in `../PeerSyncKit/`; `Mississipeer/Shared/FolderSharing.swift`, `ShareBootstrapState.swift`, `ShareEnrollmentEngine.swift`, `ShareEnrollmentEngine+Members.swift`, `ShareMemberList.swift` | Invites, join proofs (package); names, error text, share records, enrollment policy (app) | [systems/trust-and-manifests.md](systems/trust-and-manifests.md) |
| Identity | `Mississipeer/Core/Services/DeviceIdentityStore.swift`, `Shared/KeychainAccessGroup.swift` (its checks are PeerSyncKit's) | Ed25519 installation identity in the Keychain; shared access-group resolution | [systems/trust-and-manifests.md](systems/trust-and-manifests.md) |
| iOS container paths | `Mississipeer/Core/Utilities/ApplicationContainerPath.swift` | Rebases stored URLs after an iOS container move; container-free path labels | [systems/persistence.md](systems/persistence.md), [DEC-0021](decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md) |
| Sync config | `Mississipeer/Core/Persistence/SyncConfigurationStore.swift`, `Shared/ConfigurationFileLock.swift`, `ConfigurationDocumentMerge.swift` | Versioned atomic config, cross-process lock, backup recovery | [systems/persistence.md](systems/persistence.md) |
| Media database | `Mississipeer/Core/Persistence/SQLiteAppDatabase.swift` | SQLite schema, migration, media index, playback state | [systems/persistence.md](systems/persistence.md) |
| Media formats | `Mississipeer/Media/Formats/`, `Mississipeer/Vendor/FFmpeg/`, `Mississipeer/Scripts/build-ffmpeg.sh` | Format-handler registry (SVG, native, FFmpeg repackaging) and the repackaged-copy cache | [systems/media-library.md](systems/media-library.md) |
| Media library | `Mississipeer/Media/Indexing/` | Security-scoped scanning, metadata, FSEvents on Mac; iOS binds only registered joined folders under managed storage | [systems/media-library.md](systems/media-library.md) |
| Playback | `Mississipeer/Media/Playback/MediaPlayerService.swift`, `PlaybackQueue.swift`, `Features/Player/NativeMediaViews.swift`, `Features/Player/VideoFullScreenView.swift`, `Features/Player/SVGPreviewView.swift` | AVPlayer boundary, queue, resume/checkpoint, native AVKit, iPhone/iPad full screen and orientation lock, Quick Look | [systems/media-library.md](systems/media-library.md) |
| Playlists / player controls | `Mississipeer/Media/Playlists/DatabasePlaylistManager.swift`, `PlaylistPlaybackSequence.swift`, `Media/Playback/PlaybackFeatures.swift`, `Features/Player/PlaylistEditorView.swift`, `ImageSlideshowView.swift` | Device-local occurrence-preserving mixed playlists, chapters, sleep and slideshow policies | [systems/media-library.md](systems/media-library.md) |
| iOS engine build and harness | `../PeerSyncKit/EmbeddedSyncthingHarness/`, `Mississipeer/Scripts/build-syncthing-bridge.sh` | Go bridge, authenticated-source XCFramework pipeline and private loopback lifecycle test app, in PeerSyncKit; the script copies the framework here | [DEC-0018](decisions/DEC-0018-ios-syncthing-source-and-harness.md) |
| Video previews | `Mississipeer/Media/Previews/`, `Mississipeer/Features/Library/VideoPreviewRow.swift` | Local frame extraction, per-folder opt-ins, bounded disposable cache, contact sheet | [systems/media-library.md](systems/media-library.md) |
| Downloads / gateway | `Mississipeer/Sync/Transfers/`, `Sync/MediaGateway/` | Phase 3/4 scaffolding, mocks only | [systems/media-library.md](systems/media-library.md) |
| Private mode | `Mississipeer/Core/Services/PrivateMode.swift`, `Features/Privacy/PrivateModeViews.swift` | Device-owner unlock, automatic locking, the privacy-filtered sync engine every view model reads, lock button and cover (DEC-0033) | [systems/sync-engine.md](systems/sync-engine.md) |
| UI features | `Mississipeer/Features/` | Sync (Folders table), Devices, Library, Player, Settings, Onboarding; `App/RootView.swift` composes Folders, Media, and Settings | [manual/](manual/) |
| Platform / release | `Mississipeer/Scripts/`, `Mississipeer/Vendor/Syncthing/`, `../PeerSyncKit/Scripts/bootstrap-syncthing.sh` | Bootstrap (PeerSyncKit's script, run into this project's `Vendor/`), packaging, signing validation | [systems/platform-and-release.md](systems/platform-and-release.md) |
| Third-party notices | `Mississipeer/Resources/ThirdPartyNotices.txt`, `MPL-2.0.txt` | Platform attribution and verified upstream licence text; full embedded dependency/asset audit remains a release gate | [systems/platform-and-release.md](systems/platform-and-release.md) |
| Tests | `Mississipeer/Tests/` | Unit tests, opt-in real-daemon tests, fixtures | [../docs/verification/README.md](../docs/verification/README.md) |
| Private metadata reproducer | `Mississipeer/Tests/Support/selectivecachedrop/main.go`, `Scripts/build-selective-metadata-prototype.sh` | Opt-in private per-file metadata probe and authenticated-source build recipe; no production daemon replacement | selective feasibility evidence |

## Source-to-docs ownership map

Sensitive source. If you change a path in the left column, review **every** doc
in the third column and run the named tests before claiming the change is done.

| Source (change trigger) | System / decision docs to review | Manual docs to review | Automated evidence to run |
| --- | --- | --- | --- |
| `AgentCLI/*`, `Sync/Agents/*`, `Shared/AgentSyncRevision.swift`, the `mississipeerctl` target, `Scripts/test-agent-cli.py`, `Tests/AgentSyncTests.swift` | [systems/agent-sync.md](systems/agent-sync.md), [architecture/overview.md](architecture/overview.md), [systems/persistence.md](systems/persistence.md), [DEC-0024](decisions/DEC-0024-local-agent-sync-coordination.md) | [manual/agent-sync-cli.md](manual/agent-sync-cli.md), [manual/release-and-testing.md](manual/release-and-testing.md) | `AgentSyncTests`, disposable CLI/daemon gate, arm64/bundle exclusion, all platform builds; a new `Core/` or `Sync/` file the CLI needs must be added to its target |
| `PeerSyncKit.revision`, `Scripts/check-peersynckit.sh`, `Shared/MississipeerNames.swift` | [systems/platform-and-release.md](systems/platform-and-release.md), [DEC-0041](decisions/DEC-0041-peersynckit-shared-sync-package.md) | [manual/release-and-testing.md](manual/release-and-testing.md) | `MississipeerNamesTests`, `swift test` in PeerSyncKit, all suites and platform builds |
| `Shared/ProjectFolderRules.swift`, `Shared/AgentHold.swift`, `Features/Sync/ProjectFolderView.swift`, `Sync/Agents/AgentSetupGuide.swift`, `Tests/ProjectFolderTests.swift` | [systems/sync-engine.md](systems/sync-engine.md), [systems/agent-sync.md](systems/agent-sync.md), [systems/helper-daemon.md](systems/helper-daemon.md), [DEC-0040](decisions/DEC-0040-project-folders-and-agent-holds.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md), [manual/agent-sync-cli.md](manual/agent-sync-cli.md) | `ProjectFolderTests`, `ProjectFolderCoordinatorTests`, `AgentSyncTests`, `Scripts/test-agent-cli.py` |
| `Sync/ProjectFolders/GitHistory.swift`, `SyncthingCoordinator+GitHistory.swift` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0049](decisions/DEC-0049-git-history-copies.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `GitHistoryTests` |
| `Core/Models/FolderBatch.swift`, `Features/Sync/FolderImport*.swift` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0048](decisions/DEC-0048-several-folders-at-once.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `FolderBatchTests`, `ProjectFolderCoordinatorTests`, `Scripts/test-existing-copy.py` |
| `Core/Models/FolderExportFile.swift`, `Features/Sync/FolderExportView.swift`, `SyncthingCoordinator+Export.swift` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0051](decisions/DEC-0051-export-a-group-to-a-file.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `FolderExportTests`, `SelectiveSyncthingIntegrationTests` |
| `Features/Dock/*`, `Core/Models/TransferActivity.swift`, `SyncthingCoordinator+Traffic.swift` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0052](decisions/DEC-0052-dock-icon-status.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md) | `DockIconTests`; the icon in the real Dock |
| `App/MainWindowCommand.swift`, `Features/MenuBar/*` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0059](decisions/DEC-0059-menu-bar-icon.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md), [manual/library-and-playback.md](manual/library-and-playback.md) | `SyncAttentionTests`; the panel by eye |
| `Features/Notifications/*` | [DEC-0058](decisions/DEC-0058-notifications.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md) | `SyncAttentionTests` |
| `Features/Sync/FolderConflicts*.swift`, `Features/Sync/OldVersions*.swift`, `Sync/Syncthing/EngineOldVersions.swift` | [DEC-0055](decisions/DEC-0055-compare-two-versions.md), [DEC-0056](decisions/DEC-0056-keep-old-versions.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `FolderConflictTests` |
| `Core/Models/SyncChange.swift`, `SyncthingCoordinator+Activity.swift`, `Features/Sync/RecentChangesView.swift` | [DEC-0054](decisions/DEC-0054-unplugged-drives.md), [DEC-0057](decisions/DEC-0057-recent-changes.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `SyncAttentionTests` |
| `Shared/FinderTagSync.swift`, `Sync/Syncthing/FinderTagMirror.swift`, `Scripts/test-finder-tags-simulator.sh` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0045](decisions/DEC-0045-finder-tags-between-devices.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `FinderTagSyncTests`; `Scripts/test-real-syncthing.sh` (`SelectiveSyncthingIntegrationTests` tag tests); `Scripts/test-finder-tags-simulator.sh` |
| `Features/Sync/FolderGroups.swift`, `Sync/Syncthing/SyncthingCoordinator+Groups.swift` | [systems/sync-engine.md](systems/sync-engine.md), [systems/persistence.md](systems/persistence.md), [DEC-0042](decisions/DEC-0042-folder-color-groups.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `FolderGroupTests` |
| `Sync/Syncthing/SyncthingCoordinator.swift`, `SyncthingCoordinator+*.swift` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0005](decisions/DEC-0005-shared-identity-signed-manifests.md), [DEC-0010](decisions/DEC-0010-pairing-eviction-and-first-claim.md), [DEC-0011](decisions/DEC-0011-non-destructive-sync.md), [DEC-0012](decisions/DEC-0012-conservative-mode-defaults.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `Phase2SyncTests`, `MississipeerTests` (pairing, queued shares) |
| `../PeerSyncKit/`: `SyncthingRESTClient.swift`, `EngineEventSource.swift` | [systems/sync-engine.md](systems/sync-engine.md) | — | `swift test` in PeerSyncKit, `Phase2SyncTests` (REST auth, reconciliation), `EmbeddedSyncthingRuntimeTests` (stop and restart of the loop) |
| `Tests/SelectiveSyncthingIntegrationTests.swift`, `Tests/SelectiveSyncSelectionTests.swift`, `Tests/SelectiveOnlineOnlyTests.swift`, `Tests/SelectiveOnlineOnlyCoordinatorTests.swift`, `Tests/SelectiveTurnOnTests.swift` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0015](decisions/DEC-0015-selective-sync-default.md), [DEC-0034](decisions/DEC-0034-remove-all-downloads.md), selective feasibility evidence | — | Typed REST tests; opt-in private two-peer catalogue, priority, pause, eviction, and causal-history probes |
| `../PeerSyncKit/`: `SyncthingServiceManager.swift`, `ConnectivityPolicy.swift`, `SyncthingRelease.swift`, `SyncAgentSession.swift`; `Sync/Syncthing/SyncServiceManagerFactory.swift` | [systems/helper-daemon.md](systems/helper-daemon.md), [DEC-0023](decisions/DEC-0023-mac-sync-runs-while-app-is-open.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md), [manual/getting-started.md](manual/getting-started.md) | `swift test` in PeerSyncKit (login item, runtime gate, launch and relaunch, arguments, supervisor lock); `AppSessionSyncTests`; `MississipeerNamesTests` (version and Local Test label) |
| `../PeerSyncKit/Sources/PeerSyncKit/EmbeddedEngineRuntime.swift`, `Sync/Syncthing/EmbeddedSyncthingRuntime.swift`, `Tests/EmbeddedSyncthingRuntimeTests.swift` | [systems/sync-engine.md](systems/sync-engine.md), [systems/platform-and-release.md](systems/platform-and-release.md), [architecture/overview.md](architecture/overview.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md), [manual/release-and-testing.md](manual/release-and-testing.md) | `swift test` in PeerSyncKit (`EmbeddedEngineRuntimeTests`: driver, storage, key group, script pins); runtime/coordinator race and storage tests; production Go tests; iOS device/Simulator builds and private runtime checks |
| `Sync/SelectiveSync/*`, `Tests/Support/selectivecachedrop/*`, `Scripts/build-selective-metadata-prototype.sh` | [systems/sync-engine.md](systems/sync-engine.md), [systems/persistence.md](systems/persistence.md), [DEC-0015](decisions/DEC-0015-selective-sync-default.md), [DEC-0032](decisions/DEC-0032-online-only-again-and-item-states.md), selective feasibility evidence | [manual/library-and-playback.md](manual/library-and-playback.md), [manual/release-and-testing.md](manual/release-and-testing.md) | Journal migration/refusal, fence recovery, file safety and lease tests; authenticated private helper build and opt-in real-engine metadata probes |
| `Sync/Syncthing/SignedManifestRepository.swift` | [systems/trust-and-manifests.md](systems/trust-and-manifests.md), [DEC-0006](decisions/DEC-0006-manifest-privacy.md) | — | `Phase2SyncTests` (manifest tamper/replay/staleness) |
| `Core/Models/FolderPeerStatus.swift`, `Features/Sync/FolderPeerListView.swift`, `Tests/FolderPeerListTests.swift` | [systems/sync-engine.md](systems/sync-engine.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `FolderPeerListTests`; macOS and iOS builds; the list in the installed Mac app |
| `Shared/USBCable/*`, `Features/Sync/PeerTransportBadge.swift`, `Tests/USBCableBridgeTests.swift` | [systems/helper-daemon.md](systems/helper-daemon.md), [systems/sync-engine.md](systems/sync-engine.md), [DEC-0037](decisions/DEC-0037-usb-cable-sync.md), [DEC-0004](decisions/DEC-0004-private-daemon-home.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `USBCableBridgeTests`; macOS and iOS builds; physical cable acceptance with no network |
| `SyncAgent/*`, `../PeerSyncKit/Sources/PeerSyncHelper/*`, `Scripts/test-sync-agent.py` | [systems/helper-daemon.md](systems/helper-daemon.md), [DEC-0003](decisions/DEC-0003-pinned-syncthing.md), [DEC-0004](decisions/DEC-0004-private-daemon-home.md), [DEC-0023](decisions/DEC-0023-mac-sync-runs-while-app-is-open.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md), [manual/local-test-installation.md](manual/local-test-installation.md) | `Scripts/test-sync-agent.py` (built helper against a recording engine and the real one); `swift test` in PeerSyncKit (engine settings); `Scripts/test-real-syncthing.sh`; `Phase2SyncTests` |
| `Shared/SyncFolderConflictCounts.swift`, `Sync/Syncthing/DownloadProgressEvents.swift`, `Features/Sync/DownloadProgressViews.swift`, `Features/Sync/FinderTagDots.swift`, `Tests/DownloadProgressAndTagsTests.swift` | [systems/sync-engine.md](systems/sync-engine.md), [systems/helper-daemon.md](systems/helper-daemon.md), [DEC-0044](decisions/DEC-0044-download-progress-and-off-path-folder-walks.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `DownloadProgressAndTagsTests`; macOS and iOS builds; a real download on a phone and a Mac start-up with a slow external folder |
| `Sync/Syncthing/SyncFolderActivityTracker.swift`, `Features/Sync/FolderActivityFill.swift`, `Tests/SyncFolderActivityTests.swift` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0038](decisions/DEC-0038-folder-row-progress-and-browser-coalescing.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `SyncFolderActivityTests`, `FolderBrowserSortTests`; macOS and iOS builds; a large join on a device |
| `../PeerSyncKit/Sources/PeerSyncKit/ShareFormats.swift`, `Shared/FolderSharing.swift`, `Shared/ShareBootstrapState.swift`, `Shared/ShareEnrollmentEngine.swift`, `Shared/ShareEnrollmentEngine+Members.swift`, `Shared/ShareMemberList.swift`, `Features/Sync/IOSShareFolderView.swift`, `Features/Sync/QRCodeSupport.swift`, `Features/Sync/FolderBrowserListing.swift`, `Features/Sync/FolderBrowserFilterBar.swift`, `Features/Sync/IOSFolderBrowserView.swift`, `Features/Sync/MacFolderBrowserView.swift` | [systems/trust-and-manifests.md](systems/trust-and-manifests.md), [DEC-0010](decisions/DEC-0010-pairing-eviction-and-first-claim.md), [DEC-0039](decisions/DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md) | `swift test` in PeerSyncKit (`ShareFormatsTests`: a pre-move invite and proof, names, tampering), `FolderSharingTests`, `FolderBrowserAndQRCodeTests`, `FolderBrowserSortTests` |
| `Core/Services/DeviceIdentityStore.swift`, `Shared/KeychainAccessGroup.swift`, `../PeerSyncKit/Sources/PeerSyncKit/KeychainAccessGroup.swift` | [systems/trust-and-manifests.md](systems/trust-and-manifests.md), [systems/platform-and-release.md](systems/platform-and-release.md), [DEC-0005](decisions/DEC-0005-shared-identity-signed-manifests.md) | — | `Phase2SyncTests` (identity file privacy), `FolderSharingTests`, `IOSReviewFixTests` (group normalization) |
| `App/MississipeerApp.swift`, `App/AppContainer.swift` (`ApplicationScenePolicy`), `App/RootView.swift`, `Core/Utilities/ApplicationContainerPath.swift`, `Tests/IOSReviewFixTests.swift` | [architecture/overview.md](architecture/overview.md), [systems/sync-engine.md](systems/sync-engine.md), [systems/persistence.md](systems/persistence.md), [DEC-0020](decisions/DEC-0020-ios-runtime-ownership-and-storage.md), [DEC-0021](decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md) | [manual/getting-started.md](manual/getting-started.md), [manual/sync-and-devices.md](manual/sync-and-devices.md) | `IOSReviewFixTests`; iOS device/Simulator builds; physical scene/update acceptance |
| `Core/Persistence/SyncConfigurationStore.swift`, `Shared/ConfigurationFileLock.swift`, `Shared/ConfigurationDocumentMerge.swift` | [systems/persistence.md](systems/persistence.md), [DEC-0007](decisions/DEC-0007-database-migration.md) | — | `Phase2SyncTests` (atomicity, newer-schema refusal, unmodelled keys), `FolderSharingTests` (v1 fixture) |
| `Core/Persistence/SQLiteAppDatabase.swift` | [systems/persistence.md](systems/persistence.md), [DEC-0007](decisions/DEC-0007-database-migration.md), [DEC-0017](decisions/DEC-0017-synced-library-and-native-media.md) | [manual/library-and-playback.md](manual/library-and-playback.md) | `MississipeerTests` (SQLite suite), `MediaExperienceTests` (v1/v2 upgrade/refusal, retained playback) |
| `Media/Indexing/*` | [systems/media-library.md](systems/media-library.md), [DEC-0017](decisions/DEC-0017-synced-library-and-native-media.md), [DEC-0025](decisions/DEC-0025-ios-join-by-key-managed-storage.md), [DEC-0053](decisions/DEC-0053-media-index-read-once.md) | [manual/library-and-playback.md](manual/library-and-playback.md) | `MediaIndexLoadTests` (reads and writes per scan), `MississipeerTests` (scanner, bookmarks, FSEvents), `MediaExperienceTests` (types, registration/history), `IOSReviewFixTests` (iOS managed-folder indexing) |
| `Media/Previews/*`, `Features/Library/*` | [systems/media-library.md](systems/media-library.md), [systems/persistence.md](systems/persistence.md), [DEC-0016](decisions/DEC-0016-optional-video-previews.md), [DEC-0035](decisions/DEC-0035-media-grid-and-cover-flow.md) | [manual/library-and-playback.md](manual/library-and-playback.md) | `MediaPreviewTests` (generation, filter, cache bounds/races, playback preservation), `LibraryLayoutTests` (layout memory, thumbnails, grid render); platform builds |
| `Media/Playback/*`, `Media/Playlists/*`, `Features/Player/*` | [systems/media-library.md](systems/media-library.md), [systems/persistence.md](systems/persistence.md), [DEC-0017](decisions/DEC-0017-synced-library-and-native-media.md), [DEC-0019](decisions/DEC-0019-device-local-playlists-and-media-controls.md) | [manual/library-and-playback.md](manual/library-and-playback.md) | `MississipeerTests` (restore/checkpoint), `MediaExperienceTests` (queue/completion), `PlayerMediaFeatureTests` (playlist/history and player policies); platform builds and native physical acceptance |
| `../PeerSyncKit/EmbeddedSyncthingHarness/*`, `../PeerSyncKit/Scripts/bootstrap-syncthing.sh`, `Scripts/bootstrap-syncthing.sh`, `Scripts/build-syncthing-bridge.sh` | [systems/platform-and-release.md](systems/platform-and-release.md), [DEC-0018](decisions/DEC-0018-ios-syncthing-source-and-harness.md) | [manual/release-and-testing.md](manual/release-and-testing.md) | Authenticated source build, Go lifecycle tests, arm64 device/Simulator harness builds and runtime checks, `swift test` in PeerSyncKit (script pins); physical LAN/relay/lifecycle separately |
| `Sync/Transfers/*`, `Sync/MediaGateway/*` | [systems/media-library.md](systems/media-library.md), [roadmap/ROADMAP.md](roadmap/ROADMAP.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md) | `MississipeerTests` (mock lifecycle) |
| `App/AppContainer.swift`, `App/AppSection.swift`, `App/RootView.swift` | [architecture/overview.md](architecture/overview.md), [DEC-0022](decisions/DEC-0022-resilio-style-app-shell.md) | [manual/getting-started.md](manual/getting-started.md) | `MississipeerTests` (navigation, Pause All, folder-table render) |
| `Features/Sync/*`, `Features/Settings/*`, `Features/Onboarding/*` | [systems/sync-engine.md](systems/sync-engine.md), [DEC-0022](decisions/DEC-0022-resilio-style-app-shell.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md), [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md) | `MississipeerTests` (unified rows, Pause All, status summary, folder-table render); platform builds |
| `Core/Models/SyncDomain.swift`, `PairingEnvelope` | [systems/sync-engine.md](systems/sync-engine.md), [systems/trust-and-manifests.md](systems/trust-and-manifests.md) | — | `Phase2SyncTests` (envelope version), `FolderSharingTests` |
| `Media/Formats/*`, `Vendor/FFmpeg/*`, `Scripts/build-ffmpeg.sh` | [systems/media-library.md](systems/media-library.md), [DEC-0036](decisions/DEC-0036-media-format-handlers-and-ffmpeg-repackaging.md) | [manual/library-and-playback.md](manual/library-and-playback.md) | `MediaFormatRegistryTests` (fixtures in `Tests/Fixtures/Media/`) |
| `Features/Updates/*`, `BetaUpdates.plist`, `Vendor/Sparkle/VERSION`, `Scripts/*sparkle.sh`, `Scripts/make-update-feed.py`, `Tests/AppUpdateTests.swift` | [systems/platform-and-release.md](systems/platform-and-release.md), [systems/helper-daemon.md](systems/helper-daemon.md), [DEC-0050](decisions/DEC-0050-mac-app-updates.md) | [manual/settings-and-diagnostics.md](manual/settings-and-diagnostics.md) | `AppUpdateTests`; `Scripts/test-app-update.sh` |
| `Scripts/*.sh`, `Vendor/Syncthing/VERSION` | [systems/platform-and-release.md](systems/platform-and-release.md), [DEC-0002](decisions/DEC-0002-macos-arm64-only.md), [DEC-0003](decisions/DEC-0003-pinned-syncthing.md), [DEC-0009](decisions/DEC-0009-local-test-not-release.md) | [manual/release-and-testing.md](manual/release-and-testing.md) | The script itself; `RELEASE-RUNBOOK.md` |
| `Resources/ThirdPartyNotices.txt`, `Resources/MPL-2.0.txt` | [systems/platform-and-release.md](systems/platform-and-release.md), [DEC-0018](decisions/DEC-0018-ios-syncthing-source-and-harness.md) | [manual/release-and-testing.md](manual/release-and-testing.md) | Licence digest and built-bundle presence; final linked-dependency/asset/source-offer audit before distribution |
| `Core/Services/PrivateMode.swift`, `Features/Privacy/*`, `ManagedFolderRoot` private root, `SyncthingCoordinator.setFolderPrivate` | [systems/sync-engine.md](systems/sync-engine.md), [systems/persistence.md](systems/persistence.md), [systems/media-library.md](systems/media-library.md), [architecture/overview.md](architecture/overview.md), [DEC-0033](decisions/DEC-0033-private-mode.md) | [manual/sync-and-devices.md](manual/sync-and-devices.md), [manual/library-and-playback.md](manual/library-and-playback.md) | `PrivateModeTests`, `PrivateModeFolderMoveTests` (iOS Simulator), `MediaExperienceTests.testRelocatedLibraryKeepsRowsAndPlaybackPositions`; platform builds; physical Face ID/Touch ID and Files-app acceptance |
| `Tests/Fixtures/*` | [../docs/verification/README.md](../docs/verification/README.md), [DEC-0007](decisions/DEC-0007-database-migration.md) | — | `scripts/verify-docs` (fixture hashes) |

## Documentation map

| Document | Owns |
| --- | --- |
| [`../AGENTS.md`](../AGENTS.md) | Engineering constraints and the session loop |
| [`CURRENT_STATE.md`](CURRENT_STATE.md) | Operational handoff: what is true, what is next, what is blocked |
| [`architecture/overview.md`](architecture/overview.md) | Cross-subsystem structure and process topology |
| [`systems/`](systems/) | Per-subsystem behaviour and invariants |
| [`manual/`](manual/) | User-facing operation |
| [`manual/agent-sync-cli.md`](manual/agent-sync-cli.md), [`systems/agent-sync.md`](systems/agent-sync.md) | Local agent protocol, exact revision waits and explicit pause/resume |
| [`roadmap/ROADMAP.md`](roadmap/ROADMAP.md) | V1 definition, checklist, and work order |
| [`roadmap/IOS_IMPLEMENTATION_PLAN.md`](roadmap/IOS_IMPLEMENTATION_PLAN.md) | Planned iPhone/iPad milestones, dependencies, source owners, and acceptance gates |
| [`roadmap/DAILY_DRIVER_PLAN.md`](roadmap/DAILY_DRIVER_PLAN.md) | Ordered work packages for delegated agents: green baseline, Mac dogfood, iOS whole-folder alpha, then selective sync |
| [`roadmap/REAL_CONDITIONS_CHECKLIST.md`](roadmap/REAL_CONDITIONS_CHECKLIST.md) | Owner's physical pass on Mac, iPhone and iPad that finishes WP1.2 and WP3.7 |
| [`roadmap/FAXX_SHARED_SYNC.md`](roadmap/FAXX_SHARED_SYNC.md) | Agreement with Faxx: the shared `PeerSyncKit` package and what it must provide |
| `../resilio_sync_ui_reference_for_the_sync_nile.md` | Resilio Sync UX research: flows, terminology, what to copy or improve |
| [`changelog/CHANGELOG.md`](changelog/CHANGELOG.md) | What changed, when |
| [`decisions/`](decisions/) | Why lasting choices were made |
| `evidence/` | What was actually verified, with limits; includes iOS joined-folder media indexing |
| [`../docs/verification/README.md`](../docs/verification/README.md) | How to verify and report |
| [`../RELEASE-RUNBOOK.md`](../RELEASE-RUNBOOK.md) | Source → distributed build |

## Keeping this map honest

- When you add, move, or delete a source directory or a maintained doc, update
  the layout block and the source map in the same change.
- When a change touches a row of the ownership map, name that row in the
  closeout and state which docs you reviewed and which tests you ran.
- `scripts/verify-docs` will catch a link that no longer resolves. It cannot
  catch a missing row; keeping the map current is a source-review duty.

The 2026-10-02 synced-library/player change owns App shell, Media/Indexing,
Features/Library, Features/Player, Sync coordinator, SQLite, and Preferences.
`MediaExperienceTests` covers the new behavior; DEC-0017 records the schema and
registration policy; its evidence page separates native physical acceptance.
