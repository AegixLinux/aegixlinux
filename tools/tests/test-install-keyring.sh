#!/usr/bin/env bash
# Tests for wiring the GNOME keyring into the text login (install.sh), so a
# fresh install never shows "Choose password for new keyring".
# Usage: ./test-install-keyring.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LO="$HERE/../../iso-profile/live-overlay"
INSTALL="$LO/root/install.sh"
XPROFILE="$LO/etc/skel/.config/x11/xprofile"
. "$HERE/lib/fake-tui.sh"
block="$(awk '/^### >>> keyring helpers/,/^### <<< keyring helpers/' "$INSTALL")"
ok "install.sh has the keyring helpers block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

# The stock Artix files (util-linux and shadow packages).
stock() {
    mkdir -p "$T/pam" "$T/lib"
    printf '%s\n' '#%PAM-1.0' '' 'auth       requisite    pam_nologin.so' 'auth       include      system-local-login' \
        'account    include      system-local-login' 'session    include      system-local-login' \
        'password   include      system-local-login' > "$T/pam/login"
    printf '%s\n' '#%PAM-1.0' 'auth		include		system-auth' 'account		include		system-auth' \
        'password	include		system-auth' > "$T/pam/passwd"
    : > "$T/lib/pam_gnome_keyring.so"
}
# enable [MODULE_PATH]: run the helper against the fake /etc/pam.d
enable() {
    bash -c "set -euo pipefail; IFS=\$'\n\t'
        $block
        enable_keyring_login '$T/pam' '${1:-$T/lib/pam_gnome_keyring.so}'" < /dev/null > "$T/out" 2>&1
    rc=$?
}
line() { grep -n -- "$1" "$T/pam/login" | head -n 1 | cut -d: -f1; }

stock; enable
ok "succeeds"                                   '[ $rc = 0 ]'
ok "login unlocks the keyring"                  'grep -qE "^auth +optional +pam_gnome_keyring\.so\$" "$T/pam/login"'
ok "login starts the keyring"                   'grep -qE "^session +optional +pam_gnome_keyring\.so auto_start\$" "$T/pam/login"'
ok "the lines are optional, never required"     '! grep -E "pam_gnome_keyring" "$T/pam/login" "$T/pam/passwd" | grep -vq " optional\|	optional"'
ok "auth line comes after the normal login check" '[ "$(line "^auth .*pam_gnome_keyring")" -gt "$(line "^auth .*system-local-login")" ]'
ok "session line comes after the normal session" '[ "$(line "^session .*pam_gnome_keyring")" -gt "$(line "^session .*system-local-login")" ]'
ok "changing the password updates the keyring"  'grep -qE "^password[[:space:]]+optional[[:space:]]+pam_gnome_keyring\.so\$" "$T/pam/passwd"'
ok "stock lines are untouched"                  '[ "$(grep -c "system-local-login" "$T/pam/login")" = 4 ] && [ "$(grep -c "system-auth" "$T/pam/passwd")" = 3 ]'
enable
ok "running it twice adds nothing more"         '[ "$(grep -c pam_gnome_keyring "$T/pam/login")" = 2 ] && [ "$(grep -c pam_gnome_keyring "$T/pam/passwd")" = 1 ]'
stock; enable "$T/lib/absent.so"
ok "no keyring module installed: files untouched" '[ $rc = 0 ] && ! grep -q pam_gnome_keyring "$T/pam/login" "$T/pam/passwd"'
stock; : > "$T/pam/login.keep"; mv "$T/pam/login" "$T/pam/login.away"; enable
ok "no login file: no failure"                  '[ $rc = 0 ]'

echo "wired in"
ok "runs after the desktop stage installed the module" '
  b=$(grep -n "bash /root/barbs.sh" "$INSTALL" | head -n 1 | cut -d: -f1)
  k=$(grep -n "^enable_keyring_login\$" "$INSTALL" | head -n 1 | cut -d: -f1)
  [ -n "$k" ] && [ "$k" -gt "$b" ]'
ok "helper is carried into the new system"      'grep -qF "\$(declare -f enable_keyring_login)" "$INSTALL"'
ok "desktop start connects to the keyring"      'grep -qE "^[^#]*gnome-keyring-daemon --start --components=secrets" "$XPROFILE"'
ok "it does not take over the ssh agent"        '! grep -E "^[^#]*gnome-keyring-daemon" "$XPROFILE" | grep -q "ssh"'
ok "files parse"                                'bash -n "$INSTALL" && sh -n "$XPROFILE"'
finish
