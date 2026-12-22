#!/bin/bash
# Opens the demo library on each screen in the booted simulator and saves a picture.
set -u
APP=com.auxpod.app
OUT=${1:-shots}
mkdir -p "$OUT"

shot() { # name screen sheet [launch arguments]
  local name=$1 screen=$2 sheet=$3; shift 3
  xcrun simctl terminate booted $APP >/dev/null 2>&1
  SIMCTL_CHILD_AUX_SCREEN=$screen SIMCTL_CHILD_AUX_SHEET=$sheet xcrun simctl launch booted $APP "$@" >/dev/null || echo "launch failed: $name"
  picture "$name"
}

# A blank screen makes a tiny file, so keep looking until there's something on it.
picture() {
  sleep "${WAIT:-4}"
  local extra=0
  while :; do
    xcrun simctl io booted screenshot --type=png "$OUT/$1.png" >/dev/null 2>&1
    if [ "$(stat -f%z "$OUT/$1.png" 2>/dev/null || echo 0)" -gt 130000 ]; then break; fi
    if [ $extra -le 3 ]; then
      # What is it doing? Written next to the pictures.
      local pid; pid=$(pgrep -f "Aux.app/Aux" | head -1)
      { echo "== $1 after $((${WAIT:-4} + extra))s, load $(sysctl -n vm.loadavg), pid ${pid:-none}"; ps -Ao pcpu,etime,comm -r | head -8
        [ -n "$pid" ] && sample "$pid" 1 -mayDie 2>/dev/null | sed -n '/Call graph/,/Total number/p' | head -90; } >> "$OUT/slow.txt"
    fi
    if [ $extra -ge 24 ]; then echo "launch failed: $1 still blank after $((${WAIT:-4} + extra))s"; break; fi
    sleep 3; extra=$((extra + 3))
  done
  [ $extra -eq 0 ] || echo "launch failed or slow: $1 needed ${extra}s more"
}

# The way a phone does it: no demo, a library saved to disk, opened twice.
plain() {
  xcrun simctl terminate booted $APP >/dev/null 2>&1
  xcrun simctl launch booted $APP >/dev/null || echo "launch failed: $1"
  picture "$1"
}

xcrun simctl status_bar booted override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
xcrun simctl ui booted appearance dark

WAIT=6 plain first-launch
plain second-launch
plain third-launch

shot shows shows ""
shot new new ""
WAIT=9 shot browse browse ""
shot search search ""
shot show show ""
shot episode episode ""
shot books books ""
shot book book ""
WAIT=7 shot player player ""
shot player-ad playerAd ""
shot player-animated player "" -aux.nowPlayingStyle animated
WAIT=9 shot transcript player transcript
WAIT=9 shot queue player queue
WAIT=9 shot chapters player chapters
WAIT=9 shot effects player effects
WAIT=9 shot speed player speed
WAIT=9 shot bookmark player bookmark
WAIT=9 shot quote player quote
WAIT=7 shot select select ""
shot light-select select "" -aux.themeID light
WAIT=9 shot light-speed player speed -aux.themeID light
shot downloads downloads ""
shot upnext upnext ""
WAIT=7 shot settings shows settings
shot undo undo ""
for theme in light rose sand indigo forest ocean dark; do shot "theme-$theme" shows "" -aux.themeID $theme; done
shot light-new new "" -aux.themeID light
shot light-show show "" -aux.themeID light
shot light-book book "" -aux.themeID light
shot light-settings shows settings -aux.themeID light
shot compact new "" -aux.density compact
shot list shows "" -aux.showsLayout list
xcrun simctl ui booted content_size accessibility-large
shot big-new new ""
WAIT=9 shot big-player player ""
shot big-show show ""
shot big-books books ""
xcrun simctl ui booted content_size large
ls "$OUT" | wc -l
