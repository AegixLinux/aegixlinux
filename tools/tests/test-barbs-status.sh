#!/usr/bin/env bash
# Tests for the result barbs.sh reports to install.sh.
# Usage: ./test-barbs-status.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BARBS="$HERE/../../iso-profile/live-overlay/root/barbs.sh"
. "$HERE/lib/fake-tui.sh"
block="$(awk '/^### >>> status helpers/,/^### <<< status helpers/' "$BARBS")"
ok "barbs.sh has the status helpers block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

# status FAILED_COUNT: run write_status for user "sam" with only $T/cmds on PATH
status() {
    PATH="$T/cmds" BARBS_HOME_BASE="$T/home" /bin/bash -c "
        set -e
        $block
        failed_packages=(); for i in \$(seq 1 $1); do failed_packages+=(\"x\$i\"); done
        write_status sam '$T/status'" < /dev/null > "$T/out" 2>&1
    rc=$?
}
full() {
    rm -rf "$T/cmds" "$T/home"; mkdir -p "$T/cmds" "$T/home/sam/.config/x11"
    for c in Xorg startx dwm st dmenu dwmblocks; do printf '#!/bin/sh\n' > "$T/cmds/$c"; chmod +x "$T/cmds/$c"; done
    ln -s "$(command -v seq)" "$T/cmds/seq"
    touch "$T/home/sam/.config/x11/xinitrc"
}
is() { [ "$(grep -v '^setup=' "$T/status" | tr '\n' ' ')" = "$1 " ]; }

full; status 0
ok "everything present: desktop=ok failed=0"   '[ $rc = 0 ] && is "desktop=ok failed=0"'
full; rm "$T/cmds/dwm"; status 0
ok "dwm missing: incomplete"                    '[ $rc = 0 ] && is "desktop=incomplete failed=0"'
full; rm "$T/cmds/Xorg"; status 0
ok "X server missing: incomplete"               'is "desktop=incomplete failed=0"'
full; rm "$T/home/sam/.config/x11/xinitrc"; status 0
ok "user config missing: incomplete"            'is "desktop=incomplete failed=0"'
full; status 3
ok "three failed extras: still ok, failed=3"    'is "desktop=ok failed=3"'

full; rb="$(awk '/^### >>> resume helpers/,/^### <<< resume helpers/' "$BARBS")"
printf ',one,"1"\n,two,"2"\n,three,"3"\n' > "$T/list.csv"; echo ",one" > "$T/done"
PATH="$T/cmds:/usr/bin:/bin" BARBS_USER=sam BARBS_DONE="$T/done" BARBS_LIST="$T/list.csv" ERROR_LOG="$T/err" BARBS_HOME_BASE="$T/home" /bin/bash -c "
    set -e
    $block
    $rb
    status_on_exit sam '$T/status'
    exit 1" < /dev/null > "$T/out" 2>&1
ok "stopped before the list was finished: counts and lists what is missing" 'is "desktop=ok failed=2" && grep -q "two" "$T/err" && grep -q "three" "$T/err"'

ok "unfinished settings are reported"            'grep -qx "setup=incomplete" "$T/status"'

echo "the settings part"
main="$(awk '/^main\(\)/,/^}/' "$BARBS")"
# m ENV: run main with every worker faked; $T/ran lists what ran
m() {
    : > "$T/ran"; mkdir -p "$T/r"
    env "$@" BARBS_USER=sam BARBS_PASS=pw BARBS_LIST="$T/list.csv" BARBS_DONE="$T/done" BARBS_HOME_BASE="$T/home" PATH="$T/cmds:/usr/bin:/bin" timeout 10 /bin/bash -c "
    set -e
    LOG_FILE=$T/r/l ERROR_LOG=$T/r/e INSTALL_LOG=$T/r/i AUR_HELPER=yay
    $block
    $rb
    ran() { echo \"\$*\" >> $T/ran; }; log_message() { :; }; whiptail() { :; }; error() { exit 1; }; pacman_install() { :; }; curl() { :; }
    refresh_keys() { ran keys; }; add_user_and_pw() { ran \"user \$(env | grep -c BARBS_PASS || true)\"; }; configure_sudo() { :; }; configure_pacman() { :; }; limit_downloads() { :; }; manual_install() { :; }
    installation_loop() { ran programs; }; finish_setup() { ran settings; env | grep BARBS_PASS >> $T/ran || true; [ ! -e $T/badset ]; SETUP_STATE=ok; }
    $(sed "s|/root/barbs-status|$T/status|" <<< "$main")
    main" < /dev/null > "$T/out" 2>&1; rc=$?
}
full; m X=1
ok "a full run does programs, then settings" '[ $rc = 0 ] && [ "$(grep -v user "$T/ran" | tr "\n" " ")" = "keys programs settings " ] && grep -qx setup=ok "$T/status"'
ok "the login password is not passed on to the programs" 'grep -qx "user 0" "$T/ran"'
m BARBS_SETUP_ONLY=1
ok "the settings can run alone" '[ $rc = 0 ] && [ "$(cat "$T/ran")" = settings ] && grep -qx setup=ok "$T/status"'
touch "$T/badset"; m BARBS_SETUP_ONLY=1; rm "$T/badset"
ok "settings that fail are reported as such" '[ $rc != 0 ] && grep -qx setup=incomplete "$T/status"'
ok "every setting is in that part" '(for f in configure_dbus configure_touchpad setup_user_directories configure_24hour_time bluetoothd 01-aegix-wheel; do awk "/^finish_setup\(\)/,/^}/" "$BARBS" | grep -q "$f" || exit 1; done)'

# The real settings step, on a copy of the paths it writes to.
fin="$(awk '/^finish_setup\(\)/,/^}/' "$BARBS" | sed "s|/home/|$T/h/|g; s|/etc/|$T/e/|g")"
mkdir -p "$T/h/sam/.config/x11" "$T/e/sudoers.d" "$T/e/runit/sv/bluetoothd" "$T/e/runit/runsvdir/default"; touch "$T/h/sam/.config/x11/xinitrc"
printf 'keep me\n%%wheel ALL=(ALL) NOPASSWD: ALL\n' > "$T/e/sudoers"; touch "$T/e/sudoers.d/barbs-temp"
/bin/bash -c "
    set -e
    LOG_FILE=$T/r/l ERROR_LOG=$T/r/e INSTALL_LOG=$T/r/i user_name=sam SETUP_STATE=incomplete
    log_message() { echo \"\$1\"; }; sudo() { shift 2; \"\$@\"; }; chsh() { :; }; visudo() { :; }
    vim_plugin_install() { return 1; }; for f in disable_terminal_beep configure_24hour_time configure_dbus configure_touchpad setup_user_directories; do eval \"\$f() { :; }\"; done
    $fin
    finish_setup; SETUP_STATE=incomplete
    finish_setup; echo state=\$SETUP_STATE" < /dev/null > "$T/out" 2>&1
ok "a failed editor plugin does not stop the settings, and they can run twice" 'grep -qx state=ok "$T/out" && [ -L "$T/e/runit/runsvdir/default/bluetoothd" ] && [ "$(cat "$T/e/sudoers")" = "keep me" ] && [ -s "$T/e/sudoers.d/01-aegix-wheel" ] && [ ! -e "$T/e/sudoers.d/barbs-temp" ]'

s2() { /bin/bash -c "
    set -e; LOG_FILE=$T/r/l ERROR_LOG=$T/r/e INSTALL_LOG=$T/r/i user_name=sam SETUP_STATE=incomplete BARBS_SETUP_ONLY=1
    log_message() { echo \"\$1\"; }; sudo() { shift 2; \"\$@\"; }; chsh() { :; }; visudo() { [ ! -e $T/badsudo ]; }
    vim_plugin_install() { echo WENT-ONLINE; }; for f in disable_terminal_beep configure_24hour_time configure_dbus configure_touchpad setup_user_directories; do eval \"\$f() { :; }\"; done
    $fin
    finish_setup; echo state=\$SETUP_STATE" < /dev/null > "$T/out" 2>&1; }
s2; ok "a settings-only run does not go online" 'grep -qx state=ok "$T/out" && ! grep -q WENT-ONLINE "$T/out"'
rm -f "$T/e/sudoers.d/01-aegix-wheel"; touch "$T/e/sudoers.d/barbs-temp" "$T/badsudo"; s2; rm "$T/badsudo"
ok "a refused sudo rule is reported, and the working one stays" 'grep -qx state=incomplete "$T/out" && [ -e "$T/e/sudoers.d/barbs-temp" ] && [ ! -e "$T/e/sudoers.d/01-aegix-wheel" ] && [ ! -e "$T/e/sudoers.d/01-aegix-wheel.new" ]'
rmdir "$T/e/runit/sv/bluetoothd"; s2; mkdir "$T/e/runit/sv/bluetoothd"
ok "missing Bluetooth is reported" 'grep -qx state=incomplete "$T/out"'

cs="$(awk '/^configure_sudo\(\)/,/^}/' "$BARBS" | sed "s|/etc/|$T/e/|g")"; bash -c "$cs
configure_sudo"
ok "the sudo editor setting has the permissions sudo wants" '[ "$(stat -c %a "$T/e/sudoers.d/02-barbs-visudo-editor")" = 440 ]'

af="$(awk '/^AUR_FLAGS=/,/^\[ -z/' "$BARBS"; awk '/^aur_repo_install\(\)/,/^}/' "$BARBS")"
aur() { bash -c "BARBS_USER=$1; LOG_FILE=$T/r/al INSTALL_LOG=$T/r/i ERROR_LOG=$T/r/e AUR_HELPER=yay user_name=sam GIT_LIMITS=(A=1); log_message() { :; }; whiptail() { :; }; tip_line() { :; }; sudo() { echo \"\$*\" > $T/aur; }
$af
aur_repo_install ear x" > /dev/null 2>&1; cat "$T/aur"; }
ok "under the installer AUR packages skip their own tests" '[ "$(aur sam)" = "-u sam env A=1 yay -S --noconfirm --mflags=--nocheck ear" ]'
ok "BARBS on its own does not" '[ "$(aur "")" = "-u sam env A=1 yay -S --noconfirm ear" ]'

echo "a late failure still reports"
full
PATH="$T/cmds:/usr/bin:/bin" BARBS_HOME_BASE="$T/home" /bin/bash -c "
    set -e
    $block
    : > '$T/status'
    status_on_exit sam '$T/status'
    false
    echo not-reached" < /dev/null > "$T/out" 2>&1
ok "status is written when the script dies late" 'is "desktop=ok failed=0" && ! grep -q not-reached "$T/out"'
ok "barbs.sh arms it when install.sh runs it"   'grep -q "status_on_exit \"\${user_name}\" /root/barbs-status" "$BARBS"'

echo "wired into barbs.sh"
ok "closing dialog only when run on its own"    'grep -q "^    \[ -n \"\${BARBS_USER:-}\" \] || finale" "$BARBS" && ! grep -q "^    finale\$" "$BARBS"'
ok "barbs.sh still parses"                      'bash -n "$BARBS"'
finish
