# Phase 2 Physical Validation

Use the exact stapled Release build validated by `Scripts/validate-release.sh`. Run in disposable test accounts and record only sanitized evidence. Never attach `runtime.json`, `configuration.json`, API keys, Keychain exports, absolute library paths, serial numbers, or full Syncthing device IDs.

For every scenario, use Settings > Developer Diagnostics > **Copy Redacted Diagnostics** before the action and after the expected state is reached. Save those text reports beside screenshots and hashes; the report deliberately omits paths, keys, raw errors, and full device identifiers.

An ad-hoc Local Test package from `Scripts/build-local-test-zip.sh` may be used for early functional passes. Mark its evidence **LOCAL TEST — NOT RELEASE EVIDENCE**. Build it immediately before the run: any ZIP older than the current source tests code that no longer exists. Every scenario must still be repeated with the exact Developer ID-signed, notarized, stapled Release build before Phase 2 closes.

## Testbed

- [ ] Build: version ______ / build ______ / SHA-256 ______
- [ ] M2 Max, Sequoia: Home Hub and build/sign machine
- [ ] MacBook Air, Ventura: oldest-supported peer and login-persistence machine
- [ ] M1 mini, Tahoe: third peer and standalone-Syncthing coexistence machine
- [ ] Physical iPhone or iPad: model ______ / OS ______
- [ ] Two independent internet connections available

## Pairing and trust

- [ ] M2 ↔ Ventura pairing succeeds by camera QR.
- [ ] M2 ↔ M1 pairing succeeds by local discovery.
- [ ] Pinned fingerprints remain stable after app and helper relaunch.
- [ ] An untrusted discovered device and folder are rejected and not added.
- [ ] Malformed and future-version pairing codes are rejected.

## Transfer and topology

- [ ] LAN nested-media transfer reaches 100% and SHA-256 hashes match.
- [ ] Developer Diagnostics reports local TCP or QUIC for the LAN peer.
- [ ] With direct sync-port ingress blocked across two networks, diagnostics reports Relay.
- [ ] A new relay-transferred file reaches 100% and its SHA-256 matches.
- [ ] With the Home Hub offline, the other peers transfer directly; the hub converges after reconnect.

## Availability and recovery

- [ ] A remote-only folder appears on the hub without local materialization.
- [ ] Its disconnected host becomes stale after more than 180 seconds.
- [ ] Ejecting a mounted test volume reports unavailable without deleting files.
- [ ] Remounting the volume restores monitoring, indexing, and sync.
- [ ] Conflicting offline edits preserve both versions and show **Two versions found**.
- [ ] Reveal in Finder opens the folder containing the conflict copy.

## Process isolation and persistence

- [ ] Standalone Syncthing and Mississipeer use different processes, homes, GUI ports, and sync ports.
- [ ] Transfers succeed through both instances.
- [ ] Stopping Mississipeer leaves standalone Syncthing running.
- [ ] A transfer completes after the main app quits.
- [ ] After logout/login or reboot, a transfer completes before the main app is opened.

## iOS and final acceptance

- [ ] Signed iOS Release archive passes Xcode validation.
- [ ] The iOS archive contains neither MississipeerSyncAgent nor Syncthing.
- [ ] The archive installs and launches on the physical iOS/iPadOS device.
- [ ] Sync (Folders and Library), Player, and Preferences complete a smoke test. On iOS, confirm the folder list explains that sync is managed on Mac rather than dead-ending.
- [ ] All automated macOS tests pass.
- [ ] The real-Syncthing integration test runs without a skip and passes.
- [ ] Final notary log has status `Accepted`; stapler and Gatekeeper checks pass.

## Result

- Date: ______
- Tester: ______
- Result: [ ] Pass  [ ] Fail
- Sanitized evidence files/screenshots: ______
- Defects found and retest references: ______
