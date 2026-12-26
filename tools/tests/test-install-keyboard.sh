#!/usr/bin/env bash
# Tests for the keyboard step in install.sh, with a fake whiptail.
# Usage: ./test-install-keyboard.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL="$HERE/../../iso-profile/live-overlay/root/install.sh"
. "$HERE/lib/fake-tui.sh"
block="$(awk '/^### >>> keyboard helpers/,/^### <<< keyboard helpers/' "$INSTALL")"
ok "install.sh has the keyboard helpers block" '[ -n "$block" ]'
[ -n "$block" ] || { finish; exit 1; }

fake loadkeys 'echo "$*" >> "$T/loadkeys.log"; [ ! -e "$T/loadkeys_fails" ]'
mkdir -p "$T/maps/i386/qwerty" "$T/maps/i386/qwertz"
touch "$T/maps/i386/qwertz/cz-lat2.map.gz" "$T/maps/i386/qwerty/zz-odd.map.gz" "$T/maps/i386/qwerty/us.map.gz" \
    "$T/maps/i386/qwerty/la-latin1.map.gz" "$T/maps/i386/qwerty/et.map.gz" "$T/maps/i386/qwerty/ua.map.gz"

# kb [ENV=VAL...]: run choose_keyboard as install.sh would; result in $T/out, rc
kb() {
    rm -f "$T/loadkeys.log"
    env PATH="$FAKE_BIN:$PATH" AEGIX_TUI_FORCE=1 AEGIX_KEYMAPS_DIR="$T/maps" "$@" timeout 5 bash -c "
        set -euo pipefail; IFS=\$'\n\t'
        $block
        choose_keyboard
        echo \"KEYMAP=\$KEYMAP LAYOUT=\$XKB_LAYOUT VARIANT=\$XKB_VARIANT\"
        echo \"OPTIONS=\$XKB_OPTIONS\"" < "${KB_STDIN:-/dev/null}" > "$T/out" 2>&1
    rc=$?
}
fn() { bash -c "set -euo pipefail; IFS=\$'\n\t'; $block
$*"; }

echo "short list"
names="$(fn 'for e in "${KEYMAP_CHOICES[@]}"; do echo "${e%%|*}"; done')"
missing=""; for n in $names; do find /usr/share/kbd/keymaps -name "$n.map.gz" | grep -q . || missing="$missing $n"; done
ok "every short-list keymap exists on this host ($missing)" '[ -z "$missing" ]'
ok "list starts with US and has 17 entries"   '[ "$(head -n 1 <<< "$names")" = us ] && [ "$(wc -l <<< "$names")" = 17 ]'

echo "choosing"
tui_script '0|de-latin1' '0|asdf' '0|'; kb
ok "German gives de-latin1 and layout de"     'grep -qxF "KEYMAP=de-latin1 LAYOUT=de VARIANT=" "$T/out"'
ok "the layout is loaded at once"             'grep -qxF de-latin1 "$T/loadkeys.log"'
ok "offers a place to test the keys"          'tui_saw "Type a few keys to check them. Press Enter when done."'
tui_script '0|dvorak' '0|' '0|'; kb
ok "Dvorak gives layout us variant dvorak"    'grep -qxF "KEYMAP=dvorak LAYOUT=us VARIANT=dvorak" "$T/out"'
tui_script '0|us' '0|' '0|'; kb KEYMAP_DEFAULT=uk
ok "KEYMAP_DEFAULT is the preselected row"    'tui_saw "--default-item uk"'
tui_script '0|fr' '0|' '1|' '0|es' '0|' '0|'; kb
ok "answering No shows the list again"        'grep -qxF "KEYMAP=es LAYOUT=es VARIANT=" "$T/out" && [ "$(grep -c "Choose your keyboard layout" "$FAKE_TUI_LOG")" = 2 ]'

echo "More..."
tui_script '0|more' '0|cz-lat2' '0|' '0|'; kb
ok "cz-lat2 maps to layout cz"                'grep -qxF "KEYMAP=cz-lat2 LAYOUT=cz VARIANT=" "$T/out"'
tui_script '0|more' '0|zz-odd' '0|' '0|'; kb
ok "an unknown name falls back to layout us"  'grep -qxF "KEYMAP=zz-odd LAYOUT=us VARIANT=" "$T/out"'
tui_script '0|more' '1|' '0|it' '0|' '0|'; kb
ok "Back from More returns to the short list" 'grep -qxF "KEYMAP=it LAYOUT=it VARIANT=" "$T/out"'

echo "layouts that must not strand the user"
tui_script '0|ru' '0|' '0|'; kb
ok "Russian keeps a US layout first, with a switch key" 'grep -qxF "KEYMAP=ru LAYOUT=us,ru VARIANT=" "$T/out" && grep -qxF "OPTIONS=grp:alt_shift_toggle" "$T/out"'
tui_script '0|more' '0|ua' '0|' '0|'; kb
ok "Ukrainian (from More) does too"          'grep -qxF "KEYMAP=ua LAYOUT=us,ua VARIANT=" "$T/out" && grep -qxF "OPTIONS=grp:alt_shift_toggle" "$T/out"'
tui_script '0|de-latin1' '0|' '0|'; kb
ok "a Latin layout stays single, no switch key" 'grep -qxF "KEYMAP=de-latin1 LAYOUT=de VARIANT=" "$T/out" && grep -qxF "OPTIONS=" "$T/out"'
tui_script '0|more' '0|la-latin1' '0|' '0|'; kb
ok "la-latin1 is Latin American, not Lao"    'grep -qxF "KEYMAP=la-latin1 LAYOUT=latam VARIANT=" "$T/out"'
tui_script '0|more' '0|et' '0|' '0|'; kb
ok "et is Estonian, not Amharic"             'grep -qxF "KEYMAP=et LAYOUT=ee VARIANT=" "$T/out"'

echo "robustness"
touch "$T/loadkeys_fails"; tui_script '0|us' '0|' '0|'; kb; rm -f "$T/loadkeys_fails"
ok "loadkeys failing does not abort"          '[ $rc = 0 ] && grep -qxF "KEYMAP=us LAYOUT=us VARIANT=" "$T/out"'
tui_script '255|' '0|us' '0|' '0|'; kb
ok "Escape at the list asks again"            '[ $rc = 0 ] && grep -q "KEYMAP=us" "$T/out"'
tui_script; kb
ok "end of input stops with a message"        '[ $rc != 0 ] && [ $rc != 124 ] && grep -qF "sh install.sh" "$T/out"'
printf 'fr\n' > "$T/typed"; mv "$FAKE_BIN/whiptail" "$FAKE_BIN/whiptail.off"; KB_STDIN="$T/typed" kb AEGIX_TUI_FORCE=0
ok "without whiptail the typed prompt works"  'grep -qxF "KEYMAP=fr LAYOUT=fr VARIANT=" "$T/out"'
printf '\n' > "$T/typed"; KB_STDIN="$T/typed" kb AEGIX_TUI_FORCE=0 KEYMAP_DEFAULT=uk
ok "typed prompt: empty answer takes the default" 'grep -qxF "KEYMAP=uk LAYOUT=gb VARIANT=" "$T/out"'
mv "$FAKE_BIN/whiptail.off" "$FAKE_BIN/whiptail"

echo "X11 keyboard file"
conf="$(fn 'xorg_keyboard_conf us dvorak')"
ok "has layout and variant"                   'grep -qF "Option \"XkbLayout\" \"us\"" <<< "$conf" && grep -qF "Option \"XkbVariant\" \"dvorak\"" <<< "$conf"'
conf="$(fn 'xorg_keyboard_conf us,ru "" grp:alt_shift_toggle')"
ok "switch key is written when there are two layouts" 'grep -qF "Option \"XkbLayout\" \"us,ru\"" <<< "$conf" && grep -qF "Option \"XkbOptions\" \"grp:alt_shift_toggle\"" <<< "$conf"'
conf="$(fn 'xorg_keyboard_conf de ""')"
ok "no variant line when there is none"       'grep -qF "\"XkbLayout\" \"de\"" <<< "$conf" && ! grep -q XkbVariant <<< "$conf" && grep -q "MatchIsKeyboard" <<< "$conf"'

echo "wired into install.sh"
ok "old typed Keymap prompt is gone"          '! grep -qF "Keymap [\$KEYMAP_DEFAULT]" "$INSTALL"'
ok "keyboard is chosen before the internet check" '[ "$(grep -n "then choose_keyboard; fi\$" "$INSTALL" | cut -d: -f1)" -lt "$(grep -n "pacman -Sy --noconfirm parted" "$INSTALL" | head -n 1 | cut -d: -f1)" ]'
ok "X11 file is written on the new system"    'grep -q "xorg_keyboard_conf .* > /etc/X11/xorg.conf.d/00-keyboard.conf" "$INSTALL"'
ok "install.sh still parses"                  'bash -n "$INSTALL"'
finish
