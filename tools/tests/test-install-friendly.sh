#!/usr/bin/env bash
# Tests for the friendlier installer: calm progress view, failure box, battery
# warning, first-steps card, finish sound, tips during the desktop stage, and
# the logo on the Welcome box.
# Usage: ./test-install-friendly.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LO="$HERE/../../iso-profile/live-overlay"
INSTALL="$LO/root/install.sh"; BARBS="$LO/root/barbs.sh"; START="$LO/usr/local/bin/aegix-live-start"
. "$HERE/lib/fake-tui.sh"
blk() { awk "/^### >>> $1/,/^### <<< $1/" "$2"; }
kb="$(blk 'keyboard helpers' "$INSTALL")"; fin="$(blk 'finish helpers' "$INSTALL")"; prog="$(blk 'progress helpers' "$INSTALL")"
ok "install.sh has the progress helpers block" '[ -n "$prog" ]'
[ -n "$prog" ] || { finish; exit 1; }

# p CODE: run CODE with the helpers loaded. "The screen" is $T/screen (the
# script's stdout); technical output must end up in $T/log instead.
p() {
    : > "$T/screen"; : > "$T/log"; : > "$FAKE_TUI_LOG"
    env PATH="$FAKE_BIN:$PATH" AEGIX_TUI_FORCE=1 AEGIX_INSTALL_NOTES="$T/log" AEGIX_TICK=1 ${PENV:-} timeout 12 bash -c "
        set -euo pipefail; IFS=\$'\n\t'
        log() { echo \"LOG: \$*\"; }; err() { echo \"ERR: \$*\"; }; warn() { echo \"WARN: \$*\"; }
        error_exit() { err \"\$*\"; exit 1; }
        $kb
        $fin
        $prog
        $1" < /dev/null > "$T/screen" 2>&1
    rc=$?
}

echo "calm progress view"
p 'quiet_start; stage 1 "Preparing the disk"; echo "noisy mkfs output"; echo "a warning" >&2; quiet_stop; echo "back on screen"'
ok "technical output goes to the log"          'grep -q "noisy mkfs output" "$T/log" && grep -q "a warning" "$T/log"'
ok "and not to the screen"                     '! grep -q "noisy mkfs output" "$T/screen" && ! grep -q "a warning" "$T/screen"'
ok "the screen shows the step in plain words"  'tui_saw "Step 1 of 4" && tui_saw "Preparing the disk"'
ok "the box is drawn on the screen, not the log" 'grep -q "SCREEN" "$T/screen" && ! grep -q "SCREEN" "$T/log"'
ok "afterwards output is visible again"        'grep -qxF "back on screen" "$T/screen"'
p 'quiet_start; stage 2 "Installing the base system" tick; sleep 2.5; stage 3 "Configuring your system"; sleep 1.5; quiet_stop; echo done'
ok "a long step shows that it is still working" 'tui_saw "Working for"'
ok "the timer stops when the step ends"        '[ "$(grep -c "Working for" "$FAKE_TUI_LOG")" -le 3 ] && ! grep -A99 "Configuring your system" "$FAKE_TUI_LOG" | grep -q "Working for"'
ok "no timer process is left behind"           '[ $rc = 0 ] && grep -qxF done "$T/screen"'

echo "when something fails"
p 'quiet_start; stage 2 "Installing the base system" tick; echo "error: failed retrieving file core.db"; error_exit "Failed to install required packages"'
ok "the install stops with a non-zero result"  '[ $rc != 0 ]'
ok "a box says which step it stopped in"       'tui_saw "The install stopped" && tui_saw "Installing the base system"'
ok "it shows the last lines of the log"        'tui_saw "failed retrieving file core.db"'
ok "it says where the full log is"             'tui_saw "'"$T/log"'"'
ok "the terminal gets a pointer too"           'grep -q "less " "$T/screen"'
p 'quiet_start; stage 1 "Preparing the disk"; quiet_stop; exit 0'
ok "a normal exit shows no failure box"        '! tui_saw "The install stopped"'
PENV="AEGIX_TUI_FORCE=0" p 'quiet_start; stage 1 "Preparing the disk"; echo "plain output"; quiet_stop'
ok "without dialogs nothing is hidden"         'grep -q "plain output" "$T/screen" && grep -q "Preparing the disk" "$T/screen"'

echo "battery warning"
mkdir -p "$T/pw/BAT0" "$T/pw/AC" "$T/pw2/AC" "$T/pw3/BAT0" "$T/pw3/AC"
echo Discharging > "$T/pw/BAT0/status"; echo 41 > "$T/pw/BAT0/capacity"; echo 0 > "$T/pw/AC/online"
echo 1 > "$T/pw2/AC/online"
echo Charging > "$T/pw3/BAT0/status"; echo 80 > "$T/pw3/BAT0/capacity"; echo 1 > "$T/pw3/AC/online"
PENV="AEGIX_POWER_DIR=$T/pw" p 'battery_warning; echo went-on'
ok "on battery: warns and names the charge"    'tui_saw "running on battery" && tui_saw "41%" && grep -qxF went-on "$T/screen"'
PENV="AEGIX_POWER_DIR=$T/pw3" p 'battery_warning; echo went-on'
ok "plugged in: says nothing"                  '! tui_saw "battery" && grep -qxF went-on "$T/screen"'
PENV="AEGIX_POWER_DIR=$T/pw2" p 'battery_warning; echo went-on'
ok "a desktop with no battery: says nothing"   '! tui_saw "battery" && grep -qxF went-on "$T/screen"'

echo "finish screen extras"
fake poweroff 'echo off >> "$T/poweroff.log"'
p 'finish_screen ok 0 timothy'
ok "first-steps card names real shortcuts"     'tui_saw "Super + Enter" && tui_saw "Super + D" && tui_saw "Super + F1"'
ok "it says which key Super is"                'tui_saw "Windows key"'
ok "a sound is made when it finishes"          'grep -q "$(printf "\a")" "$T/screen"'
long="$(awk "/^finish_screen\(\)/,/^}/" "$INSTALL" | grep -oE "^ *'[^']*'" | sed "s/^ *'//; s/'\$//" | awk 'length > 68')"
ok "the card still fits its box"               '[ -z "$long" ]'

echo "tips while the desktop is set up"
tips="$(blk 'install tips' "$BARBS")"
ok "barbs.sh has the tips block"               '[ -n "$tips" ]'
t() { bash -c "$tips
desktop_tip $1"; }
ok "a tip is one short line"                   '[ "$(t 1 | wc -l)" = 1 ] && [ "$(t 1 | wc -c)" -le 66 ]'
ok "tips change as packages go by"             '[ "$(t 1)" != "$(t 40)" ]'
ok "a tip stays for several packages"          '[ "$(t 1)" = "$(t 2)" ]'
ok "tips never run out"                        '[ -n "$(t 5000)" ]'
alltips="$(bash -c "$tips
for i in \$(seq 1 200); do desktop_tip \$i; done" | sort -u)"
ok "every tip is a real shortcut"              '[ "$(grep -c . <<< "$alltips")" -ge 6 ] && ! grep -qvE "Super \+ (Enter|D|F1|Backspace|Q|W|R|M|F|Shift \+ W)|Click the date" <<< "$alltips"'
ok "tips appear only under the installer"      'grep -A2 "^tip_line()" "$BARBS" | grep -q BARBS_USER'
ok "desktop boxes reach the screen while output is hidden" 'grep -q "command whiptail \"\$@\" > /dev/tty" "$BARBS"'

echo "welcome box"
fake fake-welcome 'true'; touch "$T/keyring"; tui_script '1|'
env PATH="$FAKE_BIN:$PATH" AEGIX_WELCOME="$FAKE_BIN/fake-welcome" AEGIX_KEYRING="$T/keyring" timeout 10 bash "$START" < /dev/null > "$T/out" 2>&1
ok "the Welcome box carries the Aegix logo"    'tui_saw "/_/   \\_\\_____\\____|___|/_/\\_\\" && tui_saw "L I N U X"'
ok "and still says what will happen"           'tui_saw "It erases one whole disk"'

echo "wired into install.sh"
ln() { grep -n -- "$1" "$INSTALL" | head -n 1 | cut -d: -f1; }
ok "output is hidden only after the questions" '[ "$(ln "^quiet_start\$")" -gt "$(ln "^USE_LUKS=y")" ]'
ok "four steps in order"                       '[ "$(ln "^stage 1 ")" -lt "$(ln "^stage 2 ")" ] && [ "$(ln "^stage 2 ")" -lt "$(ln "^basestrap /mnt")" ] && [ "$(ln "^basestrap /mnt")" -lt "$(ln "^stage 3 ")" ] && [ "$(ln "^stage 3 ")" -lt "$(ln "^artix-chroot /mnt")" ]'
ok "the screen is restored before the finish screen" '[ "$(ln "^quiet_stop\$")" -lt "$(ln "^finish_screen \"\$DESKTOP_STATE\"")" ]'
ok "the battery is checked before the questions" '[ "$(ln "^battery_warning\$")" -lt "$(ln "^USE_LUKS=y")" ]'
ok "the log is kept on the new system"         'grep -q "/mnt/var/log/aegix-install.log" "$INSTALL"'
ok "files parse"                               'bash -n "$INSTALL" && bash -n "$BARBS" && bash -n "$START"'
finish
