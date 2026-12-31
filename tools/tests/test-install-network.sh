#!/usr/bin/env bash
# Tests for the online gate and the Wi-Fi carry-over in install.sh.
# Usage: ./test-install-network.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL="$HERE/../../iso-profile/live-overlay/root/install.sh"
. "$HERE/lib/fake-tui.sh"
kb="$(awk '/^### >>> keyboard helpers/,/^### <<< keyboard helpers/' "$INSTALL")"
block="$(awk '/^### >>> network helpers/,/^### <<< network helpers/' "$INSTALL")"
ok "install.sh has the network helpers block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

# Online when $T/online exists. The fake helper answers with the next exit
# code in $T/helper_rcs, and gets us online on a 0 when $T/helper_works exists.
fake ping '[ -e "$T/online" ]'
fake getent '[ ! -e "$T/nodns" ]'
fake curl 'if [ -e "$T/portal" ]; then echo "<html>sign in</html>"; exit 0; fi
[ -e "$T/online" ] && echo "NetworkManager is online"'
cat > "$T/helper" <<'X'
#!/bin/bash
echo "$*" >> "$T/helper.log"
rc="$(head -n 1 "$T/helper_rcs")"; sed -i 1d "$T/helper_rcs"
[ "${rc:-1}" = 0 ] && [ -e "$T/helper_works" ] && touch "$T/online"
[ "${rc:-1}" = cable ] && { touch "$T/online"; exit 10; }
exit "${rc:-1}"
X
reset() { rm -f "$T/online" "$T/portal" "$T/helper.log" "$T/helper_works"; : > "$T/helper_rcs"; }
# gate [ENV=VAL...]: run ensure_online; rc and $T/out
gate() {
    env PATH="$FAKE_BIN:$PATH" AEGIX_TUI_FORCE=1 AEGIX_NET_WAIT=0 AEGIX_WIFI_HELPER="$T/helper" AEGIX_SYSNET="$T/sysnet" "$@" timeout 8 bash -c "
        set -euo pipefail; IFS=\$'\n\t'
        err() { echo \"ERR: \$*\"; }; warn() { echo \"WARN: \$*\"; }
        $kb
        $block
        ensure_online; echo CONTINUED" < /dev/null > "$T/out" 2>&1
    rc=$?
}
runs() { [ -f "$T/helper.log" ] && wc -l < "$T/helper.log" || echo 0; }

echo "online gate"
reset; touch "$T/online"; tui_script; gate
ok "already online: Wi-Fi helper never runs"   '[ $rc = 0 ] && [ "$(runs)" = 0 ] && grep -q CONTINUED "$T/out"'
reset; touch "$T/helper_works"; echo 0 > "$T/helper_rcs"; tui_script; gate
ok "offline, helper connects: continues"       '[ $rc = 0 ] && [ "$(runs)" = 1 ] && grep -q CONTINUED "$T/out"'
ok "helper is told the installer called it"    'grep -qxF -- "--installer" "$T/helper.log"'
reset; touch "$T/helper_works"; printf '0\n0\n' > "$T/helper_rcs"; rm "$T/helper_works"
( sleep 1; touch "$T/helper_works" ) & tui_script; gate; wait
ok "helper says ok but still offline: asks again, does not continue early" '[ "$(runs)" -ge 2 ]'
reset; echo cable > "$T/helper_rcs"; tui_script '0|'; gate
ok "Skip: asks for a cable, then re-checks"    '[ $rc = 0 ] && tui_saw "Plug in a network cable, then choose Check again." && grep -q CONTINUED "$T/out"'
reset; echo 11 > "$T/helper_rcs"; tui_script '1|'; gate
ok "no adapter, no cable, Stop: leaves with a message" '[ $rc = 1 ] && grep -qF "sh install.sh" "$T/out" && [ "$(runs)" = 1 ]'
reset; echo 11 > "$T/helper_rcs"; tui_script '0|' '0|' '1|'; gate
ok "no adapter: the Wi-Fi picker is not reopened" '[ $rc = 1 ] && [ "$(runs)" = 1 ] && [ "$(grep -c "Check again" "$FAKE_TUI_LOG")" = 3 ]'
reset; echo 11 > "$T/helper_rcs"; tui_script; gate
ok "no adapter and end of input does not spin" '[ $rc = 1 ] && [ "$(runs)" = 1 ]'
reset; touch "$T/online" "$T/portal"; echo 10 > "$T/helper_rcs"; tui_script '1|'; gate
ok "a login-page network is not treated as online" '[ $rc = 1 ] && ! grep -q CONTINUED "$T/out"'
reset; echo 1 > "$T/helper_rcs"; tui_script '1|'; gate
ok "left Wi-Fi, chose not to retry: stops with a message" '[ $rc = 1 ] && ! grep -q CONTINUED "$T/out" && grep -qF "sh install.sh" "$T/out"'
reset; printf '1\n0\n' > "$T/helper_rcs"; touch "$T/helper_works"; tui_script '0|'; gate
ok "left Wi-Fi, chose to retry: helper runs again" '[ $rc = 0 ] && [ "$(runs)" = 2 ]'
reset; tui_script; gate
ok "end of input does not spin"                '[ $rc = 1 ]'
reset; gate AEGIX_WIFI_HELPER="$T/nope"
ok "no helper: plain message, exit 1"          '[ $rc = 1 ] && grep -qF "No internet connection detected. Plug in a cable or run nmtui, then run: sh install.sh" "$T/out"'
reset; gate AEGIX_TUI_FORCE=0
ok "no dialogs available: plain message"       '[ $rc = 1 ] && grep -qF "No internet connection detected." "$T/out" && [ "$(runs)" = 0 ]'

echo "Wi-Fi carried to the new system"
mkdir -p "$T/live"
printf '[connection]\nid=HomeNet\ninterface-name=wlan0\ntype=wifi\n\n[wifi-security]\npsk=secret123\n' > "$T/live/HomeNet.nmconnection"
printf '[connection]\nid=Wired\ntype=ethernet\n' > "$T/live/Wired.nmconnection"
fake nmcli 'cat "$T/active_cons"'
carry() {
    PATH="$FAKE_BIN:$PATH" bash -c "
        set -euo pipefail; IFS=\$'\n\t'
        err() { echo \"ERR: \$*\"; }; warn() { echo \"WARN: \$*\"; }
        $block
        carry_wifi_profile '$T/new'" < /dev/null > "$T/out" 2>&1
    rc=$?
}
D="$T/new/etc/NetworkManager/system-connections"
rm -rf "$T/new"; printf '802-11-wireless:%s\n802-3-ethernet:%s\n' "$T/live/HomeNet.nmconnection" "$T/live/Wired.nmconnection" > "$T/active_cons"; carry
ok "copies the Wi-Fi profile only"             '[ $rc = 0 ] && [ -f "$D/HomeNet.nmconnection" ] && [ ! -e "$D/Wired.nmconnection" ]'
ok "password is kept"                          'grep -qxF "psk=secret123" "$D/HomeNet.nmconnection"'
ok "device name line is dropped"               '! grep -q "^interface-name=" "$D/HomeNet.nmconnection"'
ok "file is 600, directory is 700"             '[ "$(stat -c %a "$D/HomeNet.nmconnection")" = 600 ] && [ "$(stat -c %a "$D")" = 700 ]'
rm -rf "$T/new"; printf '802-3-ethernet:%s\n' "$T/live/Wired.nmconnection" > "$T/active_cons"; carry
ok "no Wi-Fi in use: copies nothing, no error" '[ $rc = 0 ] && [ ! -e "$D" ]'
rm -rf "$T/new"; printf '802-11-wireless:%s\n' "$T/live/gone.nmconnection" > "$T/active_cons"; carry
ok "unreadable profile: warning, no failure"   '[ $rc = 0 ] && grep -q "^WARN:" "$T/out"'

touch "$T/online" "$T/nodns"; mkdir -p "$T/nc"; printf '#!/bin/bash\nexit 6\n' > "$T/nc/curl"; chmod +x "$T/nc/curl"
o() { PATH="$T/nc:$FAKE_BIN:$PATH" bash -c "$block
is_online"; }
ok "a dead name server is not online, even when ping works" '! o'
rm "$T/nodns"; ok "ping and names together are" 'o'

echo "a network cable"
mkdir -p "$T/sysnet/eth0/device" "$T/sysnet/wlan0/device" "$T/sysnet/wlan0/wireless" "$T/sysnet/lo"; echo 1 > "$T/sysnet/wlan0/carrier"; echo 1 > "$T/sysnet/lo/carrier"
echo 1 > "$T/sysnet/eth0/carrier"; reset; tui_script; (sleep 1.5; touch "$T/online") & gate AEGIX_NET_WAIT=5; wait
ok "a cable that needs a moment is waited for, no Wi-Fi list" '[ $rc = 0 ] && [ "$(runs)" = 0 ] && tui_saw "cable is connected" && grep -q CONTINUED "$T/out"'
echo 0 > "$T/sysnet/eth0/carrier"; reset; touch "$T/helper_works"; echo 0 > "$T/helper_rcs"; tui_script; gate AEGIX_NET_WAIT=5
ok "no live cable: straight to the Wi-Fi list" '[ "$(runs)" = 1 ] && ! tui_saw "cable is connected"'
echo 1 > "$T/sysnet/eth0/carrier"; reset; touch "$T/helper_works"; echo 0 > "$T/helper_rcs"; tui_script; gate AEGIX_NET_WAIT=1
ok "a cable without internet: Wi-Fi is still offered" '[ $rc = 0 ] && [ "$(runs)" = 1 ]'

echo "wired into install.sh"
ok "old hard stop is gone"                     '! grep -qF "error_exit \"No internet connection detected\"" "$INSTALL"'
ok "gate runs after the keyboard, before packages" '
  k=$(grep -n "then choose_keyboard; fi\$" "$INSTALL" | cut -d: -f1); e=$(grep -n "^ensure_online\$" "$INSTALL" | cut -d: -f1)
  p=$(grep -n "pacman -Sy --noconfirm parted" "$INSTALL" | head -n 1 | cut -d: -f1); [ "$k" -lt "$e" ] && [ "$e" -lt "$p" ]'
ok "profile is carried after the base install" '
  b=$(grep -n "^install_base " "$INSTALL" | cut -d: -f1); c=$(grep -n "^carry_wifi_profile /mnt\$" "$INSTALL" | cut -d: -f1); [ "$b" -lt "$c" ]'
ok "install.sh still parses"                   'bash -n "$INSTALL"'
finish
