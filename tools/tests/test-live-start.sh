#!/usr/bin/env bash
# Tests for what the live USB shows at login: the Welcome box that starts the
# installer, and the banner.
# Usage: ./test-live-start.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LO="$HERE/../../iso-profile/live-overlay"
START="$LO/usr/local/bin/aegix-live-start"
WELCOME="$LO/usr/local/bin/aegix-welcome"
PROFILE="$LO/etc/profile.d/99-aegix-welcome.sh"
. "$HERE/lib/fake-tui.sh"

fake fake-welcome 'echo "welcome noclear=${AEGIX_NO_CLEAR:-}" >> "$T/calls.log"'
fake fake-installer 'echo installer >> "$T/calls.log"; exit "$(cat "$T/installer_rc")"'
touch "$T/keyring"; echo 0 > "$T/installer_rc"

# start [ENV=VAL...]: run aegix-live-start; calls land in $T/calls.log
start() {
    : > "$T/calls.log"
    env PATH="$FAKE_BIN:$PATH" AEGIX_WELCOME="$FAKE_BIN/fake-welcome" AEGIX_INSTALLER="$FAKE_BIN/fake-installer" \
        AEGIX_KEYRING="$T/keyring" AEGIX_KEYRING_WAIT=1 "$@" timeout 10 bash "$START" < /dev/null > "$T/out" 2>&1
    rc=$?
}
calls() { tr '\n' ',' < "$T/calls.log"; }

echo "welcome box"
ok "aegix-live-start exists" '[ -f "$START" ]'
[ -f "$START" ] || { finish; exit 1; }
tui_script '0|'; start
ok "Start runs the installer, then the banner" '[ "$(calls)" = "installer,welcome noclear=1," ]'
ok "box says what will happen"                 'tui_saw "This will install Aegix Linux on this computer." && tui_saw "It erases one whole disk. You choose which one."'
ok "buttons are Start and Command line"        'tui_saw "--yes-button Start" && tui_saw "--no-button Command line"'
echo 1 > "$T/installer_rc"; tui_script '0|'; start; echo 0 > "$T/installer_rc"
ok "a failed installer keeps its message on screen" '[ "$(calls)" = "installer,welcome noclear=1," ]'
tui_script '1|'; start
ok "Command line shows only the banner"        '[ "$(calls)" = "welcome noclear=," ]'
tui_script; start
ok "Escape behaves like Command line"          '[ "$(calls)" = "welcome noclear=," ] && [ $rc = 0 ]'

echo "getting ready"
tui_script '1|'; start AEGIX_KEYRING="$T/absent"
ok "waits for the keyring, then goes on anyway" 'tui_saw "Getting ready..." && tui_saw "Welcome to Aegix Linux"'
tui_script '1|'; start
ok "no waiting when the keyring is ready"      '! tui_saw "Getting ready..."'

echo "no whiptail"
mv "$FAKE_BIN/whiptail" "$FAKE_BIN/whiptail.off"
env PATH="$FAKE_BIN:/usr/bin:/bin" AEGIX_WELCOME="$FAKE_BIN/fake-welcome" AEGIX_INSTALLER="$FAKE_BIN/fake-installer" \
    AEGIX_KEYRING="$T/keyring" AEGIX_NO_WHIPTAIL=1 timeout 10 bash "$START" < /dev/null > "$T/out" 2>&1
mv "$FAKE_BIN/whiptail.off" "$FAKE_BIN/whiptail"
ok "falls back to the banner"                  'grep -q "^welcome" "$T/calls.log" && ! grep -q installer "$T/calls.log"'

echo "login script"
mkdir -p "$T/bin2"
printf '#!/bin/sh\necho live-start\n' > "$T/bin2/aegix-live-start"
printf '#!/bin/sh\necho banner\n' > "$T/bin2/aegix-welcome"
chmod +x "$T/bin2/aegix-live-start" "$T/bin2/aegix-welcome"
login() { env -u AEGIX_WELCOMED AEGIX_BIN_DIR="$T/bin2" AEGIX_TTY="$1" sh -c ". '$PROFILE'" < /dev/null 2>&1; }
ok "first console gets the Welcome box"        '[ "$(login /dev/tty1)" = live-start ]'
ok "other terminals get the banner"            '[ "$(login /dev/pts/0)" = banner ]'
ok "second console gets the banner"            '[ "$(login /dev/tty2)" = banner ]'
ok "runs once per login"                       '[ -z "$(AEGIX_WELCOMED=1 AEGIX_BIN_DIR="$T/bin2" AEGIX_TTY=/dev/tty1 sh -c ". \"$PROFILE\"" </dev/null 2>&1)" ]'

echo "banner"
fake nmcli 'case "$*" in *STATE*general*) echo connected ;; *) echo "eth0:connected" ;; esac'
fake ip 'case "$*" in *"route get"*) exit 0 ;; *) echo "2: eth0 inet 10.0.0.5/24 scope global" ;; esac'
fake clear 'echo CLEARED'
plain() { sed 's/\x1b\[[0-9;]*m//g'; }     # drop colour codes
out="$(PATH="$FAKE_BIN:$PATH" timeout 20 sh "$WELCOME" < /dev/null 2>&1 | plain)"
ok "lists the Wi-Fi command"                   'grep -q "sh aegix-wifi" <<< "$out"'
ok "no longer sends people to nmtui"           '! grep -q nmtui <<< "$out"'
ok "says how to start the installer"           'grep -q "To start the installer, type: sh install.sh" <<< "$out"'
ok "clears the screen by default"              'grep -q CLEARED <<< "$out"'
out="$(PATH="$FAKE_BIN:$PATH" AEGIX_NO_CLEAR=1 timeout 20 sh "$WELCOME" < /dev/null 2>&1)"
ok "keeps the screen when asked"               '! grep -q CLEARED <<< "$out"'
ok "offline hint names the Wi-Fi command"      'grep -qF "Plug in a cable, or type:" "$WELCOME" && ! grep -q nmtui "$WELCOME"'
ok "scripts parse"                             'bash -n "$START" && sh -n "$WELCOME" && sh -n "$PROFILE"'
finish
