#!/usr/bin/env bash
# Tests for the notification-size fix in the desktop start script (xprofile).
# A notification sent early in login starts dunst before Xft.dpi is set. It
# then sizes itself from the raw screen DPI (288 on a P50 with the NVIDIA
# driver on X 26.1, where "xrandr --dpi" no longer works) and draws 3x too big.
# Usage: ./test-xprofile-dunst.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
XPROFILE="$HERE/../../iso-profile/live-overlay/etc/skel/.config/x11/xprofile"
. "$HERE/lib/fake-tui.sh"
block="$(awk '/^# >>> fresh dunst/,/^# <<< fresh dunst/' "$XPROFILE")"
ok "xprofile has the fresh dunst block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

fake pkill 'echo "$*" >> "$T/pkill.log"; exit "$(cat "$T/pkill_rc")"'
fake id 'echo 1234'
run() { : > "$T/pkill.log"; PATH="$FAKE_BIN:$PATH" sh -c "$block
echo after" < /dev/null > "$T/out" 2>&1; rc=$?; }

echo 0 > "$T/pkill_rc"; run
ok "stops an early dunst by exact name"        'grep -q -- "-x dunst" "$T/pkill.log"'
ok "only this user's"                          'grep -q -- "-u 1234" "$T/pkill.log"'
echo 1 > "$T/pkill_rc"; run
ok "no early dunst: carries on quietly"        '[ $rc = 0 ] && grep -qxF after "$T/out" && [ "$(wc -l < "$T/out")" = 1 ]'
line() { grep -n -- "$1" "$XPROFILE" | head -n 1 | cut -d: -f1; }
ok "runs after the DPI is set"                 '[ "$(line "^# >>> fresh dunst")" -gt "$(line "^aegix-dpi")" ]'
ok "runs before dunst is started"              '[ "$(line "^# >>> fresh dunst")" -lt "$(line "^autostart=")" ]'
ok "dunst is still in the autostart list"      'grep -q "^autostart=.*dunst" "$XPROFILE"'
ok "xprofile still parses"                     'sh -n "$XPROFILE"'
finish
