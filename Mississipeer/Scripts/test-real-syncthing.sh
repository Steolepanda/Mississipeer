#!/bin/sh
set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
BINARY="${PROJECT_ROOT}/Vendor/Syncthing/syncthing"
MARKER="${PROJECT_ROOT}/.build/run-real-syncthing-integration"
# The selective-sync suite looks in the repository's .build, the others in this one.
ROOT_MARKER="${PROJECT_ROOT}/../.build/run-real-syncthing-integration"
DERIVED_DATA="${MISSISSIPEER_REAL_TEST_DERIVED_DATA:-${PROJECT_ROOT}/.build/DerivedDataRealSyncthing}"

[ -x "${BINARY}" ] || {
  echo "error: bootstrap Syncthing first with Scripts/bootstrap-syncthing.sh" >&2
  exit 1
}

mkdir -p "$(dirname -- "${MARKER}")" "$(dirname -- "${ROOT_MARKER}")"
touch "${MARKER}" "${ROOT_MARKER}"
trap 'rm -f "${MARKER}" "${ROOT_MARKER}"' EXIT INT TERM

xcodebuild \
  -project "${PROJECT_ROOT}/Mississipeer.xcodeproj" \
  -scheme Mississipeer \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGNING_ALLOWED=NO \
  -parallel-testing-enabled NO \
  -only-testing:MississipeerTests/RealSyncthingIntegrationTests \
  -only-testing:MississipeerTests/SelectiveSyncthingIntegrationTests \
  test
