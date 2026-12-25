#!/bin/bash
# Builds app/build/Purge.app with the unmodified Mole core inside.
#   PURGE_SIGN_ID="..."  signing identity; default: first valid one, else ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(cd .. && pwd -P)"
APP="$PWD/build/Purge.app"
WORK="$(mktemp -d)"
trap '/bin/rm -rf "$WORK"' EXIT # SAFE: exact mktemp dir
CORE_VERSION="$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$ROOT/mole")"

# NOTICE.txt says the core is unmodified, so make sure it is.
if [[ -n "$(git -C "$ROOT" status --porcelain -- bin lib mole)" ]]; then
    echo "bin/, lib/ or mole has local changes. Commit them and update NOTICE.txt first." >&2
    exit 1
fi

swift build -c release --product Purge
BIN="$(swift build -c release --show-bin-path)/Purge"

/bin/rm -rf "$APP" # SAFE: this script's own build output
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/engine/app/engine"
cp "$BIN" "$APP/Contents/MacOS/Purge"
cp -R "$ROOT/bin" "$ROOT/lib" "$APP/Contents/Resources/engine/"
cp "$ROOT/mole" "$ROOT/LICENSE" "$ROOT/TRADEMARK.md" "$APP/Contents/Resources/engine/"
cp -R engine/purge-engine.sh engine/shims "$APP/Contents/Resources/engine/app/engine/"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE.txt "$APP/Contents/Resources/"
printf '\nMole core %s, commit %s\n' "$CORE_VERSION" "$(git -C "$ROOT" rev-parse HEAD)" >> "$APP/Contents/Resources/NOTICE.txt"
swift scripts/make-icon.swift "$WORK/Purge.iconset"
iconutil -c icns "$WORK/Purge.iconset" -o "$APP/Contents/Resources/Purge.icns"
cat > "$APP/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Purge</string>
<key>CFBundleDisplayName</key><string>Purge</string>
<key>CFBundleIdentifier</key><string>app.purge.mac</string>
<key>CFBundleExecutable</key><string>Purge</string>
<key>CFBundleIconFile</key><string>Purge</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>de</string>
<key>PurgeCoreVersion</key><string>$CORE_VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>GPL-3.0. Basiert auf Mole, ohne Verbindung zu dessen Machern.</string>
<key>NSAppleEventsUsageDescription</key><string>Purge bittet den Finder, Apps in den Papierkorb zu legen, die einem anderen Benutzerkonto gehören.</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" > /dev/null
ID="${PURGE_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/[0-9A-F]{40}/ {print $2; exit}')}"
codesign --force --sign "${ID:--}" "$APP" 2> /dev/null || codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "$APP"
