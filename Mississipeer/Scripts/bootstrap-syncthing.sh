#!/bin/sh
# Fetches the pinned macOS Syncthing into Vendor/Syncthing. PeerSyncKit owns the script, the
# version and the release-key check (DEC-0003, DEC-0041); this only names Mississipeer's folders.
set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-Debug}" sh "${PROJECT_ROOT}/Scripts/check-peersynckit.sh"
exec sh "${PROJECT_ROOT}/../../PeerSyncKit/Scripts/bootstrap-syncthing.sh" \
    "${PROJECT_ROOT}/Vendor/Syncthing" "${PROJECT_ROOT}/.cache/syncthing"
