---
id: DEC-0024
status: accepted
date: 2026-10-09
---

# DEC-0024 — Local agent sync coordination with exact revision waits

> [DEC-0040](DEC-0040-project-folders-and-agent-holds.md) adds the workspace holds this
> record deferred.

## Context

Agents editing synced workspaces need to see incoming/outgoing work, pause a
folder explicitly, and wait for a named change to reach peers. Folder-wide
completion alone is not a receipt for a particular change: the local scan may
not have indexed it, the global revision may have changed, or a peer may be
offline. The owner requested this interface on 2026-10-09.

## Decision

> Build change, 2026-12-04 ([DEC-0041](DEC-0041-peersynckit-shared-sync-package.md)): the tool is now an
> Xcode target, not a script with an input list. Its place, name and behaviour are the same.

- Ship `Contents/Helpers/mississipeerctl` inside the macOS app, arm64-only,
  built from the production configuration store, runtime validator and REST
  actor. No third-party CLI runtime is required. The app's build phase declares
  individual inputs in `Scripts/agent-cli-inputs.xcfilelist`; preserve Xcode's
  script sandbox. Sign and validate the executable with the app's release gates.
- Schema-1 JSON commands expose status, paged pending transfers, error codes
  and peer counts. `--path` resolves a working directory to its managed folder.
  Normal output uses local folder UUIDs and SHA-256 file/peer keys; never expose
  credentials, raw daemon errors, paths or full device IDs.
- Status and `revision` issue only read requests. `checkpoint` explicitly scans
  the named relative paths, including indexed deletions. It requires local and
  global indexed versions to match and verifies regular-file bytes using pinned
  v2.1.2 block hashes. Symlinks, special files, ignored/invalid records and
  unindexed bytes are refused. Directory/package revisions are deferred.
- A revision freezes the exact file vectors, deletion flags, sizes, block
  hashes/block counts, local engine identity, folder/root binding and chosen peer set.
  Use indexed block count to select the pinned algorithm's block size: the
  scanner may retain its previous size after resizing, and REST omits that size.
  With no `--peer`, capture all current sharing peers. A later revision is
  **superseded**, not implicitly accepted. Peer removal and folder repointing
  fail closed. New peers do not enlarge a previously captured peer set.
- `wait-until-synced` succeeds only for matching global revisions, matching
  local records and bytes, and every captured peer reporting non-temporary
  availability for those exact global records while connected and sharing the
  folder. This is Syncthing's completed-index acknowledgement, not application
  consumption, a signature, an fsync promise or stronger peer authentication.
  `--local-only` explicitly checks incoming local readiness without peer receipt.
  No-peer waits otherwise refuse vacuous success.
- Private tokens are content-addressed, versioned JSON under
  `Sync/AgentRevisions/`; refuse capture if this directory lies inside a synced
  root. A directory `flock` serializes cross-process publication and capacity
  checks. Directory
  mode is `0700`, file mode `0600`; atomic publication prevents partial reads.
  Refuse symlinks, tampering and unsupported schemas. Limit a token to 256 files
  and 1 MiB, and storage to 512 records; `forget-revision` removes only a token.
  Token paths/vectors stay private and are not diagnostic evidence.
- Pause/resume are explicit exceptions to observation-only access. Persist
  `isPaused` through `SyncConfigurationStore` before patching the daemon, then
  confirm its config. A failed/timed-out operation can retain requested intent;
  status distinguishes requested from observed pause. Pause survives CLI exit
  and needs explicit resume. It is a folder-wide setting, not an exclusive
  editing lease or filesystem lock; another user/agent can change it.
- Reuse the 5-second helper supervision interval for CLI polling. Default wait
  deadline is 300 seconds; pause/resume default to the existing 30-second REST
  deadline. Callers may choose a positive deadline up to 86400 seconds. A
  monotonic task-group deadline cancels in-flight networking and polling, rather
  than allowing a REST request to overrun it. Tests cover these choices.

## Limits

The CLI never starts or configures a standalone Syncthing and never creates,
enrolls, disconnects, deletes or repoints managed folders. It needs an already
running Mississipeer engine. No new manifest, pairing, configuration or SQLite
schema is introduced. The local private-token schema is independent of signed
payload compatibility. This interface is macOS-only; mobile agent controls,
HTTP/MCP access, workspace leases and cross-device token portability are deferred.

An acknowledgement is a point-in-time observation. An edit, peer disconnect,
other pause/resume or file replacement can follow it. It cannot make simultaneous
independent writes to a shared Git checkout safe. Physical LAN/relay, a signed
install and release-authority acceptance remain separate gates.

## Verification

`AgentSyncTests` checks parsing, content fingerprints, token safety, stale and
temporary acknowledgements, membership/root changes, deadline cancellation and
pause persistence. `Scripts/test-agent-cli.py` uses only disposable v2.1.2
loopback peers and private state roots. Exact results belong in
the evidence.
