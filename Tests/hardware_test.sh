#!/bin/bash
# End-to-end checks against the installed app and a real USB webcam.
#
#   ./build.sh install            # first, so /Applications/Flickerless.app is current
#   Tests/hardware_test.sh        # bundle + camera + "keeps the setting" checks (about a minute)
#   Tests/hardware_test.sh --photos   # also measures flicker at 60 Hz vs 50 Hz with the camera
#
# Options:  --camera "<part of the camera name>"   pick a camera when several are connected
#           --photos                              run the flicker comparison (needs camera access for Terminal)
#
# The camera is left at the value the app is set to keep (50 Hz by default).

set -u
APP="${FLICKERLESS_APP:-/Applications/Flickerless.app}"
BIN="$APP/Contents/MacOS/Flickerless"
DOMAIN="local.harsha.Flickerless"

CAMERA=""
PHOTOS=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --camera) CAMERA="${2:-}"; shift 2 ;;
    --photos) PHOTOS=1; shift ;;
    *) echo "Unknown option $1"; exit 2 ;;
  esac
done

pass=0; fail=0; skip=0
ok()   { echo "  ✓ $1"; pass=$((pass + 1)); }
bad()  { echo "  ✗ $1"; fail=$((fail + 1)); }
skip() { echo "  - $1 (skipped)"; skip=$((skip + 1)); }
finish() {
  echo
  echo "$pass passed, $fail failed, $skip skipped"
  [[ $fail -eq 0 ]]; exit $?
}

# Runs the app's command-line mode, adding --camera when one was given.
cli() {
  if [[ -n "$CAMERA" ]]; then "$BIN" "$@" --camera "$CAMERA"; else "$BIN" "$@"; fi
}
current() { cli --get 2>/dev/null | sed 's/.*: //'; }
# (macOS ships bash 3.2, which can't parse `case` inside $(...), so these are functions.)
label() {
  case "$1" in
    0) echo "Off" ;;
    1) echo "50 Hz" ;;
    2) echo "60 Hz" ;;
    3) echo "Auto" ;;
    *) echo "?" ;;
  esac
}
arg_for_raw() {
  case "$1" in
    0) echo off ;;
    2) echo 60 ;;
    3) echo auto ;;
    *) echo 50 ;;
  esac
}
raw_for_arg() {
  case "$1" in
    off) echo 0 ;;
    60) echo 2 ;;
    auto) echo 3 ;;
    *) echo 1 ;;
  esac
}
plist()   { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" 2>/dev/null; }

TARGET_RAW=$(defaults read "$DOMAIN" target 2>/dev/null || echo 1)
TARGET=$(label "$TARGET_RAW")
TARGET_ARG=$(arg_for_raw "$TARGET_RAW")
OTHER_ARG=$([[ "$TARGET_ARG" == 60 ]] && echo 50 || echo 60)

echo "App bundle"
if [[ -x "$BIN" ]]; then ok "installed at $APP"; else bad "not installed at $APP (run ./build.sh install)"; finish; fi
codesign --verify "$APP" 2>/dev/null && ok "code signature is valid" || bad "code signature is invalid"
[[ "$(plist CFBundleIdentifier)" == "$DOMAIN" ]] && ok "bundle id $DOMAIN" || bad "bundle id is '$(plist CFBundleIdentifier)'"
[[ "$(plist CFBundleExecutable)" == "Flickerless" ]] && ok "executable name" || bad "executable name is '$(plist CFBundleExecutable)'"
[[ "$(plist LSUIElement)" == "true" ]] && ok "runs as a menu-bar app" || bad "LSUIElement is not set"
[[ -n "$(plist NSCameraUsageDescription)" ]] && ok "has a camera permission message" || bad "NSCameraUsageDescription is missing"
[[ -s "$APP/Contents/Resources/AppIcon.icns" ]] && ok "app icon bundled" || bad "AppIcon.icns missing"
[[ -s "$APP/Contents/Resources/MenuIcon@2x.png" ]] && ok "menu-bar icon bundled" || bad "MenuIcon@2x.png missing"
"$BIN" --help >/dev/null 2>&1 && ok "--help works" || bad "--help failed"

echo
echo "Camera"
LIST=$(cli --list 2>&1)
echo "$LIST" | sed 's/^/    /'
if echo "$LIST" | grep -q "anti-flicker="; then
  ok "found a USB camera and read its anti-flicker setting"
else
  bad "no USB camera with a readable anti-flicker setting"
  finish
fi

for value in "$OTHER_ARG" "$TARGET_ARG"; do
  cli --set "$value" >/dev/null 2>&1
  got=$(current)
  want=$(label "$(raw_for_arg "$value")")
  [[ "$got" == "$want" ]] && ok "--set $value reads back as $want" || bad "--set $value reads back as '$got'"
done

echo
echo "Keeping the setting"
if ! pgrep -x Flickerless >/dev/null; then
  skip "Flickerless is not running – open it to test that it puts the setting back"
elif [[ "$(defaults read "$DOMAIN" enforce 2>/dev/null || echo 1)" == "0" ]]; then
  skip "\"Keep this setting\" is off in the app"
else
  interval=$(defaults read "$DOMAIN" interval 2>/dev/null || echo 3)
  interval=${interval%.*}
  [[ -z "$interval" || "$interval" -lt 1 ]] && interval=3
  wait_s=$((interval + 4))
  echo "    The app is set to keep $TARGET and checks every ${interval}s."
  echo "    Simulating a camera reset to $(label "$(raw_for_arg "$OTHER_ARG")"), then waiting up to ${wait_s}s..."
  cli --set "$OTHER_ARG" >/dev/null 2>&1
  restored=""
  for ((s = 1; s <= wait_s; s++)); do
    sleep 1
    if [[ "$(current)" == "$TARGET" ]]; then restored=$s; break; fi
  done
  if [[ -n "$restored" ]]; then
    ok "app put the camera back to $TARGET after ${restored}s"
  else
    bad "camera still reports '$(current)' after ${wait_s}s"
    cli --set "$TARGET_ARG" >/dev/null 2>&1
  fi
fi

echo
echo "Flicker"
if [[ $PHOTOS -eq 0 ]]; then
  skip "flicker comparison (add --photos to run it)"
else
  running=0
  # The app would put the value back in the middle of the measurement, so pause it.
  if pgrep -x Flickerless >/dev/null; then running=1; pkill -x Flickerless; sleep 1; fi
  OUT=$(cli --compare 2>&1)
  echo "$OUT" | sed 's/^/    /'
  [[ $running -eq 1 ]] && open "$APP"
  scores=$(echo "$OUT" | sed -n 's/.*60 Hz: \([0-9.]*\).*50 Hz: \([0-9.]*\).*/\1 \2/p')
  if [[ -z "$scores" ]]; then
    bad "comparison did not run (Terminal may need camera access in System Settings › Privacy & Security › Camera)"
  else
    read -r s60 s50 <<<"$scores"
    if awk -v a="$s60" -v b="$s50" 'BEGIN { exit !(b < a) }'; then
      ok "less flicker at 50 Hz ($s50) than at 60 Hz ($s60)"
    else
      bad "50 Hz ($s50) is not better than 60 Hz ($s60) here – your mains may be 60 Hz"
    fi
  fi
  cli --set "$TARGET_ARG" >/dev/null 2>&1
fi

finish
