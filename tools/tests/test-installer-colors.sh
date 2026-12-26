#!/usr/bin/env bash
# Tests for the installer's colours (NEWT_COLORS, read by whiptail), and for
# the calendar following the wallpaper colours (pywal).
# Usage: ./test-installer-colors.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LO="$HERE/../../iso-profile/live-overlay"
. "$HERE/lib/fake-tui.sh"
WANT='root=lightgray,black window=lightgray,black border=magenta,black title=brightcyan,black textbox=lightgray,black listbox=gray,black actsellistbox=yellow,brown button=yellow,brown compactbutton=cyan,black entry=white,blue shadow=gray,black roottext=cyan,black'
FILES="root/install.sh root/aegix-wifi usr/local/bin/aegix-live-start"

echo "installer palette"
# colors_of FILE [PRESET]: what NEWT_COLORS becomes when FILE's colour line runs
colors_of() {
    line="$(grep -m 1 '^export NEWT_COLORS=' "$LO/$1")"
    if [ -n "${2:-}" ]; then NEWT_COLORS="$2" bash -c "$line; printf '%s' \"\$NEWT_COLORS\""
    else env -u NEWT_COLORS bash -c "$line; printf '%s' \"\$NEWT_COLORS\""; fi
}
for f in $FILES; do
    ok "$f sets the chosen palette"           '[ "$(colors_of '"$f"')" = "$WANT" ]'
    ok "$f keeps a palette you set yourself"   '[ "$(colors_of '"$f"' "root=white,blue")" = "root=white,blue" ]'
done
ln() { grep -n -- "$2" "$LO/$1" | head -n 1 | cut -d: -f1; }
ok "install.sh sets it before any screen, demo included" '[ "$(ln root/install.sh "^export NEWT_COLORS=")" -lt "$(ln root/install.sh "== \"--demo\"")" ] && [ "$(ln root/install.sh "^export NEWT_COLORS=")" -lt "$(ln root/install.sh "then choose_keyboard; fi\$")" ]'
ok "aegix-wifi sets it before its first screen"   '[ "$(ln root/aegix-wifi "^export NEWT_COLORS=")" -lt "$(ln root/aegix-wifi "^if ! has_wifi")" ]'
ok "the Welcome box sets it before it draws"      '[ "$(ln usr/local/bin/aegix-live-start "^export NEWT_COLORS=")" -lt "$(ln usr/local/bin/aegix-live-start "whiptail --title")" ]'
valid="black red green brown blue magenta cyan lightgray gray brightred brightgreen yellow brightblue brightmagenta brightcyan white"
bad=""; for pair in $WANT; do v="${pair#*=}"; for c in ${v%,*} ${v#*,}; do case " $valid " in *" $c "*) ;; *) bad="$bad $c" ;; esac; done; done
ok "every colour name is one whiptail knows ($bad)" '[ -z "$bad" ]'
bgbad=""; for pair in $WANT; do v="${pair#*=}"; case " black red green brown blue magenta cyan lightgray " in *" ${v#*,} "*) ;; *) bgbad="$bgbad ${v#*,}" ;; esac; done
ok "backgrounds use only the 8 console colours ($bgbad)" '[ -z "$bgbad" ]'

echo "calendar follows the wallpaper colours"
CLOCK="$LO/etc/skel/.local/bin/sb-clock"
block="$(awk '/^# >>> calendar/,/^# <<< calendar/' "$CLOCK")"
fake yad 'echo "$*" >> "$T/yad.log"; sleep 30 & c=$!; trap "kill $c 2>/dev/null; exit 0" TERM; wait'
mkdir -p "$T/run" "$T/cache/wal" "$T/nocache"
printf "%s\n" "wallpaper='/x/y.png'" "background='#150909'" "foreground='#c4c1c1'" "color4='#92769E'" "color6='#D19795'" "color8='#6c5858'" 'evil=$(touch '"$T"'/pwned)' > "$T/cache/wal/colors.sh"
click() { : > "$T/yad.log"; PATH="$FAKE_BIN:$PATH" XDG_RUNTIME_DIR="$T/run" XDG_CACHE_HOME="$1" timeout 5 sh -c "$block
calendar_toggle" < /dev/null > "$T/out" 2>&1; sleep 0.3; kill "$(cat "$T/run/aegix-calendar.pid")" 2>/dev/null; : > "$T/run/aegix-calendar.pid"; sleep 0.2; }
click "$T/cache"
ok "uses the wallpaper background"           'grep -q -- "--css=" "$T/yad.log" && grep -qi "#150909" "$T/yad.log"'
ok "uses the wallpaper accent for today"     'grep -qi "calendar:selected { background-color: #92769E" "$T/yad.log"'
ok "the colour file is read, never run"      '[ ! -e "$T/pwned" ]'
click "$T/nocache"
ok "no wallpaper colours: plain theme, still opens" '[ -s "$T/yad.log" ] && ! grep -q -- "--css=" "$T/yad.log"'
printf "%s\n" "background='red; }'" "foreground='#c4c1c1'" > "$T/cache/wal/colors.sh"; click "$T/cache"
ok "a broken colour file falls back to the plain theme" '[ -s "$T/yad.log" ] && ! grep -q -- "--css=" "$T/yad.log"'
finish
