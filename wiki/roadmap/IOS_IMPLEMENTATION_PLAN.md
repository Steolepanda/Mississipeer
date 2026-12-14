# iPhone and iPad implementation plan

> Drafted: 2026-10-02. Status: implementation underway; individual gates below
> distinguish verified source work from pending device and release acceptance.
> Scope: one universal iOS/iPadOS 17+ app, following
> [DEC-0013](../decisions/DEC-0013-v1-resilio-parity-and-player.md),
> [DEC-0014](../decisions/DEC-0014-ios-embedded-syncthing-peer.md), and
> [DEC-0015](../decisions/DEC-0015-selective-sync-default.md).

The goal is to replace Resilio on both devices: join a shared folder, browse its
contents, keep selected files offline, exchange changes with any available
authorized peer, and use the built-in player. A Mac is a peer, not a mandatory
hub. iPhone and iPad share the engine, stores, models, and media services, with
navigation adapted to the available width.

## Starting point, verified against the working tree

The current app target and test target support iPhone and iPad, with iOS 17 as
the deployment minimum. Existing evidence records device and Simulator builds;
those builds were not repeated for this planning pass.

| Area | Exists now | Work required |
| --- | --- | --- |
| App shell | iOS tab navigation, Library, Player, Preferences | Working mobile setup, folder actions, adaptive iPad navigation |
| Sync | Shared REST client, coordinator, identity/configuration, trust decoders | Embedded engine, mobile lifecycle, mobile folder operations |
| Runtime | Mac login-item manager; iOS reports unavailable | Actor-owned in-process runtime, authenticated loopback REST |
| Helper duties | Mac publishes manifests and processes share enrollment | Reusable duties owned by the iOS app while it runs |
| Storage/index | SQLite, scanners, per-device playback state | Managed mobile roots, completed-download indexing; iOS monitor is currently a no-op |
| Acquisition | None on iOS; Mac accepts entire folders | Shared selective catalogue, download selection, local-copy removal |
| Media | AVPlayer, session queue, native AVKit/Quick Look, iOS audio session, per-device mixed playlists and player controls | Physical acceptance, acquired iOS content, codec research |
| Packaging | iOS validator rejects helper and every Syncthing-named artifact | Validate the allowed embedded library while still rejecting Mac components |

Relevant source owners are `App/AppContainer.swift`, `App/RootView.swift`,
`Sync/Syncthing/`, `SyncAgent/SyncAgentMain.swift`, `Shared/`,
`Core/Persistence/`, `Media/`, `Features/`, and `Scripts/`, all under
`Mississipeer/`. The detailed ownership and paired records are in
[the project map](../PROJECT_MAP.md).

## Milestones and dependencies

| Order | Milestone | Depends on | Exit gate |
| --- | --- | --- | --- |
| 1 | Prove the embedded Syncthing build | Current source baseline | Real-device LAN and relay transfer, safe lifecycle, verified source provenance |
| 2 | Build the production mobile runtime | 1 | Shared coordinator/trust duties work without the Mac helper |
| 3 | Build shared selective sync and catalogue | 1; integrated with 2 | Browse ignored files; selecting/removing copies never deletes peer data |
| 4 | Enable mobile pairing and folder workflows | 2 + 3 | Both devices join, share, sync, and retain offline content |
| 5 | Complete iPhone and iPad interaction | 4 | Compact and regular layouts pass device/accessibility acceptance |
| 6 | Complete the mobile player and remaining V1 media work | 4; shared media work can start earlier | Required media kinds, persistent local playlists, native controls accepted |
| 7 | Harden and distribute through TestFlight/App Store | 5 + 6 | Automated, physical, and distribution gates separately recorded |

Milestone 4 is the first useful sync alpha; it is not the full V1 release.
Milestone 6 includes shared V1 player work that also benefits Mac. The global
[V1 checklist](ROADMAP.md) remains the release scope.

## 1. Embedded-engine feasibility spike

Keep this change small: an internal harness, one disposable test folder, and
one Mac peer. Do not expose unfinished folder controls in the shipping UI.

The isolated harness has passed the authenticated-source build, ten host
tests, arm64 device/Simulator links, and executable iPhone Simulator
lifecycle/REST/events/URLSession/restart gate. The
dated evidence records those
results. Bidirectional private Simulator↔Mac transfers and full process relaunch
also passed on iPhone and iPad Simulators, including nested hashes, stable
identities, ready folders after restart, and new transfers. Production runtime
integration is next; this does not complete the physical exit criteria below.

- Authenticate the pinned upstream `v2.1.2` source using the release-key
  requirements in [DEC-0003](../decisions/DEC-0003-pinned-syncthing.md).
  Establish whether the official signatures authenticate the source needed for
  an iOS build; verifying a Mac binary alone does not authenticate that source.
  If this chain cannot be established, record the blocker and resolve it with a
  decision record before using another provenance scheme.
  [DEC-0018](../decisions/DEC-0018-ios-syncthing-source-and-harness.md) now records
  the signed official source-archive chain; the Git tag is unsigned.
- Pin Go, binding tools, dependencies, and local patches. Evaluate a small
  Go-to-Swift binding or C bridge, then package device arm64 and Simulator arm64
  slices as an XCFramework. Record the command, source revision, dependency
  hashes, build metadata, and measured runtime version. Do not assume upstream
  supplies a supported mobile embedding API.
- Prove start, readiness, cancellation/stop, suspension/relaunch recovery, and
  restart behavior within one app process. A fatal engine error must not invoke
  process exit or corrupt the stores; report any embedding limitation.
- Bind the REST/event interface to loopback with an API key, and prove that
  requests without the key are rejected. Disable updater, browser launch,
  automatic process restart, and anonymous usage reporting.
- Transfer in both directions with the Mac over LAN and a confirmed relay.
  Compare file hashes and verify persisted Syncthing and installation identities
  after relaunch. Record what stops during backgrounding and suspension.
- Audit actual UDP broadcast/multicast discovery on a physical device and the
  signing capabilities it needs. Local-network permission text alone is not
  sufficient for multicast/broadcast on iOS; Bonjour declarations apply only if
  Bonjour is actually used. See [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).
  The pinned engine's default local discovery constructs UDP broadcast and
  multicast beacons. The current iOS entitlements contain only the shared
  Keychain group; the distribution gate must establish the multicast capability
  and provisioned entitlement before claiming that discovery works. Simulator
  does not exercise local-network privacy. Test permission denial, subsequent
  approval, and foreground retry on physical iPhone and iPad.
- When the library first enters an iOS archive, revise
  `Scripts/validate-ios-archive.sh` with positive/negative coverage: allow only
  the verified embedded library, reject the Mac helper and standalone daemon,
  retain arm64 device/signature checks, and check licence/provenance/version.

**Exit:** source pipeline and arm64 Simulator work are reproducible, and the
four DEC-0014 open points have physical evidence. App Store acceptance remains
unproven. If embedding or provenance fails, resolve that finding before the
production mobile sync implementation proceeds.

## 2. Runtime, lifecycle, and shared trust duties

- Inject a platform runtime through `AppContainer`. Preserve Mac
  `SMAppService` supervision; add an iOS actor that owns the embedded engine.
  Reuse or carefully generalize `BackgroundSyncServiceManaging` so the
  coordinator can obtain readiness and runtime credentials without requiring
  Mac heartbeat files or login-item approval on iOS.
- Keep one immutable `SyncSnapshot` stream as the UI boundary. Expose actual
  mobile runtime state and distinguish user intent from OS suspension. Replace
  Mac-only error/approval language only where the mobile implementation works.
- Connect scene lifecycle to runtime activation, cancellation, and reconciliation.
  End expiring background tasks promptly; preserve partial transfers and cursor
  reset behavior on engine restart. Synchronization is foreground-first, with
  only the additional execution time the OS grants. Apple may expire that time
  or terminate the app ([background time documentation](https://developer.apple.com/documentation/uikit/uiapplication/backgroundtimeremaining)).
- Move reusable manifest publication and share-enrollment work from the helper
  into `Shared/`, retaining its format, monotonic/replay state, expiry,
  provisional-device bounds, and rejection paths. Keep separate Mac and iOS
  lifecycle owners. A phone must also be able to serve a folder and enroll a
  recipient while active.
- Preserve Keychain Ed25519 identity and private Syncthing credentials, with
  protected storage and redacted errors. Test locked-device access and first
  unlock behavior; keep the existing cross-process configuration lock even on
  the app-only path.
- Remove or re-justify old gateway/download scaffolding after the peer path
  replaces its dependencies. Syncthing owns file transport; the UI's download
  state must come from that transport.

**Exit:** repeated scene transitions do not start duplicate engines/event loops;
trust and manifests interoperate with Mac; failure/relaunch preserves identity,
folders, transfer progress, index, and playback data. Preserve established
timing constants; any new scheduling policy needs a decision and a test.

## 3. Storage, selective sync, and the online catalogue

This is shared Mac/mobile work under DEC-0015. Resolve the open points with the
real pinned engine before promising a browse/download experience.

Private probes have rejected raw unignore (an empty-version deletion reaches
the peer) and whole-folder reset (retained causal index history is discarded).
No production eviction policy is accepted. The corrected private six-test
aggregate passed a per-file cache metadata operation across all three modes,
preserving retained history and source data. Integrate that candidate only with
durable recovery, owned stop barriers, safe file removal, and authenticated
metadata-helper packaging; the private prototype is not a production path.

- Complete the evidence for `/rest/db/browse` returning peer files ignored
  locally. Private probes observed this behavior, but a depth limit does not
  paginate breadth: the pinned endpoint walks the global file set. Measure
  large-catalogue cost and add bounded presentation, caching, and cancellation
  ([Syncthing browse API](https://docs.syncthing.net/rest/db-browse-get.html)).
  If inadequate, design a private, authorized catalogue in a new decision.
  Do not add filenames/paths to existing signed status manifests.
- Verify file prioritization and explicitly test a policy for folder priority;
  the documented API prioritizes a file
  ([Syncthing priority API](https://docs.syncthing.net/rest/db-prio-post.html)).
- Decide mobile folder placement, backup exclusion for reproducible content,
  file protection, and root resolution across container relocation/updates.
  The proposed first implementation uses app-managed sandbox roots for incoming
  shares; confirm this storage convention in a decision before implementing it.
  A Files import must register a sync folder before indexing and leave the
  original source intact; no local-only ingestion path is introduced.
- Persist selection/keep-offline state separately from folder mode and playback
  history. Any new schema gets migrations, a version bump, and newer-schema
  refusal. Keep registration and folder-ID/path safety checks.
- Add a catalogue model for both local and online-only entries; preserve media
  IDs and resume records when a local copy is removed. Index completed files
  from Syncthing events and reconcile on foreground/explicit refresh, since the
  current iOS filesystem monitor does nothing. Exclude partial files.
- Default incoming folders to selective; provide explicit Keep Everything,
  Download, Keep Offline, and Remove Local Copy actions. Playback of an
  online-only item first downloads it; a peer going offline shows waiting.
- Make local-copy removal fail closed: durably apply exclusion and prove it is
  active before removing a managed downloaded copy. Cover crashes between
  steps, active playback, reselection, and concurrent remote changes. Local
  removal must never become a deletion on another peer. Never evict a user's
  original source files as a cache.
- Include peer-generated tiny video previews independent of full-movie
  selection, as required by [DEC-0016](../decisions/DEC-0016-optional-video-previews.md).
  Decide authorized transport/integrity and cache invalidation separately;
  retain current size limits, opt-ins, and offline cached-preview behavior.

**Exit:** a two-peer integration suite proves full browsing, correct item states,
priority, download/offline persistence, and zero remote deletions during local
eviction/ignore changes, including restart and mode variations. Test a large
catalogue, low disk space, unsafe paths, and unavailable peers.

## 4. Pairing, sharing, and folder operations on both devices

- Add mobile setup to start the runtime, explain local-network access, pair or
  enter a share, and retry failures. Request camera permission when scanning;
  always offer pasted codes. Handle denied camera/network permission and
  unavailable hardware without dead-end controls.
- Implement camera QR decoding and route both `mississipeer://pair` and
  `mississipeer://share` links through the existing validated payload paths.
  Keep self-pairing, conflicting identity, invalid/expired invites, replayed
  proofs, and unsafe folder-ID/path rejection. Do not claim peer identity is
  authenticated beyond the existing trust model.
- Replace the Mac-only guards on accept/join/source-share flows with supported
  platform storage/runtime behavior. Mobile destination selection chooses a
  managed root; it does not reuse the Mac arbitrary-path picker blindly.
- Support pending offers, read-only/read-write shares, explicit mode changes,
  pause/rescan/disconnect, retry/cancel, and source enrollment/revocation.
  Disconnect retains files/index/resume, while hiding browsing/playback for that
  disconnected root. Reconnect reuses history.
- Show per-item on-device, online-only, downloading, and waiting states; folder
  progress, storage usage, conflicts, and redacted diagnostics. Keep sharing
  folder by folder; device pairing does not auto-share all folders.

**Exit:** iPhone↔Mac, iPad↔Mac, and iPhone↔iPad work over appropriate LAN/relay
scenarios. Prove the phone/tablet can exchange files without a Mac online,
including a locally originated registered source folder, signed share enrollment,
and reconnection after suspension. Test both read-only and read-write policy.

## 5. iPhone and iPad UX

Use the same feature models; select navigation by available width, including a
compact iPad window, rather than by device name alone.

| iPhone / compact width | iPad / regular width |
| --- | --- |
| Sync, Player, Preferences tabs with navigation stacks | Adaptive sidebar with folder/library detail and persistent selection |
| Folder actions and pairing in sheets; reachable download/offline actions | Inspector/detail actions, roomy catalogue and queue |
| Mini-player and full-screen native video; portrait/landscape | Resizable player, landscape, multitasking and PiP |
| Long-press previews, Dynamic Type, VoiceOver | Touch, keyboard/trackpad, VoiceOver, narrow-window fallback |

**Exit:** both physical devices complete setup→join→browse→download→play→remove
local copy. Rotation/window resizing preserves navigation and playback; large
text, light/dark appearance, camera failures, and accessibility are accepted.

## 6. Player and remaining V1 media features

The shared player source foundation is implemented under
[DEC-0019](../decisions/DEC-0019-device-local-playlists-and-media-controls.md):
per-device mixed playlists preserve occurrence IDs and resume history;
audio/video and Quick Look/native viewer routing share playlist traversal;
chapter navigation, persisted playback speed, skip, sleep timer, image
slideshow, Now Playing metadata/remote commands, interruption, and route-change
policies are wired and covered by macOS tests. These playlists and positions do
not synchronize across devices.

- Validate acquired local audio/video with existing AVPlayer, queue,
  shuffle/repeat, checkpoints, AirPlay/PiP, embedded subtitles/audio tracks,
  Quick Look PDF/images/documents, and USDZ/AR on suitable devices.
- Verify Now Playing/lock-screen/Control Center behavior, interruption and
  route changes, and real background audio on iPhone and iPad. The audio
  background mode serves playback and is not a sync keepalive. Apple's
  background services must serve their intended purpose
  ([review guideline 2.5.4](https://developer.apple.com/app-store/review/guidelines/#software-requirements)).
- Exercise the media controls with acquired iOS content after the embedded peer
  and acquisition milestones land. No iOS local-only library or ingestion UI is
  introduced by the shared player work.
- Resolve the unsupported-codec engine decision with evidence for the owner's
  actual formats, bundle size, licensing, and iOS behavior. Native AVFoundation
  remains the current boundary; alternate support is not present.

**Exit:** the required V1 media corpus and player checklist pass on iPhone and
iPad. Physical AirPlay/PiP/AR/track/background-audio results are recorded apart
from automated tests. Cross-device resume and playlist sync remain V2.

## 7. Hardening, TestFlight, and App Store gates

- Exercise large transfers/catalogues, bounded memory/CPU, disk exhaustion,
  thermal/battery behavior, permission denial, network switching, IPv6-only
  connectivity, peer loss, suspension/force quit, update/relaunch, and recovery.
  Restore intent rather than silently forgetting folders or downloads.
- Run the established Mac regression tests and both mobile builds after shared
  changes. Run shared and mobile-specific tests on an installed iPhone and iPad
  Simulator destination; do not equate Simulator checks with physical behavior.
- Produce a signed iOS archive with verified embedded-engine provenance,
  arm64 device architecture, no Mac components, appropriate entitlements and
  third-party notices, privacy disclosures, icons, and permission explanations.
- Distribute a concrete beta through TestFlight once signing/App Store Connect
  access is available. Provide review instructions and a working test-sharing
  scenario. Record App Store validation/review separately from local builds.
- Update current state, changelog, affected system/manual pages, architecture,
  decisions/registry, source map, release runbook, and dated evidence with each
  implementation milestone. Only mark roadmap features built after their gates.

**Exit:** the owner can use both devices for the replacement workflow; the full
V1 checklist and separate Mac release gates are satisfied before calling the
whole product V1. Store submission and approval are distinct milestones.

## Verification commands for implementation sessions

The established commands below run from `Mississipeer/`; the documentation
check runs from the repository root. Record exact destinations and results in
`wiki/evidence/`, following [the verification workflow](../../docs/verification/README.md).

```sh
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
Scripts/test-real-syncthing.sh
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

For mobile tests, discover installed destinations with `xcodebuild
-showdestinations`, then use `test -destination 'platform=iOS Simulator,id=…'`
for an iPhone and an iPad. Add opt-in embedded-engine integration coverage as
the harness lands; the existing real-daemon script covers Mac only.

```sh
python3 scripts/verify-docs --strict
```

The documented direct `scripts/verify-docs` command currently fails because the
working-tree file is not executable. Invoking its Python interpreter runs the
same gate without changing pre-existing script permissions.

## Prerequisites, deferrals, and immediate next action

- Physical acceptance needs a real iPhone, a real iPad, a test Mac, non-sensitive
  test data, and LAN plus independent-network relay scenarios. Development
  signing is needed for devices; distribution credentials are needed only for
  the later TestFlight/App Store gate. A missing multicast capability, if needed,
  must be resolved or an explicit discovery alternative designed.
- Before implementation, review and stabilize the existing uncommitted Mac and
  player work as the baseline. Preserve it; this plan does not authorize a reset
  or silently include unrelated changes in an implementation commit.
- File Provider placeholders, camera backup, archive/version history,
  encrypted-peer folders, cross-device resume, and playlist sync stay after V1.
  The old mandatory Home Hub gateway is not the iOS path.
- Continue milestone 2 with production runtime ownership, scene lifecycle,
  and shared manifest/enrollment duties after the accepted private Simulator
  transfer gate. The selective-sync negative evidence and private six-test
  per-file metadata gate have passed; build its durable journal, file safety,
  owned runtime barriers, and maintained helper packaging in parallel.
  Estimate the remaining
  calendar schedule after lifecycle and selective-catalogue unknowns are measured.
  Production embedded sync and physical mobile acceptance have not passed.
