---
id: DEC-0020
status: accepted
date: 2026-10-03
---

# DEC-0020 — Own the iOS Syncthing runtime and its private state on the device

> Amended by [DEC-0021](DEC-0021-ios-foreground-lifecycle-and-container-paths.md):
> the engine stops when the app moves to the **background**, not when it becomes
> inactive, and the lease expiration handler ends its task synchronously.

## Context

DEC-0014 selects Syncthing as an in-process full peer on iPhone and iPad. The
authenticated, pinned v2.1.2 bridge has no cancellable `App.Start` or `App.Stop`
API, and its public lifecycle can return asynchronously after Go services have
started or stopped. A production adapter therefore needs explicit ownership,
scene transitions, credential persistence, and storage-recovery rules before
any pairing or library-acquisition controls are exposed.

## Decision

- One `EmbeddedSyncthingRuntimeManager` actor owns at most one embedded App.
  The gomobile object is touched on a private serial executor; `Start`, `Stop`,
  readiness probes, and running probes never block the main actor. A
  non-cancellable reconciliation operation serializes Start and Stop and
  rechecks the desired intent after every suspension. A successful or partial
  late Start remains owned until Stop completes. A Go App that exits
  unexpectedly also remains owned until explicit cleanup. A failed Stop retains
  ownership and prevents replacement.
- The app-wide aggregated scene phase is delivered initially and on change.
  iOS starts or resumes the engine only while enabled and active. When inactive
  or disabled, the coordinator first invalidates and drains the event source,
  resets its event cursor, and then reconciles the engine to Stopped. Snapshot
  and event-source generations reject stale REST results and events from older
  scene intents. This is foreground sync with only the operating system's
  available shutdown allowance; it is not continuous background sync.
- On inactive intent while reconciliation is in flight, request a UIKit
  background-task lease before joining a potentially held Start. The lease is
  only for bounded shutdown. Completion and OS expiration end it idempotently;
  expiration never cancels reconciliation, releases the Go handle, or permits
  an overlapping replacement. No audio or background-mode keepalive is used.
- The GUI API key is generated once and stored in the shared Keychain group with
  `AfterFirstUnlockThisDeviceOnly` accessibility. The Go production entry point
  receives the key directly, binds only its GUI API to `127.0.0.1`, and measures
  authenticated v2.1.2 readiness using the established 30-second REST
  deadline. It disables browser launch, automatic upgrades, usage reporting,
  and crash reporting. Syncthing's normal peer-network configuration remains
  intact; discovery and LAN capability still require separate physical and
  signing verification.
- The only backup-excluded path is
  `Application Support/Mississipeer/EmbeddedSyncthingMobile`, the private
  Syncthing certificate, configuration, database, and index home. Its owned
  directories are mode `0700` and protected until first user authentication.
  The `Application Support` parent, `Application Support/Mississipeer`, shared
  app configuration, selection and user-intent stores, playback/history data,
  and source/user-content roots remain backup-eligible. This prevents a
  restored private peer identity from silently claiming authority on another
  device while preserving app intent and user content for explicit recovery.
- Create a Syncthing TLS identity only in a genuinely empty private home: both
  certificate files must be absent, the config directory must have no prior
  state, and the data directory may contain only its newly acquired lock file.
  A partial/corrupt pair or missing identity in a previously used home fails
  closed without rewriting configuration or database bytes. The user must
  recover explicitly rather than silently receive a new peer identity.
- Resolve the trusted Application Support base once and create/check each owned
  directory component without following symlinks. Missing Application Support,
  unsafe components, or a symlinked owned ancestor fail closed before writes.
- Keep raw typed REST errors internal. Coordinator snapshots, folder health,
  and pending-operation summaries publish fixed safe messages, including when
  old persisted errors contain paths, addresses, credentials, or full IDs.
- Pairing, library acquisition/import, and folder controls remain hidden on
  iPhone and iPad until their later implementation milestone. Settings may
  describe the engine integration as under development, but may not imply that
  pairing is already available.

## Consequences

- Inactive/disabled cleanup can continue after UIKit's shutdown allowance
  expires. UI state may say that the engine is stopping or unavailable while
  the actor still retains its owner; it must not permit a second App to start.
- Excluding only the private Syncthing home means a device restore does not
  clone this peer's TLS identity or engine database. Shared app intent and user
  sources remain available for a later explicit enrollment/recovery flow; they
  do not by themselves restore trusted peer authority.
- Physical-device behavior across suspension, default local-network discovery,
  multicast entitlement/privacy prompts, LAN and relay transfers, and App Store
  signing are separate acceptance gates. Simulator and host checks do not close
  those gates.
- The upstream embedding surface remains a maintained adapter. Revalidate the
  adapter, lifecycle, storage, and ownership contracts whenever the pinned
  Syncthing source changes.
