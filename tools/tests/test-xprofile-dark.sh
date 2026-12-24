#!/usr/bin/env bash
# Tests for the "prefer dark" default in the desktop start script (xprofile).
# Programs that ask the desktop for its colour scheme (Brave, GTK4 apps) were
# told "no preference" on a fresh install and came up light.
# Usage: ./test-xprofile-dark.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
XPROFILE="$HERE/../../iso-profile/live-overlay/etc/skel/.config/x11/xprofile"
. "$HERE/lib/fake-tui.sh"
block="$(awk '/^# >>> dark preference/,/^# <<< dark preference/' "$XPROFILE")"
ok "xprofile has the dark preference block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

# Fake dconf: "read" prints $T/value, "write" records its arguments.
fake dconf 'case "$1" in
  read) cat "$T/value" ;;
  write) shift; echo "$*" >> "$T/writes" ;;
esac'
# run: execute the block with sh; writes land in $T/writes
run() {
    : > "$T/writes"
    PATH="$1" sh -c "$block" < /dev/null > "$T/out" 2>&1
    rc=$?
}

: > "$T/value"; run "$FAKE_BIN:$PATH"
ok "never chosen: sets prefer-dark"            'grep -qxF "/org/gnome/desktop/interface/color-scheme '"'"'prefer-dark'"'"'" "$T/writes"'
ok "and reads the right key first"             '[ $rc = 0 ]'
echo "'prefer-light'" > "$T/value"; run "$FAKE_BIN:$PATH"
ok "user chose light: left alone"              '[ ! -s "$T/writes" ] && [ $rc = 0 ]'
echo "'default'" > "$T/value"; run "$FAKE_BIN:$PATH"
ok "user chose no preference: left alone"      '[ ! -s "$T/writes" ]'
echo "'prefer-dark'" > "$T/value"; run "$FAKE_BIN:$PATH"
ok "already dark: no rewrite"                  '[ ! -s "$T/writes" ]'
mkdir -p "$T/nodconf"; ln -sf "$(command -v sh)" "$T/nodconf/sh"
: > "$T/value"; run "$T/nodconf"
ok "no dconf installed: no error, no output"   '[ $rc = 0 ] && [ ! -s "$T/out" ]'
ok "runs after the session bus line"           '
  a=$(grep -n "dbus-update-activation-environment DISPLAY" "$XPROFILE" | head -n 1 | cut -d: -f1)
  b=$(grep -n "^# >>> dark preference" "$XPROFILE" | cut -d: -f1); [ "$b" -gt "$a" ]'
ok "xprofile still parses"                     'sh -n "$XPROFILE"'
finish
