# System: Persistence

> Last reviewed: 2026-12-04 (agent holds)

Two stores with different jobs: a SQLite database for the media library and
playback state, and a versioned JSON sync configuration shared with the helper.

## Key files

| File | Role |
| --- | --- |
| `Mississipeer/Core/Persistence/SQLiteAppDatabase.swift` | Raw SQLite3 actor, schema, migration |
| `Mississipeer/Core/Persistence/AppDatabase.swift` | Protocol and in-memory implementation |
| `Mississipeer/Core/Persistence/SyncConfigurationStore.swift` | Versioned atomic config, paths, migration |
| `Mississipeer/Core/Persistence/DatabasePlaybackStateStore.swift` | Playback-state pass-through |
| `Mississipeer/Media/Playlists/DatabasePlaylistManager.swift` | Device-local playlist CRUD |
| `Mississipeer/Shared/ConfigurationFileLock.swift` | Cross-process `flock` |
| `Mississipeer/Shared/ConfigurationDocumentMerge.swift` | Preserves unmodelled keys on helper rewrites |

## SQLite media database

- Raw SQLite3 C API, no ORM, in one actor with a single connection. Open flags
  are create/read-write/full-mutex; pragmas are `foreign_keys = ON`,
  `journal_mode = WAL`, `busy_timeout = 5000`.
- Tables: `app_metadata`, `libraries`, `media_items` (FK cascade to libraries,
  unique `(library_id, relative_path)`, index on the pair), `playback_states`
  (FK cascade to media_items), and a singleton `auxiliary_snapshot` JSON blob
  for playlists, devices, and downloads. Queryable columns sit beside a
  JSON-encoded `payload` for the whole model.
- Schema version lives in `user_version`; version 0 creates the tables and
  upgrades to version 2. Version 1 upgrades in place, preserving all rows;
  version 2 admits image/PDF/3D/document payload values. A version above 2 is
  refused rather than silently opened ([DEC-0017](../decisions/DEC-0017-synced-library-and-native-media.md)).
- Disconnecting a synced library hides it without deleting its index or playback
  state. Re-adding its canonical root reuses the existing library and media IDs.
- Gate `did_seed` seeds once; production passes `seedSnapshot: nil`, so a
  shipping database is never seeded with demo content. Gate
  `did_remove_demo_content` performs a one-time purge of demo libraries,
  devices, playlists, and downloads while leaving real libraries intact.
- All writes run in `BEGIN IMMEDIATE` transactions with rollback on error.
  `updateMediaIndex` writes only the rows a scan changed, preserves prior playback
  position and last-played time and removes rows whose files are gone
  ([DEC-0053](../decisions/DEC-0053-media-index-read-once.md)); `replaceMediaIndex` is
  the same for a full list. `saveSnapshot` (delete-and-rewrite of all
  tables) is test-only; the shipping app does not call it.
- Playlist CRUD uses targeted `loadPlaylists`, `upsertPlaylist`, and
  `deletePlaylist` actor methods. SQLite updates only the auxiliary snapshot
  inside a transaction; media rows, playback checkpoints, and last-played times
  are not rewritten by a playlist edit. Playlists stay in this device's
  database. Existing `PlaylistItem.id` values preserve occurrence identity, so
  intentional duplicate references to one media item remain distinct. The
  stored representation already exists in the auxiliary snapshot, so playlists
  required no schema bump; no cross-device sync is implemented
  ([DEC-0019](../decisions/DEC-0019-device-local-playlists-and-media-controls.md)).
- There is no SQLite backup or corruption-recovery path. `corruptRecord` fires
  only when a payload column is NULL.

## Sync configuration

- `Sync/configuration.json`, version 2, is the app/helper contract. It holds
  preferences, paired devices, managed folders, control-folder ID, and shares.
- Writes are atomic (`Data.write(.atomic)`) with `completeFileProtectionUnlessOpen`
  and an explicit POSIX `0600` chmod, because the file carries share bearer
  capabilities and pending-operation URLs.
- Before each write with an existing primary, the primary is copied byte-for-byte
  to `configuration.json.backup` (`0600`, not re-encoded).
- On a decode failure the backup is decoded and written back over the primary. A
  backup whose version is **newer** than the supported version is refused rather
  than restored, so a downgrade cannot destroy newer state. This refusal happens
  before the recovery path runs.
- A V1 file is materialised into the V2 shape while the original V1 bytes are
  kept as the backup.
- Cross-process access uses an advisory `flock` on
  `configuration.json.lock` (created `0600`) around every load, save, and update.
  In-process cache coherence is by file signature (modification date + size); the
  store is not a singleton.
- The helper's rewrite preserves unmodelled top-level keys and per-folder keys so
  app-only fields such as `pendingShareOperationErrors`, a folder's `isPaused`, and
  its selective-sync `isSelective`, `selectedPaths`, `onlineOnlyPaths` and
  `pendingOnlineOnlyPaths`
  ([DEC-0031](../decisions/DEC-0031-add-only-selective-sync-and-priority.md),
  [DEC-0032](../decisions/DEC-0032-online-only-again-and-item-states.md)) survive.
  [DEC-0060](../decisions/DEC-0060-selective-sync-for-any-folder.md) adds `selectiveReadyAt` and
  `isRestoringFullCopy`, absent/off by default, and the value `/` in `selectedPaths`.
  Private mode adds `isPrivate` and `pendingPrivacyMoveURL`
  ([DEC-0033](../decisions/DEC-0033-private-mode.md)); both decode as off/absent.
  Color groups add top-level `folderGroups` and a folder's `groupID` and
  `groupChangedAt` ([DEC-0042](../decisions/DEC-0042-folder-color-groups.md),
  [DEC-0043](../decisions/DEC-0043-folder-colors-between-devices.md)). A missing list decodes as
  the defaults, an empty one stays empty. `folderGroupPalette` says which set of default
  colors the file was given; without it, saved groups get the later colors once
  ([DEC-0048](../decisions/DEC-0048-several-folders-at-once.md)). A folder's `project` gains
  the optional `savesGitHistory`, absent means off
  ([DEC-0049](../decisions/DEC-0049-git-history-copies.md)).
  The selective fields decode as off/empty when absent, so older files load
  unchanged; the schema version is not bumped. `pendingOnlineOnlyPaths` is written
  before a removal changes ignore patterns and cleared when it ends; anything left
  there is chosen again on the next refresh. Parse failure of an existing
  document is deliberately swallowed so the rewrite still proceeds.

## Disposable video previews

`MediaPreviewCache` owns per-library UUID opt-ins in the app's UserDefaults
(`videoPreviewEnabledLibraryIDs`, absent means off) and version-1 JSON preview
bundles under `Caches/Mississipeer/VideoPreviews-v1/`. It does not add fields to
the SQLite schema or shared sync configuration. Cache filenames are SHA-256
digests of item/source-version metadata; bundles are atomic, `0600`, inside a
`0700` directory. Bundles are validated before use, capped at 160 KiB each and
64 MiB total, and evicted by oldest access. This data is regenerable; clear
deletes only the cache and preserves opt-ins and playback data.
See [DEC-0016](../decisions/DEC-0016-optional-video-previews.md).

## Selective-sync state (foundation only)

`SelectiveStateStore` (`Sync/SelectiveSync/`) is a separate SQLite file, not
part of the media database. It is not yet wired to any production path
([DEC-0015](../decisions/DEC-0015-selective-sync-default.md)).

- Schema version 1 has two tables. `selective_files` holds per-file selection
  and `selective_operations` holds the cache-removal journal. Both store their
  record as a JSON `payload` beside key columns. The local intent lives only in
  the payload, and there is no `intent` column. Newer schema versions are
  refused without mutation.
- Journal stages advance only through `allowedTransition`. The
  `paused → quarantining` step records the quarantine name before any file
  moves. `SelectiveCacheFileSafety.quarantine` refuses an operation without
  that name, so crash recovery always knows where the file went.

## Paths and permissions

The Mac agent CLI stores private schema-1 revision tokens in
`Sync/AgentRevisions/`, through `AgentSyncRevisionStore`: `0700` directory,
`0600` atomically published files, content-addressed names, tamper/schema/
symlink rejection, and bounded storage. These are local coordination records,
not configuration or media database rows; see [agent-sync.md](agent-sync.md).

| Path (under `~/Library/Application Support/Mississipeer/`) | Notes |
| --- | --- |
| `Mississipeer.sqlite` (+`-wal`,`-shm`) | Umask-derived permissions |
| `Sync/agent-holds.json` | `0600`, atomic, version 1, own `flock` file (DEC-0040) |
| `Sync/configuration.json` | `0600`, atomic |
| `Sync/configuration.json.backup` | `0600`, byte copy |
| `Sync/configuration.json.lock` | `0600` |
| `Sync/runtime.json`, `Sync/heartbeat.json` | Written by the helper |
| `Sync/local-test-identity.json` | Local Test only, `0600` |
| `Sync/daemon-settings.json`, `Sync/Syncthing/` | Helper-owned daemon home |
| `Sync/Control/manifests/` | Signed peer manifests |
| `Sync/accepted-manifest-sequences.json` | Replay high-water marks |
| `Sync/recent-changes.json` | `0600`, newest 500 changes, Mac only (DEC-0057) |
| `Sync/AgentRevisions/` | Mac CLI private checkpoints; `0700` directory, `0600` token files |
| `Offline Media/` | Unwired download destination |

The macOS sandbox migration copies the old
`~/Library/Containers/com.steolepanda.mississipeer/…/Mississipeer.sqlite` (plus
`-wal`/`-shm`) into the direct-build location, leaves the original untouched, and
is skipped when source and destination coincide or the destination exists.

Both the database and the sync configuration resolve Application Support with
`create: true`. They never fall back to the purgeable temporary directory; a
writer creates the path or fails visibly.

### iOS folder storage

iPhone/iPad folders live in two app-owned roots (`ManagedFolderRoot`): the
Files-visible `Documents/Mississipeer/` (DEC-0025) and the private
`Library/Mississipeer Private/`, which Files and document pickers never list
(DEC-0033). Folders move between them only by `rename`, which keeps contents,
`.stfolder` and each folder's backup flag.

### iOS container moves

iOS moves the app data container on updates, reinstalls, and restores. Readers
rebase stored file URLs inside an earlier container onto the current one
(`ApplicationContainerPath`,
[DEC-0021](../decisions/DEC-0021-ios-foreground-lifecycle-and-container-paths.md)).
This covers `ManagedSyncFolderRecord.localURL` and `pendingPrivacyMoveURL` (on
`SyncConfigurationStore` read), and `Library.rootURL` and `MediaItem.localURL` (on
`SQLiteAppDatabase.loadSnapshot`). Stored bytes and schema versions are
unchanged until the next ordinary save. macOS paths are not affected.

## Timing

- SQLite `busy_timeout`: 5000 ms.
- No periodic SQLite maintenance, vacuum, or backup timer exists.

## Known limits

- Multiple `SyncConfigurationStore` instances exist in one process; the
  file-signature cache can in principle miss a same-size rewrite within one
  modification-time granularity. Not observed as a defect.
- The SQLite store has no backup or recovery equivalent to the config store.
- `saveSnapshot` is production-dead; the indexer uses targeted writes instead.

## Tests

- `MediaIndexLoadTests` — rows read and written per launch and per rescan, missing folders.
- `MississipeerTests` — seed-once, demo purge, atomic index replacement with
  playback preservation, checkpoint/catalog update.
- `PlayerMediaFeatureTests` — playlist create/edit/delete, reopen/device
  isolation, stable duplicate occurrence IDs, and playback/last-played
  preservation across playlist-only writes.
- `Phase2SyncTests` — config backup recovery, newer-schema refusal, `0600`
  permission, unmodelled-key preservation, non-object JSON fallback, paused
  persistence, sandbox migration copy.
- `FolderSharingTests` — the `configuration-v1.json` fixture migration, and that
  overlapping concurrent updates do not lose either mutation.

The fixture's bytes are hash-guarded by
[`../../docs/verification/fixtures.json`](../../docs/verification/fixtures.json);
changing it requires a decision record.

## Related

- [`../decisions/DEC-0007-database-migration.md`](../decisions/DEC-0007-database-migration.md)
- [`../decisions/DEC-0008-test-scratch-location.md`](../decisions/DEC-0008-test-scratch-location.md)
