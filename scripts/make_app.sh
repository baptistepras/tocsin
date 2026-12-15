#!/bin/sh
# Assembles build/Tocsin.app from the SwiftPM executable (plan step 6.1) and signs it ad hoc for this Mac.
# Usage: scripts/make_app.sh path/to/release/Tocsin
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BINARY="${1:?usage: scripts/make_app.sh path/to/Tocsin}"
APP="$REPO/build/Tocsin.app"

# Info.plist wants a plain dotted version: 0.1.0-dev gives 0.1.0
VERSION="$(sed -n 's/.*static let version: String = "\(.*\)".*/\1/p' "$REPO/Sources/TocsinCore/Tocsin.swift")"
[ -n "$VERSION" ] || { echo "make_app: no version found in Tocsin.swift" >&2; exit 1; }
SHORT="${VERSION%%-*}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Tocsin"
sed "s/__VERSION__/$SHORT/g" "$REPO/Resources/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$REPO/Resources/AppIcon.icns" "$APP/Contents/Resources/"
for language in en fr; do
    cp -R "$REPO/Resources/$language.lproj" "$APP/Contents/Resources/"
done
plutil -lint -s "$APP/Contents/Info.plist" "$APP"/Contents/Resources/*.lproj/Localizable.strings

# Extended attributes (a quarantine flag, iCloud Drive's file provider marks) break a strict signature check
xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (version $VERSION, signed ad hoc)."
