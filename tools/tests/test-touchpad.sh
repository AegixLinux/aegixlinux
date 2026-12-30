#!/usr/bin/env bash
# Tests for the touchpad on/off key: the touchpad script and its dwm bindings.
# Usage: ./test-touchpad.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ISO="$HERE/../../iso-profile"; SKEL="$ISO/live-overlay/etc/skel"
. "$HERE/lib/fake-tui.sh"
S="$SKEL/.local/bin/touchpad"
# Devices: 10 a mouse, 11 a libinput touchpad, 12 a keyboard. State in $T/state.
fake xinput 'case "$1" in *able) echo "$1 $2" >> "$T/allcalls" ;; esac
case "$1" in
  list) printf "10\n11\n12\n" ;;
  list-props)
    echo "	Device Enabled (144):	$([ "$2" = 11 ] && cat "$T/state" || echo 1)"
    [ "$2" = 11 ] && [ ! -e "$T/nopad" ] && echo "	libinput Tapping Enabled (305):	1"; true ;;
  enable|disable) [ -e "$T/stuck" ] && exit 1 ;;&
  enable) echo "enable $2" >> "$T/calls"; echo 1 > "$T/state" ;;
  disable) echo "disable $2" >> "$T/calls"; echo 0 > "$T/state" ;;
esac'
fake notify-send 'echo "$*" >> "$T/notes"'
t() { : > "$T/calls"; : > "$T/notes"; PATH="$FAKE_BIN:$PATH" timeout 10 sh "$S" "$@" > "$T/out" 2>&1; rc=$?; }
echo 1 > "$T/state"
t;     ok "the key turns a working touchpad off"  '[ "$(cat "$T/calls")" = "disable 11" ] && grep -qi "touchpad off" "$T/notes"'
t;     ok "and on again the next time"            '[ "$(cat "$T/calls")" = "enable 11" ] && grep -qi "touchpad on" "$T/notes"'
t off; t off; ok "off stays off"                  '[ "$(cat "$T/state")" = 0 ] && [ $rc = 0 ]'
t on;  ok "on turns it on"                        '[ "$(cat "$T/state")" = 1 ]'
ok "the mouse and keyboard are never touched"     '! grep -qE " (10|12)$" "$T/allcalls"'
touch "$T/stuck"; t; rm "$T/stuck"; ok "a touchpad that will not switch: says so" '[ $rc != 0 ] && grep -qi "could not" "$T/notes"'
touch "$T/nopad"; t; ok "no touchpad: says so, changes nothing" '[ ! -s "$T/calls" ] && grep -qi "no touchpad" "$T/notes" && [ $rc != 0 ]'
rm "$T/nopad"; t sideways; ok "an unknown word is refused" '[ $rc = 2 ] && [ ! -s "$T/calls" ]'
echo "wired in"
C="$SKEL/.local/src/dwm/config.h"
ok "dwm binds all three touchpad keys" 'grep -q "XF86XK_TouchpadToggle,.*\"touchpad\", NULL" "$C" && grep -q "XF86XK_TouchpadOff,.*\"touchpad\", \"off\"" "$C" && grep -q "XF86XK_TouchpadOn,.*\"touchpad\", \"on\"" "$C"'
ok "xinput ships with every install"   'grep -q "^,xorg-xinput," "$ISO/live-overlay/root/aegix-programs.csv" && grep -q -- "- xorg-xinput$" "$ISO/profile.yaml" && ! grep -qE "^never.xorg-xinput" "$HERE/../../sync/packages.manifest"'
ok "the script is executable"          '[ -x "$S" ]'
finish
