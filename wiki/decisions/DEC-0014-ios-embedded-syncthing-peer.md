---
id: DEC-0014
status: accepted
date: 2026-09-28
---

# DEC-0014 — iPhone and iPad run Syncthing in-process as full sync peers

## Context

`AGENTS.md` said iOS "must not embed the helper or Syncthing". The roadmap
planned for iOS to download media from an authenticated HTTPS gateway on a Home
Hub Mac instead (old Phase 3). That model makes every phone depend on one
particular Mac and needs its own remote-reachability work outside the home. It
also does not behave like Resilio, where a phone syncs with whichever peer is
online.

An App Store app can embed Syncthing: Möbius Sync ships Syncthing compiled as a
library inside an iOS app. That is the approach the owner chose.

## Decision

- The iOS/iPadOS app embeds the pinned Syncthing version as an in-process
  library and joins folders as an ordinary peer, using the same trust layer
  (installation identity, pairing, share invites, signed manifests) as macOS.
- iOS still never embeds the macOS helper or an `SMAppService` login item;
  those are macOS mechanisms. On iOS the app process owns the daemon lifecycle.
- The Home Hub HTTPS gateway is no longer the iOS delivery path.
- Selective sync is the default on iOS as on every platform
  ([DEC-0015](DEC-0015-selective-sync-default.md)).

## Open points the feasibility spike must settle

The first iOS milestone is a spike that proves, on a real device, that:

1. Syncthing v2.1.2 can be built for iOS arm64 (device) and arm64 Simulator from
   official release source authenticated with the release-key fingerprint in
   [DEC-0003](DEC-0003-pinned-syncthing.md). The Git tag is unsigned;
   [DEC-0018](DEC-0018-ios-syncthing-source-and-harness.md) records the signed
   source-archive trust anchor and isolated harness. There is no official iOS
   binary, so the macOS bootstrap cannot be reused as-is.
2. The embedded daemon's REST and event API is reachable from the app on
   loopback only, with an API key, so `SyncthingRESTClient` and the coordinator
   can be reused.
3. A folder syncs with a Mac running the Local Test build, over LAN and over a
   relay.
4. Behaviour across foreground, background, suspension, and relaunch is
   understood well enough to describe honestly.

## Consequences

- `AGENTS.md` platform and third-party rules change to allow this. The
  "do not present a control that cannot work" rule still applies until each iOS
  capability actually works.
- iOS sync runs while the app is active and during whatever short background
  time iOS grants. It must never be described as continuous background sync.
  Resilio on iOS has the same limitation.
- The iOS Syncthing build needs its own reproducible, verified pipeline and an
  MPL-2.0 notice in the app. Syncthing's updater stays disabled; upgrades ship
  as App Store updates.
- `BackgroundDownloadManager`, `MockMediaGateway`, and the related scaffolding
  must be re-justified or removed once the iOS peer path exists.
- A change to this record's approach needs a new decision record.
