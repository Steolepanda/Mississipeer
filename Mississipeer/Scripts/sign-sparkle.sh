#!/bin/sh
# Signs Sparkle.framework from the inside out. Xcode signs only the framework itself, which
# would leave its two helper programs without the app's signature.
# usage: sign-sparkle.sh /path/to/Sparkle.framework <identity, or - for ad-hoc>
set -eu
[ "$#" -eq 2 ] || { echo "usage: $0 /path/to/Sparkle.framework identity" >&2; exit 64; }
CONTENTS="$1/Versions/B"
TIMESTAMP="--timestamp"
[ "$2" != "-" ] || TIMESTAMP="--timestamp=none"
for item in "$CONTENTS/Autoupdate" "$CONTENTS/Updater.app" "$1"; do
  codesign --force --sign "$2" --options runtime "$TIMESTAMP" "$item"
done
codesign --verify --deep --strict "$1"
