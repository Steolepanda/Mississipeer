# Three-Mac Local Test Installation

This package is for early functional validation only. It is ad-hoc signed and is
not Developer ID signed, notarized, stapled, or acceptable as Phase 2 release
evidence. Mark any evidence from it **LOCAL TEST — NOT RELEASE EVIDENCE**.

## Install the identical build

Copy both files to each Apple-silicon Mac:

- `Mississipeer-ThreeMac-Test.zip`
- `Mississipeer-ThreeMac-Test.zip.sha256`

In the directory containing them, verify:

```sh
shasum -a 256 -c Mississipeer-ThreeMac-Test.zip.sha256
```

The result must be `Mississipeer-ThreeMac-Test.zip: OK` on every Mac. Expand the
ZIP and move `Mississipeer.app` to `/Applications` before opening it. Use a
disposable macOS test account and do not mix Local Test state with a future
release build.

Because the package is not notarized, macOS may require Control-click > Open on
first launch. If quarantine still blocks the known, hash-verified package:

```sh
xattr -dr com.apple.quarantine /Applications/Mississipeer.app
```

## Confirm Local Test mode

Open Settings > Developer Diagnostics > Runtime details. It must show:

```text
Build channel   Local Test · not for release
```

Sync runs while the app is open without any setup. Turning on **Keep syncing
after Mississipeer quits** installs a per-user LaunchAgent. Confirm it is
loaded with:

```sh
launchctl print "gui/$(id -u)/com.steolepanda.mississipeer.local-test.sync-agent"
```

The test-only application identity is stored at:

```text
~/Library/Application Support/Mississipeer/Sync/local-test-identity.json
```

It must have permissions `-rw-------`. Never collect or share that file as
evidence.

## Update or remove

A package with an update feed replaces itself; see
[Updates](settings-and-diagnostics.md#updates-mac). To do it by hand:

Before replacing the app, turn off **Keep syncing after Mississipeer quits** and
quit Mississipeer, so the old LaunchAgent and helper are stopped. A helper built
before DEC-0023 does not take the supervisor lock. A newer helper waits while
the old one's heartbeat is still advancing, but stopping the old one first
avoids that wait. Turning it off preserves synchronized media. Local Test
logs are under:

```text
~/Library/Application Support/Mississipeer/Sync/
```

Use **Copy Redacted Diagnostics** for evidence instead of attaching raw logs or
runtime files.

## Build the package

Build it immediately before a run: the ZIP embeds the current source, and an
older ZIP tests code that no longer exists.

```sh
cd Mississipeer
Scripts/bootstrap-syncthing.sh
Scripts/build-local-test-zip.sh
```

This writes `.build/Mississipeer-ThreeMac-Test.zip` and its `.sha256` companion.

## Related

- Build and release procedure: [`release-and-testing.md`](release-and-testing.md)
- Decision: [`../decisions/DEC-0009-local-test-not-release.md`](../decisions/DEC-0009-local-test-not-release.md)
- Physical checklist: `Mississipeer/Scripts/phase2-physical-validation-checklist.md`
