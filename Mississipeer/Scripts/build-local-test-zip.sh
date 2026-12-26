#!/bin/sh
set -eu
umask 077

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
DERIVED_DATA="${MISSISSIPEER_LOCAL_TEST_DERIVED_DATA:-${PROJECT_ROOT}/.build/DerivedDataLocalTest}"
OUTPUT_ZIP="${MISSISSIPEER_LOCAL_TEST_ZIP:-${PROJECT_ROOT}/.build/Mississipeer-ThreeMac-Test.zip}"
OUTPUT_HASH="${OUTPUT_ZIP}.sha256"
APP_PATH="${DERIVED_DATA}/Build/Products/Release/Mississipeer.app"
HELPER_PATH="${APP_PATH}/Contents/Library/LoginItems/MississipeerSyncAgent.app"
APP_EXECUTABLE="${APP_PATH}/Contents/MacOS/Mississipeer"
AGENT_CLI_EXECUTABLE="${APP_PATH}/Contents/Helpers/mississipeerctl"
HELPER_EXECUTABLE="${HELPER_PATH}/Contents/MacOS/MississipeerSyncAgent"
FFMPEG_FRAMEWORK="${APP_PATH}/Contents/Frameworks/MississipeerFFmpeg.framework"
SYNCTHING_EXECUTABLE="${HELPER_PATH}/Contents/Resources/Syncthing/syncthing"
SPARKLE_FRAMEWORK="${APP_PATH}/Contents/Frameworks/Sparkle.framework"
UPDATE_CHANNEL="${MISSISSIPEER_UPDATE_CHANNEL:-${PROJECT_ROOT}/BetaUpdates.plist}"
NOTICE_PATH="${APP_PATH}/Contents/Resources/LOCAL-TEST-NOT-FOR-RELEASE.txt"

for tool in xcodebuild codesign lipo ditto shasum plutil; do
    command -v "${tool}" >/dev/null || { echo "error: required tool '${tool}' is unavailable" >&2; exit 1; }
done
[ -x "${PROJECT_ROOT}/Vendor/Syncthing/syncthing" ] || {
    echo "error: run Scripts/bootstrap-syncthing.sh first" >&2
    exit 1
}
[ -d "${PROJECT_ROOT}/../.build/sparkle/output/Sparkle.xcframework" ] || {
    echo "error: run Scripts/bootstrap-sparkle.sh first" >&2
    exit 1
}

mkdir -p "$(dirname -- "${OUTPUT_ZIP}")"
xcodebuild -quiet \
    -project "${PROJECT_ROOT}/Mississipeer.xcodeproj" \
    -scheme Mississipeer \
    -configuration Release \
    -destination "generic/platform=macOS" \
    -derivedDataPath "${DERIVED_DATA}" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGN_ENTITLEMENTS= \
    INFOPLIST_KEY_MississipeerKeychainGroup= \
    MISSISSIPEER_KEYCHAIN_GROUP= \
    INFOPLIST_KEY_MississipeerLocalTestBuild=YES \
    build

plutil -replace MississipeerLocalTestBuild -bool true "${APP_PATH}/Contents/Info.plist"
plutil -replace MississipeerLocalTestBuild -bool true "${HELPER_PATH}/Contents/Info.plist"

# Only this package gets the beta update feed (DEC-0050). Without a key it has no updater.
if [ -n "$(plutil -extract SUPublicEDKey raw -o - "${UPDATE_CHANNEL}")" ]; then
    /usr/libexec/PlistBuddy -c "Merge '${UPDATE_CHANNEL}'" "${APP_PATH}/Contents/Info.plist"
else
    echo "warning: BetaUpdates.plist has no public key; this package cannot update itself" >&2
fi

for required in "${APP_EXECUTABLE}" "${AGENT_CLI_EXECUTABLE}" "${HELPER_EXECUTABLE}" "${SYNCTHING_EXECUTABLE}" \
    "${FFMPEG_FRAMEWORK}/Versions/A/MississipeerFFmpeg" \
    "${SPARKLE_FRAMEWORK}/Versions/B/Sparkle" "${SPARKLE_FRAMEWORK}/Versions/B/Autoupdate" \
    "${SPARKLE_FRAMEWORK}/Versions/B/Updater.app/Contents/MacOS/Updater"; do
    [ -x "${required}" ] || { echo "error: Local Test build is incomplete" >&2; exit 1; }
    [ "$(lipo -archs "${required}")" = "arm64" ] || {
        echo "error: Local Test executable is not arm64-only" >&2
        exit 1
    }
done
[ "$(plutil -extract MississipeerLocalTestBuild raw -o - "${APP_PATH}/Contents/Info.plist")" = "true" ] || {
    echo "error: Local Test marker is missing from the app" >&2
    exit 1
}
[ "$(plutil -extract MississipeerLocalTestBuild raw -o - "${HELPER_PATH}/Contents/Info.plist")" = "true" ] || {
    echo "error: Local Test marker is missing from the helper" >&2
    exit 1
}

printf '%s\n' \
    "This is an ad-hoc-signed Mississipeer Local Test build." \
    "It is only for the three-Mac functional matrix." \
    "It is not Developer ID signed, notarized, stapled, or eligible for release." \
    > "${NOTICE_PATH}"

# Ad-hoc code has no Team ID, so Hardened Runtime would refuse the embedded FFmpeg framework
# and the app would stop at launch. Only this package's app gets the exception; a release
# build is signed by one team and must not have it.
app_entitlements="$(mktemp "${TMPDIR:-/tmp}/Mississipeer-LocalTest.XXXXXX")"
temporary_zip=""
trap 'rm -f "${app_entitlements}" "${temporary_zip}"' EXIT INT TERM
plutil -create xml1 "${app_entitlements}"
plutil -insert 'com\.apple\.security\.cs\.disable-library-validation' -bool true "${app_entitlements}"

codesign --force --sign - --options runtime "${SYNCTHING_EXECUTABLE}"
codesign --force --sign - --options runtime "${AGENT_CLI_EXECUTABLE}"
codesign --force --sign - --options runtime "${FFMPEG_FRAMEWORK}"
sh "${PROJECT_ROOT}/Scripts/sign-sparkle.sh" "${SPARKLE_FRAMEWORK}" -
codesign --force --sign - --options runtime "${HELPER_PATH}"
codesign --force --sign - --options runtime --entitlements "${app_entitlements}" "${APP_PATH}"
codesign --verify --strict --verbose=2 "${SYNCTHING_EXECUTABLE}"
codesign --verify --strict --verbose=2 "${AGENT_CLI_EXECUTABLE}"
codesign --verify --strict --verbose=2 "${FFMPEG_FRAMEWORK}"
codesign --verify --strict --verbose=2 "${HELPER_PATH}"
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"

temporary_zip="$(mktemp "${TMPDIR:-/tmp}/Mississipeer-ThreeMac-Test.XXXXXX.zip")"
ditto -c -k --keepParent "${APP_PATH}" "${temporary_zip}"
mv -f "${temporary_zip}" "${OUTPUT_ZIP}"
(
    cd "$(dirname -- "${OUTPUT_ZIP}")"
    shasum -a 256 "$(basename -- "${OUTPUT_ZIP}")" > "$(basename -- "${OUTPUT_HASH}")"
    shasum -a 256 -c "$(basename -- "${OUTPUT_HASH}")"
)

echo "Created ${OUTPUT_ZIP}"
echo "Created ${OUTPUT_HASH}"
