---
id: DEC-0006
status: accepted
date: 2026-09-25
---

# DEC-0006 — Manifests carry opaque IDs and monotonic sequences, never paths

## Context

Manifests travel through a shared folder between machines and are written to
disk. Absolute paths, public keys, and full device identifiers would leak the
user's filesystem layout and identity surface, and would make manifests
machine-specific rather than canonical.

## Decision

Manifests contain opaque IDs, counts, progress, modes, membership, health, and
monotonic sequences — never absolute paths. Stale, replayed, tampered,
key-changed, or Syncthing-ID-mismatched manifests are rejected.

## Consequences

- The manifest schema is a compatibility surface: changing its fields or
  signing/MAC construction requires a decision record.
- Redacted diagnostics follow the same rule and omit paths, raw errors, peer
  addresses, credentials, public keys, and full device IDs.
