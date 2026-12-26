#!/usr/bin/env bash
# Tests for the closing screen of install.sh and for "install.sh --demo".
# Usage: ./test-install-finish.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL="$HERE/../../iso-profile/live-overlay/root/install.sh"
. "$HERE/lib/fake-tui.sh"
kb="$(awk '/^### >>> keyboard helpers/,/^### <<< keyboard helpers/' "$INSTALL")"
block="$(awk '/^### >>> finish helpers/,/^### <<< finish helpers/' "$INSTALL")"
ok "install.sh has the finish helpers block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }
fake poweroff 'echo off >> "$T/poweroff.log"'

# fin [ENV=VAL...] -- SHELL CODE: run code with the helpers loaded.
# Logs are emptied (not deleted) before each run; "-s" tests for content.
fin() {
    local envs=()
    while [ "$1" != "--" ]; do envs+=("$1"); shift; done
    shift
    : > "$T/poweroff.log"; : > "$T/notes"; : > "$FAKE_TUI_LOG"
    env PATH="$FAKE_BIN:$PATH" AEGIX_TUI_FORCE=1 AEGIX_INSTALL_NOTES="$T/notes" "${envs[@]}" timeout 8 bash -c "
        set -euo pipefail; IFS=\$'\n\t'
        $kb
        $block
        $*" < /dev/null > "$T/out" 2>&1
    rc=$?
}

echo "installed"
fin -- 'finish_screen ok 0 timothy'
ok "title says it is installed"            'tui_saw "Aegix Linux is installed!"'
ok "step 1: Enter turns it off"            'tui_saw "1. Press Enter. Your computer will turn off."'
ok "step 2: unplug when off"               'tui_saw "2. When it is fully off, unplug the USB stick."'
ok "step 3: turn it back on"               'tui_saw "3. Turn it back on and enjoy your new system."'
ok "names the login"                       'tui_saw "you log in as: timothy"'
ok "button says Turn off now"              'tui_saw "Turn off now"'
ok "then powers off"                       '[ -s "$T/poweroff.log" ] && [ $rc = 0 ]'
ok "no extras line when nothing failed"    '! tui_saw "extra programs"'
fin -- 'finish_screen ok 3 timothy'
ok "failed extras are mentioned"           'tui_saw "Some extra programs could not be installed." && tui_saw "/root/barbs-errors.log"'
ok "and it still powers off"               '[ -s "$T/poweroff.log" ]'

fin AUTOLOGIN=yes -- 'finish_screen ok 0 timothy'
ok "with the desktop opening by itself, it does not say you log in" 'tui_saw "your desktop opens. Your username is: timothy" && ! tui_saw "you log in as"'
fin AUTOLOGIN=no -- 'finish_screen ok 0 timothy'
ok "when a login is asked for, it says so"  'tui_saw "you log in as: timothy"'

echo "desktop not ready"
fin -- 'finish_screen incomplete 0 timothy'
ok "says the desktop setup did not finish" 'tui_saw "The desktop setup did not finish" && tui_saw "The base system is installed, but the Aegix desktop is not ready."'
ok "points at the log"                     'tui_saw "/root/barbs-errors.log"'
ok "does not power off, returns 1"         '[ ! -s "$T/poweroff.log" ] && [ $rc = 1 ]'
ok "does not claim success"                '! tui_saw "is installed!"'

echo "status file"
printf 'desktop=ok\nfailed=4\n' > "$T/st"
fin -- "read_desktop_status '$T/st'; echo \"\$DESKTOP_STATE \$DESKTOP_FAILED\""
ok "reads state and count"                 'grep -qxF "ok 4" "$T/out"'
fin -- "read_desktop_status '$T/missing'; echo \"\$DESKTOP_STATE \$DESKTOP_FAILED\""
ok "a missing file means incomplete"       'grep -qxF "incomplete 0" "$T/out"'
printf 'garbage\n' > "$T/st"
fin -- "read_desktop_status '$T/st'; echo \"\$DESKTOP_STATE \$DESKTOP_FAILED\""
ok "a garbled file means incomplete"       'grep -qxF "incomplete 0" "$T/out"'

echo "other modes"
fin AEGIX_TUI_FORCE=0 -- 'finish_screen ok 0 timothy'
ok "no dialogs: tells the user to type poweroff" 'grep -qxF "Type poweroff and press Enter." "$T/out" && [ ! -s "$T/poweroff.log" ]'
fin AEGIX_DEMO=1 -- 'finish_screen ok 0 timothy'
ok "demo never powers off"                 'grep -qxF "demo: would power off" "$T/out" && [ ! -s "$T/poweroff.log" ]'
fin -- 'note "quiet line"; echo done'
ok "note writes to the log, not the screen" 'grep -q "quiet line" "$T/notes" && ! grep -q "quiet line" "$T/out"'
long="$(awk '/^finish_screen\(\)/,/^}/' "$INSTALL" | grep -oE "^ *'[^']*'" | sed "s/^ *'//; s/'\$//" | awk 'length > 68')"
ok "every line of text fits its box (68 columns)" '[ -z "$long" ]'

echo "install.sh --demo"
: > "$T/danger.log"; : > "$T/poweroff.log"
for c in pacman parted cryptsetup mkfs.fat basestrap artix-chroot mkfs.btrfs umount; do
    fake "$c" "echo $c >> \"\$T/danger.log\""
done
tui_script '0|us' '0|' '0|' '0|1' '0|demo1234' '0|/dev/nvme0n1' '0|sam' '0|pw1' '0|pw1' '0|aegix' '0|Europe' '0|Berlin' '0|' '0|'
env PATH="$FAKE_BIN:$PATH" AEGIX_TUI_FORCE=1 AEGIX_WIFI_SETTLE=0 AEGIX_INSTALL_NOTES="$T/notes" \
    AEGIX_WIFI_HELPER="$HERE/../../iso-profile/live-overlay/root/aegix-wifi" \
    timeout 20 bash "$INSTALL" --demo < /dev/null > "$T/out" 2>&1
rc=$?
ok "runs to the end"                       '[ $rc = 0 ] && grep -qxF "demo: would power off" "$T/out"'
ok "shows keyboard, Wi-Fi and finish"      'tui_saw "Choose your keyboard layout" && tui_saw "Choose your Wi-Fi network" && tui_saw "Aegix Linux is installed!"'
ok "shows the guided questions and the review" 'tui_saw "Where to install" && tui_saw "Ready to install" && tui_saw "Your username is: sam"'
ok "touches no disk or package command"    '[ ! -s "$T/danger.log" ]'
ok "does not power off"                    '[ ! -s "$T/poweroff.log" ]'

echo "wired into install.sh"
ok "old closing lines are gone"            '! grep -qF "Run: poweroff" "$INSTALL" && ! grep -qF "log \"Syncing and unmounting" "$INSTALL" && ! grep -qF "log \"Fixing fstab" "$INSTALL"'
ok "status is read before unmounting"      '
  a=$(grep -n "^desktop_stage /mnt\$" "$INSTALL" | cut -d: -f1)
  b=$(grep -n "^umount -R /mnt" "$INSTALL" | cut -d: -f1)
  [ -n "$a" ] && [ "$a" -lt "$b" ] && grep -q "read_desktop_status \"\$target/root/barbs-status\"" "$INSTALL"'
ok "install.sh still parses"               'bash -n "$INSTALL"'
finish
