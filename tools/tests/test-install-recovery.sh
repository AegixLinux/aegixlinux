#!/usr/bin/env bash
# Tests for recovering from a failed or interrupted install: the failure menu
# (Try again, View log, Command line), pausing on lost internet, and resuming
# the desktop stage without starting over.
# Usage: ./test-install-recovery.sh </dev/null   (exit 0 = all asserts pass)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LO="$HERE/../../iso-profile/live-overlay"
INSTALL="$LO/root/install.sh"; BARBS="$LO/root/barbs.sh"
. "$HERE/lib/fake-tui.sh"
blk() { awk "/^### >>> $1/,/^### <<< $1/" "$2"; }
kb="$(blk 'keyboard helpers' "$INSTALL")"; fin="$(blk 'finish helpers' "$INSTALL")"
prog="$(blk 'progress helpers' "$INSTALL")"; gui="$(blk 'guided questions' "$INSTALL")"
prm="$(blk 'prompt helpers' "$INSTALL")"
ok "install.sh has the recovery functions" 'grep -q "^failure_menu()" <<< "$prog" && grep -q "^desktop_stage()" <<< "$prog" && grep -q "^install_base()" <<< "$prog"'

fake umount 'echo "umount $*" >> "$T/calls"'
fake cryptsetup 'echo "cryptsetup $*" >> "$T/calls"'
# net N: offline for the next N checks. picker RC: what the Wi-Fi step returns.
net() { echo "$1" > "$T/net"; }
# p CODE: run CODE with the helpers loaded and a fake network.
p() {
    : > "$T/screen"; : > "$T/log"; : > "$T/calls"
    env PATH="$FAKE_BIN:$PATH" AEGIX_TUI_FORCE=1 AEGIX_INSTALL_NOTES="$T/log" AEGIX_TICK=1 AEGIX_NET_WAIT=1 ${PENV:-} timeout 20 env --default-signal=INT bash -c "
        set -euo pipefail; IFS=\$'\n\t'
        log() { echo \"LOG: \$*\"; }; err() { echo \"ERR: \$*\"; }; warn() { echo \"WARN: \$*\"; }
        error_exit() { err \"\$*\"; exit 1; }
        is_online() { local n; n=\$(cat '$T/net'); (( n == 0 )) && return 0; echo \$((n-1)) > '$T/net'; return 1; }
        ensure_online() { echo wifi-step >> '$T/calls'; echo 'WIFI SCREEN'; [ ! -e '$T/stop' ] || exit 1; echo 0 > '$T/net'; }
        carry_wifi_profile() { echo \"carry \$1\" >> '$T/calls'; }
        $kb
        $prm
        $gui
        $fin
        $prog
        $1" < /dev/null > "$T/screen" 2>&1
    rc=$?
}
net 0

echo "failure menu, steps 1 to 3"
printf '#!/bin/bash\necho "restarted retry=$AEGIX_RETRY disk=$selected_device user=$NEWUSER pass=$USERPASS root=$ROOTPASS luks=$LUKS_PASS host=$GQ_HOST tz=$HOST_TZ keys=$KEYMAP/$XKB_LAYOUT mode=$PASSWORD_MODE auto=$AUTOLOGIN" > "$T/restarted"; echo "$DISK_ID|$ERASED_IDS|$DISK_LABEL|$DISK_SHORT" > "$T/restarted.disk"\n' > "$T/self"
answers='selected_device=/dev/sdz NEWUSER=sam USERPASS="a b\$c" ROOTPASS=r LUKS_PASS=l GQ_HOST=box HOST_TZ=Asia/Bangkok KEYMAP=de-latin1 XKB_LAYOUT=de XKB_VARIANT= XKB_OPTIONS= PASSWORD_MODE=separate AUTOLOGIN=no ROOT_MAPPER_NAME=cryptroot;'
broken='quiet_start; stage 2 "Installing the base system"; echo "error: disk full"; false'
tui_script '0|retry'
p "INSTALL_SELF='$T/self'; $answers $broken"
ok "the menu offers all three ways on" 'tui_saw "Try again" && tui_saw "View log" && tui_saw "Command line"'
ok "Try again restarts with every answer kept" 'grep -qxF "restarted retry=1 disk=/dev/sdz user=sam pass=a b\$c root=r luks=l host=box tz=Asia/Bangkok keys=de-latin1/de mode=separate auto=no" "$T/restarted"'
tui_script '0|retry'; p "INSTALL_SELF='$T/self'; $answers DISK_ID=id1 ERASED_IDS=id0 DISK_LABEL=lab DISK_SHORT=sho; $broken"
ok "the disk's identity and history go along" 'grep -qxF "id1|id0|lab|sho" "$T/restarted.disk"'
ok "after letting go of the disk" 'grep -q "umount -R /mnt" "$T/calls" && grep -q "cryptsetup close cryptroot" "$T/calls"'
ok "no password reaches the log" '! grep -qF "a b\$c" "$T/log"'
rm -f "$T/restarted"; tui_script '0|log' '0|shell'
p "INSTALL_SELF='$T/self'; $answers $broken"
ok "View log shows the log, then the menu again" 'tui_saw "--textbox" && [ "$(grep -c "Try again" "$FAKE_TUI_LOG")" = 2 ]'
ok "Command line stops with a failure and says how to go on" '[ $rc != 0 ] && [ ! -e "$T/restarted" ] && grep -q "sh install.sh" "$T/screen"'
tui_script '0|shell'; p "INSTALL_SELF='$T/nope'; $answers $broken"
ok "no Try again when the script cannot be started again" '! tui_saw "Try again" && tui_saw "Command line"'
net 9; tui_script '0|shell'; p "INSTALL_SELF='$T/self'; $answers $broken"
ok "names lost internet as the likely cause" 'tui_saw "internet connection"'
net 0; tui_script '0|shell'; p "INSTALL_SELF='$T/self'; $answers quiet_start; stage 1 x; echo 'Input/output error'; false"
ok "names a disk problem as the likely cause" 'tui_saw "problem with the disk"'

echo "back at the summary"
# lsblk: one disk, /dev/sdz, whose serial number is in $T/serial
fake lsblk 'case "$*" in *SERIAL*) [ -e "$T/blind" ] || echo "SIZE=\"$(cat "$T/size")\" MODEL=\"$(cat "$T/model")\" SERIAL=\"$(cat "$T/serial")\" WWN=\"0x5\"" ;; *NAME,SIZE*) echo "NAME=\"/dev/sdz\" SIZE=\"$(cat "$T/size")\" TRAN=\"usb\" RM=\"1\" MODEL=\"$(cat "$T/model")\" TYPE=\"disk\"" ;; esac'
mkdir -p "$T/sys/sdz"; echo 7 > "$T/sys/sdz/diskseq"; export AEGIX_SYSBLOCK="$T/sys"
export ID_A='SIZE="60000000000" MODEL="SanDisk" SERIAL="AAA" WWN="0x5" SEQ=7'
disk_a() { echo AAA > "$T/serial"; echo 60000000000 > "$T/size"; echo SanDisk > "$T/model"; echo 7 > "$T/sys/sdz/diskseq"; }
disk_b() { echo BBB > "$T/serial"; echo 4000000000000 > "$T/size"; echo "Family Photos" > "$T/model"; echo 8 > "$T/sys/sdz/diskseq"; }
echo AAA > "$T/serial"; echo 60000000000 > "$T/size"; echo SanDisk > "$T/model"
tui_script '0|' '0|'
ERASED_IDS="${ID_A% SEQ=*}" DISK_ID="$ID_A" AEGIX_RETRY=1 selected_device=/dev/sdz DISK_SHORT="60 GB" DISK_LABEL="sdz disk" NEWUSER=sam USERPASS=a ROOTPASS=b LUKS_PASS=c GQ_HOST=box HOST_TZ=UTC PASSWORD_MODE=separate \
  p 'guided_questions; echo "go $HOSTNAME $NEWUSER $PASSWORD_MODE"'
ok "a retry opens on the summary, not the first question" 'head -n 1 "$FAKE_TUI_LOG" | grep -q "Ready to install" && grep -qxF "go box sam separate" "$T/screen"'
ok "and still asks before erasing" 'tui_saw "Last check"'
ok "the summary does not claim nothing was erased" '! tui_saw "Nothing is erased yet" && tui_saw "may have erased this disk"'
echo BBB > "$T/serial"; echo 4000000000000 > "$T/size"; echo "Family Photos" > "$T/model"; tui_script '1|' '0|'
DISK_ID="$ID_A" AEGIX_RETRY=1 selected_device=/dev/sdz DISK_SHORT="60 GB" DISK_LABEL="sdz disk" NEWUSER=sam USERPASS=a ROOTPASS=b LUKS_PASS=c GQ_HOST=box HOST_TZ=UTC \
  p 'guided_questions; echo went-on'
ok "another disk under the same name: asks which disk again" 'tui_saw "Where to install" && tui_saw "Family Photos" && ! tui_saw "Ready to install" && ! grep -q went-on "$T/screen"'
p 'DISK_ID="$ID_A" selected_device=/dev/sdz; check_same_disk; echo went-on'
ok "and the installer stops rather than erase it" '[ $rc != 0 ] && ! grep -q went-on "$T/screen"'
disk_a; p 'DISK_ID="$ID_A" selected_device=/dev/sdz; check_same_disk; echo went-on'
ok "the same disk passes" 'grep -qx went-on "$T/screen"'
p 'DISK_ID=; selected_device=/dev/sdz; check_same_disk; echo went-on'
ok "a disk that was never identified does not pass" '[ $rc != 0 ] && ! grep -q went-on "$T/screen"'
touch "$T/blind"; p 'DISK_ID=; selected_device=/dev/sdz; check_same_disk; echo went-on'; rm "$T/blind"
ok "nor does one that cannot be read" '[ $rc != 0 ] && ! grep -q went-on "$T/screen"'
echo 8 > "$T/sys/sdz/diskseq"; p 'DISK_ID="$ID_A" selected_device=/dev/sdz; check_same_disk; echo went-on'; disk_a
ok "nor an identical disk plugged in later" '[ $rc != 0 ] && ! grep -q went-on "$T/screen"'
disk_b; tui_script '0|/dev/sdz' '0|' '0|'
ERASED_IDS="${ID_A% SEQ=*}" DISK_ID="$ID_A" AEGIX_RETRY=1 selected_device=/dev/sdz NEWUSER=sam USERPASS=a ROOTPASS=b LUKS_PASS=c GQ_HOST=box HOST_TZ=UTC \
  p 'guided_questions; echo "go $NEWUSER $LUKS_PASS $DISK_ID"'
ok "after choosing the disk again, the other answers really are kept" 'grep -q "^go sam c .*BBB" "$T/screen" && ! tui_saw "Your name"'
ok "a disk that was never touched is not called erased" 'tui_saw "Nothing is erased yet" && ! tui_saw "may have erased this disk"'

echo "a disk swapped while the list is open"
disk_a; cp "$FAKE_BIN/whiptail" "$T/wt.keep"
sed -i '2i case "$*" in *"Where to install"*) if [ ! -e "$T/swapped" ]; then touch "$T/swapped"; echo BBB > "$T/serial"; echo 4000000000000 > "$T/size"; echo "Family Photos" > "$T/model"; echo 8 > "$T/sys/sdz/diskseq"; fi ;; esac' "$FAKE_BIN/whiptail"
tui_script '0|/dev/sdz' '0|/dev/sdz'; p 'pick_disk; echo "picked $DISK_LABEL :: $DISK_ID"'
cp "$T/wt.keep" "$FAKE_BIN/whiptail"; rm -f "$T/swapped"
ok "it is noticed, and the list is shown again" 'tui_saw "The disks changed" && [ "$(grep -c "Where to install" "$FAKE_TUI_LOG")" = 2 ]'
ok "the name shown and the disk identified are the same disk" 'grep -q "^picked 4.0 TB Family Photos .*:: .*Family Photos.*BBB" "$T/screen"'

echo "the real disk step, with fake disk tools"
[ "$(id -u)" != 0 ] || { echo "do not run this as root"; exit 1; }
step="$(awk '/^quiet_start$/{f=1} /^stage 2 /{f=0} f' "$INSTALL" | sed "s|/mnt|$T/m|g; s|/root/|$T/iso/|g; s|^sleep 2|sleep 0|")"
mkdir -p "$T/iso" "$T/m"; cp "$BARBS" "$LO/root/aegix-programs.csv" "$T/iso/"
fake mountpoint '[ -e "$T/busy" ]'; fake curl 'exit 6'
for c in mkfs.fat mkfs.btrfs mount btrfs; do fake $c "echo \"$c \$*\" >> \"\$T/calls\""; done
fake parted 'echo "parted $*" >> "$T/calls"; [ -e "$T/swap-now" ] && echo BBB > "$T/serial"; true'
disk() { p "FS_TYPE=btrfs ESP_SIZE_MIB=512 BOOT_MODE=uefi USE_LUKS=y LUKS_PASS=zz-secret ROOT_MAPPER_NAME=testroot AEGIX_BASE_URL=http://x selected_device=/dev/sdz DISK_ID=\"\$ID_A\" INSTALL_SELF='$T/self'; need() { :; }
$step
quiet_stop; echo \"done erased=\$ERASED_IDS\""; }
disk_a; tui_script ''; disk
ok "the chosen disk is partitioned, encrypted and formatted" 'grep -q "parted .*/dev/sdz mklabel gpt" "$T/calls" && grep -q "cryptsetup luksFormat.*/dev/sdz2" "$T/calls" && grep -q "mkfs.btrfs .*/dev/mapper/testroot" "$T/calls" && grep -q "^done erased=.*AAA" "$T/screen"'
ok "the disk password is in no command and no log" '! grep -q zz-secret "$T/calls" "$T/log" "$T/screen"'
disk_b; tui_script ''; disk
ok "another disk under that name is never touched" '! grep -qE "parted|mkfs|luksFormat" "$T/calls" && tui_saw "The install stopped"'
disk_a; touch "$T/swap-now"; tui_script ''; disk; rm "$T/swap-now"
ok "swapped during partitioning: not one more command reaches the new disk" '[ "$(grep -c parted "$T/calls")" = 1 ] && ! grep -qE "mkfs|luksFormat" "$T/calls"'
cp "$FAKE_BIN/mkfs.fat" "$T/mf.keep"; echo 'echo BBB > "$T/serial"' >> "$FAKE_BIN/mkfs.fat"; disk_a; tui_script ''; disk; cp "$T/mf.keep" "$FAKE_BIN/mkfs.fat"
ok "swapped just before encryption: the new disk is not encrypted" 'grep -q mkfs.fat "$T/calls" && ! grep -q luksFormat "$T/calls"'
disk_a; mv "$T/iso/barbs.sh" "$T/b.keep"; tui_script ''; disk
ok "no desktop setup files: stops before erasing" '! grep -qE "parted|mkfs" "$T/calls"'
head -c 9000 "$T/b.keep" > "$T/iso/barbs.sh"; tui_script ''; disk
ok "a cut-off one counts as missing" '! grep -qE "parted|mkfs" "$T/calls"'; mv "$T/b.keep" "$T/iso/barbs.sh"
touch "$T/busy"; tui_script ''; disk; rm "$T/busy"
ok "a disk still in use from an earlier try: says so, erases nothing" '! grep -qE "parted|mkfs" "$T/calls" && tui_saw "Restart the computer"'
top="$(sed -n '/^set -euo/,/^# Aegix colours/p' "$INSTALL")"; mkdir -p "$T/spy"; printf '#!/bin/bash
env | grep -cE "^(USERPASS|ROOTPASS|LUKS_PASS|BARBS_PASS)=" >> "$T/leaks"
' > "$T/spy/readlink"; chmod +x "$T/spy/readlink"
rm -f "$T/leaks"; env PATH="$T/spy:$PATH" AEGIX_RETRY=1 USERPASS=a ROOTPASS=b LUKS_PASS=c BARBS_PASS=d bash -c "$top"
ok "on a retry not even the first program sees a password" '[ "$(cat "$T/leaks")" = 0 ]'

fake cp 'exit 1'; disk_a; tui_script ''; disk; rm "$FAKE_BIN/cp"
ok "a USB stick that cannot be read: stops before erasing" '! grep -qE "parted|mkfs" "$T/calls" && tui_saw "The install stopped"'
copy="$(awk '/^log "Copying BARBS/{f=1} /aegix-bg.jpg/{f=0} f' "$INSTALL" | sed "s|/mnt/|$T/m/|g")"; mkdir -p "$T/m/root"
cpy() { p "WORK_DIR='$T/iso'
$copy
echo copied"; }
cpy; ok "the setup files reach the new system whole" 'grep -qx copied "$T/screen" && cmp -s "$T/iso/barbs.sh" "$T/m/root/barbs.sh"'
fake cp 'head -c 50 "$1" > "$2/${1##*/}"'; cpy; rm "$FAKE_BIN/cp"
ok "a cut-off copy stops the install" '[ $rc != 0 ] && ! grep -qx copied "$T/screen"'

echo "the typed questions"
typed="$(awk '/^  # Identities first/{f=1} /^  prompt_hostname/{f=0} f' "$INSTALL")"
cp "$FAKE_BIN/lsblk" "$T/lsblk.keep"
sed -i '2i case "$*" in "-dpno NAME") echo /dev/sdz; exit ;; "-dpno NAME,SIZE,MODEL") echo "/dev/sdz $(cat "$T/size") $(cat "$T/model")"; [ ! -e "$T/swap-list" ] || { echo BBB > "$T/serial"; echo 8 > "$T/sys/sdz/diskseq"; }; exit ;; esac' "$FAKE_BIN/lsblk"
ty() { p "choose_disk() { printf -v \"\$1\" %s /dev/sdz; }
$typed
echo \"typed \$DISK_ID\""; }
disk_a; ty; ok "they record which disk was listed" 'grep -qxF "typed $ID_A" "$T/screen"'
disk_a; touch "$T/swap-list"; ty; rm "$T/swap-list"
ok "and stop when it was swapped while the list was on screen" '[ $rc != 0 ] && ! grep -q "^typed" "$T/screen"'
cp "$T/lsblk.keep" "$FAKE_BIN/lsblk"; disk_a

echo "changing the disk from the summary"
old='selected_device=/dev/sdy DISK_ID=old DISK_LABEL=oldlabel DISK_SHORT=old60'
sed -i '2i case "$*" in *"Where to install"*) n=$(cat "$T/sys/sdz/diskseq"); echo $((n + 1)) > "$T/sys/sdz/diskseq" ;; esac' "$FAKE_BIN/whiptail"
tui_script '0|/dev/sdz' '1|'; p "$old; pick_disk || true; echo \"now \$selected_device \$DISK_ID \$DISK_LABEL \$DISK_SHORT\""
cp "$T/wt.keep" "$FAKE_BIN/whiptail"; disk_a
ok "Back after the disks changed keeps the old choice whole" 'grep -qxF "now /dev/sdy old oldlabel old60" "$T/screen"'
tui_script '0|' '0|/dev/sdz' '0|' '0|'; p "$old; NEWUSER=sam GQ_HOST=box HOST_TZ=UTC; review; echo \"go \$selected_device\""
ok "Install with a disk that is gone asks for another first" 'tui_saw "The disks changed" && grep -qxF "go /dev/sdz" "$T/screen" && [ "$(grep -c "Last check" "$FAKE_TUI_LOG")" = 1 ]'
rm "$T/sys/sdz/diskseq"; p 'echo "id $(disk_id /dev/sdz)"'; ok "no counter: a serial number will do" 'grep -q "^id .*AAA" "$T/screen"'
printf '#!/bin/bash\necho %s\n' "'SIZE=\"6\" MODEL=\"X\" SERIAL=\"\" WWN=\"\"'" > "$FAKE_BIN/lsblk"; p 'echo "id<$(disk_id /dev/sdz)>"'; cp "$T/lsblk.keep" "$FAKE_BIN/lsblk"
ok "no counter, serial or WWN: not identified" 'grep -qxF "id<>" "$T/screen"'; disk_a
echo 9 > "$T/sys/sdz/diskseq"; tui_script '0|' '0|'; ERASED_IDS="${ID_A% SEQ=*}" DISK_ID="${ID_A%7}9" p 'selected_device=/dev/sdz NEWUSER=sam GQ_HOST=box HOST_TZ=UTC; review'; disk_a
ok "a replugged disk is still known to have been erased" 'tui_saw "may have erased this disk"'

echo "lost internet, base system"
fake basestrap 'echo "basestrap $*" >> "$T/calls"; n=$(cat "$T/bs"); echo $((n-1)) > "$T/bs"; [ "$n" -le 0 ]'
mkdir -p "$T/tgt/var/lib/pacman"; touch "$T/tgt/var/lib/pacman/db.lck"
echo 1 > "$T/bs"; net 9; tui_script ''
p "quiet_start; install_base '$T/tgt' base linux; quiet_stop; echo finished"
ok "pauses for the Wi-Fi step, then carries on" '[ "$(grep -v umount "$T/calls" | tr "\n" ";")" = "basestrap $T/tgt base linux;wifi-step;basestrap $T/tgt base linux;" ] && [ ! -e "$T/tgt/var/lib/pacman/db.lck" ] && grep -qxF finished "$T/screen"'
ok "the Wi-Fi step is on the screen, not in the log" 'grep -q "WIFI SCREEN" "$T/screen" && ! grep -q "WIFI SCREEN" "$T/log"'
echo 9 > "$T/bs"; net 0; tui_script '0|shell'; p "quiet_start; install_base '$T/tgt' base; echo finished"
ok "a failure with working internet gets one more go, then the menu" '[ "$(grep -c basestrap "$T/calls")" = 2 ] && ! grep -q wifi-step "$T/calls" && tui_saw "The install stopped" && [ $rc != 0 ]'
echo 9 > "$T/bs"; net 9; touch "$T/stop"; tui_script '0|shell'; p "quiet_start; install_base '$T/tgt' base; echo finished"; rm "$T/stop"
ok "stopping at the Wi-Fi step leads to the menu" 'tui_saw "The install stopped" && ! grep -q finished "$T/screen"'

echo 99 > "$T/bs"; fake net-off 'echo 9 > "$T/net"'; tui_script '0|shell'
p "ensure_online() { echo wifi-step >> '$T/calls'; }; is_online() { return 1; }; AEGIX_NET_WAIT=0; quiet_start; install_base '$T/tgt' base; echo finished"
ok "a connection that keeps dropping ends at the menu, not in a loop" '[ "$(grep -c wifi-step "$T/calls")" = 5 ] && tui_saw "The install stopped"'

echo "desktop stage"
mkdir -p "$T/mnt/root"; touch "$T/mnt/root/barbs.sh"
# Each run takes the next line of $T/runs: "exit code|desktop state|failed"
fake artix-chroot 'echo "desktop-run" >> "$T/calls"; l="$(head -n 1 "$T/runs")"; sed -i 1d "$T/runs"; IFS="|" read -r c s f u <<< "$l"; case "$*" in *SETUP_ONLY*) echo setup-only >> "$T/calls" ;; esac; [ -n "$s" ] && printf "desktop=%s\nfailed=%s\nsetup=%s\n" "$s" "$f" "${u:-ok}" > "$T/mnt/root/barbs-status"; [ "$c" = int ] && { kill -INT $PPID; sleep 0.3; exit 130; }; exit "$c"'
d() { printf '%s\n' "$@" > "$T/runs"; p "ROOT_MAPPER_NAME=cryptroot; quiet_start; desktop_stage '$T/mnt'; quiet_stop; echo \"end \$DESKTOP_STATE \$DESKTOP_FAILED gave_up=\$DESKTOP_GAVE_UP\"; echo \"setup=\$DESKTOP_SETUP base=\$BASE_READY\""; }
net 0; tui_script ''; d '0|ok|2'
ok "from here on the base system counts as finished" 'grep -q "base=1" "$T/screen"'
ok "a good run just finishes" 'grep -qxF "end ok 2 gave_up=0" "$T/screen" && ! tui_saw "Try again"'
tui_script '0|retry'; d '1||' '0|ok|0'
ok "Try again runs only the desktop stage again" 'grep -qxF "end ok 0 gave_up=0" "$T/screen" && [ "$(grep -c desktop-run "$T/calls")" = 2 ]'
ok "nothing is unmounted or erased for it" '! grep -qE "umount|cryptsetup" "$T/calls"'
ok "and the menu says so" 'tui_saw "Nothing will be erased"'
tui_script '0|retry'; d '1|ok|32' '0|ok|0'
ok "a run that stopped early is not called finished, even with a usable desktop" 'tui_saw "Finish without the rest" && grep -qxF "end ok 0 gave_up=0" "$T/screen"'
tui_script '0|shell'; d '1||'
ok "Command line gives up on the desktop" 'grep -qxF "end incomplete 0 gave_up=1" "$T/screen"'
net 0; tui_script ''; d '75|incomplete|40' '0|ok|0'
ok "lost internet resumes by itself, no menu" 'grep -qxF "end ok 0 gave_up=0" "$T/screen" && ! tui_saw "Try again" && grep -q wifi-step "$T/calls"'
ok "the network joined on the way goes to the new system" 'grep -qF "carry $T/mnt" "$T/calls"'
net 9; tui_script ''; d '1||' '0|ok|0'
ok "an early failure while offline is a pause too" 'grep -q wifi-step "$T/calls" && ! tui_saw "Try again" && grep -qxF "end ok 0 gave_up=0" "$T/screen"'
tui_script '255|' '255|' '255|'; d '1|ok|5|incomplete'
ok "Escape is not the same as accepting a partial desktop" 'grep -qxF "end incomplete 5 gave_up=1" "$T/screen" && ! grep -q setup-only "$T/calls"'
tui_script '0|shell'; d '1|ok|5|incomplete' '0|ok|5|ok'
ok "finishing without the rest still does the settings" 'grep -q setup-only "$T/calls" && grep -q "setup=ok" "$T/screen" && grep -qxF "end ok 5 gave_up=0" "$T/screen"'
tui_script '0|shell'; d '1|ok|5|incomplete' '1|ok|5|incomplete'
ok "and remembers when they failed" 'grep -q "setup=incomplete" "$T/screen" && grep -qxF "end ok 5 gave_up=0" "$T/screen"'
net 9; tui_script ''; d '1|ok|9' '0|ok|0'
ok "offline before the programs, with a desktop already there: a pause" 'grep -q wifi-step "$T/calls" && ! tui_saw "Try again"'
touch "$T/stop"; net 9; tui_script '0|shell'; d '75|ok|12'; rm "$T/stop"
ok "a usable desktop can be finished without the rest" 'tui_saw "Finish without the rest" && grep -qxF "end ok 12 gave_up=0" "$T/screen"'
net 0; tui_script '0|shell'; d '75|incomplete|1' '75|incomplete|1' '75|incomplete|1' '75|incomplete|1' '75|incomplete|1' '75|incomplete|1' '75|incomplete|1' '75|incomplete|1'
ok "a connection that never settles cannot loop for ever" 'tui_saw "Try again" && grep -q "gave_up=1" "$T/screen"'
net 0; tui_script '0|retry'; d 'int|ok|0' '0|ok|0'
ok "Ctrl+C in the desktop stage offers to carry on" 'tui_saw "Try again" && grep -qxF "end ok 0 gave_up=0" "$T/screen"'
mkdir -p "$T/mnt/var/lib/pacman"; touch "$T/mnt/var/lib/pacman/db.lck"; tui_script ''; d '0|ok|0'
ok "a lock left by a killed package manager is cleared" '[ ! -e "$T/mnt/var/lib/pacman/db.lck" ]'
rm -f "$T/restarted"; tui_script '0|retry'; p "INSTALL_SELF='$T/self'; $answers quiet_start; stage 1 x; kill -INT \$\$; sleep 1; echo not-reached"
ok "Try again works after Ctrl+C in the early steps" '[ -e "$T/restarted" ] && ! grep -q not-reached "$T/log"'
rm -f "$T/restarted"; tui_script '0|shell'; p "INSTALL_SELF='$T/self'; $answers quiet_start; BASE_READY=1; false"
ok "Try again never starts over once the base system is done" '! tui_saw "Try again" && [ ! -e "$T/restarted" ]'
PENV="AEGIX_TUI_FORCE=0" d '1|ok|3'
ok "without dialogs a run that stopped early is not a success" 'grep -qxF "end incomplete 3 gave_up=1" "$T/screen"'
PENV="AEGIX_TUI_FORCE=0" d '1||'
ok "without dialogs it reports and ends" 'grep -qxF "end incomplete 0 gave_up=1" "$T/screen"'

echo "barbs.sh: noticing and resuming"
rb="$(blk 'resume helpers' "$BARBS")"
ok "barbs.sh has the resume helpers" '[ -n "$rb" ]'
loop="$(awk '/^installation_loop\(\)/,/^}/' "$BARBS")"
printf '%s\n' ',one,"1"' 'A,two,"2"' 'G,https://x/three.git,"3"' ',four,"4"' > "$T/list.csv"
# b OFFLINE_AT: run the loop; package OFFLINE_AT fails and the network is gone
b() {
    : > "$T/inst"; : > "$T/err"
    env PATH="$FAKE_BIN:$PATH" BARBS_USER="${BU-sam}" AEGIX_NET_WAIT=1 timeout 20 bash -c "
        set -e
        LOG_FILE=$T/l ERROR_LOG=$T/err INSTALL_LOG=$T/i PROGRAMS_CSV=$T/work.csv user_programs_to_install=$T/list.csv
        BARBS_DONE='$T/done' BARBS_LIST=$T/list.csv failed_packages=()
        log_message() { echo \"\$1\"; }; pacman() { :; }; whiptail() { :; }
        one() { echo \"\$1\" >> '$T/inst'; [ \"\$1\" != '$1' ] || { [ -e '$T/up' ] && return 1; touch '$T/down'; return 1; }; }
        official_repo_install() { one \"\$1\"; }; aur_repo_install() { one \"\$1\"; }; git_make_install() { one \"\$1\"; }; pip_install() { one \"\$1\"; }
        $rb
        net_online() { [ ! -e '$T/down' ]; }
        $loop
        trap 'echo \"failed=\$(missing_programs | grep -c .)\"' EXIT
        installation_loop; echo completed" > "$T/screen" 2>&1
    rc=$?
}
rm -f "$T/done" "$T/down"; b two
ok "stops at the first package after the internet goes" '[ $rc = 75 ] && [ "$(tail -n 1 "$T/inst")" = two ] && ! grep -q completed "$T/screen"'
ok "counts what is still missing"                      'grep -qx "failed=3" "$T/screen"'
rm -f "$T/down"; b none
ok "the next run skips what is finished"               '[ $rc = 0 ] && [ "$(tr "\n" " " < "$T/inst")" = "two https://x/three.git four " ] && grep -q completed "$T/screen"'
rm -f "$T/done"; touch "$T/up"; b two
ok "a broken package with working internet is just skipped" '[ $rc = 0 ] && grep -qx "failed=1" "$T/screen" && [ "$(wc -l < "$T/inst")" = 4 ]'
b none; ok "and tried again on the next run"           '[ "$(cat "$T/inst")" = two ]'
rm -f "$T/done"; b one
ok "a repository package gets a second try, for a short dropout" '[ "$(grep -c "^one\$" "$T/inst")" = 2 ] && [ $rc = 0 ]'
rm -f "$T/done"; b two
BU="" b none; ok "BARBS on its own never skips"        '[ "$(wc -l < "$T/inst")" = 4 ]'
ok "both scripts judge the internet the same way"      '[ "$(awk "/^is_online\(\)/,/^}/" "$INSTALL" | tail -n +2 | tr -d " \n")" = "$(awk "/^net_online\(\)/,/^}/" "$BARBS" | tail -n +2 | tr -d " \n")" ]'

# The real thing: a terminal sends Ctrl+C to the whole group, and pacman
# catches it and ends with an ordinary 130.
cat > "$T/ctrlc.sh" <<Y
set -e
BARBS_USER=sam; BARBS_DONE=$T/cdone; PROGRAMS_CSV=$T/cwork.csv; user_programs_to_install=$T/list.csv; BARBS_LIST=$T/list.csv
LOG_FILE=$T/l; ERROR_LOG=$T/err; INSTALL_LOG=$T/i; failed_packages=()
log_message() { echo "\$1"; }; pacman() { :; }
pac() { echo "\$1" >> $T/cinst; bash -c 'trap "exit 130" INT; for i in 1 2 3 4 5; do sleep 0.2; done'; }
official_repo_install() { pac "\$1"; }; aur_repo_install() { pac "\$1"; }; git_make_install() { pac "\$1"; }
$rb
net_online() { true; }; getent() { true; }
$loop
stop_on_ctrl_c
installation_loop
echo completed
Y
: > "$T/cinst"; rm -f "$T/cdone"
python3 - "$T/ctrlc.sh" > "$T/screen" 2>&1 <<'Y'
import os, pty, sys, time
pid, fd = pty.fork()
if pid == 0: os.execvp("env", ["env", "--default-signal=INT", "bash", sys.argv[1]])
time.sleep(0.6); os.write(fd, b"\x03"); out = b""
try:
    while True:
        d = os.read(fd, 4096)
        if not d: break
        out += d
except OSError: pass
print(out.decode(errors="replace")); print("rc", os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
Y
ok "Ctrl+C stops barbs.sh at once, even when pacman swallows it" 'grep -qx "rc 130" "$T/screen" && [ "$(wc -l < "$T/cinst")" = 1 ]'
ok "and barbs.sh arms that under the installer" 'grep -q "^        stop_on_ctrl_c\$" "$BARBS"'
conf="$(awk '/^configure_touchpad\(\)/,/^}/' "$BARBS" | sed "s|/etc/X11/xorg.conf.d|$T/xorg|g")"; mkdir -p "$T/xorg"
bash -c "set -e
$conf
configure_touchpad; configure_touchpad; echo twice" > "$T/screen" 2>&1
ok "the touchpad settings can be written twice" 'grep -qx twice "$T/screen" && [ -s "$T/xorg/40-libinput.conf" ]'

echo "a download that stops halfway"
# A real server that sends half a file and then nothing, and the real makepkg.
cat > "$T/half.py" <<'Y'
import socket, sys, threading, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(5); print(s.getsockname()[1], flush=True)
def serve(c):
    path = c.recv(4096).split()[1]
    c.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 200\r\n\r\n" + b"x" * (200 if b"whole" in path else 100))
    time.sleep(60)
while True: threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
Y
if command -v makepkg >/dev/null; then
    python3 "$T/half.py" > "$T/port" & HP=$!; sleep 0.5
    fn="$(awk '/^limit_downloads\(\)/,/^}/' "$BARBS")"
    env MAKEPKG_LIMITS="$T/mk.conf" bash -c "GIT_LIMITS=(); $fn
limit_downloads; echo \"\${GIT_LIMITS[*]}\"" > "$T/out"; sed -i 's/--speed-time 30/--speed-time 3 --retry 0/' "$T/mk.conf"
    dl() { rm -rf "$T/pk"; mkdir "$T/pk"; printf 'pkgname=t\npkgver=1\npkgrel=1\narch=(any)\nsource=("%s::http://127.0.0.1:%s/%s")\nsha256sums=(SKIP)\n' "$1" "$(cat "$T/port")" "$1" > "$T/pk/PKGBUILD"
        (cd "$T/pk" && env "$(cat "$T/out")" timeout 25 makepkg --verifysource --nodeps) > "$T/dl.log" 2>&1; rc=$?; }
    t0=$SECONDS; dl half; ok "gives up by itself, so the install can pause" '[ $rc != 0 ] && [ $rc != 124 ] && [ $((SECONDS - t0)) -lt 20 ]'
    dl whole; ok "an ordinary download still works" '[ $rc = 0 ] && [ "$(stat -c %s "$T/pk/whole")" = 200 ]'
    ok "every web download has the limit" '[ "$(bash -c "source $T/mk.conf; printf \"%s\n\" \"\${DLAGENTS[@]}\"" | grep -E "^https?::" | grep -c speed-limit)" = 2 ]'
    kill "$HP"
fi
ok "the limit is set only under the installer" 'grep -q "BARBS_USER:-}\" \] || limit_downloads" "$BARBS"'

echo "wired into install.sh"
ln() { grep -n -- "$1" "$INSTALL" | head -n 1 | cut -d: -f1; }
ok "base, desktop, login, finish run in order" '[ "$(ln "^install_base ")" -lt "$(ln "^artix-chroot /mnt")" ] && [ "$(ln "^artix-chroot /mnt")" -lt "$(ln "^desktop_stage /mnt")" ] && [ "$(ln "^desktop_stage /mnt")" -lt "$(ln "^enable_keyring_login\$")" ] && [ "$(ln "^enable_keyring_login\$")" -lt "$(ln "^finish_screen \"\$DESKTOP_STATE\"")" ]'
after="$(awk '/^# Set for good now/{f=1} /^# The desktop, in a stage/{f=0} f' "$INSTALL")"
p "export USERPASS=aa ROOTPASS=bb LUKS_PASS=cc
$after
artix-chroot() { env > '$T/chrootenv'; printf 'desktop=ok\nfailed=0\nsetup=ok\n' > '$T/mnt/root/barbs-status'; }
desktop_stage '$T/mnt'; env > '$T/afterenv'"
ok "the desktop run gets the one password it needs, and only for that run" 'grep -qx BARBS_PASS=aa "$T/chrootenv" && ! grep -qE "^(USERPASS|ROOTPASS|LUKS_PASS)=" "$T/chrootenv" && [ -s "$T/afterenv" ] && ! grep -qE "^(USERPASS|ROOTPASS|LUKS_PASS|BARBS_PASS)=" "$T/afterenv"'
ok "no password is ever handed to a log function" '! grep -nE "^[^#]*(note|log|warn|err|error_exit|log_message) .*(USERPASS|ROOTPASS|LUKS_PASS|BARBS_PASS|given_pass|pass1)" "$INSTALL" "$BARBS"'
login="$(awk '/^# The login settings\./{f=1} /^# Fix fstab/{f=0} f' "$INSTALL")"
conf="$T/m/etc/runit/sv/agetty-tty1/conf"; mkdir -p "${conf%/*}"
al="$(blk 'autologin helpers' "$INSTALL")"; login="${login//\/mnt/$T/m}"
# l STATE RC CONF_AFTER: the chroot returns RC and leaves CONF_AFTER behind
l() { rm -f "$conf"; p "$al
enable_keyring_login() { :; }; AUTOLOGIN=yes DESKTOP_STATE=$1 NEWUSER=sam; export AUTOLOGIN
artix-chroot() { cat > /dev/null; echo \"login-run \$AUTOLOGIN\" >> '$T/calls'; echo '$3' > '$conf'; return $2; }
$login
echo \"auto=\$AUTOLOGIN\""; }
l ok 0 'GETTY_ARGS="--noclear --autologin sam"'; ok "login settings: done once, promise kept" 'grep -qx auto=yes "$T/screen" && [ "$(grep -c login-run "$T/calls")" = 1 ]'
l ok 1 'GETTY_ARGS="--noclear"'; ok "failed twice: the closing screen will not promise the desktop" 'grep -qx auto=no "$T/screen" && [ "$(grep -c login-run "$T/calls")" = 2 ] && [ $rc = 0 ]'
l ok 0 'GETTY_ARGS="--noclear"'; ok "reported fine but not in the file: no promise either" 'grep -qx auto=no "$T/screen"'
l ok 1 'GETTY_ARGS="--autologin sam"'; ok "failed later on, but the file is set: says what will happen" 'grep -qx auto=yes "$T/screen"'
l ok 0 'GETTY_ARGS="--autologin samuel"'; ok "somebody else's login does not count" 'grep -qx auto=no "$T/screen"'
l incomplete 0 'GETTY_ARGS="--noclear"'; ok "no desktop, no automatic login" 'grep -qx auto=no "$T/screen" && grep -qx "login-run no" "$T/calls"'
fake poweroff 'true'; tui_script ''; p 'DESKTOP_SETUP=incomplete; finish_screen ok 3 sam'
ok "the closing screen names unfinished settings" 'tui_saw "Some settings are not finished"'
p 'DESKTOP_SETUP=ok; : > "$FAKE_TUI_LOG"; finish_screen ok 0 sam'; ok "and otherwise does not" '! tui_saw "Some settings are not"'
ok "files parse" 'bash -n "$INSTALL" && bash -n "$BARBS"'
finish
