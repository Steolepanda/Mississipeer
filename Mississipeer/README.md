# Mississipeer (Xcode project)

This directory contains the Xcode project and product source. Project
documentation lives in the repository wiki:

- Entry point: [`../README.md`](../README.md)
- Current status: [`../wiki/CURRENT_STATE.md`](../wiki/CURRENT_STATE.md)
- Architecture and subsystems: [`../wiki/architecture/overview.md`](../wiki/architecture/overview.md), [`../wiki/systems/`](../wiki/systems/)
- User manual: [`../wiki/manual/`](../wiki/manual/)
- Build, test, and release: [`../wiki/manual/release-and-testing.md`](../wiki/manual/release-and-testing.md)

## Quick start

```sh
# Bootstrap the pinned Syncthing arm64 executable
Scripts/bootstrap-syncthing.sh

# Unit tests
xcodebuild -project Mississipeer.xcodeproj -scheme Mississipeer \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

Xcode writes DerivedData to `~/Library/Developer/Xcode/DerivedData` by default.
In a restricted environment, pass `-derivedDataPath <writable path>`.

The end-to-end release procedure is [`../RELEASE-RUNBOOK.md`](../RELEASE-RUNBOOK.md).
