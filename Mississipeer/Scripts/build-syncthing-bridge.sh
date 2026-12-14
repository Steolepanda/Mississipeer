#!/bin/sh
# Builds the iOS engine framework from Syncthing's signed source with PeerSyncKit's pipeline
# (DEC-0018, DEC-0041), then copies it to the place the Xcode project links it from.
set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
PACKAGE="${PROJECT_ROOT}/../../PeerSyncKit"
DESTINATION="${PROJECT_ROOT}/../.build/ios-embedded-syncthing/output"

CONFIGURATION="${CONFIGURATION:-Debug}" sh "${PROJECT_ROOT}/Scripts/check-peersynckit.sh"
sh "${PACKAGE}/EmbeddedSyncthingHarness/scripts/build-xcframework.sh"
mkdir -p "${DESTINATION}"
rm -rf "${DESTINATION}/SyncthingBridge.xcframework"
cp -R "${PACKAGE}/.build/ios-embedded-syncthing/output/SyncthingBridge.xcframework" "${DESTINATION}/"
echo "Copied SyncthingBridge.xcframework to ${DESTINATION}."
