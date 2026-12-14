---
id: DEC-0018
status: accepted
date: 2026-10-02
---

# DEC-0018 — Build the iOS feasibility harness from authenticated Syncthing source

> Since 2026-12-05 the harness, the Go bridge and their scripts live in PeerSyncKit, next to
> this repository ([DEC-0041](DEC-0041-peersynckit-shared-sync-package.md) step 6). The trust
> anchor, pins and checks below are unchanged. Paths below are as they were in Mississipeer.

## Context

DEC-0014 requires Syncthing v2.1.2 in-process on iPhone and iPad, built for both
arm64 device and arm64 Simulator. Upstream does not publish an iOS library or a
dedicated stable mobile embedding API. The public `lib/syncthing.App` lifecycle
is usable, while `App.Internals` is explicitly unstable. The v2.1.2 Git tag is
annotated but has no OpenPGP signature, so it cannot itself serve as a
signature-verified tag anchor.

## Decision

- Use the official `syncthing-source-v2.1.2.tar.gz` release asset as the source
  input. Verify its detached signature and the signed `sha256sum.txt.asc` with
  the DEC-0003 release-key fingerprint
  `FBA2 E162 F2F4 4657 B38F 0309 E566 5F9B D597 0C47`; verify the archive's
  full SHA-256 and its `RELEASE` marker (`v2.1.2`). The authenticated source
  archive is the trust anchor. The unsigned tag's resolved commit is recorded
  only as correlation metadata, not as authenticated evidence.
- Build a narrow, private Go-to-Objective-C bridge with the pinned gomobile
  module. It may use public `lib/syncthing.App` lifecycle calls and the
  minimum service/configuration initialization mirrored from the CLI. It must
  not import the CLI entry point, use `App.Internals`, call a process exit, or
  launch an automatic process restart. Revalidate this adapter whenever the
  pinned Syncthing source changes.
- The bridge is confined to an internal feasibility harness. It binds the
  REST API to loopback and authenticates with Syncthing's private API key. It
  disables browser launch, self-upgrade, anonymous usage reporting, crash
  reporting, and external discovery/relay/NAT in the local-only test mode.
  It does not add controls or sync capability to the shipping app.
- Pin the Go toolchain archive, gomobile module, each Go module graph, the
  release source digest, build tags, and arm64 device/Simulator targets in the
  harness. Disable caller-provided `GOENV`, `GOWORK`, and `GOFLAGS` so a saved
  environment, workspace replacement, or compiler overlay cannot redirect
  source selection; use `-mod=readonly` for locked build and test commands
  that support it. Test that an inherited missing workspace and invalid overlay
  are ignored. Go requires the target module to declare x/mobile for binding
  generation, so pin gomobile/gobind as Go tools in both the isolated tooling
  module and bridge module. Use the same compatible x/mobile revision in both
  and keep its selected x/mod, x/sync, x/sys, and x/tools versions aligned with
  authenticated Syncthing `go.mod`.
  Mirror the two module replacements from authenticated Syncthing `go.mod` in
  the bridge root, because Go does not inherit replacements through a module
  dependency. Re-extract source and Go from their verified archives for each
  build; verify the pinned module graphs before rebuilding the binding tools
  and bridge. Include Syncthing's MPL-2.0 licence with the harness. Do not
  modify the iOS archive allow-list until the verified framework is integrated
  into a shipping archive.
- The harness's REST requests have a tested five-second deadline. Its event
  probe sets an explicit three-second
  long-poll timeout, then validates a `ConfigSaved` event after subscribing and
  issuing a private config save. Cleanup waits for early services to terminate
  before releasing the process singleton or directory lock; it has no timeout
  that could permit overlap with a still-live service. These harness-only probe
  bounds do not change the production REST or event-loop timing rules. Run
  `App.Start`, `App.Stop`, and cleanup on a background executor; the public
  upstream API has no startup cancellation context, so this feasibility harness
  adds no arbitrary startup/stop deadline
  that could abandon an owned engine. This is an explicit remaining lifecycle
  constraint for the production adapter, not a shipping-app behavior claim.
- Exercise the actual iOS `URLSession` transport against the private
  `127.0.0.1` no-auth health endpoint, returning only HTTP success/failure to
  Swift. Scope the harness ATS exception to the `127.0.0.1` exception domain;
  do not enable arbitrary loads or broad local-network exceptions. The Swift
  request and resource deadlines are five seconds, with a 5.5-second outer wait.
- Provide an opt-in integration probe that starts one disposable Mac peer from
  the pinned vendored v2.1.2 binary and the in-process Simulator engine with
  separate private homes and one synthetic registered folder. Use direct
  `127.0.0.1` peer addresses with discovery, relays, and NAT disabled. Seed
  nested files from both peers, compare their SHA-256 values in both copies,
  stop both engines, relaunch their processes against the same private roots,
  verify device identity and file bytes persist, then wait for the folder index
  to become ready and transfer new files again. This checks index readiness
  after relaunch; it does not claim an index record survived without rescanning.
  In this disposable probe only, use a 1-second rescan interval and 0.25-second
  filesystem-watcher delay so nested file changes are observed promptly. The
  ordinary engine start path keeps Syncthing's established folder defaults and
  does not use these probe values. The private probe's transfer-readiness
  deadline is 240 seconds per phase; it is a test bound and does not set a
  production sync timing policy. Full device IDs needed by the probe stay in
  mode-0600 private control/result files and never appear in UI diagnostics,
  logs, or evidence.

## Consequences

- The release-key policy remains unchanged. The source asset's GPG signatures
  authenticate the exact archive and its v2.1.2 release marker; the unsigned
  Git tag is not described as signed.
- The adapter is Mississipeer's responsibility because upstream does not
  promise a stable iOS embedding surface. Production lifecycle, store reuse,
  and production transfer remain separate gates; the private Simulator probe
  does not establish physical-device, LAN, relay, suspension, or App Store
  behavior.
- The bridge module includes x/mobile's tool dependency so gomobile can bind the
  target module. The selected base runtime versions and x/mobile's added
  x/mod/x/sync/x/sys/x/tools versions must remain equal to those in the
  authenticated Syncthing v2.1.2 module graph. A bridge-root `go list -deps`
  is a pre-binding package graph; generated gomobile binding and sequence glue
  may use x/mobile runtime packages. Evidence records the graph's scope and
  pinned tool/module inputs without claiming those runtime packages are absent.
- The feasibility harness must never share configuration, database, identity,
  or folders with a standalone Syncthing installation. Diagnostic output may
  report only redacted status and measured version, never paths, API keys, or
  full Syncthing IDs.
- The scoped ATS exception and URLSession health probe exist only in the private
  feasibility harness; the shipping app's networking policy is unchanged.
