#!/usr/bin/env bash
# Builds Headroom and packages it as a .dmg and a .zip in ./dist, with SHA-256 checksums.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
DIST=dist
rm -rf "$DIST" && mkdir -p "$DIST"

# Zip, keeping the bundle's signature and attributes intact.
ditto -c -k --sequesterRsrc --keepParent build/Headroom.app "$DIST/Headroom-$VERSION.zip"

# Disk image with a shortcut to Applications for drag-and-drop install.
STAGE=$(mktemp -d)
cp -R build/Headroom.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Headroom $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DIST/Headroom-$VERSION.dmg" >/dev/null
rm -rf "$STAGE"

(cd "$DIST" && shasum -a 256 Headroom-"$VERSION".* > SHA256SUMS-macos.txt)
cat "$DIST/SHA256SUMS-macos.txt"
echo "Packaged Headroom $VERSION in $DIST/"
