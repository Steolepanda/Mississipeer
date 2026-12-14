---
id: DEC-0026
status: accepted
date: 2026-10-15
---

# DEC-0026 — Share keys and join proofs are signed with whole-second dates

## Context

A share key (`ShareInvite`) and a join proof (`ShareJoinProof`) are signed
over canonical JSON that includes `issuedAt` and `expiresAt`. Until now both
dates were rounded to the millisecond before signing. `configuration.json`
stores keys and proofs with ISO-8601 dates (`SyncConfigurationStore`, and the
helper's mirror of it), which keep whole seconds only. So every key or proof
reloaded from disk had lost its milliseconds and no longer matched its
signature, and:

- the Mac's Share sheet showed a key that every recipient rejected with "The
  source signature on this share key is invalid" once the app had reloaded its
  configuration (the 2026-10-07 report, and the 2026-10-15 iPhone join);
- an iOS join queued until the engine starts (DEC-0025) would fail to resume,
  because the queued key is re-verified after a reload;
- the source re-verifying an active joiner's persisted proof would fail.

Keys copied straight after creation worked, which is why the two-Mac test
passed after Rotate Keys.

## Decision

- New share keys and join proofs round `issuedAt` and `expiresAt` **down** to a
  whole second before signing. Whole seconds survive the ISO-8601 round trip
  exactly, and rounding down keeps `issuedAt` from landing in the future.
- Verification is unchanged: it checks the dates exactly as they appear in the
  payload. Fields, signature construction, MAC construction, expiry windows
  (30 days for keys, 15 minutes for proofs), and every rejection path stay as
  they are. A key from an older build whose milliseconds are still intact
  (copied straight after creation) keeps verifying.
- The configuration's date format does not change, so no schema bump or
  migration is needed and older app/helper builds read new files.

## Consequences

- Keys already stored on a source Mac are broken and cannot be repaired (the
  lost milliseconds are not recoverable). The owner must press **Rotate Keys**
  once in the Share sheet after updating. Existing enrollments are unaffected.
- A recipient on an older build accepts the new keys; nothing about the format
  is version-gated.
- `FolderSharingTests.testKeysAndProofsStillVerifyAfterAConfigurationReload`
  saves a key and proof with a fractional-second timestamp through the real
  store, reloads them, and re-verifies both.
