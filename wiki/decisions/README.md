# Decision Records

A decision record explains a choice that is expensive to reverse: architecture,
compatibility, data formats, security, or user-visible behaviour. It exists so a
future session does not relitigate a settled question or, worse, silently
contradict it.

`scripts/verify-docs` enforces the registry: every ID is unique, every row points
at an existing record whose declared ID matches, and every `DEC-NNNN-*.md` file
is registered here.

## When a record is required

Write one when a change:

- alters the on-disk format, a signed payload, a MAC/signature construction, or a
  migration path;
- changes a platform boundary, a distribution/signing property, or a dependency
  pin;
- changes a security or trust rule, or leaves a trust gap knowingly open;
- changes default user-visible behaviour with data-loss potential;
- introduces a lasting engineering convention such as the documentation system.

Routine bug fixes and refactors do not need one; record them in the
[changelog](../changelog/CHANGELOG.md) and
evidence instead.

## Registry

| ID | Status | Date | Decision |
| --- | --- | --- | --- |
| DEC-0001 | accepted | 2026-09-25 | [Documentation-first handoff with an automated structural check](DEC-0001-documentation-first-handoff.md) |
| DEC-0002 | accepted | 2026-09-25 | [macOS support is Apple silicon only (arm64)](DEC-0002-macos-arm64-only.md) |
| DEC-0003 | accepted | 2026-09-25 | [Pin Syncthing 2.1.2 and bootstrap it only from the signed official archive](DEC-0003-pinned-syncthing.md) |
| DEC-0004 | accepted | 2026-09-25 | [Private daemon home, and never touch a standalone Syncthing](DEC-0004-private-daemon-home.md) |
| DEC-0005 | accepted | 2026-09-25 | [Shared Ed25519 identity and signed control-folder manifests](DEC-0005-shared-identity-signed-manifests.md) |
| DEC-0006 | accepted | 2026-09-25 | [Manifests carry opaque IDs and monotonic sequences, never paths](DEC-0006-manifest-privacy.md) |
| DEC-0007 | accepted | 2026-09-25 | [First-launch migration copies the old database and leaves the original untouched](DEC-0007-database-migration.md) |
| DEC-0008 | accepted | 2026-09-25 | [Test scratch lives under the repository, not the system temporary directory](DEC-0008-test-scratch-location.md) |
| DEC-0009 | accepted | 2026-09-25 | [The Local Test package is functional evidence only](DEC-0009-local-test-not-release.md) |
| DEC-0010 | accepted | 2026-09-25 | [Refuse pairing codes that would evict a trusted device; the first-claim window stays open](DEC-0010-pairing-eviction-and-first-claim.md) |
| DEC-0011 | accepted | 2026-09-25 | [Sync operations are non-destructive to user files](DEC-0011-non-destructive-sync.md) |
| DEC-0012 | accepted | 2026-09-25 | [Sync-folder mode defaults are conservative](DEC-0012-conservative-mode-defaults.md) |
| DEC-0013 | accepted | 2026-09-28 | [V1 is Resilio Sync parity on Mac, iPhone, and iPad, plus a full media player](DEC-0013-v1-resilio-parity-and-player.md) |
| DEC-0014 | accepted | 2026-09-28 | [iPhone and iPad run Syncthing in-process as full sync peers](DEC-0014-ios-embedded-syncthing-peer.md) |
| DEC-0015 | accepted | 2026-09-28 | [Selective sync is the default on every platform](DEC-0015-selective-sync-default.md) |
| DEC-0016 | accepted | 2026-10-01 | [Optional, bounded video previews per folder](DEC-0016-optional-video-previews.md) |
| DEC-0017 | accepted | 2026-10-02 | [Synced libraries, file types, and native media controls](DEC-0017-synced-library-and-native-media.md) |
| DEC-0018 | accepted | 2026-10-02 | [Build the iOS feasibility harness from authenticated Syncthing source](DEC-0018-ios-syncthing-source-and-harness.md) |
| DEC-0019 | accepted | 2026-10-02 | [Device-local playlists and media controls](DEC-0019-device-local-playlists-and-media-controls.md) |
| DEC-0020 | accepted | 2026-10-03 | [Own the iOS Syncthing runtime and its private state on the device](DEC-0020-ios-runtime-ownership-and-storage.md) |
| DEC-0021 | accepted | 2026-10-03 | [iOS foreground intent ignores `.inactive`, and stored container paths are rebased](DEC-0021-ios-foreground-lifecycle-and-container-paths.md) |
| DEC-0022 | accepted | 2026-10-07 | [Resilio-style app shell and Pause All](DEC-0022-resilio-style-app-shell.md) |
| DEC-0023 | accepted | 2026-10-07 | [Mac sync runs whenever the app is open](DEC-0023-mac-sync-runs-while-app-is-open.md) |
| DEC-0024 | accepted | 2026-10-09 | [Local agent sync coordination with exact revision waits](DEC-0024-local-agent-sync-coordination.md) |
| DEC-0025 | accepted | 2026-10-15 | [iPhone/iPad join shared folders by key into managed storage](DEC-0025-ios-join-by-key-managed-storage.md) |
| DEC-0026 | accepted | 2026-10-15 | [Share keys and join proofs are signed with whole-second dates](DEC-0026-whole-second-share-timestamps.md) |
| DEC-0027 | accepted | 2026-10-15 | [Share recipients are labelled from their Syncthing hello name](DEC-0027-share-recipient-labels.md) |
| DEC-0028 | accepted | 2026-11-05 | [SVGs are shown read-only through image mode](DEC-0028-svg-read-only-image-mode.md) |
| DEC-0029 | accepted | 2026-11-05 | [iPhone and iPad share folders; join proofs refresh while waiting](DEC-0029-ios-share-source-and-proof-refresh.md) |
| DEC-0030 | accepted | 2026-11-05 | [Share keys travel by QR code; iPhone and iPad browse folders read-only](DEC-0030-qr-share-keys-and-ios-folder-browser.md) |
| DEC-0031 | accepted | 2026-11-19 | [Joined folders start selective; choices only add downloads](DEC-0031-add-only-selective-sync-and-priority.md) |
| DEC-0032 | accepted | 2026-11-19 | [Downloads can be removed again; every item shows where its download stands](DEC-0032-online-only-again-and-item-states.md) |
| DEC-0033 | accepted | 2026-11-21 | [Private mode hides folders behind device-owner authentication](DEC-0033-private-mode.md) |
| DEC-0034 | accepted | 2026-11-21 | [Remove All Downloads, keeping only the files that cannot go](DEC-0034-remove-all-downloads.md) |
| DEC-0035 | accepted | 2026-11-21 | [Media offers List, Grid and Cover Flow with in-memory QuickLook thumbnails](DEC-0035-media-grid-and-cover-flow.md) |
| DEC-0036 | accepted | 2026-11-21 | [One format-handler registry; FFmpeg repackages what Apple's player refuses](DEC-0036-media-format-handlers-and-ffmpeg-repackaging.md) |
| DEC-0037 | accepted | 2026-11-23 | [Sync over a cable with priority over every network, through usbmuxd](DEC-0037-usb-cable-sync.md) |
| DEC-0038 | accepted | 2026-11-23 | [Folder rows show engine progress; browsers coalesce reloads](DEC-0038-folder-row-progress-and-browser-coalescing.md) |
| DEC-0039 | accepted | 2026-11-27 | [Keep the main thread free while downloading; filter chips; full-screen video](DEC-0039-responsive-browsing-filter-bar-and-video-full-screen.md) |
| DEC-0040 | accepted | 2026-12-04 | [Project folders skip generated files; agents hold a folder while they work](DEC-0040-project-folders-and-agent-holds.md) |
| DEC-0041 | accepted | 2026-12-04 | [Extract the sync engine into PeerSyncKit, shared with Faxx](DEC-0041-peersynckit-shared-sync-package.md) |
| DEC-0042 | accepted | 2026-12-04 | [Color groups organise the Folders list](DEC-0042-folder-color-groups.md) |
| DEC-0043 | accepted | 2026-12-04 | [Folder colors travel between devices in an announcement label](DEC-0043-folder-colors-between-devices.md) |
| DEC-0044 | accepted | 2026-12-09 | [Per-file download progress, no folder walks on the refresh path, and the 2026-12-09 fixes](DEC-0044-download-progress-and-off-path-folder-walks.md) |
| DEC-0045 | accepted | 2026-12-09 | [Finder tags travel from Macs; iPhone and iPad copy them from the engine's record](DEC-0045-finder-tags-between-devices.md) |
| DEC-0046 | accepted | 2026-12-14 | [Public beta on GitHub: a scrubbed one-commit copy and the unsigned Local Test package](DEC-0046-public-beta-on-github.md) |
| DEC-0047 | accepted | 2026-12-22 | [Members of a shared folder sync with each other without the source](DEC-0047-members-sync-without-the-source.md) |
| DEC-0048 | accepted | 2026-12-25 | [Add and accept several folders at once, and start from a copy that is already there](DEC-0048-several-folders-at-once.md) |
| DEC-0049 | accepted | 2026-12-25 | [Project folders carry a copy of their Git history](DEC-0049-git-history-copies.md) |
| DEC-0050 | accepted | 2026-12-26 | [The Mac beta updates itself with Sparkle, from a signed feed on GitHub](DEC-0050-mac-app-updates.md) |
| DEC-0051 | accepted | 2026-12-26 | [Export a color group to one file, and import it on another device](DEC-0051-export-a-group-to-a-file.md) |
| DEC-0052 | accepted | 2026-12-28 | [The Mac Dock icon can show the sync state and transfer speeds](DEC-0052-dock-icon-status.md) |
| DEC-0053 | accepted | 2026-12-28 | [The media index is read once, and a scan writes only what changed](DEC-0053-media-index-read-once.md) |
| DEC-0054 | accepted | 2026-12-28 | [A folder on a drive that is not connected is not a problem](DEC-0054-unplugged-drives.md) |
| DEC-0055 | accepted | 2026-12-28 | [Two versions of a file are compared and settled in the app](DEC-0055-compare-two-versions.md) |
| DEC-0056 | accepted | 2026-12-28 | [A Mac keeps files that another device replaced or deleted](DEC-0056-keep-old-versions.md) |
| DEC-0057 | accepted | 2026-12-28 | [A list of recent changes, kept on this Mac](DEC-0057-recent-changes.md) |
| DEC-0058 | accepted | 2026-12-28 | [Four kinds of Mac notifications](DEC-0058-notifications.md) |
| DEC-0059 | accepted | 2026-12-28 | [A menu bar icon with a small panel](DEC-0059-menu-bar-icon.md) |
| DEC-0060 | accepted | 2026-12-31 | [Selective sync can be turned on for any folder](DEC-0060-selective-sync-for-any-folder.md) |
