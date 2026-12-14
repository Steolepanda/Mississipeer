---
id: DEC-0003
status: accepted
date: 2026-09-25
---

# DEC-0003 — Pin Syncthing 2.1.2 and bootstrap it only from the signed official archive

## Context

Mississipeer redistributes Syncthing inside its own signed bundle. Letting the
daemon self-update would change behaviour and bytes after notarization and would
make the shipped binary unauditable.

## Decision

Pin Syncthing `v2.1.2` (`Mississipeer/Vendor/Syncthing/VERSION`).
`Scripts/bootstrap-syncthing.sh` downloads only the official macOS arm64 archive
and signed checksum, imports the release key in an isolated keyring, and
requires fingerprint `FBA2 E162 F2F4 4657 B38F 0309 E566 5F9B D597 0C47`. It
verifies the GPG signature, the arm64-only executable, the reported version, and
extracts the MPL-2.0 licence beside the executable. Syncthing's own updater,
browser launch, automatic restarts, and anonymous usage reporting are disabled.

## Consequences

- Release builds fail if the verified executable or the licence is absent.
- Upgrading Syncthing means changing the pinned version and shipping a newly
  signed Mississipeer release.
- The version gate compares the measured runtime version exactly; it must not
  publish the pinned constant as if it were measured.
