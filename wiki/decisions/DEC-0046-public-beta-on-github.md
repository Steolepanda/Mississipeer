---
id: DEC-0046
status: accepted
date: 2026-12-14
---

# DEC-0046 — Public beta on GitHub: a scrubbed one-commit copy and the unsigned Local Test package

## Context

The owner wants a beta that anyone can download from GitHub, with the source, and with none of
the owner's personal information or test files. The private history carries the owner's name,
Apple team and certificate IDs, paths under the home folder, device and tailnet hostnames, a
contact address in PeerSyncKit's commits, screenshots of another app with the owner's real
folders, and records of tests on the owner's devices. No Developer ID certificate exists yet
(see [`RELEASE-RUNBOOK.md`](../../RELEASE-RUNBOOK.md) step 0), and a Developer ID signature
would show the owner's legal name in the app.

## Decision

- **Source.** `scripts/export-public` makes the public copies of Mississipeer and PeerSyncKit
  from committed files only (`git archive` of `HEAD` and of the pinned PeerSyncKit revision).
  It leaves out the screenshots, the other app's interface reference, the owner's working
  prompt, layered icon artwork and `wiki/evidence/`. It replaces the owner's identifiers with
  neutral ones, removes the team from the Xcode project, strips PNG metadata, turns links to
  removed files into plain text and writes a public README. Each copy becomes a new
  repository with one commit by the GitHub account's no-reply address, so no private history
  is published. The public `PeerSyncKit.revision` names the public PeerSyncKit commit.
- **Stop on a leak.** The script scans every exported file, binaries and PNG metadata
  included, against a list of the owner's identifiers and commits nothing if one is left. The
  list lives only in the script, and the script is never exported.
- **Binary.** The Mac beta is the Local Test package (DEC-0009), built from the public copy so
  no private path is compiled in, and published as a GitHub Release with its SHA-256. It is
  ad-hoc signed and carries no developer name; testers open it through Gatekeeper's
  exception. Settings still says *Local Test*, and the public README explains that.
- **Licence.** Both public copies carry the MIT licence in the GitHub account's name
  (Steolepanda), never the owner's legal name; the owner chose MIT on 2026-12-14. Bundled
  Syncthing (MPL-2.0) and FFmpeg (LGPL 2.1+) keep their own licences, whose texts ship in the app.
- **iOS** is not distributed on GitHub.

## Consequences

- DEC-0009 still holds: the beta is not release evidence, and a later signed, notarized
  release repeats its checks.
- The bundle identifiers `com.steolepanda.*` stay in the public copy: they match the public
  GitHub account and must never change (`MississipeerNames`).
- A new identifier, device name or test file in the private tree reaches the public copy
  unless the deny list or the exclusions know it. Before each export, add new personal
  markers to the script, and read the export's diff against the previous public commit.
- The public repositories are snapshots. Each later beta is a new export pushed as one more
  commit, never the private history.
