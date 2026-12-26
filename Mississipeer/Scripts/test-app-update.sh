#!/bin/sh
# Updates a throwaway app from build 1 to build 2 through a feed on this Mac, then checks that a
# changed ZIP and a changed feed are refused (DEC-0050). It compiles the app's own updater, signs
# like the beta package and uses make-update-feed.py. The throwaway app has its own bundle ID and
# no sync code, so it never touches Mississipeer's data. Needs Scripts/bootstrap-sparkle.sh.
set -eu
umask 077

SCRIPTS="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
PROJECT="$(CDPATH= cd -- "${SCRIPTS}/.." && pwd -P)"
SPARKLE="${PROJECT}/../.build/sparkle/output/Sparkle.xcframework/macos-arm64"
[ -d "${SPARKLE}/Sparkle.framework" ] || { echo "error: run Scripts/bootstrap-sparkle.sh first" >&2; exit 1; }
BUNDLE_ID="com.steolepanda.mississipeer.update-test"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mississipeer-update.XXXXXX")"
WORK="$(CDPATH= cd -- "${WORK}" && pwd -P)"
server=""
app=""
cleanup() {
    [ -z "${app}" ] || kill "${app}" 2>/dev/null || true
    [ -z "${server}" ] || kill "${server}" 2>/dev/null || true
    defaults delete "${BUNDLE_ID}" >/dev/null 2>&1 || true
    rm -rf "${WORK}" "${HOME}/Library/Caches/${BUNDLE_ID}" "${HOME}/Library/HTTPStorages/${BUNDLE_ID}"
}
trap cleanup EXIT INT TERM

cat > "${WORK}/main.swift" <<'SWIFT'
import AppKit
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let updater = MainActor.assumeIsolated { AppUpdater() }
let quit = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
signal(SIGUSR1, SIG_IGN)
quit.setEventHandler { application.terminate(nil) }
quit.resume()
application.run()
SWIFT
xcrun swiftc -swift-version 5 -target arm64-apple-macos13.0 -F "${SPARKLE}" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "${WORK}/UpdateTest" \
    "${WORK}/main.swift" "${PROJECT}/Features/Updates/AppUpdater.swift" \
    "${PROJECT}/Features/Updates/UpdateFeedConfiguration.swift"

# A key for this run only.
cat > "${WORK}/key.swift" <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedString().write(
    toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
public_key="$(xcrun swift "${WORK}/key.swift" "${WORK}/private-key")"

mkdir "${WORK}/www"
python3 -I -u - "${WORK}/www" > "${WORK}/port" 2>/dev/null <<'PY' &
import functools, http.server, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
print(server.server_port)
server.serve_forever()
PY
server=$!
for _ in $(seq 50); do [ -s "${WORK}/port" ] && break; sleep 0.1; done
base="http://127.0.0.1:$(cat "${WORK}/port")"

cp "${PROJECT}/BetaUpdates.plist" "${WORK}/channel.plist"
plutil -replace SUFeedURL -string "${base}/beta.xml" "${WORK}/channel.plist"
plutil -replace SUPublicEDKey -string "${public_key}" "${WORK}/channel.plist"
plutil -create xml1 "${WORK}/entitlements"
plutil -insert 'com\.apple\.security\.cs\.disable-library-validation' -bool true "${WORK}/entitlements"

make_app() { # build number, destination folder
    bundle="$2/UpdateTest.app"
    mkdir -p "${bundle}/Contents/MacOS" "${bundle}/Contents/Frameworks"
    cp "${WORK}/UpdateTest" "${bundle}/Contents/MacOS/"
    ditto "${SPARKLE}/Sparkle.framework" "${bundle}/Contents/Frameworks/Sparkle.framework"
    plist="${bundle}/Contents/Info.plist"
    plutil -create xml1 "${plist}"
    plutil -insert CFBundleIdentifier -string "${BUNDLE_ID}" "${plist}"
    plutil -insert CFBundleName -string UpdateTest "${plist}"
    plutil -insert CFBundleExecutable -string UpdateTest "${plist}"
    plutil -insert CFBundlePackageType -string APPL "${plist}"
    plutil -insert CFBundleVersion -string "$1" "${plist}"
    plutil -insert CFBundleShortVersionString -string "0.0.$1" "${plist}"
    plutil -insert LSMinimumSystemVersion -string 13.0 "${plist}"
    plutil -insert MississipeerLocalTestBuild -bool true "${plist}"
    /usr/libexec/PlistBuddy -c "Merge '${WORK}/channel.plist'" "${plist}"
    sh "${SCRIPTS}/sign-sparkle.sh" "${bundle}/Contents/Frameworks/Sparkle.framework" - 2>/dev/null
    codesign --force --sign - --options runtime --entitlements "${WORK}/entitlements" "${bundle}" 2>/dev/null
}
make_app 1 "${WORK}/one"
make_app 2 "${WORK}/two"
ditto -c -k --keepParent "${WORK}/two/UpdateTest.app" "${WORK}/www/UpdateTest.zip"
echo "Test notes with <markup> & symbols" > "${WORK}/notes"
make_feed() {
    python3 "${SCRIPTS}/make-update-feed.py" --zip "${WORK}/www/UpdateTest.zip" \
        --url "${base}/UpdateTest.zip" --label "0.0.2" --notes "${WORK}/notes" \
        --key-file "${WORK}/private-key" --channel "${WORK}/channel.plist" "$@"
}
make_feed --out "${WORK}/www/beta.xml"
if make_feed --previous "${WORK}/www/beta.xml" --out "${WORK}/again.xml" 2>/dev/null; then
    echo "error: a feed for a build that is already live was accepted" >&2
    exit 1
fi

# Runs a copy of build 1 with automatic installation, quits it, and prints the build left behind.
run_case() { # name, seconds to wait for the background download
    defaults delete "${BUNDLE_ID}" >/dev/null 2>&1 || true
    defaults write "${BUNDLE_ID}" SUAutomaticallyUpdate -bool true
    rm -rf "${HOME}/Library/Caches/${BUNDLE_ID}"
    mkdir "${WORK}/$1"
    ditto "${WORK}/one/UpdateTest.app" "${WORK}/$1/UpdateTest.app"
    "${WORK}/$1/UpdateTest.app/Contents/MacOS/UpdateTest" > "${WORK}/$1/log" 2>&1 &
    app=$!
    sleep "$2"
    kill -USR1 "${app}"
    wait "${app}" 2>/dev/null || true
    app=""
    for _ in $(seq 10); do
        installed="$(plutil -extract CFBundleVersion raw -o - "${WORK}/$1/UpdateTest.app/Contents/Info.plist" 2>/dev/null || true)"
        [ "${installed}" != 2 ] || break
        sleep 0.5
    done
}
expect() { # name, expected build
    [ "${installed}" = "$2" ] || {
        echo "error: $1: build ${installed:-none} is installed, expected $2" >&2
        tail -20 "${WORK}/$1/log" >&2
        exit 1
    }
    codesign --verify --deep --strict "${WORK}/$1/UpdateTest.app"
    echo "ok: $1"
}

run_case update-installs 10
expect update-installs 2

cp "${WORK}/www/UpdateTest.zip" "${WORK}/good.zip"
cp "${WORK}/www/beta.xml" "${WORK}/good.xml"
python3 -I - "${WORK}/www/UpdateTest.zip" <<'PY'
import sys
path = sys.argv[1]
data = bytearray(open(path, "rb").read())
data[len(data) // 2] ^= 1
open(path, "wb").write(data)
PY
run_case changed-zip-refused 10
expect changed-zip-refused 1

cp "${WORK}/good.zip" "${WORK}/www/UpdateTest.zip"
sed 's/Test notes/Best notes/' "${WORK}/good.xml" > "${WORK}/www/beta.xml"
run_case changed-feed-refused 10
expect changed-feed-refused 1
echo "The update was installed, and the changed ZIP and feed were refused."
