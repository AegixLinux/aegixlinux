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
is() { [ "$(tr '\n' ' ' < "$T/status")" = "$1 " ]; }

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
