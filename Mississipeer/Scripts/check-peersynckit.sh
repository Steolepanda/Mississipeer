#!/bin/sh
# Fails unless the sibling PeerSyncKit folder is exactly the pinned revision (DEC-0041).
# PEERSYNCKIT_ALLOW_LOCAL=YES turns that into a warning while the package is being
# changed. A Release build ignores it.
set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
PIN_FILE="${PROJECT_ROOT}/../PeerSyncKit.revision"
PACKAGE="${PROJECT_ROOT}/../../PeerSyncKit"

refuse() {
    if [ "${PEERSYNCKIT_ALLOW_LOCAL:-NO}" = YES ] && [ "${CONFIGURATION:-Release}" != Release ]; then
        echo "warning: $1 (allowed by PEERSYNCKIT_ALLOW_LOCAL)"
        exit 0
    fi
    echo "error: $1" >&2
    exit 1
}

pinned="$(tr -d '[:space:]' < "${PIN_FILE}")"
printf '%s' "${pinned}" | grep -Eq '^[0-9a-f]{40}$' || { echo "error: PeerSyncKit.revision is not a full Git revision" >&2; exit 1; }
[ -d "${PACKAGE}/.git" ] || { echo "error: PeerSyncKit must be a Git checkout next to Mississipeer" >&2; exit 1; }
PACKAGE="$(CDPATH= cd -- "${PACKAGE}" && pwd -P)"

# This folder is used from two accounts, so Git must accept another owner. Nothing is written.
in_package() { git --no-optional-locks -c "safe.directory=${PACKAGE}" -C "${PACKAGE}" "$@"; }

actual="$(in_package rev-parse HEAD)"
[ "${actual}" = "${pinned}" ] || refuse "PeerSyncKit is at ${actual}, but Mississipeer is pinned to ${pinned}"
changes="$(in_package status --porcelain)"
[ -z "${changes}" ] || refuse "PeerSyncKit has uncommitted changes"
echo "PeerSyncKit ${pinned}"
