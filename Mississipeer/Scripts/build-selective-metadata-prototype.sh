#!/bin/sh
set -eu

# Builds the opt-in, test-only DropFilesNamed probe against a freshly
# authenticated Syncthing v2.1.2 source archive and freshly extracted pinned Go.
# This never replaces the official Mac daemon or writes into a managed folder.

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
PROJECT_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd -P)"
BUILD_ROOT="$PROJECT_ROOT/.build"
INPUT_ROOT="$BUILD_ROOT/ios-embedded-syncthing"
CACHE_ROOT="$BUILD_ROOT/selective-metadata-prototype-build"
OUTPUT_BINARY="$BUILD_ROOT/selective-metadata-prototype"
OPT_IN_MARKER="$BUILD_ROOT/run-selective-metadata-prototype"
UPSTREAM_ROOT="$INPUT_ROOT/upstream"
GO_ARCHIVE="$INPUT_ROOT/toolchain/go1.26.0.darwin-arm64.tar.gz"
SOURCE_ARCHIVE="$UPSTREAM_ROOT/syncthing-source-v2.1.2.tar.gz"
SOURCE_SIGNATURE="$SOURCE_ARCHIVE.asc"
SIGNED_CHECKSUMS="$UPSTREAM_ROOT/sha256sum.txt.asc"
RELEASE_KEY="$UPSTREAM_ROOT/release-key.txt"
SOURCE_SHA256="584261eb7c705b9a2c4b624ba10bff8521de8c288bb7e2facffc7558291f678e"
GO_SHA256="b1640525dfe68f066d56f200bef7bf4dce955a1a893bd061de6754c211431023"
RELEASE_FINGERPRINT="FBA2E162F2F44657B38F0309E5665F9BD5970C47"
VERSION="2.1.2"
GO_VERSION="1.26.0"

fail() { echo "error: $*" >&2; exit 1; }
require_tool() { command -v "$1" >/dev/null 2>&1 || fail "required tool '$1' is unavailable"; }
ensure_project_cache() {
  value="$1"
  case "$value" in "$PROJECT_ROOT/.build"|"$PROJECT_ROOT/.build/"*) ;; *) fail "refusing path outside project .build" ;; esac
  [ ! -L "$value" ] || fail "refusing symlinked private cache path"
  mkdir -p "$value"
  [ -d "$value" ] && [ ! -L "$value" ] || fail "private cache path is not a real directory"
}
require_regular() {
  [ ! -L "$1" ] || fail "refusing symlinked pinned input"
  [ -f "$1" ] || fail "required pinned input is missing"
}

for tool in awk gpg grep lipo mkdir rm shasum tar xcrun; do require_tool "$tool"; done
ensure_project_cache "$BUILD_ROOT"
ensure_project_cache "$CACHE_ROOT"
ensure_project_cache "$CACHE_ROOT/gnupg"
ensure_project_cache "$CACHE_ROOT/source"
ensure_project_cache "$CACHE_ROOT/toolchain"
ensure_project_cache "$CACHE_ROOT/gopath"
ensure_project_cache "$CACHE_ROOT/gomodcache"
ensure_project_cache "$CACHE_ROOT/gocache"
ensure_project_cache "$CACHE_ROOT/output"
require_regular "$RELEASE_KEY"
require_regular "$SIGNED_CHECKSUMS"
require_regular "$SOURCE_ARCHIVE"
require_regular "$SOURCE_SIGNATURE"
require_regular "$GO_ARCHIVE"

# Recreate an isolated keyring and require both the signed checksum-list
# signature and detached source signature from the pinned release identity.
GNUPG_HOME="$CACHE_ROOT/gnupg"
[ ! -L "$GNUPG_HOME" ] || fail "refusing symlinked GnuPG home"
rm -rf "$GNUPG_HOME"
mkdir -m 700 "$GNUPG_HOME"
GNUPGHOME="$GNUPG_HOME" gpg --batch --import "$RELEASE_KEY" >/dev/null 2>&1 || true
fingerprints="$(GNUPGHOME="$GNUPG_HOME" gpg --batch --with-colons --fingerprint release@syncthing.net | awk -F: '$1 == "fpr" {print $10}')"
printf '%s\n' "$fingerprints" | grep -qx "$RELEASE_FINGERPRINT" || fail "release key fingerprint mismatch"
verify_status="$(GNUPGHOME="$GNUPG_HOME" gpg --batch --status-fd 1 --verify "$SIGNED_CHECKSUMS" 2>/dev/null || true)"
printf '%s\n' "$verify_status" | awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" {print $3}' | grep -qx "$RELEASE_FINGERPRINT" ||
  fail "signed checksum list is not authenticated by the pinned release key"
checksum_file="$CACHE_ROOT/authenticated-checksums.txt"
rm -f "$checksum_file"
GNUPGHOME="$GNUPG_HOME" gpg --batch --decrypt --output "$checksum_file" "$SIGNED_CHECKSUMS" >/dev/null 2>&1 || true
[ -s "$checksum_file" ] || fail "cannot read authenticated checksums"
expected_source="$(awk -v name="syncthing-source-v2.1.2.tar.gz" '$2 == name || $2 == "*" name {print $1; exit}' "$checksum_file")"
actual_source="$(shasum -a 256 "$SOURCE_ARCHIVE" | awk '{print $1}')"
[ "$expected_source" = "$SOURCE_SHA256" ] && [ "$actual_source" = "$SOURCE_SHA256" ] || fail "authenticated source archive digest mismatch"
source_status="$(GNUPGHOME="$GNUPG_HOME" gpg --batch --status-fd 1 --verify "$SOURCE_SIGNATURE" "$SOURCE_ARCHIVE" 2>/dev/null || true)"
printf '%s\n' "$source_status" | awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" {print $3}' | grep -qx "$RELEASE_FINGERPRINT" ||
  fail "source archive signature is not valid for the pinned release key"

actual_go="$(shasum -a 256 "$GO_ARCHIVE" | awk '{print $1}')"
[ "$actual_go" = "$GO_SHA256" ] || fail "pinned Go archive digest mismatch"

# Discard extracted source/toolchain state on every run; only authenticated
# archive bytes and the pinned compiler archive are inputs.
SOURCE_ROOT="$CACHE_ROOT/source"
TOOLCHAIN_ROOT="$CACHE_ROOT/toolchain"
rm -rf "$SOURCE_ROOT" "$TOOLCHAIN_ROOT"
mkdir -p "$SOURCE_ROOT/staging" "$TOOLCHAIN_ROOT/staging"
tar -xzf "$SOURCE_ARCHIVE" -C "$SOURCE_ROOT/staging"
[ "$(cat "$SOURCE_ROOT/staging/syncthing/RELEASE")" = "v$VERSION" ] || fail "source release marker mismatch"
[ -f "$SOURCE_ROOT/staging/syncthing/LICENSE" ] || fail "verified source has no licence"
mv "$SOURCE_ROOT/staging/syncthing" "$SOURCE_ROOT/syncthing"
rm -rf "$SOURCE_ROOT/staging"
tar -xzf "$GO_ARCHIVE" -C "$TOOLCHAIN_ROOT/staging"
GO_ROOT="$TOOLCHAIN_ROOT/go"
mv "$TOOLCHAIN_ROOT/staging/go" "$GO_ROOT"
rm -rf "$TOOLCHAIN_ROOT/staging"
[ "$("$GO_ROOT/bin/go" version)" = "go version go$GO_VERSION darwin/arm64" ] || fail "pinned Go compiler version/host mismatch"

export GOROOT="$GO_ROOT"
export GOPATH="$CACHE_ROOT/gopath"
export GOMODCACHE="$CACHE_ROOT/gomodcache"
export GOCACHE="$CACHE_ROOT/gocache"
export GOTOOLCHAIN=local GOENV=off GOWORK=off GOFLAGS= CGO_ENABLED=1
unset GOOS GOARCH GOAMD64 GOARM64 GOARM GO386 GOEXPERIMENT CGO_CFLAGS CGO_CPPFLAGS CGO_CXXFLAGS CGO_LDFLAGS CC CXX GOPRIVATE GONOSUMDB GONOPROXY
export GOPROXY="https://proxy.golang.org,direct" GOSUMDB="sum.golang.org"
export PATH="$GO_ROOT/bin:$PATH"
SOURCE_DIR="$SOURCE_ROOT/syncthing"
mkdir -p "$SOURCE_DIR/cmd/selectivecachedrop"
cp "$PROJECT_ROOT/Mississipeer/Tests/Support/selectivecachedrop/main.go" "$SOURCE_DIR/cmd/selectivecachedrop/main.go"
cd "$SOURCE_DIR"
go mod download all
go mod verify
GOFLAGS=-mod=readonly go build -trimpath -buildvcs=false -o "$OUTPUT_BINARY" ./cmd/selectivecachedrop
go mod verify
[ "$(lipo -archs "$OUTPUT_BINARY")" = "arm64" ] || fail "test helper must contain exactly the arm64 slice"

mkdir -p "$CACHE_ROOT/logs"
umask 077
{
  printf 'Source archive SHA-256: %s\n' "$actual_source"
  printf 'Release-key fingerprint: %s\n' "$RELEASE_FINGERPRINT"
  printf 'Go compiler: %s\n' "$(go version)"
  printf 'Go compiler archive SHA-256: %s\n' "$actual_go"
  printf 'C compiler: %s\n' "$("$(xcrun --find clang)" --version | sed -n '1p')"
  printf 'Helper source SHA-256: %s\n' "$(shasum -a 256 "$PROJECT_ROOT/Mississipeer/Tests/Support/selectivecachedrop/main.go" | awk '{print $1}')"
  printf 'Helper output SHA-256: %s\n' "$(shasum -a 256 "$OUTPUT_BINARY" | awk '{print $1}')"
} > "$CACHE_ROOT/logs/build-provenance.txt"
chmod 600 "$CACHE_ROOT/logs/build-provenance.txt"
printf 'test-only selective metadata helper; built from authenticated Syncthing v2.1.2 source\n' > "$OPT_IN_MARKER"
chmod 600 "$OPT_IN_MARKER"
cat "$CACHE_ROOT/logs/build-provenance.txt"
echo "test-only helper built at $OUTPUT_BINARY"
