#!/bin/bash
# Usage: screenshots.sh <simulator-udid> <app-path> <output-dir>
set -euo pipefail
udid=$1; app=$2; out=$3; id=com.lankenstuff.lankalyzer
mkdir -p "$out"
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3
xcrun simctl install "$udid" "$app"
shoot() { # name, launch arguments…
  local name=$1; shift
  xcrun simctl launch --terminate-running-process "$udid" "$id" "$@" >/dev/null
  sleep 7
  xcrun simctl io "$udid" screenshot --type=png "$out/$name.png" >/dev/null 2>&1
  # A crash on launch would otherwise just produce a picture of the Home Screen.
  xcrun simctl spawn "$udid" launchctl list | grep -q "$id" || { echo "::error::$name: the app is not running"; exit 1; }
}
for t in scan air live log setup; do shoot "demo-$t" -demo -tab "$t"; done
for t in scan air live log; do shoot "real-$t" -tab "$t"; done
shoot import-air -tab air -import "$(cat "$(dirname "$0")/sample-scan.txt")"
