---
id: DEC-0050
status: accepted
date: 2026-12-26
---

# DEC-0050 — The Mac beta updates itself with Sparkle, from a signed feed on GitHub

Amends [DEC-0046](DEC-0046-public-beta-on-github.md) (what a beta release publishes).

## Context

The owner asked for **Check for Updates…** in the menu bar and an automatic-update setting. Two
kinds of Mac build exist, and they keep the device identity in different places: the public beta
is ad-hoc signed and uses a file (DEC-0009); a team-signed build uses the Keychain (DEC-0005).
Replacing one with the other would make that Mac a new device to every peer.

## Decision

- **Sparkle 2.11.1**, macOS only. `Scripts/bootstrap-sparkle.sh` downloads the release archive,
  checks its pinned SHA-256 (also committed in Sparkle's `Package.swift` at that tag), keeps only
  arm64 (DEC-0002) and removes the XPC services, which only sandboxed apps use.
- **Only a packaged beta has a feed.** `BetaUpdates.plist` holds the feed address, public key and
  settings. `build-local-test-zip.sh` merges it into the app; nothing else does. Every other build
  starts no updater, and its menu command and Settings say why. The release validator refuses the
  beta feed. A future signed channel needs its own feed and its own key.
- **Everything is signed.** The ZIP and the feed carry EdDSA signatures; `SURequireSignedFeed` and
  `SUVerifyUpdateBeforeExtraction` are on. `make-update-feed.py` also refuses a ZIP without the
  Local Test marker, with another feed or key, or with a build number that is not newer.
- **Feed address:** `beta.xml` on an `updates` branch of the public repository, which holds only
  that file. "Latest release" links on GitHub skip pre-releases, so they cannot be used.
- **Schedule:** one check a day (86,400 s), on by default. Installing without asking is off by
  default; when on, the update is installed when the app quits. No system profile is sent.
- **Background helper:** after an update the helper that syncs without the app still runs from the
  old bundle. The first launch of a different build number registers it again, once, and tries
  again at the next launch if that fails.

## Consequences

- Losing the private key means installed betas can never update again; it needs a backup. Anyone
  who has it and can write to the repository can install code on testers' Macs.
- `CURRENT_PROJECT_VERSION` must rise for every beta, or it is not offered.
- Beta 1 and beta 2 have no updater. Their users install the next beta by hand once.
- The beta is still ad-hoc signed, so macOS can ask again for folder and network access after an
  update. A Developer ID signature would end that.
- After an install on quit, an already running background helper stays on the old build until the
  app is opened.
- The app target's build scripts run without Xcode's script sandbox, like the helper target's,
  because `sign-sparkle.sh` signs inside the built app.
