# Sync and Devices

Mississipeer syncs whole folders between your own Macs. The Folders section is
folder-first; Settings → Trusted Devices is a device-first view over the same
state.

## Folder modes

| Mode | Behaviour |
| --- | --- |
| **Send Only** | This Mac publishes changes; remote changes are not applied. Default for a new local folder. |
| **Receive Only** | This Mac accepts changes; local edits are not published. Default when you accept an offered folder. |
| **Two-Way** | Changes propagate in both directions. Enabling it always shows a modification/deletion warning. |

Changing a read-only share to Two-Way requires explicit confirmation. Only the
owner of a share can rotate its keys; a recipient cannot.

## Adding and accepting folders

- **Add a Folder** (macOS): click the large **+** at the top of the sidebar
  (or press Command-O), then choose a folder, or drop one on the window.
  It is registered as Send Only before indexing, including while the sync
  engine is still starting. Create a share key or choose a paired device separately;
  adding never gives peers automatic access.
- **Add several folders** (macOS): drop them together, or select several in the picker. In
  **Add Folders**, untick what you do not want, choose one **color group** for all of them (a
  new one or one you have), the direction, and which paired devices to share them with. Drop
  them on a color heading to choose that group. If you drop a folder that only holds
  projects, each project is listed on its own; **Keep as One Folder** changes that.
- **Enter a Key or Link** in the same **+** panel joins a folder someone shared.
  **Pair a Device** opens pairing in Settings.
- Folders is one Resilio-style table with **All**, **Syncing**, **Needs
  Attention**, **Paused**, and **On Other Devices** filters and toolbar search.
  A number on a tab says how many folders it lists. **Up to date · no device online** in grey
  means nothing is missing here, but changes made elsewhere cannot be known until a device is online.
  Click **Name**, **Status** (problems first) or **Size** (largest first) to sort inside each
  group; click again to turn the order around. A group heading shows how many of its folders are
  syncing or need attention, also when it is folded.
  Wide windows show Name, Status, **Size** (for a selective folder how much is on this Mac, such as
  "12 of 80 GB"; a dash while it is not known), Peers online (online of all devices sharing
  the folder, whether paired or joined by key), and **Sync Direction** on this Mac:
  ↓ **Receive Only**, ↑ **Send Only** or ↑↓ **Two-Way** (a dash if the folder is not synced here);
  compact windows move the peer count, the direction and the size under the name. A small cloud with an arrow after the name
  marks a folder with selective sync, also on iPhone and iPad; a folder without it downloads
  everything. If changes made on
  this Mac do not reach the others, look here first: **Receive Only** never sends them. Click the peer count (or
  **Peers online** in Details) for the folder's **peer list**: each device the folder
  is shared with, with what it is doing — **N files to** (connected and still missing
  files this Mac has), **Synced with**, **Not set up on** (connected, but the folder
  is not added there yet), **Paused**, or **Offline** (greyed) — and a cable, Wi-Fi or
  globe icon for how a connected device is reached. Connected devices come first. The
  list follows the folder as it changes; it does not show which device files are
  coming *from*, because the sync engine does not report that per device. Hovering or selecting a
  row shows icons for Pause/Resume and Share, and a ⋯ menu; the ⋯ menu and right-click
  menu hold Browse Files, Details, Rescan, Reveal in Finder, Sync Direction,
  Share with Trusted Devices, Manage Share, Turn On Selective Sync… or Download
  Everything…, and Disconnect. While a folder syncs, its status shows the time
  left. **Click a row to
  browse its files** inside Mississipeer (see below); **Details** shows its
  location, mode, counts, conflicts, and sharing actions.
- **Offered folders** (from a paired Mac) appear as pending. Accepting one
  requires a destination and starts it as Receive Only. Rejecting leaves nothing
  behind. **Accept All…** adds all of them into one place you choose.
- **If the files are already on this Mac**, for example from Resilio Sync, choose the folder
  that holds them. **Accept All…** finds copies by name; after a share key, choose **Use
  Existing Files**. Matching files are not downloaded again. If a file differs, both versions
  are kept, one of them with `sync-conflict` in its name. Stop the other sync app first, once
  both Macs match, so two apps never sync the same folder.
- A folder can be paused and resumed. Pausing is stored and survives mode
  changes, shares, and enrollment passes — the app will not silently un-pause it.
- **Pause All** in the Folders status bar pauses every folder on this Mac, one
  folder at a time. It is not a separate global switch, so you can then resume
  only the folder you want to sync. When every folder is paused the button reads
  **Resume All**. Folders that exist only on another device are not affected. If
  some folders fail, the app says how many and leaves the others as they are.
  The status bar also summarises the folders: up to date, syncing, needing
  attention, or paused. On its right it shows the current download speed, and the
  icon at the far right opens **Sync status**: whether sync is running, the speed,
  how much is left to download and the time left, the folder count, the sync engine
  version, and **Check All Folders for Changes**.
- **"This device is almost out of storage. Free some space to keep syncing."**
  means the sync engine has stopped the folder or is holding back downloads
  because this Mac, iPhone or iPad is nearly full (under about 1% free). Your files
  are not removed. After you free some space the engine retries on its own, which
  can take up to about an hour, and on iPhone or iPad only while the app is open.
- **Disconnect** a folder never deletes your files or saved playback data. Its
  media leaves Library until the same root is added again.

### Project folders

When you add a folder that holds code, the Mac treats it as a **project folder**:

- Git data (`.git`), `node_modules`, `.build`, `DerivedData`, `.next`, `.venv`,
  `__pycache__`, `xcuserdata`, `.claude/worktrees`, other tool caches and `.DS_Store` are
  not synced. Hold the pointer over **Always skipped** in Project Settings for the full list.
- Changes are sent once the folder has been quiet for 2 minutes. Use **Rescan** to send
  them at once.

Choose **Project Settings…** in the folder's menu to turn this on or off, to sync Git
data, or to skip more. The list suggests output folders, test results and entries from
your `.gitignore` files, largest first, and says when one holds a Git repository, app
archives, or audio or video. Nothing in it is skipped until you turn it on, except that **Add
Folders** offers to skip plain build output for you.

Add each project as its own folder. Pausing, and an agent's hold, always cover the whole
folder. Folders you added before this version stay as they were.

**Git history.** For a project you add on this Mac, Mississipeer saves a copy of its commits,
branches and tags in the folder, so your other devices have it too. It looks for new commits
every 15 minutes while it is open; **Save Now** in Project Settings does it at once. On another
Mac, **Restore** there brings the Git data back and leaves your files as they are. Not in the
copy: changes you have not committed, all but the newest stash, and Git LFS files. Add remotes
again yourself. The copy, in the hidden `.mississipeer-git` folder, is about as large as the
Git data, and anyone you share the folder with can read it. Turn it off with **Save Git history
in this folder**.

Mississipeer keeps these rules in a `.stignore` file in the folder. Your own lines in it
are kept. Skipping something that already synced leaves the copies on your other devices.
If another device deletes the whole project, skipped files stay on this Mac, and the
folder reports that it could not be removed until you delete them.

### While an agent is working

A coding agent can hold a folder while it works. Nothing is sent or received, and the row
shows who is working, for example **Claude Code working**. Sync resumes when the last
agent finishes. Choose **Sync Now** to stop waiting. If an agent quits without finishing,
its hold ends after 30 minutes and sync resumes once the files are quiet.

Set it up in **Project Settings…**: **Copy Hooks** copies what Claude Code needs in
`~/.claude/settings.json`, and **Add AGENT-SYNC.md** puts instructions for other agents in
the folder. Details are in [Sync coordination for coding agents](agent-sync-cli.md).

## Pairing two Macs

The device you pair with must be trusted before it can share folders or appear
in your Library.

- **Camera QR** (macOS): the other Mac shows a `mississipeer://pair` code; scan
  it. macOS will ask for camera permission the first time.
- **Local discovery**: a Mac on the same network can be accepted explicitly.
  Discovery alone does not grant trust.
- **Copy/paste**: a pairing URL can be copied and pasted.

Trust rules:

- A code that names an already-trusted Mac but presents a different key is
  **refused** — it cannot silently replace a trusted device.
- Re-pairing the same identity and key is harmless.
- A trusted device can be paused or forgotten. Forgetting removes it from the
  daemon only when no other folder or share still uses it.

**Residual risk worth knowing:** a device accepted from local discovery has no
out-of-band key check, so the first signed status it publishes establishes its
key. Confirming a fingerprint out of band is not yet implemented. This is the
known first-claim window.

## Sharing a folder with a recipient

Sharing creates a signed invite with read-only and read-write variants. The
recipient joins from the invite; the source verifies a signed join proof before
granting access. A recipient starts provisionally and receives no folder data
until the proof is verified. Recipients can be revoked, and rotating keys
invalidates old invites while keeping active recipients working.

Read-only access is enforced by mapping the recipient to Syncthing's
`receiveonly` mode, not by a daemon ACL.

In the source Mac's Share sheet, each enrolled destination shows a name and a
seven-character short device ID, so you can pick the right row to revoke. A Mac
appears under its network name (for example `Alexs-Air`); an iPhone or iPad
appears as **iPhone** or **iPad**, not by its personal name. A device that gives
no usable name, such as an iPhone that joined before 2026-10-15 and has not
reconnected since updating, appears as **Unnamed device**. Older rows labelled
"Shared Mac" are renamed automatically. Names are what the device announces and
are not verified; the short ID is the reliable way to tell two devices apart
([DEC-0027](../decisions/DEC-0027-share-recipient-labels.md)).

On a Mac that **joined** a folder, **Share** opens a compact **Shared Folder**
sheet. It shows this Mac's access (Read Only or Read & Write), what that access
means, and that the source Mac controls membership. Share keys, enrollment
status ("Accepting new recipients" / "New recipients stopped"), the Read Only
enforcement caveat, and the recipient list appear only on the source Mac,
because a recipient has no enrollment state of its own.

### Move a whole group to another device

Works between Macs, iPhones and iPads that have this version. The devices need not be paired
([DEC-0051](../decisions/DEC-0051-export-a-group-to-a-file.md)).

1. Put the folders in one color group.
2. Right-click the group's heading (touch and hold on iPhone and iPad), or open the groups menu,
   and choose **Export**. Choose Read & Write or Read Only, and a password if you want one.
   **Read & Write makes Send Only folders Two-Way.**
3. Save the file, or send it with AirDrop.
4. On the other device, open the file. You can also use **+ → Import an Export File**, or drop
   the file on the window on a Mac.
5. On a Mac, choose the main folder to put them in. A folder there with the same name is used,
   and matching files are not downloaded again. On iPhone and iPad they go into Mississipeer's
   own storage, and you choose what downloads unless you pick **Everything**.

Keep Mississipeer running on the first device until the folders have joined. The file works until
the date it shows, at most 30 days. **Anyone with the file can join these folders**, so send it
only to people you trust, or add a password. It leaves out, and names, folders you joined from
another device, folders with **Allow New Devices** off, and Receive Only folders you never shared.
Folders you add to the group later need a new export.

### When the device that shared the folder is off

There is no master device. Devices that joined the same folder also sync with each other, so
changes and online-only downloads keep working while the device that shared it is off. On an
iPhone or iPad this still needs Mississipeer open.

- Every device needs the version of 2026-12-22 or later. Folders you joined earlier pick it up
  by themselves once they reach the device that shared them; you don't join or download again.
- That device is still needed to let a new device in, to remove one, and for **Remove Download**.
- After you remove a device, each of the others stops syncing with it the next time it reaches
  the device that shared the folder.
- The devices connect to each other directly, so people you share a folder with can see each
  other's network address
  ([DEC-0047](../decisions/DEC-0047-members-sync-without-the-source.md)).

## Remote-only and conflict states

- A folder that exists on a peer but is not yet on this Mac appears in Sync and
  Devices as **remote only**. It does not appear in the playable Library until it
  is materialized locally.
- If a peer has not published status for more than 180 seconds, its state is
  shown as stale.
- Offline edits on two Macs produce a conflict copy. Mississipeer presents
  **Two versions found** with the affected folder.
  Nothing is overwritten or deleted automatically.
- A folder on a drive or card that is unplugged reads **Drive not connected** and is not counted
  as a problem. It is checked as soon as the drive is back.

### Choose between two versions (Mac)

Click **Two versions found**, or right-click the folder and choose **Compare Versions…**. Text
files show the parts that differ side by side; other files show a preview.

- **Keep This One** keeps that version. The other one goes to the Trash.
- **Keep Both** gives the other version a name of its own.
- **Remove Identical Copies** and **Keep Current for All…** settle many files at once.

On a drive without a Trash the app changes nothing and tells you.

### Get back a deleted or replaced file (Mac)

When another device deletes or replaces a file, this Mac keeps the old one for 30 days.
Right-click the folder, choose **Old Versions…**, and restore it. A restore never overwrites a
file. Kept files use space on the same drive; change or turn this off in **Settings → Old Versions**.
Files you delete on this Mac are not kept here: look in the Trash.

### See what changed (Mac)

**Folders → Recent Changes** lists files that arrived, changed or were deleted, and which device
did it. Right-click a file to open it or show it in Finder. Changes made while Mississipeer is
closed are not listed.

## iPhone and iPad

### Share a folder from a phone or iPad

No Mac is needed ([DEC-0029](../decisions/DEC-0029-ios-share-source-and-proof-refresh.md)).

1. Open **Folders → Share a Folder** and name it. Optionally choose **Copy a Folder
   from Files**; the files are copied and the original stays where it is.
2. In the Share sheet that opens, use **Copy** or **Send** for the key. The folder
   starts as Read Only. **Enable Read & Write…** lets other devices change and delete
   files here too.
3. On the other device, use **Enter a Key or Link**.

**Both devices must have Mississipeer open at the same time**, to join and for every
transfer. Nothing happens on a phone while the app is closed. If you join while the
source is closed, the folder shows **Waiting for iPhone. Open Mississipeer on it to
continue.** It finishes joining when both are open, however long that takes, while
the key is valid (30 days).

Add files later through **Files → On My iPhone/iPad → Mississipeer**. A folder you
created here is included in iCloud Backup if that is on; folders you joined are not.
Anyone who has a key can join until you turn off **Allow New Devices** or use
**Rotate Keys**. **Remove** stops a device receiving the folder and deletes nothing,
but that device is not told. It will show that the source has not let it in.

### Join a folder

1. On the source device, open the folder's **Share** sheet and choose Read Only or
   Read & Write. It shows that key as a QR code. On iPhone and iPad, the sheet is the
   Share button at the top of the folder, the folder's ⓘ button, or touch and hold the folder in the list.
2. In Mississipeer on the phone, open **Folders**, tap **+**, choose **Scan a QR Code** and point the camera
   at the code. To send the key instead, copy it (AirDrop, Messages, Universal
   Clipboard), then paste it into **Folders → + → Enter a Key or Link** and tap
   **Check Key**. Opening a `mississipeer://share` link also works.
3. Check the folder details and tap **Join**. Joining turns sync on.

A joined folder starts with **selective sync** on, on iPhone, iPad and Mac: you see every
file, and nothing downloads until you choose it (see below).

A Mac scans from **Enter a Key or Link → Scan QR Code…** if it has a camera. A QR code is
as powerful as the key, so anyone who can photograph it can join until you turn off
**Allow New Devices** or use **Rotate Keys**. A folder you joined shows no key; ask its
source for one.

### Selective sync: choose what downloads

In a folder with selective sync, items that are only on other devices show a cloud
badge and **Online only**, with their size and roughly how long they would take to
download at the current speed. Every item shows one of five states:

| State | Meaning |
| --- | --- |
| On this device | No badge. |
| **Downloading** | Bytes are arriving now (arrow badge). |
| **Waiting to download** | Chosen, in the queue; a connected device has it (clock badge). |
| **Waiting for a device** | Chosen, but no device that has it is connected (orange cloud). It downloads when one connects. |
| **Online only** | Only on other devices; nothing downloads until you choose it (cloud badge). |

- **iPhone and iPad:** tap an online-only file to download it, or swipe right on it for
  **Download** (first in line). Touch and hold a file or folder for **Download** (or
  **Download Folder**) and **Prioritize Download**.
- **Mac:** double-click an online-only file to download it. Right-click for **Download**
  and **Prioritize Download**; they work on several selected items at once.
- **Prioritize Download** moves the item, or every file in a folder, to the front of
  the queue. It also works in folders that download everything, while files are still
  arriving.
- **Remove Download** frees the space: the item goes back to online only on this device
  and stays on the others. On iPhone and iPad swipe left on the item, or touch and hold;
  on the Mac right-click (several items at once). On an item that has not arrived it reads **Stop Download**. It works
  only while a device that keeps the whole folder is connected and has the current
  version (the device it was shared from, or another one with selective sync off), and a file with changes that have not synced yet, or one open in the player,
  is kept; you see why. Choose the item again to download it again. Media keeps its
  place in the Library and your playback position
  ([DEC-0032](../decisions/DEC-0032-online-only-again-and-item-states.md)).
- **Remove All Downloads…** frees a whole folder at once: everything you downloaded goes
  back to online only. On Mac it is in the folder's ⋯ menu and the bar at the top of the
  browser. On iPhone and iPad it is in the folder's ⓘ details, its touch-and-hold menu,
  and the banner at the top of the folder. Inside a subfolder the banner offers **Remove
  Downloads Here…** for just that part. Files that can't go yet (open in the player,
  with changes that have not synced, or not on a device with the whole folder) are kept and keep
  syncing; the rest are removed, and you're told how many were kept and why. The same
  applies when you remove a folder or several items. Up to 10,000 files at a time
  ([DEC-0034](../decisions/DEC-0034-remove-all-downloads.md)).
- **Download Everything…** downloads the whole folder: the banner at the top of the
  folder, the folder's ⓘ details (turn off **Selective Sync**) on iPhone and iPad, or the
  folder's ⋯ menu on the Mac. It shows the size and an estimate first. You can turn
  selective sync back on later.

Folders you add from this device, folders accepted from a paired device, and folders joined
before 2026-11-19 download everything until you turn selective sync on.

**Turn it on for any folder.** On the Mac choose **Turn On Selective Sync…** in the folder's ⋯ menu;
on iPhone and iPad turn on **Selective Sync** in the folder's ⓘ details
([DEC-0060](../decisions/DEC-0060-selective-sync-for-any-folder.md)).

- Nothing is removed: everything here stays, and new files keep downloading. Use **Remove
  Download** on what you don't need here, after about half a minute.
- A **Send Only** folder becomes **Two-Way**, so that it can download again. Changes and deletions
  made on other devices then also apply here.
- At least one device must keep the whole folder. Files are removed only while such a device is
  connected and has this version of Mississipeer or a later one; the last full copy always stays.
- For a project folder, turn off its rules in **Project Settings…** first. A folder with your own
  `.stignore` rules must have them removed first.
- A file you put into an online-only directory on this device does not sync until you download that
  directory again.

Choosing files never deletes or changes anything on another device
([DEC-0031](../decisions/DEC-0031-add-only-selective-sync-and-priority.md)).

Time estimates use the measured download speed. Folder rows show the time left while a
folder transfers; when nothing is moving, estimates use the last measured speed, and no
estimate is shown before any speed has been measured.

### The Folders list on iPhone and iPad

Folders is one list, one row per folder: its name, then **Peers: N** (a check mark
when it is up to date), **No peers**, or its state, with a percentage while it
transfers. The row itself is a progress bar while the folder is busy (see
[What a folder is doing](#what-a-folder-is-doing)). A crossed-out pencil marks a Read Only folder. The **ⓘ** button opens the
folder's details: status, access, peers online (tap it for the same peer list as on the Mac), size, and Share, Pause/Resume, Check
for Changes and Disconnect. Swiping left or touching and holding a row offers the same
actions.

While files download in any folder, a **Downloading N files** row tops the list with
the size left, the speed, the time left and an overall bar. Tap it for every file
downloading now, each with its own bar, and how many are still waiting in each folder.
The tab bar at the bottom keeps its background, so rows never show through it.

The top bar holds the rest. **+** offers **Share a Folder**, **Scan a QR Code** and
**Enter a Key or Link**. The button on the left opens **This Device**: whether sync is
running, and **Turn On Sync** when it is off. When sync is off or starting, a line
above the folders says so.

### Organise folders by color

Put folders in color groups to keep a long list in order, much as in Transmission.

- **Choose a group:** right-click a folder on the Mac, or touch and hold it on iPhone and
  iPad, then **Color Group**. It is also in the Mac's **…** menu and under **ⓘ** on iPhone
  and iPad. The folder's icon takes the color. **No Group** takes it out again.
- **Headings:** once a folder has a group, the list is headed by group, with **No Group**
  last. Click or tap a heading to fold it. On the Mac you can also drag a folder onto
  another heading, or onto the folders under it. Folders dropped there from Finder are added
  to that group.
- **Show one group:** use **All Groups** at the top right of the Mac's list, or the filter
  button in the top bar on iPhone and iPad. The same menu turns **Group by Color** off for
  one alphabetical list.
- **Edit Groups…**, in either menu, renames, recolors, reorders, adds and removes groups.
  Removing a group keeps its folders; they move to No Group. There are 16 ready-made colors,
  and a group can have any other color.

A folder has the same color on every device it is shared with. Change it on any of them and
the others follow the next time they are connected to the device that shares the folder,
with Mississipeer open. Renaming or recoloring a group follows too; the order of your groups
does not. Anyone you share a folder with sees its group's name and color and can change
them, even with a read-only key. Update Mississipeer on every device: an older version shows
a color as an offered folder named `mississipeer-color…`. Do not accept it.

Colors change nothing about what syncs. A folder that is only on other devices cannot have a group. The names of
your groups stay listed in the menu while Private is locked.

### What a folder is doing

On the Mac and on iPhone and iPad, a folder's row fills like a progress bar while it
is busy, and its status names the phase:

- **Indexing 42%**: reading this device's files. The fill shows how much has been read.
- **Receiving file list · 12,340 items**: other devices' lists of files are arriving,
  for example just after joining a large folder. A band sweeps across the row because
  the total is not known in advance; the count is how many items are listed so far.
  Until it finishes, a subfolder can look emptier than it is.
- **Downloading 7%**: files are downloading. The fill counts from the start of this
  download, so choosing one file in a huge folder still fills from 0%. On the Mac a
  time estimate follows.

A paused folder, or one waiting for a device to connect, shows no fill. Uploads from
a Send Only folder show no fill yet. With Reduce Motion the sweeping band is a steady
tint.

### Browse a folder on the Mac

Click a folder in **Folders** to list its files without opening Finder. The top bar
holds ‹ (back), a clickable path (**Folders › Music › 2024**), **Reveal in Finder**
and ⓘ for the folder's details and actions. Under it, a row of filter chips works as on
iPhone and iPad (below): **Downloaded**, then **All**, **Folders Only**, **Audio**,
**Video**, **Images** or **Documents**, then one chip per Finder tag color used in the
folder you are looking at.

- The table has **Name**, **Date Modified**, **Date Created**, **Size** and **Kind**
  columns; click a heading to sort, again to reverse. Finder color tags show as dots
  after a name. Folders stay first and show their total size and
  item count once counted.
- Double-click (or press Return on) a subfolder to open it, or a file to preview it in
  Quick Look. ⌘↑ goes up one level, and from the top back to Folders.
- Right-click for **Quick Look**, **Open with Default App**, **Reveal in Finder**,
  **Copy Path** and **Share…**. Reveal in Finder at the top shows the selected items,
  or the current folder when nothing is selected.
- The toolbar search field filters the current level by name.
- The **Status** column says **On this Mac**, **Downloading** or **Online only**, with a
  time estimate.
- Documents stored as bundles, such as `.rtfd` or `.pages`, open as files.

As on iPhone and iPad, the list updates as files arrive and is read-only: move, rename
or delete files in Finder.

### Browse a folder on iPhone and iPad

Tap a folder in **Folders** to see what is inside. Subfolders come first and show their
size and file count; files show their size and when they changed. Open subfolders and
tap a file to open it. Audio and video play in Mississipeer's player, which remembers
your position and has picture in picture (also started by leaving the app while a video
plays); **Done** closes it and playback continues in Media → Now Playing. Other files
open in Quick Look. MKV and similar files play after a one-time copy (see
[Library and playback](library-and-playback.md)). A format Mississipeer cannot play
yet, such as VP9 or WMV video, says so; share it to an app that plays it. **Search** filters the current level by name.

- Swipe left on a downloaded file or folder for **Remove Download** (or **Stop
  Download** while it is still arriving), in folders that download only what you
  choose. Swipe right for **Share** and **Quick Look** on a file that is here, or
  **Download** on one that is not.

- Tap the folder name in the top bar to see the path from this folder back to its top.
  Choose a level to jump back to it, or **Folders** to return to the list.
- The **sort** button at the top right sorts by **Name**, **Date Modified**, **Date
  Created** or **Size**. Choose the same option again to reverse the order. Files not on
  this device have no creation date yet and sort by when they changed.
- Under the search field, a row of chips filters the list; swipe it sideways to see
  them all (it only moves sideways). **All**, **Folders Only**, **Audio**, **Video**, **Images** and
  **Documents** pick a kind; kind filters keep subfolders visible so you can still
  open them. **Downloaded** shows only what is on this device, and combines with a
  kind: **Downloaded** with **Video** lists the videos you can watch offline.
  **Downloaded** appears once the folder has something that is not here yet. The
  choices are remembered on this device.
- After the kind chips come the **Finder tag** colors used by items in this folder (red,
  orange, yellow, green, blue, purple, gray, as in Finder's sidebar). Tap one to show
  only files and folders with that tag; tap more to show items with any of them. Tags
  combine with the other chips: **Red** with **Video** lists the red-tagged videos.
  Unlike the kind chips, a tag hides subfolders without that tag. Only items on this
  device have tags, so **Online only** items are hidden while a tag is on. Tag choices
  are cleared when you open another folder, because each folder has its own tags.
- Swipes respond at once: the row turns **Waiting to download** as soon as you swipe,
  so you can keep scrolling and swipe the next one. Once the file starts arriving its
  row shows a progress bar with the percentage, how much has arrived and the time left;
  a folder row adds up the files downloading inside it. Progress updates every few
  seconds; a small file can finish before it shows a bar.
- While anything in the folder downloads, a **Downloading N files** row at the top
  shows what is left, the speed and the time left. Tap it to see each download's bar.
- Finder color tags show as dots after a file's name when the file on this device
  carries them. Tags set on a Mac arrive with the file (see "Finder tags on other devices" below).

The list updates as files arrive, about a second after a burst of changes settles;
pull down to refresh at once. Files only on other devices appear as **Online only**
(see "Selective sync" above), including inside subfolders that have nothing on this
device yet. It is read-only. To move, rename or delete files, use the Files app.
3. Keep the app open. Choose the files you want, or **Download Everything**. The source
   must be online with Mississipeer running, and its share must still accept new
   recipients.

If the phone says **"The source signature on this share key is invalid"**, the
key came from a Mac running a build from before 2026-10-15, which saved its keys
in a way that broke their signatures. Update Mississipeer on the source Mac,
press **Rotate Keys** once in the folder's Share sheet, and copy the new key.
Devices that already joined stay connected
([DEC-0026](../decisions/DEC-0026-whole-second-share-timestamps.md)).

Joined files land in a new folder under **Files → On My iPhone/iPad → Mississipeer**,
which is excluded from iCloud Backup. Sync runs only while Mississipeer is open
and stops when you leave the app. Swipe a folder to pause or disconnect it;
disconnecting keeps the files on the device and deletes nothing elsewhere.
Deleting a file in the Files app inside a Read & Write folder deletes it on
your other devices too ([DEC-0025](../decisions/DEC-0025-ios-join-by-key-managed-storage.md)).

### Finder tags on other devices

Color tags you set in Finder on a Mac follow the file to your other devices: other Macs
show them in Finder, and iPhone and iPad show them as dots in the folder browser. They
travel with the file in Send & Receive and Send Only folders on the Mac. A tag change
reaches the others like an edit, but nothing is downloaded again. Update every Mac: one on
an older version neither sends nor keeps tags.

- Tags set in a Mac's **Receive Only** folder stay on that Mac.
- Tags set in the Files app on iPhone or iPad stay on that device.
- Editing a file on a device that does not send tags (iPhone, iPad, or an older Mac)
  removes its tags on the Macs, as saving a new copy of a file does.

See [DEC-0045](../decisions/DEC-0045-finder-tags-between-devices.md).

## Private folders

Private hides a folder from Folders and Media until you unlock it with Face ID,
Touch ID, or your device passcode or Mac login password
([DEC-0033](../decisions/DEC-0033-private-mode.md)).

- **Make a folder private:** on Mac, the folder's **…** menu or right-click →
  **Make Private…**; on iPhone and iPad, the folder's ⓘ button or touch and hold →
  **Make Private…**. The folder disappears, along with its media, search results and
  playlist entries. It keeps syncing exactly as before, and other devices are not
  told.
- **Show private folders:** tap or click the **lock** at the top of Folders or Media
  and authenticate. Private folders come back with a small lock beside their name.
  Tap the lock again to hide them.
- **Private locks again by itself:** on iPhone and iPad, as soon as you leave the
  app; on Mac, when you hide the app, close or minimise its last window, lock the screen,
  or the Mac sleeps. When you come back you are on the Folders list, not in the private
  folder you left. Each time the app opens it starts locked. Playback of a private item stops when Private locks.
- **Remove from Private** (shown only while unlocked) makes the folder ordinary again.
- **iPhone and iPad: hidden from the Files app.** A private folder's files leave
  **Files → On My iPhone/iPad → Mississipeer**, so neither Files nor another app's file
  browser can list them. **Remove from Private** puts them back. **Disconnect** also
  moves them back into Files first, so they never become unreachable; nothing is deleted.
- **Mac: files stay in place.** A private folder stays where it is and remains
  visible in Finder.
- **Make Private needs a passcode.** It is refused on a device with no passcode or
  password, because the folder could never be shown again. If you remove the passcode
  later, private folders keep syncing but stay hidden until you set one.

Private hides folders; it does **not** encrypt them. Anyone using your unlocked
device, a backup, or Finder on your Mac can still reach the files.

## Sync over a USB cable

Devices that already sync a folder can sync over a cable, with no Wi-Fi and no
internet ([DEC-0037](../decisions/DEC-0037-usb-cable-sync.md)). There is no button:
plug in, open Mississipeer on both devices, and sync starts by itself within about
10 seconds.

**The cable always wins.** While the cable works, sync between those two devices goes
only through it, even if Wi-Fi, Personal Hotspot or the internet is also available. A
connection that was running another way is dropped and resumes over the cable within
seconds. When you unplug, or the iPhone or iPad leaves Mississipeer, sync goes back to
Wi-Fi or the internet by itself. Other devices are not affected.

**Mac and iPhone or iPad.** Use a normal USB cable.

1. The first time, unlock the iPhone or iPad and tap **Trust** when it asks whether
   to trust this computer.
2. Open Mississipeer on the Mac.
3. Open Mississipeer on the iPhone or iPad, with sync on, and keep it open and
   unlocked. iPhone and iPad sync only while the app is in front.

**See how you're connected.** A small icon next to each folder's peer count shows how
its online devices are reached:

- a cable plug: a USB cable or Thunderbolt Bridge;
- the Wi-Fi symbol: Wi-Fi or another local network, including Personal Hotspot;
- a globe: the internet, directly or through a relay.

On the Mac it is in the **Peers online** column and in the status bar at the bottom of
Folders. On iPhone and iPad it is in each folder row, next to the device status at top
left, and as **Connection** in a folder's ⓘ details. Hover over it on the Mac, or use
VoiceOver, for the words, such as "Connected by cable". While private mode is locked, a
private folder's devices are left out. A device listed under Settings › Trusted Devices
also shows **USB cable** or **Thunderbolt Bridge** as its transport. The cable carries the same encrypted connection as Wi-Fi, checked against the same device
identity; it trusts nothing new. With "Keep syncing after Mississipeer quits" on, the
Mac side keeps working after the Mac app quits.

**Mac and Mac.** Use a Thunderbolt or USB4 cable. macOS creates a **Thunderbolt
Bridge** network between the two Macs, and Mississipeer finds the other Mac on it as
on any local network. If they do not find each other, check that Thunderbolt Bridge
is listed in System Settings › Network on both Macs. The connection shows as
**Thunderbolt Bridge**. Not yet tried between two Macs.

Limits:

- iPhone to iPad by cable is not possible. iOS gives apps no way to connect two
  devices over a cable.
- The devices must already share the folder. Sharing a new folder still needs a share
  key or QR code.
- Tried between a Mac and an iPhone; not yet with an iPad, by unplugging, or between
  two Macs. See the evidence.

## Coexistence with standalone Syncthing

Mississipeer uses its own Syncthing process, home, database, GUI port, and sync
port. It never reads, modifies, stops, or shares an independently installed
Syncthing. Stopping Mississipeer leaves a standalone Syncthing running.

## What sync does not do

- On iPhone and iPad it syncs only while the app is open, on both devices. Pairing
  and accepting folder offers are not available there yet. See "iPhone and iPad" above.
- It cannot sync an iPhone and an iPad over a cable between them (see "Sync over a
  USB cable").
- It does not execute configuration changes on another Mac remotely.
- It does not resolve conflicts automatically.
- It cannot remove downloads in a folder until selective sync is on for it. Online-only items
  appear inside Mississipeer only, not in Finder or the Files app, and an online-only
  item in Media must be downloaded from the folder before it plays.

## Related

- Design and invariants: [`../systems/sync-engine.md`](../systems/sync-engine.md)
- Trust details and residual risks: [`../systems/trust-and-manifests.md`](../systems/trust-and-manifests.md)
- Decisions: [`../decisions/DEC-0010-pairing-eviction-and-first-claim.md`](../decisions/DEC-0010-pairing-eviction-and-first-claim.md), [`../decisions/DEC-0011-non-destructive-sync.md`](../decisions/DEC-0011-non-destructive-sync.md)
