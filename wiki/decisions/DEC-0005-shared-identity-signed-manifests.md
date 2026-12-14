---
id: DEC-0005
status: accepted
date: 2026-09-25
---

# DEC-0005 — Shared Ed25519 identity and signed control-folder manifests

## Context

Two macOS processes share one product identity: the SwiftUI app and the
`MississipeerSyncAgent` login item, which keeps syncing after the app quits.
Trust must survive either process restarting, and peers must be able to exchange
canonical state without a central server.

## Decision

Store a shared Ed25519 identity in an app/helper Keychain access group.
Explicitly accepted discovered devices are pinned on the first signed manifest.
A hidden control folder carries canonical signed manifests published about every
60 seconds; manifests are signed and validated before they are trusted.

## Consequences

- Key material must never be exported, logged, or attached to a report.
- The signing key proves possession of the key the envelope carries; it does not
  by itself bind a Syncthing device ID to a real peer (see DEC-0010).
