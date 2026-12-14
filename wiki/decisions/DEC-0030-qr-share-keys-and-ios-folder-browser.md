---
id: DEC-0030
status: accepted
date: 2026-11-05
---

# DEC-0030 — Share keys travel by QR code; iPhone and iPad browse folders read-only

## Context

Moving a share key between devices meant copying and sending a long link. The Mac
showed a small QR code but nothing in the app could read one, and iPhone and iPad could
neither show nor scan one. Tapping a folder on iPhone or iPad opened only its share
sheet, so the app offered no way to see the files inside. `AGENTS.md` still said iOS
has no QR scanner, written before iOS gained join and share.

The macOS app also runs under the Hardened Runtime without the camera entitlement, so
camera scanning could not work on a signed build. That affected pairing too.

## Decision

- **QR on every platform.** A source's Share sheet shows the selected key as a QR code on
  iPhone, iPad and Mac. **Scan a QR Code** on iPhone and iPad, and **Scan QR Code…** on
  Mac, fill the key entry sheet and check the key as if it had been pasted.
- **The format does not change.** The code holds the existing signed
  `mississipeer://share` URL, so DEC-0006 is not engaged. A scanned key passes the same
  signature and capability checks. A QR code is as powerful as the key: anyone who can
  photograph it can join until keys rotate.
- **Only the source shows keys.** A joined folder still cannot be shared onward (DEC-0029).
- **A camera is optional.** A device without one, or with access denied, is told so and
  can still paste. iOS pairing remains unbuilt, so scanning there accepts share keys only.
- **Mac camera entitlement.** `com.apple.security.device.camera` is added to the macOS app
  only. The helper and CLI do not get it.
- **The iOS browser is read-only.** Tapping a folder lists its contents. Subfolders open
  another level and files open in Quick Look. It offers no move, rename or delete: in a
  Read & Write folder those would reach other devices, so they stay in the Files app with
  its existing warning. It shows only files on this device, because no catalogue of
  remote files exists until selective sync.
- **What the listing leaves out.** Hidden items, which covers Syncthing's metadata and
  temporary files, and symbolic links, because a peer can sync a link pointing outside the
  folder. A directory outside the folder root is refused.

## Consequences

- Tapping a folder now browses it. Its share sheet moved to the browser's toolbar and
  the row's context menu.
- Physical camera scanning must be accepted on devices. The Simulator has no camera.
- Browsing files that are not on the device remains V1 work under selective sync.

## Amendment — 2026-11-19: the Mac browses folders too

The owner asked to see a folder's files on the Mac without going to Finder, keeping
**Reveal in Finder** at the top. Clicking a Folders row now shows the same read-only
listing in place of the table (`MacFolderBrowserView`). The same rules apply: hidden
items and symbolic links are left out, a directory outside the root is refused, only
files on this Mac are shown, and nothing moves, renames or deletes files. Opening a file
uses Quick Look or the default app, which is a local read. Details moved from double-click
to the row menu and the browser's ⓘ button.
