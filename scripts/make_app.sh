#!/bin/sh
# Assembles build/Tocsin.app from the SwiftPM executables (plan step 6.1) and signs it ad hoc for this Mac. The app
# carries the hook binary (Contents/Helpers) and tocsin-unhook (Contents/Resources), so it can install the hooks
# itself on first launch (8.1).
# Usage: scripts/make_app.sh path/to/release/Tocsin path/to/release/tocsin-hook
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BINARY="${1:?usage: scripts/make_app.sh path/to/Tocsin path/to/tocsin-hook}"
HOOK="${2:?usage: scripts/make_app.sh path/to/Tocsin path/to/tocsin-hook}"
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

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Tocsin"
cp "$HOOK" "$APP/Contents/Helpers/tocsin-hook"
cp "$REPO/scripts/tocsin-unhook" "$APP/Contents/Resources/tocsin-unhook"
chmod 755 "$APP/Contents/Helpers/tocsin-hook" "$APP/Contents/Resources/tocsin-unhook"
sed "s/__VERSION__/$SHORT/g" "$REPO/Resources/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$REPO/Resources/AppIcon.icns" "$APP/Contents/Resources/"
for language in en fr; do
    cp -R "$REPO/Resources/$language.lproj" "$APP/Contents/Resources/"
done
plutil -lint -s "$APP/Contents/Info.plist" "$APP"/Contents/Resources/*.lproj/*.strings

xattr -cr "$APP"
# Nested code is signed before the bundle that seals it
codesign --force --sign - "$APP/Contents/Helpers/tocsin-hook"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

# The copy in build/ may get iCloud's attributes again; install.sh copies it without them and checks it again
rm -rf "$DEST"
mkdir -p "$(dirname "$DEST")"
ditto --noextattr --noqtn "$APP" "$DEST"
echo "Built $DEST (version $VERSION, signed ad hoc)."
