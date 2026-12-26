#!/bin/sh
set -eu
umask 077

[ "$#" -eq 1 ] || { echo "usage: $0 /path/to/Mississipeer.app" >&2; exit 64; }
APP_PATH="$1"
[ -d "${APP_PATH}" ] || { echo "error: app not found: ${APP_PATH}" >&2; exit 1; }

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
EVIDENCE_DATE="$(date +%Y-%m-%d)"
EVIDENCE_DIR="${PHASE2_EVIDENCE_DIR:-${PROJECT_ROOT}/.build/phase2-evidence/${EVIDENCE_DATE}}"
NOTARY_KEYCHAIN_PROFILE="${NOTARY_KEYCHAIN_PROFILE:-MississipeerNotary}"
HELPER_PATH="${APP_PATH}/Contents/Library/LoginItems/MississipeerSyncAgent.app"
APP_EXECUTABLE="${APP_PATH}/Contents/MacOS/Mississipeer"
AGENT_CLI_EXECUTABLE="${APP_PATH}/Contents/Helpers/mississipeerctl"
HELPER_EXECUTABLE="${HELPER_PATH}/Contents/MacOS/MississipeerSyncAgent"
SYNCTHING_DIRECTORY="${HELPER_PATH}/Contents/Resources/Syncthing"
SYNCTHING_EXECUTABLE="${SYNCTHING_DIRECTORY}/syncthing"
SYNCTHING_LICENSE="${SYNCTHING_DIRECTORY}/MPL-2.0.txt"
FFMPEG_EXECUTABLE="${APP_PATH}/Contents/Frameworks/MississipeerFFmpeg.framework/Versions/A/MississipeerFFmpeg"
FFMPEG_LICENSE="${APP_PATH}/Contents/Resources/LGPL-2.1.txt"

SPARKLE_CONTENTS="${APP_PATH}/Contents/Frameworks/Sparkle.framework/Versions/B"
SPARKLE_UPDATER="${SPARKLE_CONTENTS}/Updater.app"

mkdir -p "${EVIDENCE_DIR}"
for required_path in \
    "${APP_EXECUTABLE}" \
    "${AGENT_CLI_EXECUTABLE}" \
    "${HELPER_PATH}" \
    "${HELPER_EXECUTABLE}" \
    "${SYNCTHING_EXECUTABLE}" \
    "${SYNCTHING_LICENSE}" \
    "${FFMPEG_EXECUTABLE}" \
    "${FFMPEG_LICENSE}" \
    "${SPARKLE_CONTENTS}/Sparkle" \
    "${SPARKLE_CONTENTS}/Autoupdate" \
    "${SPARKLE_UPDATER}"
do
    [ -e "${required_path}" ] || { echo "error: required release artifact missing: ${required_path##*/}" >&2; exit 1; }
done

require_arm64_only() {
    binary_path="$1"
    display_name="$2"
    architectures="$(lipo -archs "${binary_path}")"
    [ "${architectures}" = "arm64" ] || {
        echo "error: ${display_name} must be arm64-only; found: ${architectures}" >&2
        exit 1
    }
    printf '%s: %s\n' "${display_name}" "${architectures}" >> "${EVIDENCE_DIR}/architectures.txt"
}

verify_developer_id_signature() {
    signed_path="$1"
    display_name="$2"
    signature_output="$(codesign --display --verbose=4 "${signed_path}" 2>&1)"
    printf '%s\n' "${signature_output}" > "${EVIDENCE_DIR}/${display_name}-signature.txt"
    printf '%s\n' "${signature_output}" | grep -q '^Authority=Developer ID Application:' || {
        echo "error: ${display_name} is not signed with Developer ID Application" >&2
        exit 1
    }
    printf '%s\n' "${signature_output}" | grep -q 'flags=.*runtime' || {
        echo "error: ${display_name} does not enable Hardened Runtime" >&2
        exit 1
    }
    printf '%s\n' "${signature_output}" | grep -q '^Timestamp=' || {
        echo "error: ${display_name} does not have a secure timestamp" >&2
        exit 1
    }
}

reject_debug_entitlement() {
    signed_path="$1"
    display_name="$2"
    entitlements_file="${EVIDENCE_DIR}/${display_name}-entitlements.plist"
    codesign --display --entitlements :- "${signed_path}" > "${entitlements_file}" 2>/dev/null || true
    if plutil -extract com.apple.security.get-task-allow raw -o - "${entitlements_file}" 2>/dev/null | grep -qx true; then
        echo "error: ${display_name} contains com.apple.security.get-task-allow=true" >&2
        exit 1
    fi
}

run_and_capture() {
    output_file="$1"
    shift
    if "$@" > "${output_file}" 2>&1; then
        cat "${output_file}"
    else
        cat "${output_file}" >&2
        exit 1
    fi
}

: > "${EVIDENCE_DIR}/architectures.txt"
require_arm64_only "${APP_EXECUTABLE}" "Mississipeer"
require_arm64_only "${AGENT_CLI_EXECUTABLE}" "mississipeerctl"
require_arm64_only "${HELPER_EXECUTABLE}" "MississipeerSyncAgent"
require_arm64_only "${SYNCTHING_EXECUTABLE}" "Syncthing"
require_arm64_only "${FFMPEG_EXECUTABLE}" "MississipeerFFmpeg (DEC-0036)"
require_arm64_only "${SPARKLE_CONTENTS}/Sparkle" "Sparkle (DEC-0050)"
require_arm64_only "${SPARKLE_CONTENTS}/Autoupdate" "Sparkle Autoupdate"
require_arm64_only "${SPARKLE_UPDATER}/Contents/MacOS/Updater" "Sparkle Updater"
grep -q 'GNU LESSER GENERAL PUBLIC LICENSE' "${FFMPEG_LICENSE}" || {
    echo "error: the FFmpeg LGPL text is not bundled" >&2
    exit 1
}
grep -q '^Mozilla Public License Version 2\.0' "${SYNCTHING_LICENSE}" || {
    echo "error: embedded Syncthing license is not MPL-2.0" >&2
    exit 1
}
"${SYNCTHING_EXECUTABLE}" --version | tee "${EVIDENCE_DIR}/syncthing-version.txt" | grep -q 'syncthing v2\.1\.2' || {
    echo "error: embedded Syncthing is not v2.1.2" >&2
    exit 1
}

# A release must never follow the unsigned beta's feed: that would change the Mac's identity.
if [ "$(plutil -extract SUFeedURL raw -o - "${APP_PATH}/Contents/Info.plist" 2>/dev/null || true)" = \
     "$(plutil -extract SUFeedURL raw -o - "${PROJECT_ROOT}/BetaUpdates.plist")" ]; then
    echo "error: the release carries the beta update feed" >&2
    exit 1
fi

codesign --verify --strict --verbose=2 "${SYNCTHING_EXECUTABLE}"
codesign --verify --strict --verbose=2 "${AGENT_CLI_EXECUTABLE}"
codesign --verify --strict --verbose=2 "${HELPER_PATH}"
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
verify_developer_id_signature "${APP_PATH}" "Mississipeer"
verify_developer_id_signature "${AGENT_CLI_EXECUTABLE}" "mississipeerctl"
verify_developer_id_signature "${HELPER_PATH}" "MississipeerSyncAgent"
verify_developer_id_signature "${SYNCTHING_EXECUTABLE}" "Syncthing"
verify_developer_id_signature "${SPARKLE_CONTENTS}" "Sparkle"
verify_developer_id_signature "${SPARKLE_CONTENTS}/Autoupdate" "Sparkle-Autoupdate"
verify_developer_id_signature "${SPARKLE_UPDATER}" "Sparkle-Updater"
reject_debug_entitlement "${APP_PATH}" "Mississipeer"
reject_debug_entitlement "${AGENT_CLI_EXECUTABLE}" "mississipeerctl"
reject_debug_entitlement "${HELPER_PATH}" "MississipeerSyncAgent"

(
    cd "${APP_PATH}"
    find . -print | LC_ALL=C sort
) > "${EVIDENCE_DIR}/archive-inventory.txt"

archive="$(mktemp "${TMPDIR:-/tmp}/Mississipeer-notary.XXXXXX.zip")"
trap 'rm -f "${archive}"' EXIT INT TERM
ditto -c -k --keepParent "${APP_PATH}" "${archive}"

submission_file="${EVIDENCE_DIR}/notary-submission.json"
xcrun notarytool submit "${archive}" \
    --keychain-profile "${NOTARY_KEYCHAIN_PROFILE}" \
    --wait \
    --output-format json > "${submission_file}"
submission_status="$(plutil -extract status raw -o - "${submission_file}")"
submission_id="$(plutil -extract id raw -o - "${submission_file}")"
[ "${submission_status}" = "Accepted" ] || {
    echo "error: notarization status was ${submission_status}" >&2
    exit 1
}
xcrun notarytool log "${submission_id}" \
    --keychain-profile "${NOTARY_KEYCHAIN_PROFILE}" \
    "${EVIDENCE_DIR}/notary-log.json"

run_and_capture "${EVIDENCE_DIR}/stapler-staple.txt" xcrun stapler staple "${APP_PATH}"
run_and_capture "${EVIDENCE_DIR}/stapler-validate.txt" xcrun stapler validate "${APP_PATH}"
run_and_capture "${EVIDENCE_DIR}/gatekeeper.txt" spctl --assess --type execute --verbose=4 "${APP_PATH}"

if [ -f "${PROJECT_ROOT}/Scripts/phase2-physical-validation-checklist.md" ] &&
   [ ! -f "${EVIDENCE_DIR}/physical-validation-checklist.md" ]; then
    cp "${PROJECT_ROOT}/Scripts/phase2-physical-validation-checklist.md" \
        "${EVIDENCE_DIR}/physical-validation-checklist.md"
fi

echo "Developer ID, nested-code, arm64, notarization, stapling, and Gatekeeper checks passed."
echo "Evidence: ${EVIDENCE_DIR}"
