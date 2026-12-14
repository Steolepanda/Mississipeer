# Verification Workflow

This page defines how a Mississipeer change is verified and how the result is
reported. It follows the rule in [`../../AGENTS.md`](../../AGENTS.md): do not
claim behaviour that source or verification evidence does not support, and do
not blur automated checks with physical-device acceptance.

## The three evidence classes

| Class | What it proves | Where it is recorded |
| --- | --- | --- |
| Automated | Compiles, unit/integration behaviour, documentation structure | Command output, `.build/` artifacts, this workflow |
| Physical | Real Macs, real networks, camera, login persistence, relay, coexistence | `Mississipeer/Scripts/phase2-physical-validation-checklist.md`, then `wiki/evidence/` |
| Release-authority | Developer ID signing, notarization, stapling, Gatekeeper | `Scripts/validate-release.sh` output in `.build/phase2-evidence/<date>/` |

An automated pass never substitutes for a physical or release-authority check.
A physical pass on an ad-hoc Local Test package is functional evidence only and
must be labelled **LOCAL TEST — NOT RELEASE EVIDENCE**.

## Documentation checks

Run before every commit that touches documentation:

```sh
scripts/verify-docs
```

It checks, across all maintained Markdown:

1. local links resolve;
2. heading anchors exist;
3. decision IDs are unique, registered, and backed by a matching record file;
4. `docs/verification/fixtures.json` hashes match the files on disk.

Add `--strict` to fail on warnings, `--json` for machine-readable output. CI
runs the same command (`.github/workflows/verify-docs.yml`).

## Source checks

Run from `Mississipeer/`:

```sh
# macOS unit tests
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' \
  -derivedDataPath ../.build/DerivedData-verify CODE_SIGNING_ALLOWED=NO test

# Opt-in real-daemon integration (needs the pinned Syncthing)
Scripts/bootstrap-syncthing.sh
Scripts/test-real-syncthing.sh

# Platform compiles
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS' \
  -derivedDataPath ../.build/DerivedData-verify CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ../.build/DerivedData-verify CODE_SIGNING_ALLOWED=NO build
```

**Keep verification builds out of Xcode's DerivedData.** These commands build
unsigned (`CODE_SIGNING_ALLOWED=NO`). Without `-derivedDataPath` they write into the
same `DerivedData/…/Debug/Mississipeer.app` that Xcode runs, replacing the
team-signed app with an ad-hoc one. That copy cannot open the device identity in the
Keychain (`-34018`, errSecMissingEntitlement), so sync stops with "Sync needs
attention". If it happens, run the app again from Xcode.

Tests write scratch under the gitignored `.build/test-scratch/`.
`MISSISSIPPEER_TEST_SCRATCH_ROOT` overrides the location.

## Recording a result

An evidence page in `wiki/evidence/` names the commit, the exact commands, the
observed result, and the limits. The limits matter as much as the pass: write
down which platforms, devices, networks, or credentials were **not** exercised.

Template:

```markdown
# YYYY-MM-DD — <what was verified>

- Commit: <sha>
- Machine: <model, OS, Xcode>
- Scope: <what this run does and does not cover>

## Commands and results

| Check | Command | Result |
| --- | --- | --- |

## Not run / limits

## Follow-ups
```

## Physical-device acceptance

Physical scenarios are enumerated in
`Mississipeer/Scripts/phase2-physical-validation-checklist.md`. Capture
**Copy Redacted Diagnostics** before and after each scenario. Never attach
`runtime.json`, `configuration.json`, the Syncthing home, Keychain exports, raw
logs containing paths or keys, or full Syncthing device identifiers.
