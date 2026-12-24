#!/usr/bin/env bash
# Tests for the calendar opened by clicking the date in the status bar
# (sb-clock). It must stay open until dismissed, and clicking the date again
# must close it.
# Usage: ./test-sb-clock-calendar.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLOCK="$HERE/../../iso-profile/live-overlay/etc/skel/.local/bin/sb-clock"
. "$HERE/lib/fake-tui.sh"
block="$(awk '/^# >>> calendar/,/^# <<< calendar/' "$CLOCK")"
ok "sb-clock has the calendar block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

# Fake yad: records its arguments and stays running, like an open window.
fake yad 'echo "$*" >> "$T/yad.log"; sleep 30 & c=$!; trap "kill $c 2>/dev/null; exit 0" TERM; wait'
mkdir -p "$T/run"
# Fake xdotool: pointer at 900,10; the calendar window is id 4242.
fake xdotool 'case "$1" in
  getmouselocation) echo "X=900"; echo "Y=10"; echo "SCREEN=0"; echo "WINDOW=1" ;;
  search) echo 4242 ;;
  windowmove) echo "$*" >> "$T/move.log" ;;
esac'
: > "$T/move.log"
# No wallpaper colours here (XDG_CACHE_HOME is empty): this file tests open and close.
click() { PATH="$FAKE_BIN:$PATH" XDG_RUNTIME_DIR="$T/run" XDG_CACHE_HOME="$T/run" timeout 5 sh -c "$block
calendar_toggle" < /dev/null > "$T/out" 2>&1; rc=$?; sleep 0.3; }
pid() { cat "$T/run/aegix-calendar.pid" 2>/dev/null; }
alive() { [ -n "$(pid)" ] && kill -0 "$(pid)" 2>/dev/null; }

: > "$T/yad.log"; click
ok "first click opens the calendar"            'alive && [ "$(wc -l < "$T/yad.log")" = 1 ]'
ok "the click returns at once"                 '[ $rc = 0 ]'
ok "it does not close when focus leaves"       '! grep -q -- "--close-on-unfocus" "$T/yad.log"'
ok "it has a Close button"                     'grep -q -- "--button=Close" "$T/yad.log"'
ok "nothing is printed into the status bar"    '[ ! -s "$T/out" ]'
ok "it stays where it opens: nothing moves it"  '[ ! -s "$T/move.log" ] && ! grep -q -- "--mouse" "$T/yad.log"'
first="$(pid)"; click
ok "second click closes it"                    '! kill -0 "$first" 2>/dev/null'
ok "and does not open another"                 '[ "$(wc -l < "$T/yad.log")" = 1 ]'
click
ok "third click opens it again"                'alive && [ "$(wc -l < "$T/yad.log")" = 2 ]'
third="$(pid)"; kill "$third" 2>/dev/null; sleep 0.2; click
ok "closed another way (Escape, Close): next click opens it" 'alive && [ "$(wc -l < "$T/yad.log")" = 3 ]'
kill "$(pid)" 2>/dev/null
# A stale pid file that now names some other program must not get that program killed.
sleep 30 & other=$!
echo "$other" > "$T/run/aegix-calendar.pid"; click
ok "never kills a program that is not the calendar" 'kill -0 "$other" 2>/dev/null'
ok "and opens the calendar instead"            '[ "$(wc -l < "$T/yad.log")" = 4 ]'
kill "$other" "$(pid)" 2>/dev/null

echo "when the calendar program is missing"
fake notify-send 'echo "$*" >> "$T/notify.log"'
mkdir -p "$T/noyad"; for c in sh cat sed head printf id timeout; do ln -sf "$(command -v $c)" "$T/noyad/$c"; done; ln -sf "$FAKE_BIN/notify-send" "$T/noyad/notify-send"
: > "$T/notify.log"; : > "$T/run/aegix-calendar.pid"
PATH="$T/noyad" XDG_RUNTIME_DIR="$T/run" XDG_CACHE_HOME="$T/run" timeout 5 sh -c "$block
calendar_toggle" < /dev/null > "$T/out" 2>&1; rc=$?
ok "a click says why nothing opened"           'grep -q "yad" "$T/notify.log" && [ $rc = 0 ]'
ok "and records no calendar as running"        '[ ! -s "$T/run/aegix-calendar.pid" ]'
ok "the package list ships the calendar program" 'grep -qE "^[a-z,]*rootfs[a-z,]*	yad	" "$HERE/../../sync/packages.manifest" && grep -q "^,yad," "$HERE/../../iso-profile/live-overlay/root/aegix-programs.csv" && grep -qE "^ +- yad\$" "$HERE/../../iso-profile/profile.yaml"'

echo "wired in"
ok "left click uses it"                        'grep -qE "^\s*1\).*calendar_toggle" "$CLOCK"'
ok "old self-closing popup is gone"            '! grep -q -- "--close-on-unfocus" "$CLOCK"'
ok "sb-clock parses"                           'sh -n "$CLOCK"'
finish
