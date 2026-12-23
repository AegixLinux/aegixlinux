#!/usr/bin/env bash
# Tests aegix-dpi's autodetection with a fake xrandr.
# Usage: ./test-aegix-dpi.sh   (exit 0 = all asserts pass)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DPI="$HERE/../../iso-profile/live-overlay/etc/skel/.local/bin/aegix-dpi"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/cfg"
printf '#!/bin/sh\ncat "%s/line"\n' "$T" > "$T/bin/xrandr"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/xrdb"
chmod +x "$T"/bin/*
n=0 bad=0
# check "label" "xrandr line" expected-dpi
check() {
    printf '%s\n' "$2" > "$T/line"
    got=$(PATH="$T/bin:$PATH" DISPLAY=:9 XDG_CONFIG_HOME="$T/cfg" sh "$DPI" --info | awk '/^Snapped/{print $3}')
    n=$((n+1)); if [ "$got" = "$3" ]; then echo "  ok   $1 -> $got"; else echo "  FAIL $1: expected $3, got $got"; bad=$((bad+1)); fi
}
check '15.6in 1080p laptop'  'eDP-1 connected primary 1920x1080+0+0 (normal) 344mm x 194mm'  96
check '14in 1080p laptop'    'eDP-1 connected primary 1920x1080+0+0 (normal) 309mm x 174mm'  96
check '12.5in 1366x768'      'LVDS-1 connected primary 1366x768+0+0 (normal) 277mm x 156mm'  96
check '24in 1080p monitor'   'HDMI-1 connected primary 1920x1080+0+0 (normal) 527mm x 296mm' 96
check '27in 1440p monitor'   'DP-3.1 connected primary 2560x1440+1080+0 (normal) 700mm x 400mm' 96
check '24in 1440p monitor'   'DP-1 connected primary 2560x1440+0+0 (normal) 527mm x 296mm'   120
check '27in 4K monitor'      'DP-1 connected primary 3840x2160+0+0 (normal) 597mm x 336mm'   144
check 'Pixel 2013 2560x1700' 'eDP-1 connected primary 2560x1700+0+0 (normal) 272mm x 181mm'  192
check '15.6in 4K laptop'     'eDP-1 connected primary 3840x2160+0+0 (normal) 344mm x 194mm'  192
check '14in 1440p laptop'    'eDP-1 connected primary 2560x1440+0+0 (normal) 310mm x 174mm'  192
check 'no physical size (VM)' 'Virtual-1 connected primary 1280x800+0+0 (normal) 0mm x 0mm'  96
check 'not primary, first connected' 'DP-4 connected 1920x1080+0+0 (normal) 344mm x 194mm'   96
echo; echo "$n asserts, $bad failed"; [ $bad = 0 ]
