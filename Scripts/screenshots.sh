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
  sleep "${WAIT:-4}"
  xcrun simctl io booted screenshot --type=png "$OUT/$name.png" >/dev/null 2>&1 || echo "no picture: $name"
}

xcrun simctl status_bar booted override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
xcrun simctl ui booted appearance dark

WAIT=8 shot shows shows ""
shot new new ""
WAIT=9 shot browse browse ""
shot search search ""
shot show show ""
shot episode episode ""
shot books books ""
shot book book ""
shot player player ""
shot player-ad playerAd ""
shot player-animated player "" -aux.nowPlayingStyle animated
shot transcript player transcript
shot queue player queue
shot chapters player chapters
shot effects player effects
shot speed player speed
shot bookmark player bookmark
shot quote player quote
shot select select ""
shot settings shows settings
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
shot big-player player ""
shot big-show show ""
shot big-books books ""
xcrun simctl ui booted content_size large
ls "$OUT" | wc -l
