---
id: DEC-0029
status: accepted
date: 2026-11-05
---

# DEC-0029 — iPhone and iPad share folders; join proofs refresh while waiting

## Context

iPhone and iPad could join a share but not create one, because enrollment ran only
in the Mac helper. Resilio Sync can share from a phone, and V1 is judged by whether the
owner can stop using it. A phone also differs from a Mac helper: nothing runs while the
app is closed (DEC-0014, DEC-0021). That exposed two defects in the existing rules:

- A join proof lasts 15 minutes, and a source ignores an expired one without telling the
  recipient. A device that joined more than 15 minutes before the source next ran was
  stuck until it disconnected and joined again.
- A saved `pending` enrollment whose proof expired was marked `rejected`. That blocks the
  device from the share for good, and rotating keys does not clear it. Suspending a phone
  in the middle of an admission could cause this.

The owner approved this design on 2026-11-05.

## Decision

- **Shared engine.** Enrollment, provisional admission, revocation reconciliation and
  recipient labels move to `Shared/ShareEnrollmentEngine.swift`, behind small protocols
  for the configuration file and Syncthing's REST API. The Mac helper still runs it from
  its 5 s loop, and the Mac app does not run it. On iPhone and iPad the coordinator runs
  the same passes at the same 5 s interval, only while its event source runs. No timing
  constant is added.
- **Phone-originated folders.** `createOrReuseShare` is allowed on iOS only strictly
  inside `Documents/Mississipeer`. **Share a Folder** always makes a new directory, as
  joins do. **Copy a Folder from Files** copies in and only reads the original. Sharing a
  Files folder in place is not offered, because the engine cannot keep security-scoped
  access across launches.
- **Same source rules as Mac.** A folder starts Send Only with a Read Only key, and Read &
  Write needs explicit confirmation. The source name is the device kind (DEC-0027), and a
  recipient may announce the same kind as its source, so two iPhones keep their label. A
  joined folder cannot be shared onward.
- **iCloud Backup.** A phone-originated folder may be the only copy, so it is backed up.
  Joined folders stay excluded. This amends DEC-0025: the flag moves from the root to each
  folder. Everything already under the flagged root stays excluded, including disconnected
  folders, and the root is cleared last.
- **Recipient refreshes its proof.** When a proof has under 5 minutes left or has expired,
  the invite is still valid, the folder is not paused, and the connected source reports
  `remoteState: notSharing` for the folder, the recipient makes a new proof and updates the
  folder label. Syncthing does not re-announce a label-only change, which the first
  two-Simulator run showed, so the recipient then pauses and resumes that one folder to
  re-announce it. The source's report is the only trigger, so a folder syncing with its
  source is never rewritten and nothing happens while the source is away.
- **Expiry alone no longer rejects.** A saved pending enrollment that fails only because
  its proof expired is removed, and its device is taken back off the folder. The next proof
  gets the full check. Any other failure still rejects.
- **Closed source app.** Nothing happens on the source until it is opened. There is no
  background attempt and no hub. Both devices must have the app open to join and to
  transfer, and the Share sheet, join notice and folder row say so.

## Consequences

- Signed formats are unchanged. `ShareJoinProof.make`, its fields, MAC, signature and
  15-minute lifetime stay as they were (DEC-0006, DEC-0026).
- An expired proof is still never admitted. Capability, signature, binding, revocation and
  stop-accepting checks are unchanged. Only one rejection path changes, and only for expiry,
  and it admits nothing by itself.
- A device can make new proofs only while it holds a valid key, so rotating keys or stopping
  new devices still cuts it off. A revoked device may re-offer about every 10 minutes while
  connected through another share; the source refuses each one.
- A phone source admits unknown devices with no folders, up to the existing limit of 32,
  only while a share accepts new devices, as a Mac does.
- Removing a recipient deletes nothing on either device, and the recipient is still not told
  (known gap).
- A key is a bearer secret, and the Share sheet says so.
- Not covered: manifests (WP2.2), iOS pairing and `acceptFolder`, background sync, and
  transfer between phones without both apps open.
