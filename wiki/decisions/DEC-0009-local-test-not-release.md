---
id: DEC-0009
status: accepted
date: 2026-09-25
---

# DEC-0009 — The Local Test package is functional evidence only

## Context

Developer ID credentials are not installed on every development machine, but
physical three-Mac validation still has to happen. An ad-hoc build can exercise
pairing and transfer behaviour, but it cannot satisfy the release gates.

## Decision

`Scripts/build-local-test-zip.sh` produces `.build/Mississipeer-ThreeMac-Test.zip`
and its `.sha256` companion, ad-hoc signed, arm64, using a per-user LaunchAgent
instead of `SMAppService`, with its test identity at
`Sync/local-test-identity.json` (mode `0600`). Diagnostics label it
**Local Test · not for release**. Evidence from it is marked
**LOCAL TEST — NOT RELEASE EVIDENCE** and every scenario is later repeated on the
stapled Developer ID build.

The ad-hoc app, and only the app, is signed with
`com.apple.security.cs.disable-library-validation` (added 2026-12-04). Ad-hoc code has no Team
ID, so Hardened Runtime would otherwise refuse the embedded FFmpeg framework (DEC-0036) and the
app could not start. A release build is signed by one team, does not need the exception and must
not have it.

## Consequences

- The ZIP must be rebuilt immediately before a run; an older ZIP tests code that
  no longer exists.
- The ad-hoc package and its identity file are never collected as release
  evidence and never mixed with release-build state.
