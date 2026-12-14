# Sync coordination for coding agents (macOS)

The Mac app includes `Contents/Helpers/mississipeerctl`. Use its absolute path
or add a shell alias. The CLI requires Mississipeer to be open, or its background
sync helper to be running. It never starts an engine itself.

```sh
ctl=/Applications/Mississipeer.app/Contents/Helpers/mississipeerctl
"$ctl" status --path "$PWD"
"$ctl" status --path "$PWD" --file Sources/App.swift --page 1
```

Every command emits one schema-1 JSON object to stdout; `help` prints usage.
`--json` is accepted for compatibility. `--folder UUID` and `--path PATH` are
mutually exclusive. `--path` can name the synced root or a path beneath it;
`--file` always names a path **relative to the synced root**, not to that
working directory. Status without a selection lists all managed local folders.

## Status and readiness

Status shows requested/observed pause separately, engine state, pending file and
byte counts, error counts/codes, a page of transfers with downloading/queued/
pending phases, and each sharing peer's connection/completion/pending counts.
Transfers expose hashed file keys rather than paths. A file query reports its
indexed revision, local-index equality and peer availability. Neither index
equality nor folder completion alone proves that saved bytes have arrived.
File acknowledgements exclude offline, paused and non-sharing peers.

File and peer keys are SHA-256 values; folder selection uses this installation's
local UUID. No credentials, raw errors, paths or full device IDs are emitted.
When status says `unavailable`, wait for the app/engine to start or resolve its
reported state. An observational status command still exits 0 when reporting
an unavailable engine; the `service`/folder fields describe its health.

## Wait for your saved changes

After saving, capture the explicit change set. Repeat `--file` for each created,
edited or deleted regular file; deletions must already have an index history.

```sh
receipt=$("$ctl" checkpoint --path "$PWD" \
  --file Sources/App.swift --file Tests/AppTests.swift) || exit $?
revision=$(printf '%s' "$receipt" | jq -r '.revision')
"$ctl" wait-until-synced --revision "$revision" --timeout 300
```

`jq` is used only in this shell example; the CLI itself has no such dependency.
Agents can parse JSON directly. `checkpoint` scans these paths, checks the local
and global index and actual bytes, then returns a private revision key. To
limit receipt to chosen peers, repeat `--peer KEY` using keys from status;
otherwise all current sharing peers are captured.

Success means these exact revisions are still global, local bytes match, and
all captured peers have reported completed non-temporary copies while connected
and sharing. Temporary downloads, offline/paused peers and a folder showing
100% cannot substitute for this acknowledgement. The command does not require
unrelated later transfers to finish. A changed global revision exits 4; inspect
the new state and deliberately capture a new revision rather than treating the
old change as delivered. A same-size edit with its timestamp restored is also
detected by hashing actual bytes.

To wait for incoming indexed changes, use `revision` instead of `checkpoint`;
it observes the global index without scanning local files. Then use
`wait-until-synced --revision KEY --local-only` to require local index and bytes
only. An entirely unindexed new path cannot supply a revision yet; inspect
status again after its catalogue arrives. A normal peer wait with no peers
fails instead of succeeding vacuously.

Tokens survive CLI and engine restarts on this Mac, but cannot move to a
different installation or a repointed folder. Private records are `0600` under
`Sync/AgentRevisions/` in a `0700` directory; never attach them as evidence or put
them into a shared workspace. Storage is limited to 512 records; each captures
at most 256 files and 1 MiB. Remove an obsolete token with:

```sh
"$ctl" forget-revision --revision "$revision"
```

## Hold a folder while you work

```sh
"$ctl" hold --path "$PWD" --agent "My agent"
# {"applied":true,"expiresAt":"…","folder":"…","hold":"KEY","schemaVersion":1}
"$ctl" renew --hold KEY      # at least every 30 minutes
"$ctl" release --hold KEY
```

Start work only on `applied:true`. Otherwise the hold is saved and Mississipeer applies it
when it can, and the command exits non-zero. Several agents can hold one folder; it syncs
again after the last release. A release never resumes a folder the owner paused. `--hold`
lets a caller choose the key (letters, digits, `.`, `_`, `-`).

A hold not renewed for 30 minutes expires, and the folder resumes after 2 quiet minutes.
`renew` then exits 4 with `holdNotFound`. It does the same after the owner chose
**Sync Now**; do not take a new hold for the same work without asking.

Release before `checkpoint` or `wait-until-synced`, which need a running folder.

### Claude Code

In the app, **Project Settings… → Copy Hooks** copies a `hooks` block for
`~/.claude/settings.json`. If that file already has hooks, merge the entries. The hooks
run `mississipeerctl claude-hook`, which holds the folder when you send a prompt, renews
while tools run, and releases when the turn or session ends. It does nothing outside
synced folders, and it never blocks Claude Code or adds to the conversation. If you
interrupt a turn, the hold lasts until your next turn ends, or until it expires.

## Pause before editing

```sh
"$ctl" pause --path "$PWD" --timeout 30
# Continue only after success with applied:true.
# Make and save edits; then explicitly resume.
"$ctl" resume --path "$PWD" --timeout 30
```

Pause/resume writes existing managed-folder intent through the locked
configuration store and confirms the daemon's configuration. Pause is for the
whole folder, persists after the CLI exits, and needs explicit resume. If the
operation fails or times out, intent may still be saved: inspect
`pauseRequested` and `paused` before proceeding. No failure reports `applied:true`.
Resume before checkpointing or waiting for transfer.

Prefer `hold`: it ends by itself if you crash. While another agent holds the folder,
`resume` exits 3 with `folderHeld`.

This is a sync setting, not an editing lock. Another user or agent can resume
it, and processes already writing files are outside its control. Use separate
Git worktrees and ordinary collaboration rules for concurrent edits. A sync
acknowledgement is a point-in-time index report, not peer application consumption
or a durability guarantee.

## Exit contract

| Exit | Meaning |
| --- | --- |
| 0 | Successful command (inspect health fields for status) |
| 2 | Deadline expired; no sync-success claim |
| 3 | Engine unavailable, folder held by another agent, folder error, changed binding/membership or no peers |
| 4 | Unknown or ended hold, superseded revision, or saved bytes differ from the index |
| 5 | Invalid/private token or unsafe path |
| 64 | Invalid command/options |
| 130 | Cooperative cancellation; normal shell signals retain shell signal semantics |

Default wait is 300 seconds; pause/resume default to 30. Positive deadlines up
to 86400 seconds are accepted. Polling uses the existing 5-second helper
interval and an overall monotonic deadline cancels in-flight requests. Folder
errors fail closed; peer/network waiting does not report success.

The CLI is macOS-only. HTTP/MCP access, directory/package revisions, mobile controls and cross-device token portability are deferred.
See [DEC-0024](../decisions/DEC-0024-local-agent-sync-coordination.md),
[DEC-0040](../decisions/DEC-0040-project-folders-and-agent-holds.md),
[the system page](../systems/agent-sync.md) and
verification evidence.
