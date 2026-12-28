# Settings and Diagnostics

On a Mac, open Settings from the sidebar, or with **Mississipeer → Settings…** (⌘,).

Settings (formerly Preferences) includes **Add a Folder** and **Run Library Setup Again**, even after
first-launch setup was skipped. Appearance can follow System or use Light/Dark.
The Services section reports the actual indexed-file/scan state; the former
mock “Gateway ready” readout is gone. iOS identifies its missing embedded sync
engine explicitly.

## Settings sections

| Section | What it shows |
| --- | --- |
| Updates (macOS) | Version, automatic checks and automatic installation; see below |
| Dock Icon (macOS) | Normal, status color, or status and activity; see below |
| Libraries | Indexed folders and their scan state |
| Trusted Devices | Paired Macs, trust state, pause/forget, and **Pair a Trusted Device**. The sidebar **+ → Pair a Device** opens the same pairing sheet. |
| Sync (macOS) | Sync engine state, **Keep syncing after Mississipeer quits**, Home Hub toggle, and, only when macOS is waiting for login-item approval, **Open Login Items Settings** |
| Services | Published Syncthing version and service state |
| Developer Diagnostics | Build channel, device identity state, peer transports, folder completion, conflicts, and **Copy Redacted Diagnostics** |

### Dock Icon (Mac)

- **Normal** is the usual icon, and the default.
- **Status color** colors the logo and a ring around it.
- **Status and activity** adds a graph of the last minute: downloads in blue above the line,
  uploads in purple below it. Right-click the icon for the state and speeds in words.

| Color | Meaning |
| --- | --- |
| Green | Everything that can sync now is up to date |
| Orange | Syncing; the ring fills while this Mac downloads |
| Gray | Paused, no device online, or files waiting for a device |
| Red, with an exclamation mark | A folder error, a folder missing from a connected drive, or sync not running for more than a minute |

A folder on a drive or SD card that is not plugged in does not change the color, and neither do
two versions of a file; Folders still lists both. The normal icon comes back when you quit, even
if Mississipeer keeps syncing in the background.

### Menu Bar (Mac)

The menu bar icon shows the sync state. Click it for speeds, **Pause All** and the last changed
files. Private folders never appear there, also while they are unlocked in the window, and
**Pause All** there leaves them out. Turn it off with **Show Mississipeer in the menu bar**.

### Notifications (Mac)

While Mississipeer is in the background it can tell you about two versions of a file, a folder
that stops syncing, a folder offered by a device, and a finished download of 500 MB or more. Each
has a switch. macOS asks for permission the first time. Private folders are never named.

### Old Versions (Mac)

**Keep files that other devices replace or delete** sets how long this Mac keeps files that another device
replaced or deleted. See [Sync and Devices](sync-and-devices.md).

### Updates (Mac)

**Mississipeer → Check for Updates…** looks for a new version now. In Settings → Updates:

- **Check for updates automatically** looks on GitHub once a day. It is on by default.
- **Install updates automatically** downloads an update and installs it when you quit. It is off
  by default, so you are asked first.

Sync stops while the app restarts and then continues. macOS can ask again for access to folders
or the network after an update, because the beta has no Apple developer signature. Beta 1 and
beta 2 cannot update themselves: install the next beta by hand once. A copy built from Xcode has
no updates and says so. On iPhone and iPad, updates come from TestFlight or the App Store.

Sync always runs while Mississipeer is open
([DEC-0023](../decisions/DEC-0023-mac-sync-runs-while-app-is-open.md)). The
toggle only controls whether it keeps running after you quit and after you log
in. Toggling Home Hub on also turns that on; turning it off also clears Home
Hub. If the login item needs approval, use **Open Login Items Settings**.

Turning **Keep syncing after Mississipeer quits** off updates configuration and
unregisters the login item. Sync continues while the app is open: the app's own
helper takes over within a few seconds. All synchronized files stay intact.

## Runtime files

Managed state lives under:

```text
~/Library/Application Support/Mississipeer/
  Mississipeer.sqlite
  Sync/
    configuration.json
    configuration.json.backup
    configuration.json.lock
    runtime.json
    heartbeat.json
    daemon-settings.json
    agent-error.log
    syncthing.log
    Syncthing/
    Control/manifests/
```

Useful checks:

```sh
tail -n 200 "$HOME/Library/Application Support/Mississipeer/Sync/agent-error.log"
tail -n 200 "$HOME/Library/Application Support/Mississipeer/Sync/syncthing.log"
```

Do **not** attach `runtime.json` (contains the local API key),
`configuration.json` (contains local folder paths and share capabilities), the
Syncthing home (contains the private Syncthing identity), or any Keychain export
to a bug report.

## Copy Redacted Diagnostics

**Copy Redacted Diagnostics** produces a timestamped report with OS/app
versions, build channel, service state, peer transports, folder completion,
conflict counts, and pending counts. It deliberately omits raw errors, peer
addresses, API credentials, filesystem paths, public keys, and full device
identifiers. Free-text values are single-lined and truncated.

Two related strings are easy to confuse:

- The Settings runtime details show
  `Build channel   Local Test · not for release` on a Local Test build.
- The **copied report** emits `Build channel: Local Test (not for release)`.

**Copy Redacted Diagnostics** is available on iPhone and iPad as well as Mac.
On iPhone and iPad, library locations in Settings read "On this device ›
Documents/…" or show only the folder name; the app's internal container path is
never shown.

Use the copied report, not screenshots of Settings, as evidence.

A report still contains a folder's own display name and the last path component
of a pending share destination. Review before sharing.

## Peer transport labels

Developer Diagnostics reports the sanitized transport for each peer as
**Local network** (optionally with the protocol), **Direct remote**, or
**Relay**. Raw addresses are not shown.

## Related

- Helper and login item: [`../systems/helper-daemon.md`](../systems/helper-daemon.md)
- Redaction rules: [`../systems/trust-and-manifests.md`](../systems/trust-and-manifests.md)
- Verification workflow: [`../../docs/verification/README.md`](../../docs/verification/README.md)
