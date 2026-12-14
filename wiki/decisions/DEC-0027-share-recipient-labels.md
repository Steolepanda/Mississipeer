---
id: DEC-0027
status: accepted
date: 2026-10-15
---

# DEC-0027 — Share recipients are labelled from their Syncthing hello name

## Context

The source Mac's Share sheet lists each enrolled destination so the owner can
revoke one. Every row read "Shared Mac": the helper looked the joiner up in
Syncthing's pending-devices list, but stage one of the bootstrap had already
configured the device, which removes it from that list, so the lookup always
fell back to the placeholder. On 2026-10-15 a MacBook Air, an iPhone XS Max and
an iOS Simulator were indistinguishable.

The names Syncthing actually held were not usable as they were either: the
MacBook announced its LAN hostname (`…-Air.lan`), the Simulator announced its
host Mac's tailnet hostname (the source's own name, with a private domain), and
the iPhone announced `localhost`.

The signed join proof carries no name or platform. Adding one would change a
signed payload format (DEC-0006).

## Decision

- The source derives the label from the name the recipient's Syncthing
  announced in its hello, taken from the pending-device entry, Syncthing's
  configured device name (which Syncthing fills from the first hello), or the
  provisional record, in that order. `ShareRecipientName.displayName` keeps
  only the first DNS label of a hostname, caps it at 40 characters, and rejects
  `localhost`, addresses, blanks, the old placeholder, and a name equal to the
  source's own. Anything rejected becomes **Unnamed device**.
- A `DeviceConnected` event's hello name refreshes an existing label. An
  uninformative hello never replaces a real name. Enrollments stored as "Shared
  Mac" by older helpers are repaired once from Syncthing's configured name.
- The sheet shows Syncthing's seven-character short device ID next to the name,
  so two devices with the same name stay distinguishable. The full device ID is
  still never shown.
- On iPhone and iPad, the embedded engine renames its own Syncthing device to
  "iPhone" or "iPad" (by interface idiom) instead of `localhost`. The owner's
  personal device name is not used. Macs keep Syncthing's hostname default.
- No signed payload, `configuration.json` schema, or Syncthing option changes.

## Consequences

- The label is an unauthenticated display hint, like any hello name; it does
  not identify a device. The short ID is the reliable distinguisher.
- An iPhone that joined before this change announces "iPhone" only after it
  updates and reconnects; until then its row reads Unnamed device.
- Two iPhones both read "iPhone" and differ only by short ID.
- `FolderSharingTests.testRecipientNamesAreDistinctAndCarryNoAddresses` and
  `testRecipientLabelRefreshRepairsPlaceholderWithoutLosingRealNames` cover the
  rules with the announcements observed on 2026-10-15.
