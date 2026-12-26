#!/bin/sh
# Fetches the pinned Sparkle updater (DEC-0050) and makes Sparkle.xcframework for the Mac app:
# arm64 only (DEC-0002), without the XPC services, which only sandboxed apps use.
# Output goes to .build/sparkle/output, which is gitignored; rerun this on a fresh checkout.
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
APP_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd -P)"
PROJECT_ROOT="$(CDPATH= cd -- "$APP_DIR/.." && pwd -P)"
VERSION="$(cat "$APP_DIR/Vendor/Sparkle/VERSION")"
[ "$VERSION" = "2.11.1" ] || { echo "error: VERSION and the pinned hash below disagree" >&2; exit 1; }
# The release asset's digest, and the checksum committed in Package.swift at the 2.11.1 tag.
ARCHIVE_SHA256="a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628"
ARCHIVE="Sparkle-for-Swift-Package-Manager.zip"
URL="https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/$ARCHIVE"

CACHE_DIR="$PROJECT_ROOT/.build/sparkle"
UPSTREAM_DIR="$CACHE_DIR/upstream"
WORK_DIR="$CACHE_DIR/work"
OUTPUT_DIR="$CACHE_DIR/output"

fail() { echo "error: $*" >&2; exit 1; }
for tool in curl shasum ditto lipo codesign xcodebuild; do
  command -v "$tool" >/dev/null 2>&1 || fail "required tool '$tool' is not installed"
done
mkdir -p "$UPSTREAM_DIR"
for path in "$CACHE_DIR" "$UPSTREAM_DIR"; do
  [ ! -L "$path" ] || fail "refusing symlinked cache path $path"
done

if [ ! -f "$UPSTREAM_DIR/$ARCHIVE" ] || [ -L "$UPSTREAM_DIR/$ARCHIVE" ]; then
  curl -fsSL --proto '=https' --tlsv1.2 "$URL" -o "$UPSTREAM_DIR/$ARCHIVE.partial"
  mv "$UPSTREAM_DIR/$ARCHIVE.partial" "$UPSTREAM_DIR/$ARCHIVE"
fi
ACTUAL_SHA256="$(shasum -a 256 "$UPSTREAM_DIR/$ARCHIVE" | awk '{print $1}')"
[ "$ACTUAL_SHA256" = "$ARCHIVE_SHA256" ] || fail "Sparkle archive SHA-256 $ACTUAL_SHA256 does not match the pin"

rm -rf "$WORK_DIR" "$OUTPUT_DIR"
mkdir -p "$WORK_DIR" "$OUTPUT_DIR/bin"
ditto -x -k "$UPSTREAM_DIR/$ARCHIVE" "$WORK_DIR"
FRAMEWORK="$WORK_DIR/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
CONTENTS="$FRAMEWORK/Versions/B"
[ -d "$CONTENTS" ] || fail "the Sparkle archive has an unexpected layout"

rm -rf "$CONTENTS/XPCServices" "$FRAMEWORK/XPCServices"
for binary in "$CONTENTS/Sparkle" "$CONTENTS/Autoupdate" "$CONTENTS/Updater.app/Contents/MacOS/Updater"; do
  lipo "$binary" -thin arm64 -output "$binary.arm64"
  mv "$binary.arm64" "$binary"
  chmod 755 "$binary"
done
sh "$SCRIPT_DIR/sign-sparkle.sh" "$FRAMEWORK" -

xcodebuild -create-xcframework -framework "$FRAMEWORK" -output "$OUTPUT_DIR/Sparkle.xcframework" >/dev/null
cp "$WORK_DIR/bin/generate_keys" "$WORK_DIR/bin/sign_update" "$OUTPUT_DIR/bin/"
rm -rf "$WORK_DIR"
echo "Sparkle $VERSION is ready in $OUTPUT_DIR"
