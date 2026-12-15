#!/bin/sh
# Assembles build/Tocsin.app from the SwiftPM executable (plan step 6.1) and signs it ad hoc for this Mac.
# Usage: scripts/make_app.sh path/to/release/Tocsin
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BINARY="${1:?usage: scripts/make_app.sh path/to/Tocsin}"
DEST="$REPO/build/Tocsin.app"
# Built and signed outside the repo: iCloud Drive puts its attributes back on files in Documents at any moment,
# which fails a strict signature check
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Tocsin.app"

# Info.plist wants a plain dotted version: 0.1.0-dev gives 0.1.0
VERSION="$(sed -n 's/.*static let version: String = "\(.*\)".*/\1/p' "$REPO/Sources/TocsinCore/Tocsin.swift")"
[ -n "$VERSION" ] || { echo "make_app: no version found in Tocsin.swift" >&2; exit 1; }
SHORT="${VERSION%%-*}"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Tocsin"
sed "s/__VERSION__/$SHORT/g" "$REPO/Resources/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$REPO/Resources/AppIcon.icns" "$APP/Contents/Resources/"
for language in en fr; do
    cp -R "$REPO/Resources/$language.lproj" "$APP/Contents/Resources/"
done
plutil -lint -s "$APP/Contents/Info.plist" "$APP"/Contents/Resources/*.lproj/Localizable.strings

xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"

# The copy in build/ may get iCloud's attributes again; install.sh copies it without them and checks it again
rm -rf "$DEST"
mkdir -p "$(dirname "$DEST")"
ditto --noextattr --noqtn "$APP" "$DEST"
echo "Built $DEST (version $VERSION, signed ad hoc)."
