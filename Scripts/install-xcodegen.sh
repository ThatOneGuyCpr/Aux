#!/bin/bash
# XcodeGen's own prebuilt download. Homebrew has none for Intel Macs and builds it from source there, which is slow
# and can time out, so it's only the backup.
VERSION=2.49.1
DIR="${RUNNER_TEMP:-/tmp}/xcodegen"
mkdir -p "$DIR"
if curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 --max-time 180 -o "$DIR/xcodegen.zip" \
     "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip" \
   && unzip -qo "$DIR/xcodegen.zip" -d "$DIR" && "$DIR/xcodegen/bin/xcodegen" --version; then
  [ -n "$GITHUB_PATH" ] && echo "$DIR/xcodegen/bin" >> "$GITHUB_PATH"
  exit 0
fi
echo "Prebuilt XcodeGen didn't work, trying Homebrew"
for try in 1 2 3; do brew install xcodegen && exit 0; sleep 10; done
exit 1
