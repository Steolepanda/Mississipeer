---
id: DEC-0010
status: accepted
date: 2026-09-25
---

# DEC-0010 — Refuse pairing codes that would evict a trusted device; the first-claim window stays open

## Context

A pasted `mississipeer://pair` code could name an already-trusted Mac and
present a different key, silently replacing that device's identity. Separately,
a device admitted by local discovery has no out-of-band key binding: whichever
peer publishes a manifest naming the device's Syncthing device ID first supplies
that device's key.

## Decision

Refuse a pairing code that would evict an already-trusted device by naming it
with a different key. Re-pairing the same identity and key remains idempotent.
Do **not** claim the first-claim window is closed.

## Consequences

- The identity claim of a *new* code stays unauthenticated; that is inherent to
  a bare pasted code.
- Closing the first-claim window needs an out-of-band binding — fingerprint
  confirmation, or Syncthing attestation of the device ID/key pair.
- Signing the pairing envelope would not fix it: a signature only proves
  possession of the key the envelope already carries, which an attacker
  generates. This is recorded as a known residual risk in `CURRENT_STATE.md`.
