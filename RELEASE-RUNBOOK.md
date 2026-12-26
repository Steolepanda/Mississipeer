# Phase 2 Release Runbook

The single path from source to a validated, distributed Phase 2 build. Every
command here is verified against the current tree except where marked
**blocked on credentials**.

Current state, verified 2026-09-23:

- 64 unit tests and 2 real-daemon integration tests pass; iOS device and
  Simulator builds succeed.
- A Release archive builds with the exact bundle layout the validator requires,
  and satisfies every non-signature check: arm64-only app, helper, and
  Syncthing; MPL-2.0 licence embedded; Syncthing reporting exactly `v2.1.2`.
- Not done, because the credentials do not exist on this machine: Developer ID
  signing, notarization, stapling, and Gatekeeper assessment.

---

## Step 0 — Prerequisites (blocked on credentials)

Verified by inspecting the login and System keychains:

| Needed | Status |
| --- | --- |
| `Developer ID Application` certificate + private key | **missing** |
| `notarytool` Keychain profile | **missing** |
| Apple Development certificate | present |
| Team `ABCDE12345` (Your Name) | present, profiles valid to 2027 |
| Developer ID Certification Authority intermediates | present |

The only code-signing identity installed is
`Apple Development: Your Name (ABCDE67890)`. Note that
`security find-certificate -c "Developer ID"` matches the Apple *intermediates*,
which is easy to mistake for a signing certificate — check with
`security find-identity -v -p codesigning` instead.

A Mac provisioning profile is not required; Developer ID distribution needs the
certificate and key only.

### Create the certificate

1. On the Mac that will sign, open **Keychain Access → Certificate Assistant →
   Request a Certificate From a Certificate Authority**. Save the CSR to disk.
   The private key is generated here, so the CSR must be created on the signing
   Mac.
2. At developer.apple.com → **Certificates, Identifiers & Profiles →
   Certificates → +** → **Developer ID Application** → upload the CSR →
   download and double-click to import.
3. Confirm:

   ```sh
   security find-identity -v -p codesigning
   ```

   Expect a second line reading `Developer ID Application: …`.

### Store notary credentials

Create an app-specific password at appleid.apple.com, then:

```sh
xcrun notarytool store-credentials MississipeerNotary \
  --apple-id "<your-apple-id>" \
  --team-id ABCDE12345 \
  --password "<app-specific-password>"
```

An App Store Connect API key (`.p8`) works too, via `--key`, `--key-id`, and
`--issuer`.

---

## Step 1 — Verify the pinned Syncthing artifact

```sh
cd Mississipeer
Scripts/bootstrap-syncthing.sh
```

Downloads only the official `v2.1.2` macOS arm64 archive, verifies the GPG
signature against release key
`FBA2 E162 F2F4 4657 B38F 0309 E566 5F9B D597 0C47`, confirms an arm64-only
executable, and copies the MPL-2.0 licence beside it. Release builds fail
without both files.

## Step 2 — Run the automated gates

From the repository root, first check the documentation:

```sh
scripts/verify-docs
```

Then, from `Mississipeer/`:

```sh
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test

Scripts/test-real-syncthing.sh

xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Expected: `verify-docs` reports 0 errors; 75 unit tests and 2 real-daemon tests
pass with 0 failures; the iOS build succeeds. The two real-daemon tests exercise
a live pinned Syncthing process and a two-daemon share bootstrap.

If Xcode's default DerivedData location is not writable, add
`-derivedDataPath <writable path>` to each `xcodebuild` invocation.

## Step 3 — Archive

```sh
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "$PWD/.build/Mississipeer.xcarchive" archive
```

Confirm the archive contains:

```text
Mississipeer.app/Contents/Library/LoginItems/MississipeerSyncAgent.app
Mississipeer.app/Contents/Helpers/mississipeerctl
MississipeerSyncAgent.app/Contents/Resources/Syncthing/syncthing
MississipeerSyncAgent.app/Contents/Resources/Syncthing/MPL-2.0.txt
```

`Scripts/validate-release.sh` requires the helper, CLI, daemon and licence. The
CLI also passes arm64-only, Developer ID, Hardened Runtime, timestamp and debug
entitlement checks; it is covered by the app's notarization/stapling/Gatekeeper
gate. iOS bundles must contain neither the Mac helper nor `mississipeerctl`.

## Step 4 — Validate, notarize, staple

```sh
NOTARY_KEYCHAIN_PROFILE=MississipeerNotary \
Scripts/validate-release.sh \
  "$PWD/.build/Mississipeer.xcarchive/Products/Applications/Mississipeer.app"
```

The script requires arm64-only nested executables, Syncthing `v2.1.2`,
Developer ID signatures, Hardened Runtime, secure timestamps, absence of the
debug entitlement, an `Accepted` notarization, a valid staple, and a passing
Gatekeeper assessment. It fails rather than continuing if notarization
credentials are absent.

Expected final line:

```text
Developer ID, nested-code, arm64, notarization, stapling, and Gatekeeper checks passed.
```

Sanitized evidence lands in `.build/phase2-evidence/<date>/`. Do not add
`runtime.json`, `configuration.json`, the Syncthing home, or Keychain exports
to it — the script already excludes raw errors, peer addresses, credentials,
filesystem paths, public keys, and full device identifiers.

## Step 5 — Distribute and run the physical matrix

Use the stapled Release build from Step 4, not the Local Test package, for
release evidence. Run `Scripts/phase2-physical-validation-checklist.md` on the
three Apple-silicon Macs, capturing **Copy Redacted Diagnostics** before and
after each scenario.

For an early functional pass before Step 0 is unblocked, the ad-hoc Local Test
package is usable and must be labelled **LOCAL TEST — NOT RELEASE EVIDENCE**:

```sh
Scripts/build-local-test-zip.sh   # writes .build/Mississipeer-ThreeMac-Test.zip + .sha256
```

Verify the ZIP hash on each Mac before expanding, install to `/Applications`,
and use a disposable test account. Build it immediately before the run: the
package embeds the current source, and an older ZIP tests code that no longer
exists. It enables a per-user LaunchAgent instead of `SMAppService`, and
diagnostics label it **Local Test · not for release**.

## App Store Connect encryption answers

The iOS app contains Syncthing's own standard TLS, not only Apple's, and the owner chose to
distribute in France (2026-12-23). `ShareInfo.plist` therefore sets
`ITSAppUsesNonExemptEncryption` to `YES`.

1. File the declaration with ANSSI:
   <https://demarche.numerique.gouv.fr/commencer/declaration-relative-a-un-moyen-de-cryptologie>.
2. In App Store Connect choose **Standard encryption algorithms instead of, or in addition
   to…**, answer Yes to France, and upload the French document.
3. After Apple approves it, add the code it gives as `ITSEncryptionExportComplianceCode`
   in `ShareInfo.plist` and raise `CURRENT_PROJECT_VERSION` before the next upload.

Until step 3 is done, builds can still ask for export compliance. Never answer "None of the
algorithms". US export rules are separate and have not been reviewed.

## Public beta on GitHub

[DEC-0046](wiki/decisions/DEC-0046-public-beta-on-github.md). Run from the repository root
with a clean tree, because only committed files are exported. `OUT` must not exist.

```sh
OUT=<new folder>
scripts/export-public --out "$OUT" --owner Steolepanda \
  --author "Steolepanda <306712607+Steolepanda@users.noreply.github.com>" \
  --version 0.2.0-beta.1
```

Raise `CURRENT_PROJECT_VERSION` first. Build outside the home folder. In a new, deeply nested
folder the first run of the two setup scripts can stop at the key import; run them again. The
signature checks still have to pass.

It stops, committing nothing, if any of the owner's identifiers is left in a file, a file
name or PNG metadata. When it passes, build the beta from the public copy so no private path
is compiled in:

```sh
cd "$OUT/Mississipeer/Mississipeer"
Scripts/bootstrap-syncthing.sh
Scripts/build-ffmpeg.sh
MISSISSIPEER_LOCAL_TEST_ZIP="$OUT/Mississipeer-0.2.0-beta.1-mac.zip" Scripts/build-local-test-zip.sh
```

Check that the app names nothing of the owner's (`strings -a` on every Mach-O in the app,
plus `codesign -dvv`, which must say `Signature=adhoc` and show no team), then push both
copies to their public repositories and attach the ZIP and its `.sha256` to a GitHub
pre-release. A later beta is a fresh export pushed as one more commit, never the private
history.

### Mac app updates

[DEC-0050](wiki/decisions/DEC-0050-mac-app-updates.md). The signing key was created on
2026-12-26 in the owner's login Keychain, account `mississipeer-beta`; its public half is in
`Mississipeer/BetaUpdates.plist`. Never create another: betas already installed accept only this
one. Keep a backup of it. This writes the private key to a file, which belongs in a password
manager and nowhere else, never in this folder (the export and `.gitignore` both block it):

```sh
.build/sparkle/output/bin/generate_keys --account mississipeer-beta -x <private file>
```

macOS asks once before `sign_update` may use the key.

**For every beta:** also run `Scripts/bootstrap-sparkle.sh` in the public copy before
`build-local-test-zip.sh`. Publish the GitHub release with the ZIP first, then make the feed
from this repository, where the key is:

```sh
curl -fsSLo live-beta.xml https://raw.githubusercontent.com/Steolepanda/Mississipeer/updates/beta.xml
Mississipeer/Scripts/make-update-feed.py --zip "$OUT/Mississipeer-0.2.0-beta.3-mac.zip" \
  --url https://github.com/Steolepanda/Mississipeer/releases/download/v0.2.0-beta.3/Mississipeer-0.2.0-beta.3-mac.zip \
  --label "0.2.0 beta 3" --notes docs/release-notes/0.2.0-beta.3-update-window.txt --previous live-beta.xml --out beta.xml
```

For the first feed, leave out the `curl` line and `--previous`. Push `beta.xml` as the only file
on the public repository's `updates` branch. GitHub can take about five minutes to serve it.

---

## Known constraints

- **macOS support is Apple silicon only.** The app, login item, and embedded
  Syncthing are arm64-only, and the validator enforces it. The sync helper
  previously built universal, which made both packaging scripts fail; that is
  fixed.
- **Scripts must be executable.** `test-real-syncthing.sh`,
  `validate-release.sh`, and `validate-ios-archive.sh` were missing their
  executable bit, so the commands in the README failed with
  `Permission denied`. Fixed; if a copy loses the bit, run `chmod +x Scripts/*.sh`.
- **Tests write scratch under the repository.** Scratch directories live in the
  gitignored `.build/test-scratch/`. A restricted environment can refuse to read
  back or truncate files in the shared system temporary directory; set
  `MISSISSIPPEER_TEST_SCRATCH_ROOT` to redirect them.
- **The app icon comes from the owner's logo** in `docs/Icon logo/`. After changing
  the artwork, regenerate it from `Mississipeer/` with
  `swift Scripts/generate-app-icon.swift`.

## Remaining security caveat

The manifest **first-claim window** is open: a device admitted by local
discovery has no out-of-band key binding, so whichever peer publishes a
manifest naming a device's Syncthing device ID first supplies that device's
key. Closing it needs an out-of-band binding — fingerprint confirmation, or
Syncthing attesting the identity. Signing the pairing envelope would not fix it,
because a signature only proves possession of the key the envelope already
carries. See [`wiki/CURRENT_STATE.md`](wiki/CURRENT_STATE.md) and
[`wiki/decisions/DEC-0010-pairing-eviction-and-first-claim.md`](wiki/decisions/DEC-0010-pairing-eviction-and-first-claim.md).
