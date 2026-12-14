---
id: DEC-0004
status: accepted
date: 2026-09-25
---

# DEC-0004 — Private daemon home, and never touch a standalone Syncthing

## Context

Users may already run Syncthing independently. Hijacking or mutating that
instance's home, database, ports, or process would be destructive and would make
coexistence unpredictable.

## Decision

Mississipeer owns a private Syncthing home, database, certificate identity,
loopback REST endpoint, generated API credential, a dynamic REST port, and a
stable available transfer port under Mississipeer Application Support. The app
never reads, modifies, stops, or shares the home or database of a separately
installed Syncthing instance, and stopping Mississipeer leaves a standalone
Syncthing running.

## Consequences

- Port selection must avoid a standalone instance; the physical checklist
  verifies different processes, homes, GUI ports, and sync ports.
- Diagnostics must stay sanitized so a support report cannot leak either
  instance's identity or paths.
