#!/bin/bash
# Put dist/FEAR Native.app (tools/package.sh) into the disk image players download: release/FEAR-Native-macOS-ARM64.dmg.
set -euo pipefail
PORT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$PORT/dist/FEAR Native.app"
OUT="$PORT/../release/FEAR-Native-macOS-ARM64.dmg"
codesign --verify --deep --strict "$APP"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
ditto "$APP" "$DIR/FEAR Native.app"
ln -s /Applications "$DIR/Applications"
cat > "$DIR/How to install.txt" <<'T'
1. Drag "FEAR Native" onto "Applications".

2. Open FEAR Native from your Applications folder.
   The first time, macOS says it can't check the app. Click Done, then open
   System Settings > Privacy & Security, scroll down, and click Open Anyway.
   You only do this once.

3. The launcher finds your F.E.A.R. game folder and sets the game up by itself.
   If it can't find the folder, drag it onto the launcher window.
   It is the folder with FEAR.exe in it, from your own Windows copy of the game.

4. Press Play.

Help: https://github.com/Alyx-ML/F.E.A.R-MacOS#install
T
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil create -quiet -volname "FEAR Native" -srcfolder "$DIR" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$OUT"
hdiutil verify -quiet "$OUT"
echo "built $OUT"
shasum -a 256 "$OUT"
