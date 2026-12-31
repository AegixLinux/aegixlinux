#!/usr/bin/env bash
# Tests for the clock: set from the network during the install, and corrected
# on the new system once it is online.
# Usage: ./test-install-clock.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL="$HERE/../../iso-profile/live-overlay/root/install.sh"
. "$HERE/lib/fake-tui.sh"
block="$(awk '/^### >>> clock helpers/,/^### <<< clock helpers/' "$INSTALL")"
ok "install.sh has the clock helpers" '[ -n "$block" ]'
# $T/web-URLPART holds a server's Date line; $T/now is this computer's clock
fake curl 'for a; do u="$a"; done; echo "$u" >> "$T/asked"; f="$T/web-${u%%:*}"; [ -e "$f" ] || exit 60; printf "HTTP/1.1 200 OK\r\nDate: %s\r\n\r\n" "$(cat "$f")"'
fake date 'case "$1" in -s) echo "$2" >> "$T/set" ;; +%s) cat "$T/now" ;; *) exec /usr/bin/date "$@" ;; esac'
c() { : > "$T/set"; : > "$T/asked"; PATH="$FAKE_BIN:$PATH" bash -c "set -euo pipefail; IFS=\$'\n\t'; note() { echo \"NOTE \$*\"; }
$block
set_clock; echo went-on" > "$T/out" 2>&1; rc=$?; }
at() { /usr/bin/date -u -d "@$1" '+%a, %d %b %Y %H:%M:%S GMT'; }
T0=1798755211; at $T0 > "$T/web-https"
echo $((T0 - 16332)) > "$T/now"; c
ok "a slow clock is set, as on the spare (4 h 32 min)" '[ "$(cat "$T/set")" = "@$T0" ] && grep -q "off by 16332 seconds" "$T/out"'
echo $((T0 + 90000)) > "$T/now"; c; ok "a fast clock too" '[ "$(cat "$T/set")" = "@$T0" ]'
echo $((T0 - 5)) > "$T/now"; c; ok "a clock that is right is left alone" '[ ! -s "$T/set" ] && grep -qx went-on "$T/out"'
rm "$T/web-https"; at $T0 > "$T/web-http"; echo 1000 > "$T/now"; c
ok "so wrong that certificates fail: plain http" '[ "$(cat "$T/set")" = "@$T0" ]'
at 946684800 > "$T/web-http"; echo $T0 > "$T/now"; c; ok "a server with a nonsense time is ignored" '[ ! -s "$T/set" ] && [ $rc = 0 ]'
echo garbage > "$T/web-http"; c; ok "an unreadable date is ignored" '[ ! -s "$T/set" ] && grep -qx went-on "$T/out"'
rm "$T/web-http"; c; ok "no answer at all: the install goes on" '[ $rc = 0 ] && grep -qx went-on "$T/out"'

echo "on the new system"
bash -c "$block
clock_when_online '$T/nm/dispatcher.d/50-aegix-clock'"; H="$T/nm/dispatcher.d/50-aegix-clock"
ok "the hook is a runnable script" '[ -x "$H" ] && sh -n "$H"'
fake ntpctl 'cat "$T/ntp"'; fake sv 'echo "sv $*" >> "$T/sv"'
h() { : > "$T/sv"; PATH="$FAKE_BIN:$PATH" sh "$H" "$@"; }
echo "5/9 peers valid, constraint offset 16332s, clock unsynced" > "$T/ntp"
h wlan0 up;   ok "online with a wrong clock: the time service starts again" 'grep -qx "sv restart openntpd" "$T/sv"'
h wlan0 down; ok "not when going offline" '[ ! -s "$T/sv" ]'
h lo up;      ok "not for the loopback device" '[ ! -s "$T/sv" ]'
echo "9/9 peers valid, constraint offset 0s, clock synced, stratum 3" > "$T/ntp"
h wlan0 up;   ok "not when the clock is right" '[ ! -s "$T/sv" ]'

echo "wired in"
ln() { grep -n -- "$1" "$INSTALL" | head -n 1 | cut -d: -f1; }
ok "set right after going online, before anything is downloaded" '[ "$(ln "^set_clock\$")" -gt "$(ln "^ensure_online\$")" ] && [ "$(ln "^set_clock\$")" -lt "$(ln "pacman -Sy --noconfirm parted")" ]'
ok "the hook goes into the new system" 'grep -qF "\$(declare -f clock_when_online)" "$INSTALL" && grep -q "^clock_when_online /etc/NetworkManager/dispatcher.d/50-aegix-clock" "$INSTALL"'
finish
