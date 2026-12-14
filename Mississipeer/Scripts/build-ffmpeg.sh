#!/bin/sh
# Builds MississipeerFFmpeg.xcframework (DEC-0036): a dynamic framework holding
# an LGPL-only, minimal FFmpeg plus Mississipeer's C shim, for iOS device, iOS
# Simulator and macOS, all arm64 (DEC-0002).
#
# The source is the official FFmpeg release tarball, accepted only if its
# detached signature verifies against the pinned release-key fingerprint in an
# isolated keyring and its SHA-256 matches the pin. Output goes to
# .build/ffmpeg/output, which is gitignored; rerun this script on a fresh checkout.
set -eu

VERSION="$(cat "$(dirname -- "$0")/../Vendor/FFmpeg/VERSION")"
[ "$VERSION" = "9.1" ] || { echo "error: VERSION and the pinned hash below disagree" >&2; exit 1; }
SOURCE_SHA256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
RELEASE_KEY_FINGERPRINT="FCF986EA15E6E293A5644F10B4322F04D67658D8"
IOS_MINIMUM="17.0"
MACOS_MINIMUM="13.0"
BUNDLE_ID="com.steolepanda.mississipeer.ffmpeg"

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
APP_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd -P)"
PROJECT_ROOT="$(CDPATH= cd -- "$APP_DIR/.." && pwd -P)"
SHIM_DIR="$APP_DIR/Vendor/FFmpeg/shim"
CACHE_DIR="$PROJECT_ROOT/.build/ffmpeg"
UPSTREAM_DIR="$CACHE_DIR/upstream"
GNUPG_HOME="$CACHE_DIR/gnupg"
WORK_DIR="$CACHE_DIR/work"
OUTPUT_DIR="$CACHE_DIR/output"
ARCHIVE="ffmpeg-$VERSION.tar.xz"
BASE_URL="https://ffmpeg.org/releases"
FRAMEWORK="MississipeerFFmpeg"

fail() { echo "error: $*" >&2; exit 1; }
for tool in curl gpg shasum tar xcrun make xcodebuild lipo; do
  command -v "$tool" >/dev/null 2>&1 || fail "required tool '$tool' is not installed"
done

mkdir -p "$UPSTREAM_DIR" "$OUTPUT_DIR"
mkdir -p "$GNUPG_HOME" && chmod 700 "$GNUPG_HOME"
for path in "$CACHE_DIR" "$UPSTREAM_DIR" "$GNUPG_HOME"; do
  [ ! -L "$path" ] || fail "refusing symlinked cache path $path"
done

fetch() {
  [ -f "$UPSTREAM_DIR/$2" ] && [ ! -L "$UPSTREAM_DIR/$2" ] && return 0
  curl -fsSL --proto '=https' --tlsv1.2 "$1" -o "$UPSTREAM_DIR/$2.partial"
  mv "$UPSTREAM_DIR/$2.partial" "$UPSTREAM_DIR/$2"
}
fetch "$BASE_URL/$ARCHIVE" "$ARCHIVE"
fetch "$BASE_URL/$ARCHIVE.asc" "$ARCHIVE.asc"
fetch "https://ffmpeg.org/ffmpeg-devel.asc" "ffmpeg-devel.asc"

# Signature first, against the pinned key only.
gpg --homedir "$GNUPG_HOME" --batch --quiet --import "$UPSTREAM_DIR/ffmpeg-devel.asc" 2>/dev/null
gpg --homedir "$GNUPG_HOME" --batch --with-colons --fingerprint "$RELEASE_KEY_FINGERPRINT" \
  | grep -q "^fpr:::::::::$RELEASE_KEY_FINGERPRINT:" || fail "pinned FFmpeg release key not found"
STATUS="$(gpg --homedir "$GNUPG_HOME" --batch --status-fd 1 \
  --verify "$UPSTREAM_DIR/$ARCHIVE.asc" "$UPSTREAM_DIR/$ARCHIVE" 2>/dev/null || true)"
echo "$STATUS" | grep -q "^\[GNUPG:\] VALIDSIG $RELEASE_KEY_FINGERPRINT " \
  || echo "$STATUS" | grep -Eq "^\[GNUPG:\] VALIDSIG [0-9A-F]+ .* $RELEASE_KEY_FINGERPRINT$" \
  || fail "FFmpeg signature did not verify against the pinned release key"
ACTUAL_SHA256="$(shasum -a 256 "$UPSTREAM_DIR/$ARCHIVE" | awk '{print $1}')"
[ "$ACTUAL_SHA256" = "$SOURCE_SHA256" ] || fail "FFmpeg archive SHA-256 $ACTUAL_SHA256 does not match the pin"

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
tar -xJf "$UPSTREAM_DIR/$ARCHIVE" -C "$WORK_DIR"
SOURCE_DIR="$WORK_DIR/ffmpeg-$VERSION"
[ -x "$SOURCE_DIR/configure" ] || fail "extracted source has no configure script"

# Only what the repackaging handler needs: four demuxers, the MP4 muxer, the
# parsers and decoders used to read stream parameters, and two bitstream filters.
CONFIGURE_FLAGS="
  --disable-everything --disable-programs --disable-doc --disable-network
  --disable-autodetect --disable-debug --disable-asm --enable-pic
  --enable-static --disable-shared
  --disable-avdevice --disable-avfilter --disable-swscale --disable-swresample
  --enable-protocol=file
  --enable-demuxer=matroska,avi,mpegts,flv
  --enable-muxer=mp4
  --enable-parser=h264,hevc,aac,ac3,mpegaudio,flac
  --enable-decoder=h264,hevc,aac,ac3,eac3,mp3,flac,alac
  --enable-bsf=extract_extradata,aac_adtstoasc
"

build_slice() {
  name="$1" sdk="$2" target="$3"
  prefix="$WORK_DIR/install-$name"
  build="$WORK_DIR/build-$name"
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  cc="$(xcrun --sdk "$sdk" --find clang)"
  flags="-target $target -isysroot $sysroot"
  mkdir -p "$build"
  (
    cd "$build"
    # shellcheck disable=SC2086
    "$SOURCE_DIR/configure" --prefix="$prefix" \
      --enable-cross-compile --target-os=darwin --arch=aarch64 \
      --cc="$cc" --sysroot="$sysroot" \
      --extra-cflags="$flags" --extra-ldflags="$flags" \
      $CONFIGURE_FLAGS >"$build/configure.log" 2>&1 || { tail -40 "$build/configure.log" >&2; exit 1; }
    grep -q "^License: LGPL version 2.1 or later" "$build/configure.log" || { echo "error: configure is not LGPL-only" >&2; exit 1; }
    make -j"$(sysctl -n hw.ncpu)" >"$build/make.log" 2>&1 || { tail -40 "$build/make.log" >&2; exit 1; }
    make install >>"$build/make.log" 2>&1
  )
  "$cc" $flags -O2 -fPIC -I"$prefix/include" -c "$SHIM_DIR/$FRAMEWORK.c" -o "$build/shim.o"
  "$cc" $flags -dynamiclib -o "$build/$FRAMEWORK" \
    -install_name "@rpath/$FRAMEWORK.framework/$FRAMEWORK" \
    -compatibility_version 1 -current_version 1 \
    -Wl,-exported_symbols_list,"$SHIM_DIR/exported_symbols.txt" \
    "$build/shim.o" "$prefix/lib/libavformat.a" "$prefix/lib/libavcodec.a" "$prefix/lib/libavutil.a" \
    -lm
  xcrun strip -x "$build/$FRAMEWORK"
  [ "$(lipo -archs "$build/$FRAMEWORK")" = "arm64" ] || fail "$name slice is not arm64-only"
}

write_plist() {
  platform="$1" minimum_key="$2" minimum="$3" destination="$4"
  cat >"$destination" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$FRAMEWORK</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$FRAMEWORK</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
  <key>$minimum_key</key><string>$minimum</string>
</dict>
</plist>
PLIST
}

# iOS frameworks are flat bundles; macOS frameworks use the versioned layout.
package_ios() {
  name="$1" platform="$2"
  framework="$WORK_DIR/frameworks-$name/$FRAMEWORK.framework"
  mkdir -p "$framework/Headers" "$framework/Modules"
  cp "$WORK_DIR/build-$name/$FRAMEWORK" "$framework/$FRAMEWORK"
  cp "$SHIM_DIR/$FRAMEWORK.h" "$framework/Headers/"
  cp "$SHIM_DIR/module.modulemap" "$framework/Modules/"
  write_plist "$platform" MinimumOSVersion "$IOS_MINIMUM" "$framework/Info.plist"
}

package_macos() {
  framework="$WORK_DIR/frameworks-macos/$FRAMEWORK.framework"
  version="$framework/Versions/A"
  mkdir -p "$version/Headers" "$version/Modules" "$version/Resources"
  cp "$WORK_DIR/build-macos/$FRAMEWORK" "$version/$FRAMEWORK"
  cp "$SHIM_DIR/$FRAMEWORK.h" "$version/Headers/"
  cp "$SHIM_DIR/module.modulemap" "$version/Modules/"
  write_plist MacOSX LSMinimumSystemVersion "$MACOS_MINIMUM" "$version/Resources/Info.plist"
  ln -s A "$framework/Versions/Current"
  for item in "$FRAMEWORK" Headers Modules Resources; do ln -s "Versions/Current/$item" "$framework/$item"; done
}

build_slice ios iphoneos "arm64-apple-ios$IOS_MINIMUM"
build_slice simulator iphonesimulator "arm64-apple-ios$IOS_MINIMUM-simulator"
build_slice macos macosx "arm64-apple-macos$MACOS_MINIMUM"
package_ios ios iPhoneOS
package_ios simulator iPhoneSimulator
package_macos

rm -rf "$OUTPUT_DIR/$FRAMEWORK.xcframework"
xcodebuild -create-xcframework \
  -framework "$WORK_DIR/frameworks-ios/$FRAMEWORK.framework" \
  -framework "$WORK_DIR/frameworks-simulator/$FRAMEWORK.framework" \
  -framework "$WORK_DIR/frameworks-macos/$FRAMEWORK.framework" \
  -output "$OUTPUT_DIR/$FRAMEWORK.xcframework" >/dev/null
cp "$SOURCE_DIR/COPYING.LGPLv2.1" "$OUTPUT_DIR/COPYING.LGPLv2.1"
echo "Built $OUTPUT_DIR/$FRAMEWORK.xcframework from verified FFmpeg $VERSION ($ACTUAL_SHA256)"
