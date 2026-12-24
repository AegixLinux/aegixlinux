#!/usr/bin/env bash
# Tests for aegix-wifi (the live USB Wi-Fi picker) with fake whiptail, nmcli
# and curl. No root, no network, no hardware.
# Usage: ./test-aegix-wifi.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WIFI="$HERE/../../iso-profile/live-overlay/root/aegix-wifi"
. "$HERE/lib/fake-tui.sh"
KEY="$T/nm/aegix-install-wifi.nmconnection"

# Fake nmcli, driven by files in $T: devices, radio, scan, good_psk, active.
fake nmcli '
printf "%s\n" "$*" >> "$T/nmcli.log"
all="$*"
keypsk() { sed -n "s/^psk=//p" "$1"; }
keyssid() { sed -n "s/^ssid=//p" "$1" | tr ";" "\n" | while read -r b; do [ -n "$b" ] && printf "\\$(printf %03o "$b")"; done; }
case "$*" in
  "-t -f DEVICE,TYPE dev") cat "$T/devices" ;;
  "radio wifi") cat "$T/radio" ;;
  "radio wifi on") echo enabled > "$T/radio" ;;
  "dev wifi rescan") : ;;
  "-t -f SIGNAL,SECURITY,SSID dev wifi list") cat "$T/scan" ;;
  "con load "*) : ;;
  "-w 25 con up filename "*) f="${all#-w 25 con up filename }"
      if [ -f "$T/good_psk" ] && [ "$(keypsk "$f")" != "$(cat "$T/good_psk")" ]; then
        echo "Error: Connection activation failed: Secrets were required, but not provided." >&2; exit 4
      fi
      s="$(keyssid "$f")"; s="${s//\\/\\\\}"; s="${s//:/\\:}"
      printf "yes:%s\n" "$s" > "$T/active" ;;
  "-t -f ACTIVE,SSID dev wifi") cat "$T/active" 2>/dev/null ;;
  "con delete filename "*) rm -f "${all#con delete filename }" ;;
  *) echo "fake nmcli: unexpected: $*" >&2; exit 99 ;;
esac'
# Fake curl: answers the online probe according to $T/verdict.
fake curl '
case "$(cat "$T/verdict")" in
  online) printf "NetworkManager is online\n\n200 " ;;
  portal) printf "<html>sign in</html>\n302 http://portal.example/login" ;;
  *) exit 7 ;;
esac'
fake bash-installer 'echo ran >> "$T/installer.log"'

reset() {
    rm -rf "$T/nm" "$T/nmcli.log" "$T/active" "$T/good_psk" "$T/installer.log"
    printf 'wlan0:wifi\nlo:loopback\n' > "$T/devices"
    echo enabled > "$T/radio"; echo online > "$T/verdict"
    printf '%s\n' '80:WPA2:HomeNet' '55::CoffeeShop' '30:WPA2 802.1X:CorpNet' > "$T/scan"
}
# wifi ARGS...: run the picker; sets rc, output in $T/out
wifi() {
    PATH="$FAKE_BIN:$PATH" AEGIX_NM_DIR="$T/nm" AEGIX_WIFI_SETTLE=0 AEGIX_INSTALLER="$FAKE_BIN/bash-installer" \
        timeout 10 bash "$WIFI" "$@" < /dev/null > "$T/out" 2>&1
    rc=$?
}
decode() { sed -n 's/^ssid=//p' "$KEY" | tr ';' '\n' | while read -r b; do [ -n "$b" ] && printf "\\$(printf %03o "$b")"; done; }

echo "open network"
reset; tui_script '0|2'; wifi --installer
ok "exits 0"                          '[ $rc = 0 ]'
ok "keyfile has no security section"  '[ -f "$KEY" ] && ! grep -q "wifi-security" "$KEY"'

echo "password network"
reset; echo 'hunter2hunter2' > "$T/good_psk"; tui_script '0|1' '0|hunter2hunter2'; wifi --installer
ok "exits 0"                          '[ $rc = 0 ]'
ok "keyfile is mode 600"              '[ "$(stat -c %a "$KEY")" = 600 ]'
ok "keyfile holds the password"       'grep -qxF "psk=hunter2hunter2" "$KEY"'
ok "password never passed to nmcli"   '! grep -qF hunter2hunter2 "$T/nmcli.log"'
ok "install question not asked"       '! tui_saw "Install Aegix now"'

echo "wrong password, then right"
reset; echo 'rightpass1' > "$T/good_psk"; tui_script '0|1' '0|wrongpass1' '0|rightpass1'; wifi --installer
ok "says the password did not work"   'tui_saw "That password did not work. Try again."'
ok "then succeeds"                    '[ $rc = 0 ] && grep -qxF "psk=rightpass1" "$KEY"'

echo "odd password"
reset; printf '%s\n' 'a\b "c" $d' > "$T/good_psk.raw"
printf '%s\n' 'a\\b "c" $d' > "$T/good_psk"      # what the keyfile must hold
tui_script '0|1' '0|a\b "c" $d'; wifi --installer
ok "stored with backslash doubled"    'grep -qxF "psk=a\\\\b \"c\" \$d" "$KEY"'
ok "exits 0"                          '[ $rc = 0 ]'
ok "not passed to nmcli"              '! grep -qF "\"c\"" "$T/nmcli.log"'

echo "password length"
reset; echo 'longenough1' > "$T/good_psk"; tui_script '0|1' '0|short12' '0|longenough1'; wifi --installer
ok "7 characters is rejected"         'tui_saw "Wi-Fi passwords are 8 to 63 characters. Try again."'
ok "nmcli was tried once, not twice"  '[ "$(grep -c "con up" "$T/nmcli.log")" = 1 ]'
ok "the next password is used exactly" '[ $rc = 0 ] && grep -qxF "psk=longenough1" "$KEY"'
ok "no dialog drew into a captured value" '! grep -q "SCREEN" "$KEY"'
long64="$(printf 'a%.0s' $(seq 1 64))"
reset; echo 'longenough1' > "$T/good_psk"; tui_script '0|1' "0|$long64" '0|longenough1'; wifi --installer
ok "64 characters is rejected"        'tui_saw "Wi-Fi passwords are 8 to 63 characters. Try again." && [ "$(grep -c "con up" "$T/nmcli.log")" = 1 ] && [ $rc = 0 ]'
reset; printf '%s\n' '\sleadspace1' > "$T/good_psk"; tui_script '0|1' '0| leadspace1'; wifi --installer
ok "a leading space is kept"          '[ $rc = 0 ] && grep -qxF "psk=\\sleadspace1" "$KEY"'

echo "odd network name"
reset; printf '%s\n' '70:WPA2:Caf\: "x" -y' > "$T/scan"; tui_script '0|1' '0|password99'; wifi --installer
ok "name round trips into the keyfile" '[ "$(decode)" = "Caf: \"x\" -y" ]'
ok "exits 0"                           '[ $rc = 0 ]'
reset; printf '%s\n' '70:WPA2:-dash Café' > "$T/scan"; tui_script '0|1' '0|password99'; wifi --installer
ok "leading dash and non-ASCII name round trips" '[ $rc = 0 ] && [ "$(decode)" = "-dash Café" ]'

echo "crowded scan"
reset; { for i in $(seq 1 40); do echo "$((i + 20)):WPA2:Net$((i % 12))"; done; echo '99:WPA2:'; echo '15:WPA2:Net3'; } > "$T/scan"
tui_script; wifi --installer
menu="$(grep -F 'Choose your Wi-Fi network' "$FAKE_TUI_LOG" | head -n 1)"
ok "one row per name"                 '[ "$(grep -o "Net[0-9]* " <<< "$menu" | sort | uniq -d | wc -l)" = 0 ]'
ok "twelve names listed"              '[ "$(grep -o "Net[0-9]* " <<< "$menu" | sort -u | wc -l)" = 12 ]'
ok "strongest first"                  '[[ "$menu" == *" 1 Net4 "* ]]'
ok "escape at the list exits 1"       '[ $rc = 1 ]'
ok "and says how to retry"            'grep -qF "sh aegix-wifi" "$T/out"'

echo "company network"
reset; tui_script '0|3' '0|skip'; wifi --installer
ok "explains and offers nmtui"        'tui_saw "CorpNet is a company network that needs a username."'
ok "returns to the list"              '[ $rc = 10 ]'

echo "connected but not online"
reset; echo portal > "$T/verdict"; tui_script '0|2' '0|skip'; wifi --installer
ok "login page is explained"          'tui_saw "CoffeeShop needs you to sign in on a web page"'
ok "keyfile removed"                  '[ ! -e "$KEY" ]'
ok "did not report online"            '[ $rc != 0 ]'
reset; echo offline > "$T/verdict"; tui_script '0|2' '0|skip'; wifi --installer
ok "no internet is explained"         'tui_saw "Connected to CoffeeShop, but the internet is not reachable."'
ok "keyfile removed"                  '[ ! -e "$KEY" ]'
ok "did not report online"            '[ $rc != 0 ]'

echo "skip, no hardware, radio off"
reset; tui_script '0|skip'; wifi --installer
ok "skip exits 10"                    '[ $rc = 10 ]'
reset; printf 'eth0:ethernet\nlo:loopback\n' > "$T/devices"; tui_script; wifi --installer
ok "no adapter exits 11"              '[ $rc = 11 ] && tui_saw "No Wi-Fi adapter was found. Plug in a network cable."'
reset; echo disabled > "$T/radio"; tui_script '0|2'; wifi --installer
ok "radio is switched on"             'grep -qxF "radio wifi on" "$T/nmcli.log" && [ $rc = 0 ]'

echo "standalone"
reset; tui_script '0|2' '0|'; wifi
ok "asks to install, yes starts it"   'tui_saw "online. Install Aegix now?" && [ -f "$T/installer.log" ]'
reset; tui_script '0|2' '1|'; wifi
ok "no leaves without installing"     '[ $rc = 0 ] && [ ! -f "$T/installer.log" ]'

echo "hidden network and rescan"
reset; echo 'hiddenpass1' > "$T/good_psk"; tui_script '0|rescan' '0|hidden' '0|Secret Net' '0|' '0|hiddenpass1'; wifi --installer
ok "rescan asks nmcli to rescan"      'grep -qxF "dev wifi rescan" "$T/nmcli.log"'
ok "hidden network is marked hidden"  '[ $rc = 0 ] && grep -qxF "hidden=true" "$KEY" && [ "$(decode)" = "Secret Net" ]'

echo "demo mode"
reset; tui_script '0|1' '0|demo1234'
PATH="$FAKE_BIN:$PATH" AEGIX_WIFI_DEMO=1 AEGIX_WIFI_SETTLE=0 AEGIX_NM_DIR="$T/nm" timeout 10 bash "$WIFI" --installer </dev/null >"$T/out" 2>&1; rc=$?
ok "demo succeeds"                    '[ $rc = 0 ]'
ok "demo calls no nmcli, writes nothing" '[ ! -e "$T/nmcli.log" ] && [ ! -e "$KEY" ]'

finish
