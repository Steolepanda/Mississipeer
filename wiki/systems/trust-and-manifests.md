# System: Trust and Manifests

> Last reviewed: 2026-12-05 (signed share formats moved to PeerSyncKit)

Peer trust without Syncthing ACLs: one installation identity, signed pairing and
share envelopes, a bounded share-enrollment bootstrap, and signed status
manifests on a hidden control folder.

## Key files

| File | Role |
| --- | --- |
| `Mississipeer/Core/Services/DeviceIdentityStore.swift` | Ed25519 identity creation, storage, signing, verification |
| `PeerSyncKit/Sources/PeerSyncKit/ShareFormats.swift` | The signed invite and join proof, `SharePermission`, device/folder ID validation (DEC-0041 step 5) |
| `Mississipeer/Shared/FolderSharing.swift` | Mississipeer's link scheme, label prefix and error text for those formats; share records, pending operations, recipient names, enrollment policy |
| `Mississipeer/Shared/ShareBootstrapState.swift` | Provisional→proof→active phase machine and admission policy |
| `Mississipeer/Sync/Syncthing/SignedManifestRepository.swift` | Reads and validates peer manifests; replay high-water marks |
| `Mississipeer/Core/Models/SyncDomain.swift` | Envelope, manifest, and error models |
| `Mississipeer/Core/Models/SyncDiagnosticsReport.swift` | Redacted support report |

## Identity

- One identity per installation: a `UUID` plus a raw Curve25519 signing
  (Ed25519) key. Public key 32 bytes; signature 64 bytes.
- Stored as a generic-password Keychain item, service
  `com.steolepanda.mississipeer.device-identity`, account `installation`, in the
  app/helper access group ending `com.steolepanda.mississipeer.shared`,
  accessibility `AfterFirstUnlockThisDeviceOnly`.
- Creation is race-safe: if two processes create at once, the loser re-reads and
  adopts the winner's identity.
- Fingerprint is the first 10 bytes of SHA-256 of the public key, uppercase
  colon-separated hex.
- A Local Test build stores the identity as plaintext `local-test-identity.json`
  with mode `0600` instead of using the Keychain (`DEC-0009`).
- There is no Secure Enclave backing, attestation, key rotation, or revocation.

## Pairing envelope

A `mississipeer://pair?v=1&data=…` URL carries installation ID, display name,
platform, role, public key, capabilities, Syncthing device ID, and control
folder ID. Decoding checks scheme/host, base64, version, and a 32-byte key. The
envelope is **not signed**; its fields are self-declared.

`pair(using:)` rejects an invalid envelope, self-pairing, and — importantly — a
different key for an already-trusted installation ID or Syncthing device ID
(`identityConflict`). Same identity and key re-pairs idempotently.

## Share invite and join proof

- An invite (`mississipeer://share?...`, version 2) binds share ID, folder ID,
  permission, source installation and Syncthing identity, a 32-byte capability,
  and an expiry (default 30 days). It is Ed25519-signed by the source.
- The recipient joins with a `ShareJoinProof` (version 2) bound to the invite:
  recipient installation ID, Syncthing device ID, public key, 16-byte nonce, an
  HMAC-SHA256 of the capability, and the recipient's signature. Default proof
  expiry is 15 minutes.
- The proof travels inside a Syncthing pending-folder label
  (`Mississipeer Share Join v2:` prefix, ≤2048 chars).
- Both formats are in PeerSyncKit since 2026-12-05, unchanged. The `mississipeer` scheme and the
  label prefix come from `PeerSyncNames.mississipeer`, so another app's links and labels are
  refused. The package's tests hold an invite and a proof made before the move, valid to 2099.
- The source's `ShareEnrollmentEngine` verifies the proof, matches it to an active
  share and invite, and admits the device in two bounded stages: provisional (zero
  folders) then active. Read-only is policy-mapped to Syncthing `receiveonly`; it is
  not a daemon ACL. A Mac runs the engine in its helper; an iPhone or iPad runs it
  in the coordinator only while the app is in the foreground (DEC-0029).
- A waiting recipient replaces a proof with under 5 minutes left, or an expired one,
  only when the connected source reports `remoteState: notSharing` for that folder.
  It needs a still-valid invite, and the source checks the new proof in full. It then
  pauses and resumes the folder, because Syncthing does not re-announce a label-only
  change (DEC-0029).

## Member lists

The source announces a signed list of a share's active members, and each member adds the
others to that folder (`Shared/ShareMemberList.swift`,
`Shared/ShareEnrollmentEngine+Members.swift`, DEC-0047). Accepted only from the source's own
offer, signed with the invite's key (or a newer key from another accepted invite of the same
device and installation), for this share and folder, when newer than
`ManagedShareRecord.memberListIssuedAt`. The members are kept in `memberDeviceIDs`; they are
never paired devices and are not swept as provisional ones. A missing list removes nobody.

## Enrollment policy

- `ShareBootstrapPolicy.maximumConcurrentProvisionalDevices = 32`.
- A device may be admitted while unknown only if it is already trusted or the
  local device has an active source share and is under the provisional cap.
- Provisional devices are swept after 15 minutes if never enrolled.
- A saved pending enrollment that fails only because its proof expired is removed,
  not rejected, so a fresh proof can be checked. `rejected` blocks a device from the
  share permanently, so it is kept for every other failure (DEC-0029).
- Revocation marks the enrollment revoked, removes the device from the folder
  and provisional list, and deletes the Syncthing device only when unused
  elsewhere.
- Key rotation re-signs the invites with a new generation, invalidating old
  proofs while keeping already-active recipients active.

## Signed manifests

A manifest carries version, monotonic sequence, `emittedAt`, installation ID,
display name, Syncthing device ID, the author's public key, and device/folder
summaries. Canonical bytes are JSON with ISO-8601 dates and sorted keys; the
signature is Ed25519 over those bytes. Absolute paths and local record IDs are
deliberately absent (`DEC-0006`).

The helper writes `<installationID>.json` into `Sync/Control/manifests/` on a
relevant event or when 60 s have elapsed since its previous publication attempt,
incrementing a plaintext `manifest-sequence.txt`.

The app keeps a per-installation `(emittedAt, sequence)` high-water mark in
`Sync/accepted-manifest-sequences.json` and accepts a manifest when its timestamp
is newer, or its timestamp is equal and its sequence is higher. Timestamp leads
sequence deliberately, so a device that lost its counter can restart at 1 with
a newer timestamp while a captured older manifest is still refused.

## Rejection rules

- Invite: bad shape/scheme/base64/JSON, wrong version, bad signature, oversize
  (>32 KiB payload, >48 KiB URL), expired, or invalid field sizes.
- Proof: bad label/prefix/JSON, oversize label, wrong version or field sizes,
  binding mismatch (share, variant, folder, source, recipient key), capability
  MAC mismatch, or bad recipient signature.
- Bootstrap: wrong device ID, repeated nonce, or promotion without a pending
  proof.
- Folder ID: must be well-formed (≤128 printable ASCII, no separators) and not
  already managed. This closes the peer-supplied folder-ID repointing path,
  which would otherwise overwrite whichever daemon folder matched the ID.
- Manifest: skip a decode failure, the local installation, a pinned-key
  mismatch, a bad signature, a non-newer `(emittedAt, sequence)`, a device-ID
  mismatch, an attempt to overwrite a non-empty pinned key, or an installation
  ID another record already represents. Manifests ≥180 s old are ignored.

## Residual weaknesses (do not overstate the guarantees)

- **First-claim window.** A device admitted by local discovery has no
  out-of-band key binding, so the first signed manifest naming its Syncthing
  device ID pins its key. Closing this needs fingerprint confirmation or
  Syncthing attestation (`DEC-0010`).
- **Self-declared pairing fields.** A new pairing code's installation ID,
  Syncthing device ID, and key are unverified. Signing the envelope would not
  help: a signature only proves possession of the key the envelope carries.
- **No clock-skew grace.** Expiry and freshness comparisons are strict, so a
  fast-clocked peer's manifest or invite is discarded with no tolerance.
- **Replay state depends on the date strategy matching.** An ISO-8601
  encoder/decoder drift would silently empty the accepted-sequences state.
- `SharePolicy.validateEnrollment(usedNonces:)` defaults to an empty list and no
  production caller supplies nonces, so that replay check does not fire in
  production; replay is blocked instead by persisted-proof equality in the
  helper.
- `ShareBootstrapState` is a test-only state machine. Production uses
  `ShareProvisionalDevice` plus the two policy predicates.

## Format constants

| Item | Value |
| --- | --- |
| Invite version | 2 |
| Invite default expiry | issued + 30 days |
| Invite payload / URL caps | 32 KiB / 48 KiB |
| Proof version | 2 |
| Proof default expiry | issued + 15 min |
| Proof label prefix | `Mississipeer Share Join v2:` |
| Nonce / capability / key / signature | 16 / 32 / 32 / 64 bytes |
| Envelope version | 1 |
| Manifest version | 1 |
| Manifest freshness | 180 s |
| Provisional cap / sweep | 32 devices / 15 min |
| Fingerprint | SHA-256, first 10 bytes |

## Diagnostics redaction

`SyncDiagnosticsReport.make` omits device IDs, keys, fingerprints, API keys, raw
errors, and absolute paths; free-text values are single-lined and truncated to
120 characters. It does emit a folder's own name and the last path component of
a pending share destination, which is worth knowing when reviewing a report.

## Tests

- `FolderSharingTests` — invite tamper/redaction/size, join-proof binding and
  replay, bootstrap phases and nonce replay, admission policy and checksum,
  multi-recipient independence, revocation/rotation re-checks, destination
  safety, v1 fixture migration.
- `Phase2SyncTests` — envelope version, manifest tamper/replay/staleness/path
  omission, lost-counter recovery, identity-file privacy, diagnostics redaction.
- `MississipeerTests` — pairing refusal of an already-trusted device; a phone refuses
  to share outside the managed root.
- `ShareEnrollmentEngineTests` — the full enrollment pipeline against a scripted
  Syncthing: admission, bad capability and signature, revocation, stop-accepting
  (including the final gate), expiry recovery, proof refresh triggers.

## Related

- [`../decisions/DEC-0005-shared-identity-signed-manifests.md`](../decisions/DEC-0005-shared-identity-signed-manifests.md)
- [`../decisions/DEC-0006-manifest-privacy.md`](../decisions/DEC-0006-manifest-privacy.md)
- [`../decisions/DEC-0010-pairing-eviction-and-first-claim.md`](../decisions/DEC-0010-pairing-eviction-and-first-claim.md)

## Share keys as QR codes

`Features/Sync/QRCodeSupport.swift` renders the existing signed `mississipeer://share`
URL as a QR code and reads one with the camera on iPhone, iPad and Mac
([DEC-0030](../decisions/DEC-0030-qr-share-keys-and-ios-folder-browser.md)). The format
is unchanged, and a scanned key goes through the same validation as a pasted one.
`FolderBrowserListing` is the read-only listing behind the iOS folder browser and
the Mac one (`MacFolderBrowserView`, shown in place of the Folders table). A document
package (`.rtfd`, `.pages`, an app bundle) is listed as one file of its total size and
counts as one file in folder totals; the system package flag decides, falling back to
the extension's declared type. `merged(local:remote:directory:isSelective:selectedPaths:onlineOnlyPaths:)`
adds the items other devices have from the coordinator's one-level global listing,
marked `.downloading`, `.queued`, `.waitingForDevice` or `.onlineOnly` (DEC-0031,
DEC-0032); `canRemoveDownload` decides where Remove Download is offered; hidden remote names are dropped like
local ones, and a directory that exists only remotely lists as empty rather than as an
error. It leaves
out hidden items and symbolic links and refuses a directory outside the folder root. Its
`summary(of:)` counts a subfolder's files and bytes recursively under the same rules,
off the main thread and cancellable; `arranged(_:sort:ascending:filter:summaries:)`
keeps folders first and sorts by name, modification date or size; `ancestry(of:root:)`
builds the title's path menu. The browser pops back to a chosen level through a shared
`FolderBrowserNavigator`: the view one level above the target dismisses itself, which
removes every deeper level. Sort and filter choices are per-device `@AppStorage`
values, not configuration. On the Mac the path bar sets the browsed directory directly
(no navigation stack), and the table's column sort is view state only.
