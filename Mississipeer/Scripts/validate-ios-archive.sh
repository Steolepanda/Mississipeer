#!/bin/sh
set -eu
umask 077

[ "$#" -eq 1 ] || { echo "usage: $0 /path/to/Mississipeer-iOS.xcarchive" >&2; exit 64; }
ARCHIVE_PATH="$1"
[ -d "${ARCHIVE_PATH}" ] || { echo "error: archive not found" >&2; exit 1; }

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
EVIDENCE_DATE="$(date +%Y-%m-%d)"
EVIDENCE_DIR="${PHASE2_EVIDENCE_DIR:-${PROJECT_ROOT}/.build/phase2-evidence/${EVIDENCE_DATE}}"
APPLICATIONS_DIRECTORY="${ARCHIVE_PATH}/Products/Applications"

set -- "${APPLICATIONS_DIRECTORY}"/*.app
[ "$#" -eq 1 ] && [ -d "$1" ] || {
    echo "error: iOS archive must contain exactly one application" >&2
    exit 1
}
APP_PATH="$1"
APP_EXECUTABLE="${APP_PATH}/Mississipeer"

[ -x "${APP_EXECUTABLE}" ] || { echo "error: iOS app executable is missing" >&2; exit 1; }
[ "$(lipo -archs "${APP_EXECUTABLE}")" = "arm64" ] || {
    echo "error: iOS Release executable must be arm64-only" >&2
    exit 1
}

forbidden_path="$(
    find "${APP_PATH}" \
        \( -name 'MississipeerSyncAgent*' -o -name 'mississipeerctl' -o -iname '*syncthing*' \) \
        -print -quit
)"
[ -z "${forbidden_path}" ] || {
    echo "error: iOS archive contains a macOS helper or Syncthing artifact" >&2
    exit 1
}

codesign --verify --strict --verbose=2 "${APP_PATH}"
mkdir -p "${EVIDENCE_DIR}"
codesign --display --verbose=4 "${APP_PATH}" \
    > "${EVIDENCE_DIR}/ios-signature.txt" 2>&1
(
    cd "${ARCHIVE_PATH}"
    find Products/Applications -print | LC_ALL=C sort
) > "${EVIDENCE_DIR}/ios-archive-inventory.txt"
printf '%s\n' 'Mississipeer iOS executable: arm64' > "${EVIDENCE_DIR}/ios-architecture.txt"

echo "Signed iOS archive architecture and macOS-component exclusion checks passed."
echo "Evidence: ${EVIDENCE_DIR}"
