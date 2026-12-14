# Getting Started

Mississipeer is a private media library. On Mac it plays media from folders
registered with its bundled Syncthing engine, keeping them synchronized,
Resilio-style, between your own Macs. It is not a cloud service and does not
require an account.

## Platform and distribution limits

- **macOS 13 or later, Apple silicon only.** The app, its login item, and the
  embedded Syncthing executable are arm64-only. Distributed directly with
  Developer ID signing, notarization, and stapling.
- **iOS/iPadOS 17 or later, App Store.** The phone and iPad app compiles and
  launches, but in Phase 2 it cannot add local folders, run Syncthing, scan QR
  codes, or manage pairing and shares. Sync is managed on Mac.
- **Mac sync runs whenever Mississipeer is open**, with no setup or approval
  ([DEC-0023](../decisions/DEC-0023-mac-sync-runs-while-app-is-open.md)).
  Quitting the app stops sync unless you turn on **Settings → Sync → Keep
  syncing after Mississipeer quits**. That option registers an `SMAppService`
  login item, which macOS may ask you to approve in System Settings.

## First launch

1. On Mac, choose **Add a Library**, **Join with a Share Key**, or **Set Up Later**.
   Add and Join open the folder picker or key-entry flow. Sync is already
   starting in the background of the open app; nothing needs enabling.
2. Optional: to keep syncing after you quit, turn on **Settings → Sync → Keep
   syncing after Mississipeer quits**. If macOS asks for approval, use **Open
   Login Items Settings** there.
3. **Add a Folder** registers the folder with sync as **Send Only**, then indexes
   its supported media. A folder added while the engine is still starting is
   pushed to it once it runs. Choose a paired device or create a share key to
   give another device access.
4. Use **Settings → Your Libraries → Run Library Setup Again** any time.
   **Add a Folder** is always available from the large **+** at the top of the
   Mac sidebar (or Command-O), and from the empty Folders, Media, and Settings
   screens. No local-only library path is offered.

## Navigation

The layout follows Resilio Sync ([DEC-0022](../decisions/DEC-0022-resilio-style-app-shell.md)).
On Mac, a large **+** sits at the top of the sidebar, above exactly three
sections:

| Section | Purpose |
| --- | --- |
| **+** (Mac) | Add a Folder, Enter a Key or Link, or Pair a Device |
| **Folders** | Every synced folder in one table, with Pause All / Resume All |
| **Media** | **Library** (browse by type) and **Now Playing** (player and playlists) |
| **Settings** | Libraries, trusted devices and pairing, background sync, diagnostics |

The macOS window uses a sidebar. iPhone, and iPad in Split View or Slide Over,
use a tab bar; a full-width iPad uses a sidebar. iPad can open more than one
window. Earlier Home and
Downloads top-level screens were removed; `HomeView`/`HomeViewModel` and
`DownloadsView` remain in source but are unreachable.

## What Phase 2 is and is not

Implemented: macOS folder synchronization (add/accept/reject, modes, pause,
sharing, pairing, signed manifests, conflict presentation), local media indexing
and playback, and atomic persistent configuration.

Still unimplemented: iOS media acquisition or downloads, remote execution of
settings on another Mac, automatic conflict resolution, placeholder/eviction
files, and cross-device progress. Persistent mixed playlists and resume are
local to each device. The native player and Quick Look viewers compile on iOS,
but media acquisition requires DEC-0014.

## Next

- Sync with another Mac: [sync-and-devices.md](sync-and-devices.md)
- Play media: [library-and-playback.md](library-and-playback.md)
- Tune or troubleshoot: [settings-and-diagnostics.md](settings-and-diagnostics.md)
