#!/bin/bash
# Pictures of what 1.0 adds: widgets, Live Activities, the watch app and CarPlay.
set -u
APP=com.auxpod.app
OUT=${1:-shots}
P=dd/Build/Products
mkdir -p "$OUT"

shot() {
  xcrun simctl terminate booted $APP >/dev/null 2>&1
  SIMCTL_CHILD_AUX_SCREEN=$2 SIMCTL_CHILD_AUX_SHEET=${3:-} xcrun simctl launch "$SIM" $APP >/dev/null || echo "launch failed: $1"
  sleep "${WAIT:-6}"
  xcrun simctl io "$SIM" screenshot "$OUT/$1.png" >/dev/null 2>&1
}
xcrun simctl install "$SIM" "$P/Debug-iphonesimulator/Aux.app"
xcrun simctl status_bar "$SIM" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
WAIT=12 shot widgets widgets
shot live-activities live
shot one-settings shows settings
# A real pair of downloads would need a server, so the sleep timer stands in for Live Activities on the Lock Screen.

echo "== watch"
W=$(xcrun simctl list devices available | grep -E "Apple Watch (Series|Ultra)" | head -1 | grep -oE '[0-9A-F-]{36}')
echo "watch $W"
if [ -n "$W" ]; then
  xcrun simctl boot "$W" || true
  xcrun simctl bootstatus "$W" -b | tail -1
  xcrun simctl install "$W" "$P/Debug-watchsimulator/AuxWatch.app" && for page in 0 1 2; do
    xcrun simctl terminate "$W" com.auxpod.app.watchkitapp >/dev/null 2>&1
    SIMCTL_CHILD_AUX_PAGE=$page xcrun simctl launch "$W" com.auxpod.app.watchkitapp
    sleep 8
    xcrun simctl io "$W" screenshot "$OUT/watch-$page.png" >/dev/null 2>&1
  done
  xcrun simctl shutdown "$W"
fi

echo "== carplay"
open -a Simulator --args -CurrentDeviceUDID "$SIM"
sleep 12
osascript -e 'tell application "Simulator" to activate' -e 'delay 2' \
  -e 'tell application "System Events" to tell process "Simulator" to click menu item "CarPlay" of menu 1 of menu item "External Displays" of menu 1 of menu bar item "I/O" of menu bar 1' || echo "menu failed"
sleep 12
xcrun simctl io "$SIM" enumerate | grep -iE "class|name|size|display" | head -40
xcrun simctl io "$SIM" screenshot --display=external "$OUT/car-home.png" || echo "no external display"
cat > /tmp/click.swift <<'SW'
import CoreGraphics
import Foundation
let a = CommandLine.arguments, p = CGPoint(x: Double(a[1])!, y: Double(a[2])!)
for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(120_000)
}
SW
swiftc -o /tmp/click /tmp/click.swift
# The car's screen inside its window, worked out from a picture of the desktop: 402,115 and 419 by 251 points.
car() { # name x y (0 to 1 across the car's screen)
  /tmp/click "$(python3 -c "print(402+419*$2)")" "$(python3 -c "print(115+251*$3)")"
  sleep "${WAIT:-5}"
  xcrun simctl io "$SIM" screenshot --display=external "$OUT/$1.png" >/dev/null 2>&1
}
xcrun simctl terminate "$SIM" $APP >/dev/null 2>&1
SIMCTL_CHILD_AUX_SCREEN=shows xcrun simctl launch "$SIM" $APP
sleep 8
WAIT=8 car car-shows 0.252 0.587
car car-new 0.42 0.09
car car-upnext 0.565 0.09
car car-books 0.72 0.09
car car-upnext-again 0.565 0.09
car car-row 0.5 0.45
car car-playing-next 0.93 0.09
screencapture -x "$OUT/desktop.png" || true
xcrun simctl io "$SIM" screenshot "$OUT/phone-with-car.png" >/dev/null 2>&1
sleep 3
python3 - <<'PY'
import glob, json, os
for f in sorted(glob.glob(os.path.expanduser('~/Library/Logs/DiagnosticReports/Aux*.ips')))[-2:]:
    head, _, body = open(f).read().partition('\n')
    d = json.loads(body)
    print('CRASH', os.path.basename(f), d.get('exception'), d.get('termination'), d.get('asi'))
    images = d['usedImages']
    if d.get('lastExceptionBacktrace'):
        print('last exception:')
        for fr in d['lastExceptionBacktrace'][:25]: print('  ', images[fr['imageIndex']].get('name'), fr.get('symbol'), fr.get('sourceFile'), fr.get('sourceLine'))
    t = d['threads'][d['faultingThread']]
    for fr in t['frames'][:40]: print('  ', images[fr['imageIndex']].get('name'), fr.get('symbol'), fr.get('sourceFile'), fr.get('sourceLine'))
PY
exit 0
