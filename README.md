# Mississipeer 0.2.0-beta.6

Mississipeer keeps folders in sync between your Macs, iPhone and iPad, peer to
peer, with no server in the middle, and plays the music, films and pictures in
them. It runs a private, pinned copy of [Syncthing](https://syncthing.net) that
never touches a Syncthing you may already use.

**This is a beta.** Keep a backup of anything you sync with it.

## Install the Mac beta

You need an Apple silicon Mac (M1 or later) with macOS 13 Ventura or later.
Intel Macs are not supported.

1. Download `Mississipeer-0.2.0-beta.6-mac.zip` from the
   [Releases](https://github.com/Steolepanda/Mississipeer/releases) page, and check it if you like:
   `shasum -a 256 -c Mississipeer-0.2.0-beta.6-mac.zip.sha256`
2. Double-click the zip and move **Mississipeer** to **Applications**.
3. Open it once. The beta is not signed by an Apple-registered developer, so
   macOS stops it the first time:
   - **macOS 13 or 14:** in Applications, Control-click Mississipeer, choose
     **Open**, then **Open** again.
   - **macOS 15 or later:** try to open it, then go to **System Settings →
     Privacy & Security**, scroll down, click **Open Anyway** and confirm.
4. Install it the same way on each Mac you want to sync, then share a folder
   from one Mac and join it from the other.

Settings shows the build channel as *Local Test*: that is this unsigned beta.
It runs its sync engine as a per-user launch agent instead of a signed login
item, and keeps its device key in a private file instead of the Keychain.

### Updates

**Mississipeer → Check for Updates…** installs a newer beta, and Settings → Updates can do it
automatically. Beta 1 and beta 2 do not have this yet: install the next one by hand.

### iPhone and iPad

There is no iPhone or iPad download here: Apple only allows those through the
App Store or TestFlight. You can build the iOS app yourself from this source
with your own Apple developer account.

## Build from source

Clone this repository and [PeerSyncKit](https://github.com/Steolepanda/PeerSyncKit) side by side:

```sh
git clone https://github.com/Steolepanda/Mississipeer.git
git clone https://github.com/Steolepanda/PeerSyncKit.git
cd Mississipeer/Mississipeer
Scripts/bootstrap-syncthing.sh     # official Syncthing, signature checked
Scripts/build-ffmpeg.sh            # LGPL FFmpeg from the official tarball
Scripts/bootstrap-sparkle.sh       # Sparkle updater, hash checked
open Mississipeer.xcodeproj
```

Choose your own team under Signing & Capabilities. `Scripts/build-local-test-zip.sh`
makes the same unsigned package as this beta. The rest of the engineering notes
start at [`AGENTS.md`](AGENTS.md) and [`wiki/`](wiki/README.md).

## Licence

Mississipeer's own code is under the [MIT licence](LICENSE), as is
[PeerSyncKit](https://github.com/Steolepanda/PeerSyncKit). The software it bundles
keeps its own licence:

- Syncthing v2.1.2, MPL-2.0, from the official signed release. The licence
  ships inside the app.
- FFmpeg 9.1, LGPL 2.1 or later, built from the official release tarball by
  `Mississipeer/Scripts/build-ffmpeg.sh` as a separate dynamic framework.
- Sparkle, MIT and other permissive licences, from the official release. They ship inside the app.

## Engineering notes

A private Apple-platform media library with managed, Resilio-style folder
synchronization between Macs, built on a pinned Syncthing daemon.

### Where to start

New sessions should read, in order:

1. [`AGENTS.md`](AGENTS.md) — engineering constraints and the handoff loop.
2. [`wiki/CURRENT_STATE.md`](wiki/CURRENT_STATE.md) — what is true now, what is
   next, what is blocked.
3. [`wiki/PROJECT_MAP.md`](wiki/PROJECT_MAP.md) — source map and the
   source-to-docs change-review checklist.
4. [`wiki/architecture/overview.md`](wiki/architecture/overview.md) — process
   topology, stores, concurrency.
5. The relevant [`wiki/systems/`](wiki/systems/) page and the
   [`roadmap`](wiki/roadmap/ROADMAP.md).

### Documentation map

| Need | Location |
| --- | --- |
| Engineering rules | [`AGENTS.md`](AGENTS.md) |
| Current status | [`wiki/CURRENT_STATE.md`](wiki/CURRENT_STATE.md) |
| Source + ownership map | [`wiki/PROJECT_MAP.md`](wiki/PROJECT_MAP.md) |
| Architecture | [`wiki/architecture/overview.md`](wiki/architecture/overview.md) |
| Subsystems | [`wiki/systems/`](wiki/systems/) |
| User manual | [`wiki/manual/`](wiki/manual/) |
| Roadmap | [`wiki/roadmap/ROADMAP.md`](wiki/roadmap/ROADMAP.md) |
| Changelog | [`wiki/changelog/CHANGELOG.md`](wiki/changelog/CHANGELOG.md) |
| Decisions | [`wiki/decisions/`](wiki/decisions/) |
| Evidence | `wiki/evidence/` |
| Verification workflow | [`docs/verification/README.md`](docs/verification/README.md) |
| Release procedure | [`RELEASE-RUNBOOK.md`](RELEASE-RUNBOOK.md) |

### Layout

Product source lives in [`Mississipeer/`](Mississipeer/) (the Xcode project);
repository process tooling lives in [`scripts/`](scripts/); documentation lives
in [`wiki/`](wiki/) and [`docs/`](docs/).

### Quick checks

```sh
# Documentation consistency (links, anchors, decisions, fixture hashes)
scripts/verify-docs

# macOS unit tests
cd Mississipeer
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

See [`wiki/manual/release-and-testing.md`](wiki/manual/release-and-testing.md)
for the full gate list, and [`RELEASE-RUNBOOK.md`](RELEASE-RUNBOOK.md) for the
path to a distributed build.

The Mac app includes `Contents/Helpers/mississipeerctl` for agents: JSON sync
status, pause/resume, and `wait-until-synced` for exact file revisions and peer
acknowledgements. See [the agent manual](wiki/manual/agent-sync-cli.md).
