#!/usr/bin/env bash
# Tests for "straight to the desktop after the disk password" (auto-login on
# the first console) in install.sh.
# Usage: ./test-install-autologin.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL="$HERE/../../iso-profile/live-overlay/root/install.sh"
. "$HERE/lib/fake-tui.sh"
blk() { awk "/^### >>> $1/,/^### <<< $1/" "$INSTALL"; }
block="$(blk 'autologin helpers')"
ok "install.sh has the autologin helpers block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

# The stock Artix files.
stock() {
    mkdir -p "$T/sv" "$T/home/sam/.local/share" "$T/etc"
    printf '%s\n' 'if [ -x /sbin/agetty -o -x /bin/agetty ]; then' '	# util-linux specific settings' \
        '	if [ "${tty}" = "tty1" ]; then' '		GETTY_ARGS="--noclear"' '	fi' 'fi' '' 'BAUD_RATE=38400' 'TERM_NAME=linux' > "$T/sv/conf"
    printf '%s\n' '[options]' 'HoldPkg = pacman glibc' '' '[system]' 'Include = /etc/pacman.d/mirrorlist' > "$T/etc/pacman.conf"
    : > "$T/chown.log"
}
fake chown 'echo "$*" >> "$T/chown.log"'
# on USER: run enable_autologin against the fake files
on() {
    PATH="$FAKE_BIN:$PATH" bash -c "set -euo pipefail; IFS=\$'\n\t'
        $block
        enable_autologin '$1' '$T/sv/conf' '$T/home' '$T/etc/pacman.conf'" < /dev/null > "$T/out" 2>&1
    rc=$?
}
K="$T/home/sam/.local/share/keyrings"

stock; on sam
ok "succeeds"                                   '[ $rc = 0 ]'
ok "the first console logs the user in"         'grep -qxF "		GETTY_ARGS=\"--noclear --autologin sam\"" "$T/sv/conf"'
ok "the rest of the console settings are kept"  'grep -qxF "BAUD_RATE=38400" "$T/sv/conf" && [ "$(wc -l < "$T/sv/conf")" = 9 ]'
ok "the settings file still parses"             'sh -n "$T/sv/conf"'
ok "package updates will not undo it"           'grep -qxF "NoUpgrade = etc/runit/sv/agetty-tty1/conf" "$T/etc/pacman.conf" && [ "$(grep -n "^NoUpgrade" "$T/etc/pacman.conf" | cut -d: -f1)" -lt "$(grep -n "^\[system\]" "$T/etc/pacman.conf" | cut -d: -f1)" ]'
ok "a keyring that needs no password is the default" '[ "$(cat "$K/default")" = "Default_keyring" ] && grep -qxF "[keyring]" "$K/Default_keyring.keyring" && grep -qxF "lock-on-idle=false" "$K/Default_keyring.keyring"'
ok "the keyring files are private"              '[ "$(stat -c %a "$K")" = 700 ] && [ "$(stat -c %a "$K/default")" = 600 ] && [ "$(stat -c %a "$K/Default_keyring.keyring")" = 600 ]'
ok "they belong to the user"                    'grep -q "^-R sam: .*/home/sam/.local\$" "$T/chown.log"'
on sam
ok "running it twice changes nothing more"      '[ "$(grep -c -- "--autologin" "$T/sv/conf")" = 1 ] && [ "$(grep -c "^NoUpgrade" "$T/etc/pacman.conf")" = 1 ]'
K2="$T/home/kim/.local/share/keyrings"   # a second user, with a keyring already
stock; mkdir -p "$K2"; echo "login" > "$K2/default"; echo secret > "$K2/login.keyring"; on kim
ok "an existing keyring is left alone"          '[ "$(cat "$K2/default")" = login ] && [ ! -e "$K2/Default_keyring.keyring" ] && grep -q -- "--autologin kim" "$T/sv/conf"'
stock; printf '%s\n' 'BAUD_RATE=38400' > "$T/sv/conf"; on sam
ok "an unexpected settings file still gets the option" '[ $rc = 0 ] && grep -q -- "--autologin sam" "$T/sv/conf" && sh -n "$T/sv/conf"'
stock; mv "$T/sv/conf" "$T/sv/conf.gone"; on sam
ok "no settings file: no failure, nothing invented" '[ $rc = 0 ] && [ ! -e "$T/sv/conf" ]'
stock; on 'bad name'
ok "a name that is not a username is refused"   '[ $rc = 0 ] && ! grep -q -- "--autologin" "$T/sv/conf"'

echo "wired in"
ok "runs only when chosen, after the desktop stage" '
  b=$(grep -n "bash /root/barbs.sh" "$INSTALL" | head -n 1 | cut -d: -f1)
  a=$(grep -nE "^if \[\[ \"\\\\\\\$\{AUTOLOGIN\}\" == \"yes\" \]\]; then enable_autologin" "$INSTALL" | head -n 1 | cut -d: -f1)
  [ -n "$a" ] && [ "$a" -gt "$b" ]'
ok "helper is carried into the new system"      'grep -qF "\$(declare -f enable_autologin)" "$INSTALL"'
ok "install.sh still parses"                    'bash -n "$INSTALL"'
finish
