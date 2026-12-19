#!/bin/bash
# Builds an unsigned UDZO DMG with the styled window: scripts/make-dmg.sh <SoundPath.app> <out.dmg>
# Layout numbers come from tools/dmg-background.swift (--layout), the same ones it draws with.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$1"; OUT="$2"

swift tools/dmg-background.swift   # regenerates tools/dmg/background.tiff
read -r W H ICON APPX APPSX ICONY <<<"$(swift tools/dmg-background.swift --layout)"
# Measured on macOS 26/27: once a background picture is set Finder stores icon positions 52 pt lower (icon size 128) than
# the value given (checked in .DS_Store Iloc), so ask for 52 pt less to land on the drawn slots.
BGSHIFT=52
TITLEBAR=28   # Finder window bounds include the title bar; toolbar/statusbar/pathbar are hidden
# A DMG stores one fixed window position, so it can't centre itself on every screen: centre it on the
# most common Mac screen (13" MacBook Air, 1470x956 pt); on other sizes it opens near the middle.
SCREEN_W=1470; SCREEN_H=956
L=$(( (SCREEN_W - W) / 2 )); T=$(( (SCREEN_H - H - TITLEBAR) / 2 )); R=$((L + W)); B=$((T + H + TITLEBAR))

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/dmg/.background"
ditto "$APP" "$WORK/dmg/SoundPath.app"
ln -s /Applications "$WORK/dmg/Applications"
cp tools/dmg/background.tiff "$WORK/dmg/.background/background.tiff"
chflags hidden "$WORK/dmg/.background"
SetFile -a V "$WORK/dmg/.background" 2>/dev/null || true

hdiutil create -volname SoundPath -srcfolder "$WORK/dmg" -ov -format UDRW "$WORK/rw.dmg" >/dev/null
VOLUME=$(hdiutil attach -readwrite -noverify -noautoopen "$WORK/rw.dmg" | sed -n 's|.*\(/Volumes/.*\)$|\1|p' | head -1)
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$(basename "$VOLUME")"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    try
      set pathbar visible of container window to false
    end try
    set bounds of container window to {$L, $T, $R, $B}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to $ICON
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "SoundPath.app" of container window to {$APPX, $ICONY - $BGSHIFT}
    set position of item "Applications" of container window to {$APPSX, $ICONY - $BGSHIFT}
    -- Hidden, but Macs that show hidden files would see it: park it outside the window.
    try
      set position of item ".background" of container window to {$APPX, $H + 200}
    end try
    update without registering applications
    close
    -- Finder writes .DS_Store lazily: reopen and wait so the layout is on disk before detaching.
    delay 2
    open
    delay 2
    close
  end tell
end tell
APPLESCRIPT
sleep 2
sync
hdiutil detach "$VOLUME" >/dev/null
# Remove .fseventsd (made by opening the volume in Finder) on a mount Finder doesn't see.
VOLUME=$(hdiutil attach -readwrite -noverify -noautoopen -nobrowse "$WORK/rw.dmg" | sed -n 's|.*\(/Volumes/.*\)$|\1|p' | head -1)
rm -rf "$VOLUME/.fseventsd"
hdiutil detach "$VOLUME" >/dev/null
rm -f "$OUT"
hdiutil convert "$WORK/rw.dmg" -format UDZO -o "$OUT" >/dev/null
