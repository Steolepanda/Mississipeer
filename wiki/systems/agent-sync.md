# System: Local agent sync coordination

> Last reviewed: 2026-12-04 (holds and the Claude Code hook)

`AgentCLIMain` calls the actor-isolated `AgentSyncService`. It uses the same
`SyncConfigurationStore`, typed `SyncthingRESTClient`, and
`SyncthingServiceManager.runtime()` validation as the app (both from PeerSyncKit), with no helper-launch
side effect. The normal state root is Mississipeer's own `Sync/` directory.
Debug CLI builds alone accept `MISSISSIPEER_AGENT_SYNC_DIRECTORY` for private
integration state; Release ignores it.

## Source ownership

| Source | Responsibility |
| --- | --- |
| `AgentCLI/AgentCLIMain.swift` | CLI entry and redacted schema-1 JSON/exit contract |
| `Sync/Agents/AgentCLICommand.swift` | Strict option parsing, path/peer bounds and help |
| `Sync/Agents/AgentSyncService.swift` | Read observations, checkpoints, exact-revision waits, explicit pause/resume |
| `Shared/AgentHold.swift` | Hold list, expiry rules and the helper's `AgentHoldEnforcer` (DEC-0040) |
| `Sync/Agents/AgentSetupGuide.swift` | Claude Code hook settings and the `AGENT-SYNC.md` text |
| `Shared/AgentSyncRevision.swift` | Private token schema/storage and descriptor-based file-byte hashing; compiled by app/helper |
| `mississipeerctl` target in `Mississipeer.xcodeproj` | arm64-only tool built from production sources; the app target embeds and signs it |
| `Tests/AgentSyncTests.swift`, `Scripts/test-agent-cli.py` | Focused unit and disposable real-engine verification |

## Authority and observations

The daemon controls observations and peer completed-index availability. The
locked app configuration still controls folder intent. Every operation checks
that the daemon folder path/type/membership matches the managed record and
excludes the hidden control folder. CLI status has its own immutable, redacted
report; UI continues to observe the coordinator's single `SyncSnapshot`.
The CLI never reads a standalone Syncthing home or creates/enrolls folders.

Pending transfers use `/rest/db/need` with explicit 100-entry pages; errors
emit counts/codes, never daemon strings. Peer completion is informational.
Exact receipt uses `/rest/db/file` availability for the current global vector,
excluding temporary copies, plus connected and `remoteState == valid` checks.
Missing fields fail closed.

`checkpoint` submits explicitly named paths to the synchronous scan endpoint
and verifies local/global record equality and v2.1.2 block hashes against saved
bytes. `revision` only captures global records, allowing a wait for incoming
content. Roots and path components are opened with no-follow descriptors;
regular-file hashes check inode/size/mtime/ctime stability. Empty and multi-block
files follow upstream's hash-of-block-hashes algorithm. The indexed `numBlocks`
selects the block size, including a size retained after growth/shrink; the REST
API omits the size itself. Ignored/invalid records,
symlinks, special files and unindexed byte changes cannot be ready.

Tokens freeze exact records and the chosen current peers. Global-version change
is superseded; root/engine rebinding or removal of required peers invalidates
the wait. Success rechecks versions/context and local bytes after peer reads.
`--local-only` bypasses peer receipt explicitly. Observations do not create a
filesystem lease or prove fsync/application consumption.

## Holds (DEC-0040)

`hold` saves the hold, then pauses the engine folder and confirms it; a failure reports
`applied:false` with the key, and the helper applies the hold when it can. `release`
resumes a folder only when no hold is left and `isPaused` is false. Both re-check the list
after patching, because another agent can start in between, and the helper repairs
whatever is left on its next 5 s pass. The release is remembered in `resuming` until the
engine confirms it.

`handleHook` maps Claude Code events: `UserPromptSubmit` holds and clears an earlier
override, `PreToolUse` renews (or holds again if the turn carried on), `Stop` and
`SessionEnd` release. A session the owner overrode with **Sync Now** cannot hold again
through `PreToolUse`. The command is silent and always exits 0.

| Constant | Value |
| --- | --- |
| Hold lifetime without a renewal | 1,800 s |
| Hook renewal, at most every | 60 s |
| Quiet files needed after expiry | 120 s |
| Holds stored at once | 64 |

A newer or unreadable hold list holds nothing and is never overwritten. See
[DEC-0040](../decisions/DEC-0040-project-folders-and-agent-holds.md).

## Persistence and timing

Private schema-1 tokens are atomically published under `Sync/AgentRevisions/`;
their filenames are SHA-256 of sorted-key encoded contents. Modes are
directory `0700`, files `0600`, bounded to 512 tokens, 256 files/token and 1 MiB.
Capture rejects token storage inside a registered sync root; a directory
`flock` serializes publication/capacity checks across CLI processes.
Reject unsafe filenames, symlink/private-permission failures, unsupported schema
and mismatched digests. Forget deletes only a private token. No configuration,
SQLite, pairing or signed-manifest schema changes.

Pause/resume persists `isPaused` through `SyncConfigurationStore.update` before
the daemon patch, then validates observed pause. Failure can retain requested
intent; reports keep requested and actual separate. It is folder-wide and
persists until explicit resume. Existing coordinator/helper reconciliation
continues to treat that field as authoritative.

Polling is 5 seconds (existing supervision interval). Default wait deadline is
300 seconds; pause/resume default to existing 30-second REST timeout. Callers
may request positive deadlines up to 86400 seconds. A monotonic task-group
deadline cancels networking and sleeping. REST still uses its unchanged
30-second default. [DEC-0024](../decisions/DEC-0024-local-agent-sync-coordination.md)
records protocol, timing, privacy, persistence and packaging choices.

## Verification and limits

Unit tests cover argument rejection, disk fingerprints, peer availability,
revision changes during observation, no-peer/local-only behavior, incoming
readiness, deletion, root/membership changes, private tokens, redaction and
deadline/pause ordering. The private real-engine script checks receipt, stale
bytes/vectors, pause/resume, deletion and restart against two pinned loopback
peers, then stops only its own processes and removes scratch.

Commands and exact results are in the evidence.
Physical networking, signed install/release checks and mobile controls are
separate. See [the manual](../manual/agent-sync-cli.md) for the caller contract.
