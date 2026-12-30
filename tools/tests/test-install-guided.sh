#!/usr/bin/env bash
# Tests for the guided questions in install.sh: disk, name, password, computer
# name, time zone and the review screen, with fake whiptail and lsblk.
# Usage: ./test-install-guided.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL="$HERE/../../iso-profile/live-overlay/root/install.sh"
. "$HERE/lib/fake-tui.sh"
blk() { awk "/^### >>> $1/,/^### <<< $1/" "$INSTALL"; }
kb="$(blk 'keyboard helpers')"; prompts="$(blk 'prompt helpers')"; guided="$(blk 'guided questions')"
ok "install.sh has the guided questions block" '[ -n "$guided" ]'
[ -n "$guided" ] || { finish; exit 1; }

# Fake disks: an internal SSD with Linux, the 64 GB install stick, an 8 GB
# stick, a USB drive with Windows, an SD card with files, an empty SSD, a loop.
fake lsblk 'case "$*" in
  "-dbnP -o SIZE,MODEL,SERIAL,WWN "*) "$0" -dpnb -P -o NAME,SIZE,TRAN,RM,MODEL,TYPE | grep "NAME=\"$4\"" | sed "s/.* \(SIZE=\"[^\"]*\"\) .* \(MODEL=\"[^\"]*\"\) .*/\1 \2 SERIAL=\"S1\" WWN=\"\"/" ;;
  "-dpnb -P -o NAME,SIZE,TRAN,RM,MODEL,TYPE") [ -e "$T/nodisks" ] && exit 0; cat <<X
NAME="/dev/nvme0n1" SIZE="512110190592" TRAN="nvme" RM="0" MODEL="SAMSUNG MZVLB512" TYPE="disk"
NAME="/dev/sda" SIZE="64000000000" TRAN="usb" RM="1" MODEL="Cruzer Glide" TYPE="disk"
NAME="/dev/sdb" SIZE="8000000000" TRAN="usb" RM="1" MODEL="Tiny Stick" TYPE="disk"
NAME="/dev/sdc" SIZE="1000204886016" TRAN="usb" RM="0" MODEL="Portable SSD" TYPE="disk"
NAME="/dev/mmcblk0" SIZE="256000000000" TRAN="mmc" RM="0" MODEL="" TYPE="disk"
NAME="/dev/nvme1n1" SIZE="2000398934016" TRAN="nvme" RM="0" MODEL="PNY CS1030" TYPE="disk"
NAME="/dev/loop0" SIZE="1500000000" TRAN="" RM="0" MODEL="" TYPE="loop"
X
  ;;
  "-nr -o FSTYPE,MOUNTPOINT /dev/nvme0n1") printf "\nvfat\ncrypto_LUKS\n" ;;
  "-nr -o FSTYPE,MOUNTPOINT /dev/sda") printf "iso9660\niso9660 /run/artix/bootmnt\nvfat\n" ;;
  "-nr -o FSTYPE,MOUNTPOINT /dev/sdc") printf "\nntfs\n" ;;
  "-nr -o FSTYPE,MOUNTPOINT /dev/mmcblk0") printf "\nexfat\n" ;;
  "-nr -o FSTYPE,MOUNTPOINT /dev/nvme1n1") printf "\n" ;;
  *) exit 0 ;;
esac'
mkdir -p "$T/zone/Europe" "$T/zone/America/Argentina" "$T/zone/Asia"
touch "$T/zone/Europe/Berlin" "$T/zone/Europe/Paris" "$T/zone/America/New_York" "$T/zone/America/Argentina/Salta" "$T/zone/Asia/Tokyo" "$T/zone/UTC"

# g CODE: run CODE with the helpers loaded; output in $T/out, rc
g() {
    env PATH="$FAKE_BIN:$PATH" AEGIX_TUI_FORCE=1 AEGIX_ZONEINFO="$T/zone" ${GENV:-} timeout 10 bash -c "
        set -euo pipefail; IFS=\$'\n\t'
        warn() { echo \"WARN: \$*\"; }; err() { echo \"ERR: \$*\"; }
        NEWUSER_GROUPS='wheel,audio,video,storage,lp,network'; HOST_TZ_DEFAULT=America/New_York
        KEYMAP=us; XKB_LAYOUT=us; XKB_VARIANT=; XKB_OPTIONS=
        $kb
        $prompts
        $guided
        $1" < /dev/null > "$T/out" 2>&1
    rc=$?
}
SHOW='echo "DISK=$selected_device USER=$NEWUSER HOST=$HOSTNAME TZ=$HOST_TZ"; echo "PW=$USERPASS|$ROOTPASS|$LUKS_PASS"'

echo "disk list"
g 'list_disks'
ok "internal disk with Linux is described"   'grep -qF "/dev/nvme0n1|512 GB|Internal drive|SAMSUNG MZVLB512|has Linux on it|" "$T/out"'
ok "USB drive with Windows is described"     'grep -qF "/dev/sdc|1.0 TB|USB drive|Portable SSD|has Windows on it|" "$T/out"'
ok "SD card with files is described"         'grep -qF "/dev/mmcblk0|256 GB|SD card||has files on it" "$T/out"'
ok "an empty disk says so"                   'grep -qF "/dev/nvme1n1|2.0 TB|Internal drive|PNY CS1030|empty|" "$T/out"'
ok "the install USB stick is never offered"  '! grep -q "/dev/sda|" "$T/out"'
ok "disks under 20 GB are not offered"       '! grep -q "/dev/sdb|" "$T/out"'
ok "loop devices are not offered"            '! grep -q "loop0" "$T/out"'

echo "the whole flow"
tui_script '0|/dev/nvme0n1' '0|timothy' '0|pw one 1' '0|pw one 1' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'
g "guided_questions; $SHOW"
ok "answers land in the installer's variables" 'grep -qxF "DISK=/dev/nvme0n1 USER=timothy HOST=p50 TZ=Europe/Berlin" "$T/out"'
ok "one password serves login, admin and disk" 'grep -qxF "PW=pw one 1|pw one 1|pw one 1" "$T/out"'
ok "the disk is chosen from a list"            'tui_saw "Internal drive" && tui_saw "has Linux on it"'
ok "encryption is explained in plain words"    'tui_saw "unlocks your encrypted disk" && ! grep -qi "luks" "$FAKE_TUI_LOG"'
ok "the summary lists every choice on one screen" 'tui_saw "Ready to install" && tui_saw "Username       timothy" && tui_saw "Computer name  p50" && tui_saw "Time zone      Europe/Berlin" && tui_saw "512 GB SAMSUNG MZVLB512"'
ok "its buttons say what they do"              'grep -q -- "--yes-button Install --no-button Change something" "$FAKE_TUI_LOG"'
ok "every summary line fits the box"           '[ -z "$(awk "/Ready to install/,/Nothing is erased yet/" "$FAKE_TUI_LOG" | awk "length > 70 && !/--title/")" ]'
ok "the last question names the disk"          'tui_saw "512 GB" && tui_saw "will be erased"'
ok "the erase question defaults to going back" 'grep -q -- "--defaultno --yes-button Erase and install --no-button Go back" "$FAKE_TUI_LOG"'

echo "mistakes are caught on the spot"
tui_script '0|/dev/nvme0n1' '0|Bad Name' '0|root' '0|timothy' '0|one' '0|two' '0|same' '0|same' '0|bad host' '0|p50' '0|Europe' '0|Paris' '0|' '0|'
g "guided_questions; $SHOW"
ok "bad and reserved usernames are re-asked"   'tui_saw "Use lowercase letters" && tui_saw "already a system account" && grep -q "USER=timothy" "$T/out"'
ok "mismatched passwords are re-asked"         'tui_saw "did not match" && grep -qxF "PW=same|same|same" "$T/out"'
ok "bad computer names are re-asked"           'tui_saw "Use letters, digits and" && grep -q "HOST=p50" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|' '0|pässwörd' '0|pässwörd' '0|plain1' '0|plain1' '0|p50' '0|Asia' '0|Tokyo' '0|' '0|'
g "guided_questions; $SHOW"
ok "an empty password is refused"              'tui_saw "cannot be empty"'
ok "a password the boot screen cannot type is refused" 'tui_saw "US keyboard" && grep -qxF "PW=plain1|plain1|plain1" "$T/out"'

echo "the same rules in the live USB's language setting (en_US.UTF-8)"
# The live USB runs in en_US.UTF-8, where character ranges do not mean what
# they mean in the C locale. QEMU caught an ordinary password being refused.
ok "this machine has the en_US.UTF-8 locale, so these checks are real" 'locale -a | grep -qiE "^en_US\.utf-?8\$"'
GENV="LC_ALL=en_US.UTF-8"
tui_script '0|/dev/nvme0n1' '0|timothy' '0|pw12' '0|pw12' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'
g "guided_questions; $SHOW"
ok "an ordinary password is accepted"          'grep -qxF "PW=pw12|pw12|pw12" "$T/out" && ! tui_saw "US keyboard"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|Sym!@#$%^&*()_+-=[]{};:,.<>/?~ 9' '0|Sym!@#$%^&*()_+-=[]{};:,.<>/?~ 9' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'
g "guided_questions; $SHOW"
ok "every US keyboard symbol is accepted"      '! tui_saw "US keyboard" && grep -q "USER=timothy" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|pässwörd' '0|pässwörd' '0|plain1' '0|plain1' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'
g "guided_questions; $SHOW"
ok "an accented password is still refused"     'tui_saw "US keyboard" && grep -qxF "PW=plain1|plain1|plain1" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|émile' '0|Timothy' '0|timothy' '0|a1' '0|a1' '0|bücher' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'
g "guided_questions; $SHOW"
ok "accented and capital usernames are refused" '[ "$(grep -c "Use lowercase letters" "$FAKE_TUI_LOG")" -ge 2 ] && grep -q "USER=timothy" "$T/out"'
ok "accented computer names are refused"       'tui_saw "Use letters, digits and" && grep -q "HOST=p50" "$T/out"'
GENV=""

echo "going back and changing your mind"
tui_script '0|/dev/sdc' '1|' '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'
g "guided_questions; $SHOW"
ok "Back at the name returns to the disk list" 'grep -q "DISK=/dev/nvme0n1 USER=timothy" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '0|' '1|' '1|' '0|disk' '0|/dev/sdc' '0|' '0|'
g "guided_questions; $SHOW"
ok "saying no at the erase question erases nothing and returns to the summary" 'grep -q "DISK=/dev/sdc" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '1|' '0|password' '0|separate' '0|u1' '0|u1' '0|r1' '0|r1' '0|d1' '0|d1' '1|' '0|tz' '0|America' '0|Argentina/Salta' '0|' '0|'
g "guided_questions; $SHOW"
ok "separate passwords can be set from the change list" 'grep -qxF "PW=u1|r1|d1" "$T/out"'
ok "time zone can be changed from the change list"      'grep -q "TZ=America/Argentina/Salta" "$T/out"'

tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '1|' '1|' '0|' '0|'
g "guided_questions; $SHOW"
ok "Done in the change list returns to the summary" 'tui_saw "What do you want to change" && grep -q "USER=timothy" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '255|' '0|Europe' '0|Paris' '0|' '0|'
g "guided_questions; $SHOW"
ok "Escape on the summary goes back one step"  'grep -q "TZ=Europe/Paris" "$T/out"'

echo "starting up: straight to the desktop, or log in"
SHOWA='echo "AUTO=$AUTOLOGIN"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'
g "guided_questions; $SHOWA"
ok "by default the desktop opens by itself"    'grep -qxF "AUTO=yes" "$T/out" && tui_saw "Starting up    disk password, then your desktop"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '1|' '0|startup' '0|no' '0|' '0|'
g "guided_questions; $SHOWA"
ok "it can be set to ask for the password"     'grep -qxF "AUTO=no" "$T/out" && tui_saw "Starting up    disk password, then log in"'
ok "the choice is explained without jargon"    'tui_saw "Every time you turn the computer on" && ! grep -qiE "autologin|auto-login|getty|tty" "$FAKE_TUI_LOG"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '1|' '0|password' '0|separate' '0|u1' '0|u1' '0|r1' '0|r1' '0|d1' '0|d1' '0|' '0|'
g "guided_questions; $SHOWA"
ok "separate passwords switch it to logging in" 'grep -qxF "AUTO=no" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '1|' '0|startup' '255|' '0|' '0|'
g "guided_questions; $SHOWA"
ok "backing out of the question changes nothing" 'grep -qxF "AUTO=yes" "$T/out"'

echo "never stuck, never silent"
tui_script; g "guided_questions; echo CONTINUED"
ok "end of input stops with a message, nothing chosen" '[ $rc != 0 ] && [ $rc != 124 ] && ! grep -q CONTINUED "$T/out" && grep -qF "sh install.sh" "$T/out"'
tui_script '1|' '1|' '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '0|' '0|'; g "guided_questions; $SHOW"
ok "Back on the first screen asks before leaving; Stay stays" 'tui_saw "Leave the installer" && grep -q "DISK=/dev/nvme0n1 USER=timothy" "$T/out"'
tui_script '0|/dev/nvme0n1' '0|timothy' '0|a1' '0|a1' '0|p50' '0|Europe' '0|Berlin' '1|' '0|password' '0|separate' '1|' '0|' '0|'
g "guided_questions; $SHOW"
ok "backing out of separate passwords keeps one password, and says so" 'grep -qxF "PW=a1|a1|a1" "$T/out" && ! grep -q "Password       separate passwords" "$FAKE_TUI_LOG"'
touch "$T/nodisks"; tui_script; g "guided_questions; echo CONTINUED"
ok "no usable disk: says so and stops"         '[ $rc != 0 ] && tui_saw "No disk" && ! grep -q CONTINUED "$T/out"'
: > "$T/nodisks.off"; mv "$T/nodisks" "$T/nodisks.off"

echo "wired into install.sh"
ok "guided questions run when dialogs are available" 'grep -qE "^  guided_questions\$" "$INSTALL"'
ok "typed questions remain as the fallback"    'grep -q "choose_disk selected_device" "$INSTALL" && grep -q "prompt_username NEWUSER" "$INSTALL"'
ok "the typed fallback no longer says LUKS to the user" '! grep -E "read -r.*-p \"[^\"]*LUKS" "$INSTALL"'
ok "install.sh still parses"                   'bash -n "$INSTALL"'
finish
