---
id: DEC-0002
status: accepted
date: 2026-09-25
---

# DEC-0002 — macOS support is Apple silicon only (arm64)

## Context

Mississipeer embeds a Syncthing executable and ships a login helper. A universal
(arm64 + x86_64) helper made both packaging scripts fail, and the release
validator requires a single architecture across the app, helper, and embedded
daemon.

## Decision

macOS support is Apple silicon only. The app, the `MississipeerSyncAgent` login
item, and the embedded Syncthing executable are arm64-only, and
`Scripts/validate-release.sh` enforces it.

## Consequences

- Intel Macs are not supported and will not be tested.
- Any dependency added to a macOS target must build arm64-only; a universal
  slice is a release-gate failure, not a warning.
