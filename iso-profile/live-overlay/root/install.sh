#!/usr/bin/env bash
# Aegix/Artix installer: unified UEFI + legacy BIOS
# - Auto-detects boot mode (UEFI vs BIOS)
# - GPT + ESP for UEFI, msdos + boot for BIOS
# - Optional LUKS on root
# - btrfs root by default with subvolumes and compression
# - Aegix base (Artix-based) with runit services

set -euo pipefail
IFS=$'\n\t'

### -------------------------------
### helpers
### -------------------------------
log() { printf "\n\033[1;32m[+] %s\033[0m\n" "$*"; }
warn() { printf "\n\033[1;33m[!] %s\033[0m\n" "$*"; }
err() { printf "\n\033[1;31m[✗] %s\033[0m\n" "$*"; }
error_exit() { err "$*"; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || error_exit "missing dependency: $1"; }

# The only option is --demo. A mistyped one must not start a real install.
case "${1:-}" in
  ""|--demo) ;;
  *) echo "install.sh: unknown option: $1 (the only option is --demo)" >&2; exit 2 ;;
esac

# After "Try again" the passwords arrive in the environment. Take them out of
# it before any other program is started.
if [[ "${AEGIX_RETRY:-0}" == 1 ]]; then export -n USERPASS ROOTPASS LUKS_PASS BARBS_PASS; fi

# Where this script is, so a failed install can start it again ("Try again").
INSTALL_SELF="$(readlink -f "${BASH_SOURCE[0]:-$0}" 2>/dev/null || true)"

# Aegix colours for every installer screen (whiptail reads NEWT_COLORS): black
# background, magenta borders, cyan titles, yellow-on-orange highlights. Keep this line the
# same in install.sh, aegix-wifi and aegix-live-start (a test checks). To try
# others: docs/installer-palette.html in the AEGIX_AGENTIC notebook.
export NEWT_COLORS="${NEWT_COLORS:-root=lightgray,black window=lightgray,black border=magenta,black title=brightcyan,black textbox=lightgray,black listbox=gray,black actsellistbox=yellow,brown button=yellow,brown compactbutton=cyan,black entry=white,blue shadow=gray,black roottext=cyan,black}"

### >>> keyboard helpers (tested by tools/tests/test-install-keyboard.sh)
# The keyboard is chosen first: every password typed after this, and the disk
# password prompt at every boot, depends on it.

# True when full-screen dialogs can be used. When install.sh is fetched on its
# own onto another live system, whiptail may be missing: every dialog has a
# typed fallback.
tui_available() {
  command -v whiptail >/dev/null 2>&1 && { [ -t 0 ] || [ "${AEGIX_TUI_FORCE:-0}" = 1 ]; }
}
# whiptail draws on stdout and answers on stderr; swap them for $(...).
tui_ask() { whiptail --title "Aegix Linux" "$@" 3>&1 1>&2 2>&3; }

# console keymap | X11 layout | X11 variant | label
KEYMAP_CHOICES=(
  "us|us||English (US)"
  "uk|gb||English (UK)"
  "de-latin1|de||German"
  "fr|fr||French"
  "es|es||Spanish"
  "it|it||Italian"
  "pt-latin1|pt||Portuguese"
  "br-abnt2|br||Portuguese (Brazil)"
  "sv-latin1|se||Swedish"
  "no-latin1|no||Norwegian"
  "dk-latin1|dk||Danish"
  "fi|fi||Finnish"
  "nl|nl||Dutch"
  "pl2|pl||Polish"
  "ru|ru||Russian"
  "dvorak|us|dvorak|English (Dvorak)"
  "colemak|us|colemak|English (Colemak)"
)
KEYMAPS_DIR="${AEGIX_KEYMAPS_DIR:-/usr/share/kbd/keymaps}"
XKB_BASE_LST="${AEGIX_XKB_LST:-/usr/share/X11/xkb/rules/base.lst}"

# Console names whose prefix is a different country's X11 layout.
XKB_OVERRIDES=("la-latin1|latam" "et|ee" "et-nodeadkeys|ee")
# Layouts with no Latin letters. On their own nobody could type a command, a
# web address or a password, and dwm's shortcuts would not register. They are
# installed after a US layout, with Alt+Shift to switch.
XKB_NON_LATIN=" ru ua bg by mk gr il ge am ara ir kz kg mn rs tj th "

# keymap_to_xkb NAME: print "layout|variant|options" for the X11 desktop.
keymap_to_xkb() {
  local name="$1" entry rest prefix layout="" variant="" options=""
  for entry in "${KEYMAP_CHOICES[@]}"; do
    if [[ "${entry%%|*}" == "$name" ]]; then
      rest="${entry#*|}"
      layout="${rest%%|*}"; variant="$(cut -d'|' -f2 <<< "$rest")"
    fi
  done
  for entry in "${XKB_OVERRIDES[@]}"; do
    if [[ "${entry%%|*}" == "$name" ]]; then layout="${entry#*|}"; fi
  done
  if [[ -z "$layout" ]]; then
    # Other console keymaps: "cz-lat2" is layout "cz" when X11 knows one.
    prefix="${name%%[-0-9]*}"
    if [[ -n "$prefix" ]] && awk -v p="$prefix" '/^! layout/{f=1;next} /^!/{f=0} f&&$1==p{ok=1} END{exit !ok}' "$XKB_BASE_LST" 2>/dev/null; then
      layout="$prefix"
    else
      layout="us"
    fi
  fi
  if [[ "$XKB_NON_LATIN" == *" $layout "* ]]; then
    layout="us,$layout"; options="grp:alt_shift_toggle"
  fi
  printf '%s|%s|%s\n' "$layout" "$variant" "$options"
}

# xorg_keyboard_conf LAYOUT VARIANT [OPTIONS]: print the X11 keyboard config file.
xorg_keyboard_conf() {
  echo 'Section "InputClass"'
  echo '    Identifier "system-keyboard"'
  echo '    MatchIsKeyboard "on"'
  echo "    Option \"XkbLayout\" \"$1\""
  if [ -n "${2:-}" ]; then echo "    Option \"XkbVariant\" \"$2\""; fi
  if [ -n "${3:-}" ]; then echo "    Option \"XkbOptions\" \"$3\""; fi
  echo 'EndSection'
}

# choose_keyboard: sets KEYMAP, XKB_LAYOUT, XKB_VARIANT, XKB_OPTIONS and loads
# the keymap.
choose_keyboard() {
  local default="${KEYMAP_DEFAULT:-us}" rows entry choice rc cancels=0 all name
  if ! tui_available; then
    read -rp "Keymap [$default]: " KEYMAP || { printf '\nNo input, aborting.\n' >&2; exit 1; }
    KEYMAP="${KEYMAP:-$default}"
  else
    while :; do
      rows=()
      for entry in "${KEYMAP_CHOICES[@]}"; do rows+=("${entry%%|*}" "${entry##*|}"); done
      rows+=("more" "More...")
      rc=0
      choice="$(tui_ask --notags --default-item "$default" --ok-button "Choose" --nocancel \
        --menu -- "Choose your keyboard layout" 22 60 14 "${rows[@]}")" || rc=$?
      if [[ "$rc" != 0 || -z "$choice" ]]; then
        cancels=$((cancels + 1))
        if (( cancels >= 3 )); then
          printf '\nNo keyboard was chosen, so the installer stopped.\nTo start again, type: sh install.sh\n' >&2
          exit 1
        fi
        continue
      fi
      cancels=0
      if [[ "$choice" == "more" ]]; then
        rows=()
        all="$(find "$KEYMAPS_DIR" -name '*.map.gz' 2>/dev/null | sed 's|.*/||; s|\.map\.gz$||' | sort -u)"
        for name in $all; do rows+=("$name" "$name"); done
        rc=0
        choice="$(tui_ask --notags --ok-button "Choose" --cancel-button "Back" \
          --menu -- "All keyboard layouts" 22 60 14 "${rows[@]}")" || rc=$?
        [[ "$rc" == 0 && -n "$choice" ]] || continue
      fi
      [[ "${AEGIX_DEMO:-0}" == 1 ]] || loadkeys "$choice" >/dev/null 2>&1 || true
      tui_ask --inputbox -- "Type a few keys to check them. Press Enter when done." 10 60 >/dev/null || true
      if tui_ask --yesno -- "Did the keys look right?" 8 50; then
        KEYMAP="$choice"
        break
      fi
      default="$choice"
    done
  fi
  IFS='|' read -r XKB_LAYOUT XKB_VARIANT XKB_OPTIONS <<< "$(keymap_to_xkb "$KEYMAP")" || true
  XKB_LAYOUT="${XKB_LAYOUT:-us}"; XKB_VARIANT="${XKB_VARIANT:-}"; XKB_OPTIONS="${XKB_OPTIONS:-}"
}
### <<< keyboard helpers

### >>> network helpers (tested by tools/tests/test-install-network.sh)
# Online means a known web page comes back as itself. A network with a login
# page answers every request with its own page, and must not count as online.
# Only when the check cannot be reached at all does a plain ping decide, and
# then names must resolve too: with a dead name server every download fails.
is_online() {
  local body
  if body="$(curl -sS -m 6 http://ping.archlinux.org/nm-check.txt 2>/dev/null)"; then
    [[ "$body" == "NetworkManager is online"* ]]
    return
  fi
  ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1 || return 1
  timeout 10 getent hosts archlinux.org >/dev/null 2>&1 || timeout 10 getent hosts github.com >/dev/null 2>&1
}

# The Wi-Fi picker ships beside install.sh on the Aegix ISO. It is absent when
# install.sh was fetched on its own onto another live system.
find_wifi_helper() {
  local f
  for f in "${AEGIX_WIFI_HELPER:-}" /root/aegix-wifi "$(dirname "${BASH_SOURCE[0]:-$0}")/aegix-wifi"; do
    if [[ -n "$f" && -f "$f" ]]; then printf '%s\n' "$f"; return 0; fi
  done
  return 1
}

# cable_connected: some wired port has a live cable in it.
cable_connected() {
  local d
  for d in "${AEGIX_SYSNET:-/sys/class/net}"/*; do
    [[ -d "$d/device" && ! -d "$d/wireless" && "$(cat "$d/carrier" 2>/dev/null)" == 1 ]] && return 0
  done
  return 1
}

# ensure_online: return once the internet is reachable. Offline, it opens the
# Wi-Fi picker; it only stops the installer when the user says so.
ensure_online() {
  local helper rc use_wifi=1 waited
  while ! is_online; do
    helper="$(find_wifi_helper)" || helper=""
    if [[ -z "$helper" ]] || ! tui_available; then
      err "No internet connection detected. Plug in a cable or run nmtui, then run: sh install.sh"
      exit 1
    fi
    # A cable that was just plugged in needs a moment; do not ask about Wi-Fi yet.
    if cable_connected; then
      TERM=ansi whiptail --title "Aegix Linux" --infobox -- "A network cable is connected. Waiting for it to come online..." 7 66 1>&2 || true
      waited=$SECONDS
      while (( SECONDS - waited < ${AEGIX_NET_WAIT:-15} )); do
        is_online && return 0
        sleep 1
      done
    fi
    rc=10
    if (( use_wifi )); then
      rc=0
      bash "$helper" --installer || rc=$?
    fi
    case "$rc" in
      0) ;;
      10|11)
        # No Wi-Fi to offer (11), or the user wants a cable (10). Every pass
        # through here needs an answer, and "Stop" always gets out.
        [[ "$rc" == 11 ]] && use_wifi=0
        if ! tui_ask --yes-button "Check again" --no-button "Stop" \
            --yesno -- "Plug in a network cable, then choose Check again.

If the Wi-Fi list comes back, the cable is not working." 10 64; then
          err "No internet connection. To start again, type: sh install.sh"
          exit 1
        fi
        # A freshly plugged cable needs a moment to get an address.
        waited=0
        while ! is_online && (( waited < ${AEGIX_NET_WAIT:-15} )); do sleep 1; waited=$((waited + 1)); done
        ;;
      *)
        if ! tui_ask --yesno -- "The installer needs the internet. Try again?" 8 60; then
          err "No internet connection. To start again, type: sh install.sh"
          exit 1
        fi ;;
    esac
  done
}

# carry_wifi_profile TARGET_ROOT: copy the Wi-Fi network in use to the new
# system, so its first boot is already online. Never fatal.
carry_wifi_profile() {
  local target="$1" dest line file
  dest="$target/etc/NetworkManager/system-connections"
  while IFS= read -r line; do
    [[ "${line%%:*}" == "802-11-wireless" ]] || continue
    file="${line#*:}"; file="${file//\\:/:}"
    if [[ -r "$file" ]] && mkdir -p "$dest" && chmod 700 "$dest" \
       && grep -v '^interface-name=' "$file" > "$dest/${file##*/}" \
       && chmod 600 "$dest/${file##*/}"; then
      chown root:root "$dest/${file##*/}" 2>/dev/null || true
    else
      warn "Could not copy the Wi-Fi settings; join Wi-Fi again after the first boot."
    fi
  done < <(nmcli -t -f TYPE,FILENAME con show --active 2>/dev/null || true)
  return 0
}
### <<< network helpers

### >>> clock helpers (tested by tools/tests/test-install-clock.sh)
# set_clock: many computers have a wrong hardware clock, and nothing on the live
# USB corrects it. Ask a web server for the time and set it when it is more than
# half a minute off; step 3 then stores it in the hardware clock. The plain http
# address is for a clock so wrong that certificates are refused. Never fatal.
set_clock() {
  local url there now off
  for url in https://www.google.com https://archlinux.org http://ping.archlinux.org/nm-check.txt; do
    there="$(curl -sI -m 8 "$url" 2>/dev/null | tr -d '\r' | sed -n 's/^[Dd]ate: *//p' | head -n 1)" || true
    [[ -n "$there" ]] && there="$(date -d "$there" +%s 2>/dev/null)" || continue
    # A time before this installer was written is no time at all.
    [[ "$there" =~ ^[0-9]+$ ]] && (( there > 1798700000 )) || continue
    now="$(date +%s)"; off=$((there - now))
    if (( off > 30 || off < -30 )); then
      date -s "@$there" >/dev/null 2>&1 || return 0
      note "the clock was off by $off seconds; set to $(date -u '+%F %T') UTC"
    fi
    return 0
  done
  return 0
}

# clock_when_online FILE: a NetworkManager hook for the new system.
clock_when_online() {
  mkdir -p "$(dirname "$1")"
  cat > "$1" << 'HOOK'
#!/bin/sh
# Set the clock as soon as there is a network. openntpd corrects a wrong clock
# only in its first seconds; on Wi-Fi it starts before the network does, misses
# that moment, and would then need months. So start it again, once online, for
# as long as the clock is not right.
[ "$2" = up ] && [ "$1" != lo ] || exit 0
command -v ntpctl >/dev/null 2>&1 || exit 0
ntpctl -s status 2>/dev/null | grep -q 'clock synced' && exit 0
exec sv restart openntpd >/dev/null 2>&1
HOOK
  chmod 755 "$1"
}
### <<< clock helpers

### >>> disk prompt helper (tested by tools/tests/test-install-prompts.sh)
# choose_disk VAR DISK...: ask which of the listed disks to erase, and for a
# typed YES. A slip (Enter alone, a typo, a partition name, "yes") asks again:
# nothing is erased and the installer does not quit. Only end of input stops it.
choose_disk() {
  local __var="$1" __name __really __d __ok; shift
  while :; do
    IFS= read -rp "Enter target disk (e.g., /dev/nvme0n1): " __name \
      || { printf '\nNo input, aborting. Nothing was erased.\n' >&2; exit 1; }
    __name="${__name#"${__name%%[![:space:]]*}"}"; __name="${__name%"${__name##*[![:space:]]}"}"
    __ok=0
    for __d in "$@"; do [[ "$__d" == "$__name" ]] && __ok=1; done
    if (( ! __ok )); then
      echo "Type one of the disk names listed above, exactly, for example: $1" >&2
      continue
    fi
    warn "THIS WILL WIPE $__name completely."
    IFS= read -rp "Type YES in capitals to confirm, or press Enter to choose again: " __really \
      || { printf '\nNo input, aborting. Nothing was erased.\n' >&2; exit 1; }
    [[ "$__really" == "YES" ]] && break
    echo "Nothing was erased." >&2
  done
  printf -v "$__var" '%s' "$__name"
}
### <<< disk prompt helper

### >>> prompt helpers (tested by tools/tests/test-install-prompts.sh)
# Every answer is validated HERE, before the disk is touched. Bad answers used
# to be accepted and only fail at the very end, inside the chroot (useradd,
# chpasswd), after the disk had already been wiped.
# Helpers prompt on stderr (like read -p) and abort cleanly on end of input.

# Groups the new user joins; used by useradd in the chroot below.
NEWUSER_GROUPS="wheel,audio,video,storage,lp,network"

_prompt_eof() { printf '\nNo input, aborting.\n' >&2; exit 1; }

# prompt_username VAR DEFAULT: a name useradd will accept and that does not
# collide with root, a system account/group, or a group the user joins.
# check_username NAME: succeed when the name is usable; otherwise print why.
check_username() {
  # C locale for the checks: in en_US.UTF-8 (the live USB) a range like [a-z]
  # follows dictionary order and would let accented or capital letters in.
  local __name="$1" __g LC_ALL=C
  if [[ ! "$__name" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
    echo "Use lowercase letters, digits, '_' or '-', starting with a letter or '_'."
    return 1
  fi
  if (( ${#__name} > 32 )); then
    echo "Usernames can be at most 32 characters."
    return 1
  fi
  if [[ "$__name" == root || ",$NEWUSER_GROUPS," == *",$__name,"* ]] \
     || { __g=$(getent passwd "$__name" | cut -d: -f3) && (( __g < 1000 )); } \
     || { __g=$(getent group  "$__name" | cut -d: -f3) && (( __g < 1000 )); }; then
    echo "'$__name' is already a system account or group, pick another."
    return 1
  fi
  return 0
}

# check_hostname NAME: succeed when the name is usable; otherwise print why.
check_hostname() {
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] && return 0
  echo "Use letters, digits and '-' (1 to 63 chars, not starting or ending with '-')."
  return 1
}

prompt_username() {
  local __var="$1" __default="$2" __name
  while :; do
    IFS= read -rp "Username to create [$__default]: " __name || _prompt_eof
    __name=${__name:-$__default}
    check_username "$__name" >&2 && break
  done
  printf -v "$__var" '%s' "$__name"
}

# prompt_hostname VAR DEFAULT: a single RFC 1123 label (letters, digits,
# hyphens; 1 to 63 chars; no leading or trailing hyphen).
prompt_hostname() {
  local __var="$1" __default="$2" __host
  while :; do
    IFS= read -rp "Hostname [$__default]: " __host || _prompt_eof
    __host=${__host:-$__default}
    check_hostname "$__host" >&2 && break
  done
  printf -v "$__var" '%s' "$__host"
}

# prompt_password VAR "Label": ask until the answer is non-empty and typed the
# same twice (a mistyped, unconfirmed password locks you out just as badly).
prompt_password() {
  local __var="$1" __label="$2" __pw __pw2
  while :; do
    IFS= read -rsp "$__label: " __pw || _prompt_eof; echo >&2
    if [[ -z "$__pw" ]]; then
      echo "Password cannot be empty, try again." >&2
      continue
    fi
    IFS= read -rsp "Confirm $__label: " __pw2 || _prompt_eof; echo >&2
    [[ "$__pw" == "$__pw2" ]] && break
    echo "Passwords do not match, try again." >&2
  done
  printf -v "$__var" '%s' "$__pw"
}
### <<< prompt helpers

### >>> guided questions (tested by tools/tests/test-install-guided.sh)
# The questions as full-screen steps: disk, name, password, computer name,
# time zone, then a review. Nothing is erased until the last "Erase and
# install". Back (or Escape) always returns to the step before.
ZONEINFO_DIR="${AEGIX_ZONEINFO:-/usr/share/zoneinfo}"
PASSWORD_MODE="${PASSWORD_MODE:-one}"
# yes: after the disk password, go straight to the desktop. no: ask to log in.
AUTOLOGIN="${AUTOLOGIN:-yes}"
GQ_HOST="${GQ_HOST:-aegix}"
DISK_LABEL="${DISK_LABEL:-}"
DISK_SHORT="${DISK_SHORT:-}"
DISK_ID="${DISK_ID:-}"
# The disks earlier tries had started on, one per line, without the plug-in
# counter: a replugged disk is still the disk that was erased.
ERASED_IDS="${ERASED_IDS:-}"
mark_erased() { ERASED_IDS+="${DISK_ID% SEQ=*}"$'\n'; }
was_erased() { [[ -n "$DISK_ID" ]] && grep -qxF -- "${DISK_ID% SEQ=*}" <<< "$ERASED_IDS"; }

gq() { local t="$1"; shift; whiptail --backtitle "Aegix Linux installer" --title "$t" "$@" 3>&1 1>&2 2>&3; }
gq_msg() { whiptail --backtitle "Aegix Linux installer" --title "$1" --msgbox -- "$2" 13 70 1>&2; }

human_size() { awk -v b="$1" 'BEGIN { if (b >= 1e12) printf "%.1f TB", b / 1e12; else printf "%d GB", b / 1e9 }'; }

# list_disks: one line per disk Aegix can be installed on, as
#   name|size|kind|model|what is on it
# Never listed: the USB stick this installer started from, anything under
# 20 GB, and things that are not disks.
list_disks() {
  local line name bytes tran rm model type parts kind contents id
  if [[ "${AEGIX_DEMO:-0}" == 1 ]]; then
    printf '%s\n' '/dev/nvme0n1|512 GB|Internal drive|SAMSUNG MZVLB512|has Windows on it|demo' \
                  '/dev/sdb|1.0 TB|USB drive|Portable SSD|has files on it|demo'
    return 0
  fi
  while IFS= read -r line; do
    [[ "$line" =~ NAME=\"([^\"]*)\"\ SIZE=\"([^\"]*)\"\ TRAN=\"([^\"]*)\"\ RM=\"([^\"]*)\"\ MODEL=\"([^\"]*)\"\ TYPE=\"([^\"]*)\" ]] || continue
    name="${BASH_REMATCH[1]}"; bytes="${BASH_REMATCH[2]}"; tran="${BASH_REMATCH[3]}"
    rm="${BASH_REMATCH[4]}"; model="${BASH_REMATCH[5]}"; type="${BASH_REMATCH[6]}"
    [[ "$type" == "disk" ]] || continue
    [[ "$bytes" =~ ^[0-9]+$ ]] && (( bytes >= 20000000000 )) || continue
    # The identity must describe the very disk on this line of the list.
    id="$(disk_id "$name")"
    [[ "$id" == "SIZE=\"$bytes\" MODEL=\"$model\" "* ]] || continue
    parts="$(lsblk -nr -o FSTYPE,MOUNTPOINT "$name" 2>/dev/null || true)"
    case "$parts" in *iso9660*|*/run/artix/bootmnt*|*/run/archiso*) continue ;; esac
    kind="Internal drive"
    if [[ "$tran" == "usb" || "$rm" == "1" ]]; then kind="USB drive"; fi
    if [[ "$tran" == "mmc" || "$name" == *mmcblk* ]]; then kind="SD card"; fi
    contents="has files on it"
    case "$parts" in
      *ntfs*) contents="has Windows on it" ;;
      *crypto_LUKS*|*btrfs*|*ext4*|*ext3*|*xfs*|*f2fs*|*LVM2_member*) contents="has Linux on it" ;;
    esac
    [[ -n "${parts//[[:space:]]/}" ]] || contents="empty"
    model="${model#"${model%%[![:space:]]*}"}"; model="${model%"${model##*[![:space:]]}"}"
    printf '%s|%s|%s|%s|%s|%s\n' "$name" "$(human_size "$bytes")" "$kind" "${model//|/ }" "$contents" "$id"
  done < <(lsblk -dpnb -P -o NAME,SIZE,TRAN,RM,MODEL,TYPE 2>/dev/null || true)
}

# disk_id DEVICE: what makes this disk itself, whatever name it gets: size,
# model, serial number, WWN, and the kernel's own counter, which goes up each
# time a disk is plugged in. Empty when the disk cannot be read.
disk_id() {
  local id seq
  id="$(lsblk -dbnP -o SIZE,MODEL,SERIAL,WWN "$1" 2>/dev/null)" || return 0
  [[ -n "$id" ]] || return 0
  seq="$(cat "${AEGIX_SYSBLOCK:-/sys/class/block}/${1##*/}/diskseq" 2>/dev/null || true)"
  # An old kernel has no counter. Then a serial number or WWN must do; with
  # neither, two disks of one model could not be told apart.
  [[ -n "$seq" || "$id" != *' SERIAL="" WWN=""' ]] || return 0
  printf '%s SEQ=%s\n' "$id" "$seq"
}

# same_disk: the chosen name still belongs to the disk that was chosen. A
# replugged or failing disk can give its name to another one. Not knowing
# counts as no.
# same_disk [DEVICE ID]: by default the chosen disk.
same_disk() {
  local dev="${selected_device:-}" id="${DISK_ID:-}"
  if (( $# )); then dev="$1"; id="$2"; fi
  [[ -n "$id" && "$(disk_id "$dev")" == "$id" ]]
}
check_same_disk() {
  same_disk || error_exit "$selected_device is not the disk that was chosen any more, so the installer stopped."
}

pick_disk() {
  local rows line name size kind model contents id choice rc all
  while :; do
    all="$(list_disks)"
    if [[ -z "$all" ]]; then
      gq_msg "No disk found" "No disk that Aegix can be installed on was found.

Disks smaller than 20 GB, and the USB stick you started from, are not offered."
      err "No disk to install on. To start again, type: sh install.sh"
      exit 1
    fi
    rows=(); rc=0
    while IFS='|' read -r name size kind model contents id; do
      rows+=("$name" "$(printf '%-14s %7s  %-20s %s' "$kind" "$size" "${model:0:20}" "$contents")")
    done <<< "$all"
    choice="$(gq "Where to install" --notags --default-item "${selected_device:-}" --ok-button "Choose" --cancel-button "Back" \
      --menu -- "Choose the disk to install Aegix on.
Everything on it will be erased, but only after you confirm at the end." 16 76 6 "${rows[@]}")" || rc=$?
    [[ "$rc" == 0 && -n "$choice" ]] || return 1
    # The identity comes from the same list the person read, so what the next
    # screens call this disk and what gets erased cannot be two disks. The
    # disk chosen before stays chosen until this one has passed.
    while IFS='|' read -r name size kind model contents id; do
      if [[ "$name" == "$choice" ]] && { [[ "${AEGIX_DEMO:-0}" == 1 ]] || same_disk "$name" "$id"; }; then
        selected_device="$name"; DISK_ID="$id"
        DISK_LABEL="$size ${model:-disk} ($kind, $name)"
        DISK_SHORT="$size ${model:-disk}"
        return 0
      fi
    done <<< "$all"
    gq_msg "The disks changed" "A disk was plugged in or removed while the list was open.

Please choose again."
  done
}

ask_username() {
  local name rc why note=""
  while :; do
    rc=0
    name="$(gq "Your username" --cancel-button "Back" --inputbox -- "${note}Choose a username: the name you log in with.
Lowercase letters and digits, for example: sam" 12 64 "${NEWUSER:-aegix}")" || rc=$?
    [[ "$rc" == 0 ]] || return 1
    if why="$(check_username "$name")"; then NEWUSER="$name"; return 0; fi
    note="$why

"
  done
}

# us_keyboard_only TEXT: true when every character is one a US keyboard types
# (space to tilde). Checked in the C locale: in en_US.UTF-8, the live USB's
# setting, that range means something else and refused ordinary passwords.
us_keyboard_only() {
  local LC_ALL=C
  [[ "$1" =~ ^[\ -~]*$ ]]
}

# ask_secret TITLE TEXT: ask for a password twice; prints it. Returns 1 on Back.
# It must be typeable at the boot screen, which only knows a US keyboard's
# characters until the system has started.
ask_secret() {
  local title="$1" text="$2" pw pw2 rc note=""
  while :; do
    rc=0
    pw="$(gq "$title" --cancel-button "Back" --passwordbox -- "${note}${text}" 16 66)" || rc=$?
    [[ "$rc" == 0 ]] || return 1
    if [[ -z "$pw" ]]; then note="The password cannot be empty.

"; continue; fi
    if ! us_keyboard_only "$pw"; then note="Use only letters, digits and symbols found on a US keyboard, so it can always be typed when the computer starts.

"; continue; fi
    rc=0
    pw2="$(gq "$title" --cancel-button "Back" --passwordbox -- "Type it once more, to be sure." 10 66)" || rc=$?
    [[ "$rc" == 0 ]] || return 1
    if [[ "$pw" == "$pw2" ]]; then printf '%s' "$pw"; return 0; fi
    note="The two passwords did not match. Try again.

"
  done
}

ask_passwords() {
  local one u r d
  if [[ "$PASSWORD_MODE" == "one" ]]; then
    one="$(ask_secret "Your password" "Choose one password for everything:

  * logging in
  * admin tasks
  * it unlocks your encrypted disk each time
    the computer starts")" || return 1
    USERPASS="$one"; ROOTPASS="$one"; LUKS_PASS="$one"
    return 0
  fi
  u="$(ask_secret "Login password" "Password for logging in as ${NEWUSER:-you}.")" || return 1
  r="$(ask_secret "Admin password" "Password for admin tasks (the root account).")" || return 1
  d="$(ask_secret "Disk password" "Disk password: it unlocks your encrypted disk each time the computer starts.")" || return 1
  USERPASS="$u"; ROOTPASS="$r"; LUKS_PASS="$d"
}

ask_hostname() {
  local name rc why note=""
  while :; do
    rc=0
    name="$(gq "Computer name" --cancel-button "Back" --inputbox -- "${note}A name for this computer. Other devices on your
network see it. Press Enter to keep the suggestion." 12 64 "$GQ_HOST")" || rc=$?
    [[ "$rc" == 0 ]] || return 1
    if why="$(check_hostname "$name")"; then GQ_HOST="$name"; return 0; fi
    note="$why

"
  done
}

ask_timezone() {
  local rows=() r region city rc current="${HOST_TZ:-${HOST_TZ_DEFAULT:-America/New_York}}" cities
  for r in Africa America Antarctica Asia Atlantic Australia Europe Indian Pacific; do
    if [[ -d "$ZONEINFO_DIR/$r" ]]; then rows+=("$r" "$r"); fi
  done
  if [[ -e "$ZONEINFO_DIR/UTC" ]]; then rows+=("UTC" "UTC (no local time zone)"); fi
  while :; do
    rc=0
    region="$(gq "Time zone" --notags --default-item "${current%%/*}" --ok-button "Choose" --cancel-button "Back" \
      --menu -- "Which part of the world are you in?" 18 60 10 "${rows[@]}")" || rc=$?
    [[ "$rc" == 0 && -n "$region" ]] || return 1
    if [[ "$region" == "UTC" ]]; then HOST_TZ="UTC"; return 0; fi
    cities="$(find "$ZONEINFO_DIR/$region" -type f 2>/dev/null | sed "s|^$ZONEINFO_DIR/$region/||" | sort)"
    local crow=()
    for city in $cities; do crow+=("$city" "${city//_/ }"); done
    rc=0
    city="$(gq "Time zone" --notags --default-item "${current#*/}" --ok-button "Choose" --cancel-button "Back" \
      --menu -- "Pick the city nearest to you in $region." 20 60 12 "${crow[@]}")" || rc=$?
    if [[ "$rc" == 0 && -n "$city" ]]; then HOST_TZ="$region/$city"; return 0; fi
  done
}

# review: one screen with every choice and two buttons: Install, or Change
# something (which lists the choices). Returns 0 to install, 1 to go back a step.
review() {
  local rc pwtext starttext erased
  while :; do
    pwtext="one for everything"; [[ "$PASSWORD_MODE" == "one" ]] || pwtext="separate passwords"
    starttext="disk password, then your desktop"; [[ "$AUTOLOGIN" == "yes" ]] || starttext="disk password, then log in"
    erased="Nothing is erased yet."
    if was_erased; then erased="An earlier try may have erased this disk. It will be erased again."; fi
    rc=0
    gq "Ready to install" --yes-button "Install" --no-button "Change something" --yesno -- "Aegix will be installed like this:

  Disk           $DISK_SHORT
  Username       $NEWUSER
  Password       $pwtext
  Computer name  $GQ_HOST
  Time zone      $HOST_TZ
  Keyboard       ${KEYMAP:-us}
  Starting up    $starttext

$erased" 18 72 || rc=$?
    case "$rc" in
      0)
        if [[ "${AEGIX_DEMO:-0}" != 1 ]] && ! same_disk; then
          gq_msg "The disks changed" "The disk you chose is not there any more, or another disk has
taken its place. Please choose again."
          pick_disk || true
          continue
        fi
        if gq "Last check" --defaultno --yes-button "Erase and install" --no-button "Go back" --yesno -- "Everything on

  $DISK_LABEL

will be erased. This cannot be undone." 13 70; then
          return 0
        fi ;;
      1) change_something ;;
      *) return 1 ;;   # Escape: back to the step before
    esac
  done
}

# change_something: pick one choice to change, then return to the summary.
change_something() {
  local choice rc=0 mode oldmode
  choice="$(gq "Change something" --notags --ok-button "Change" --cancel-button "Done" \
    --menu -- "What do you want to change?" 17 60 7 \
    disk     "The disk to install on" \
    user     "Your username" \
    password "Your password" \
    host     "The computer's name" \
    tz       "The time zone" \
    keyboard "The keyboard layout" \
    startup  "What happens when the computer starts")" || rc=$?
  [[ "$rc" == 0 && -n "$choice" ]] || return 0
  case "$choice" in
    disk) pick_disk || true ;;
    user) ask_username || true ;;
    host) ask_hostname || true ;;
    tz) ask_timezone || true ;;
    keyboard) choose_keyboard ;;
    startup)
      rc=0
      mode="$(gq "Starting up" --notags --default-item "$AUTOLOGIN" --cancel-button "Back" --menu -- "Every time you turn the computer on, it asks for your
disk password. What should happen after that?" 13 70 2 \
        yes "Go straight to my desktop" \
        no  "Ask for my password again, to log in")" || rc=$?
      if [[ "$rc" == 0 && ( "$mode" == "yes" || "$mode" == "no" ) ]]; then AUTOLOGIN="$mode"; fi ;;
    password)
      rc=0
      mode="$(gq "Password" --notags --default-item "$PASSWORD_MODE" --cancel-button "Back" --menu -- "How many passwords?" 12 70 2 \
        one "One password for everything (simplest)" \
        separate "Separate passwords for login, admin and disk")" || rc=$?
      if [[ "$rc" == 0 && -n "$mode" ]]; then
        oldmode="$PASSWORD_MODE"
        PASSWORD_MODE="$mode"
        if ask_passwords; then
          # A separate login password is only worth having if it is asked for.
          if [[ "$mode" != "$oldmode" ]]; then
            if [[ "$mode" == "separate" ]]; then AUTOLOGIN=no; else AUTOLOGIN=yes; fi
          fi
        else
          PASSWORD_MODE="$oldmode"   # backed out: nothing changed
        fi
      fi ;;
  esac
  return 0
}

# guided_questions: run the steps in order; sets selected_device, NEWUSER,
# USERPASS, ROOTPASS, LUKS_PASS, HOSTNAME and HOST_TZ.
guided_questions() {
  local steps=(pick_disk ask_username ask_passwords ask_hostname ask_timezone review) i=0 rc erased
  NEWUSER="${NEWUSER:-}"; HOST_TZ="${HOST_TZ:-}"; selected_device="${selected_device:-}"
  # "Try again" after a failure: the answers are all here (see retry_install),
  # so open on the summary, unless the disk is no longer the same one.
  if [[ "${AEGIX_RETRY:-0}" == 1 && -n "$selected_device" && -n "$NEWUSER" && -n "${LUKS_PASS:-}" ]]; then
    if [[ -n "$DISK_ID" ]] && same_disk; then
      i=$((${#steps[@]} - 1))
    else
      gq_msg "Check the disk" "The disk you chose is not there any more, or another disk has
taken its place.

Please choose the disk again. Your other answers are kept."
      selected_device=""; DISK_ID=""
      if pick_disk; then i=$((${#steps[@]} - 1)); fi
    fi
  fi
  while (( i < ${#steps[@]} )); do
    rc=0
    "${steps[$i]}" || rc=$?
    if (( rc == 0 )); then i=$((i + 1)); continue; fi
    if (( i > 0 )); then i=$((i - 1)); continue; fi
    # Back on the first step: leave only if the user says so. Escape or no
    # answer at all also leaves, so this can never spin.
    rc=0; erased="Nothing has been changed on this computer."
    if [[ -n "$ERASED_IDS" ]]; then erased="An earlier try may have erased the disk chosen then."; fi
    gq "Aegix Linux" --defaultno --yes-button "Leave" --no-button "Stay" --yesno -- "Leave the installer?

$erased" 10 60 || rc=$?
    if (( rc != 1 )); then
      err "You left the installer. $erased To start again, type: sh install.sh"
      exit 1
    fi
  done
  HOSTNAME="$GQ_HOST"
}
### <<< guided questions

### >>> finish helpers (tested by tools/tests/test-install-finish.sh)
INSTALL_NOTES="${AEGIX_INSTALL_NOTES:-/root/aegix-install.log}"
# note TEXT: record a technical step in the log without showing it.
note() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$INSTALL_NOTES" 2>/dev/null || true; }

# read_desktop_status FILE: sets DESKTOP_STATE, DESKTOP_SETUP (ok|incomplete)
# and DESKTOP_FAILED from what barbs.sh reported. No file means it never finished.
read_desktop_status() {
  DESKTOP_STATE=incomplete; DESKTOP_FAILED=0; DESKTOP_SETUP=incomplete
  [[ -r "$1" ]] || return 0
  [[ "$(sed -n 's/^setup=//p' "$1" | head -n 1)" == "ok" ]] && DESKTOP_SETUP=ok
  [[ "$(sed -n 's/^desktop=//p' "$1" | head -n 1)" == "ok" ]] && DESKTOP_STATE=ok
  DESKTOP_FAILED="$(sed -n 's/^failed=//p' "$1" | head -n 1 | tr -cd '0-9')"
  DESKTOP_FAILED="${DESKTOP_FAILED:-0}"
  return 0
}

# finish_screen DESKTOP FAILED USERNAME: the last thing the user sees.
# Returns 1 when the desktop is not usable (and then does not power off).
finish_screen() {
  local state="$1" failed="${2:-0}" user="$3" title body
  local after="you log in as: $user"
  if [[ "${AUTOLOGIN:-no}" == "yes" ]]; then after="your desktop opens. Your username is: $user"; fi
  if [[ "$state" == "ok" ]]; then
    title="Aegix Linux is installed!"
    body="$(printf '%s\n' \
      '1. Press Enter. Your computer will turn off.' \
      '2. When it is fully off, unplug the USB stick.' \
      '3. Turn it back on and enjoy your new system.' \
      '' \
      'First it will ask for your disk password, then' \
      "$after" \
      '' \
      'Three keys to try first (Super is the Windows key):' \
      '  Super + Enter   open a terminal' \
      '  Super + D       start a program by name' \
      '  Super + F1      the built-in guide')"
    if (( failed > 0 )); then
      body+="$(printf '\n%s' \
      '' \
      'Some extra programs could not be installed.' \
      'The list is in /root/barbs-errors.log on your' \
      'new system.')"
    fi
    if [[ "${DESKTOP_SETUP:-ok}" != "ok" ]]; then
      body+="$(printf '\n%s' \
      '' \
      'Some settings are not finished, such as Bluetooth.')"
    fi
  else
    title="The desktop setup did not finish"
    body="$(printf '%s\n' \
      'The base system is installed, but the Aegix desktop is not ready.' \
      '' \
      'The details are in /root/aegix-install.log here, and in' \
      '/root/barbs-errors.log on the new system.' \
      '' \
      'Press Enter to go to the command line.')"
  fi

  # A sound, for whoever walked away during the long part.
  if [[ "$state" == "ok" ]]; then printf '\a'; sleep 0.3; printf '\a'; sleep 0.3; printf '\a'; fi

  if tui_available; then
    if [[ "$state" == "ok" ]]; then
      whiptail --title "$title" --ok-button "Turn off now" --msgbox -- "$body" 23 64 || true
    else
      whiptail --title "$title" --msgbox -- "$body" 14 72 || true
    fi
  else
    printf '\n%s\n\n%s\n' "$title" "$body"
    if [[ "$state" == "ok" ]]; then
      printf '\n%s\n' "Type poweroff and press Enter."
      return 0
    fi
  fi
  [[ "$state" == "ok" ]] || return 1
  if [[ "${AEGIX_DEMO:-0}" == 1 ]]; then
    echo "demo: would power off"
  else
    poweroff
  fi
}
### <<< finish helpers

### >>> progress helpers (tested by tools/tests/test-install-friendly.sh)
# Once the questions are answered, the technical output (partitioning, package
# downloads, ...) goes to the log and the screen shows one calm box per step.
# If anything fails, a box says in which step and shows the end of the log.
QUIET=0
CURRENT_STAGE=""
TICKER_PID=""
STAGE_TOTAL=4
INSTALL_SELF="${INSTALL_SELF:-}"
POWER_DIR="${AEGIX_POWER_DIR:-/sys/class/power_supply}"

# battery_warning: a laptop on battery may not last a 20 to 60 minute install.
battery_warning() {
  local b cap
  tui_available || return 0
  for b in "$POWER_DIR"/*; do
    [[ -r "$b/status" ]] || continue
    # Batteries are usually BAT0, BAT1; some machines name them otherwise.
    [[ "${b##*/}" == BAT* || "$(cat "$b/type" 2>/dev/null)" == "Battery" ]] || continue
    [[ "$(cat "$b/status")" == "Discharging" ]] || continue
    cap="$(cat "$b/capacity" 2>/dev/null || true)"
    whiptail --backtitle "Aegix Linux installer" --title "Running on battery" --ok-button "Continue" --msgbox -- \
"This laptop is running on battery${cap:+ (${cap}% left)}.

The install takes 20 to 60 minutes. Plug it in now if you can,
then press Enter." 12 68 || true
    return 0
  done
  return 0
}

# box_term: the terminal type to draw a box that must STAY on screen. Outside
# the Linux console (ssh, a terminal window), whiptail switches to an alternate
# screen and the box vanishes the moment it is drawn; "ansi" has no such screen.
box_term() { if [[ "${TERM:-}" == "linux" ]]; then echo linux; else echo ansi; fi; }

stage_box() {
  TERM="$(box_term)" whiptail --backtitle "Aegix Linux installer" --title "$( [[ "$1" == paused ]] && echo "Paused" || echo "Step $1 of $STAGE_TOTAL" )" --infobox -- "$2" 10 68 >&3 2>/dev/null || true
}

# release_target: let go of the disk being installed to. Needed after a failed
# attempt, or the next attempt fails at once because the disk is still in use.
release_target() {
  umount -R /mnt 2>/dev/null || true
  cryptsetup close "${ROOT_MAPPER_NAME:-cryptroot}" 2>/dev/null || true
  return 0
}

# check_released: say so plainly when an earlier attempt still holds the disk.
check_released() {
  if mountpoint -q /mnt || [[ -e "/dev/mapper/${ROOT_MAPPER_NAME:-cryptroot}" ]]; then
    error_exit "An earlier try is still using the disk. Restart the computer and start again."
  fi
}

ticker_stop() {
  if [[ -n "$TICKER_PID" ]]; then
    kill "$TICKER_PID" 2>/dev/null || true
    wait "$TICKER_PID" 2>/dev/null || true
    TICKER_PID=""
  fi
  return 0
}

# A long step redraws its box with the time spent, so it never looks stuck.
ticker_start() {
  local n="$1" text="$2" every="${AEGIX_TICK:-10}" start e
  (
    start=$SECONDS
    while :; do
      sleep "$every"
      e=$((SECONDS - start))
      stage_box "$n" "$text

Working for $((e / 60)) min $((e % 60)) s. This is the slow part.
It has not stopped."
    done
  ) &
  TICKER_PID=$!
}

# stage N TEXT [tick]: say which step is running.
stage() {
  ticker_stop
  CURRENT_STAGE="$2"
  note "step $1 of $STAGE_TOTAL: $2"
  if (( QUIET )); then
    stage_box "$1" "$2

You do not need to do anything."
    if [[ "${3:-}" == "tick" ]]; then ticker_start "$1" "$2"; fi
  else
    log "$2..."
  fi
  return 0
}

# on_screen COMMAND...: run something the person must see and answer, while
# the technical output is going to the log.
on_screen() { if (( QUIET )); then "$@" 1>&3 2>&4; else "$@"; fi; }

clean_log() { sed 's/\x1b\[[0-9;]*m//g; s/\r/\n/g' "$INSTALL_NOTES" 2>/dev/null | grep -v '^[[:space:]]*$' || true; }

# likely_cause: a plain sentence about what probably went wrong, or nothing.
likely_cause() {
  if declare -F is_online >/dev/null && ! is_online; then
    echo "The internet connection seems to be down."
  elif clean_log | tail -n 40 | grep -qiE 'input/output error|I/O error|no space left|read-only file system'; then
    echo "There may be a problem with the disk."
  fi
}

# failure_menu TITLE TEXT RETRY(yes|no) [LEAVE_LABEL]: returns 0 for Try again,
# 1 when the person chose LEAVE_LABEL, 2 when nobody chose anything (Escape, a
# dialog that failed, or no dialogs at all).
failure_menu() {
  local title="$1" text="$2" retry="$3" leave="${4:-Command line}" rows=() choice rc cause tmp cancels=0
  tui_available || return 2
  cause="$(likely_cause)"
  if [[ "$retry" == "yes" ]]; then rows+=(retry "Try again"); fi
  rows+=(log "View log" shell "$leave")
  while :; do
    rc=0
    choice="$(whiptail --backtitle "Aegix Linux installer" --title "$title" --notags --ok-button "Choose" --nocancel \
      --menu -- "$text${cause:+
$cause}

The last lines of the log:

$(clean_log | tail -n 4 | cut -c1-68)

The full log is $INSTALL_NOTES" 23 76 3 "${rows[@]}" 3>&1 1>&2 2>&3)" || rc=$?
    if [[ "$rc" != 0 ]]; then
      cancels=$((cancels + 1))
      (( cancels < 3 )) || return 2
      continue
    fi
    case "$choice" in
      retry) return 0 ;;
      log)
        tmp="$(mktemp)"; clean_log | tail -n 400 > "$tmp"
        whiptail --backtitle "Aegix Linux installer" --title "Install log (arrows scroll; Tab, then Enter, to go back)" --scrolltext --textbox -- "$tmp" 23 78 || true
        rm -f "$tmp" ;;
      shell) return 1 ;;
      *) return 2 ;;
    esac
  done
}

# retry_install: start this script again with the answers kept. It opens on the
# summary, where they can be changed. Used while nothing worth keeping is on
# the disk; the passwords travel in the environment, which only root can read.
retry_install() {
  export AEGIX_RETRY=1 selected_device DISK_LABEL DISK_SHORT DISK_ID ERASED_IDS NEWUSER USERPASS ROOTPASS LUKS_PASS
  export GQ_HOST HOST_TZ PASSWORD_MODE AUTOLOGIN KEYMAP XKB_LAYOUT XKB_VARIANT XKB_OPTIONS
  cd /
  exec bash "$INSTALL_SELF"
}

# pause_for_internet: wait a little for a dropped connection, then open the
# Wi-Fi step. Returns 1 when the person chose to stop there.
pause_for_internet() {
  local start=$SECONDS rc=0
  ticker_stop
  note "the internet connection was lost; paused"
  while ! is_online && (( SECONDS - start < ${AEGIX_NET_WAIT:-15} )); do
    if (( QUIET )); then stage_box 'paused' "The internet connection dropped.

Waiting for it to come back..."; fi
    sleep 1
  done
  # In a subshell: choosing "Stop" in there must not end the installer.
  ( trap - EXIT; on_screen ensure_online ) || rc=$?
  if (( rc == 0 )); then note "back online; carrying on"; return 0; fi
  return 1
}

# setup_files_ok DIR: barbs.sh and the program list are there and complete.
setup_files_ok() {
  [[ "$(tail -n 1 "$1/barbs.sh" 2>/dev/null)" == "main" ]] && bash -n "$1/barbs.sh" 2>/dev/null \
    && [[ -s "$1/aegix-programs.csv" && -z "$(tail -c 1 "$1/aegix-programs.csv")" ]] \
    && grep -q '/dwm' "$1/aegix-programs.csv" && ! grep -qi '<html' "$1/aegix-programs.csv"
}

# install_base TARGET PACKAGE...: the base system, pausing when the internet
# goes. After five pauses the connection is not worth waiting for: the menu.
install_base() {
  local target="$1" tries=0 pauses=0
  shift
  until basestrap "$target" "$@"; do
    if is_online; then
      # The connection may have dropped and come back: one more go.
      tries=$((tries + 1))
      (( tries < 2 )) || error_exit "Could not install the base system"
    else
      pauses=$((pauses + 1))
      (( pauses <= 5 )) || error_exit "The internet connection keeps dropping"
      pause_for_internet || error_exit "No internet connection"
    fi
    rm -f "$target/var/lib/pacman/db.lck"   # left behind if pacman was killed
    stage 2 "Installing the base system" tick
  done
}

# desktop_stage TARGET: run barbs.sh in the new system. The base system is
# finished by now, so nothing here erases anything: after a failure or a lost
# connection this stage alone runs again, and barbs.sh skips what is done.
# Sets DESKTOP_STATE, DESKTOP_FAILED, DESKTOP_SETUP, and DESKTOP_GAVE_UP=1 when
# it ended without a usable desktop, or without anyone accepting a partial one.
BASE_READY=0
DESKTOP_GAVE_UP=0
desktop_stage() {
  local target="$1" rc pauses=0 text leave answer
  BASE_READY=1; DESKTOP_GAVE_UP=0; DESKTOP_STATE=incomplete; DESKTOP_FAILED=0; DESKTOP_SETUP=incomplete
  if [[ ! -f "$target/root/barbs.sh" ]]; then note "barbs.sh is missing: no desktop"; return 0; fi
  # Ctrl+C stops barbs.sh and leads to the menu below, not out of the installer.
  trap 'DESKTOP_INT=1' INT
  while :; do
    stage 4 "Setting up your desktop"
    DESKTOP_INT=0; rc=0
    # A package manager that was killed leaves its lock behind, and every
    # later install would fail on it. Nothing else uses this one.
    rm -f "$target/root/barbs-status" "$target/var/lib/pacman/db.lck"
    # The password goes to this one run only; barbs.sh drops it at once.
    BARBS_PASS="${USERPASS:-}" BARBS_SETUP_ONLY=0 artix-chroot "$target" /bin/bash -c 'bash /root/barbs.sh </dev/null' || rc=$?
    read_desktop_status "$target/root/barbs-status"
    note "desktop stage ended: exit $rc, desktop $DESKTOP_STATE, $DESKTOP_FAILED missing"
    if (( ! DESKTOP_INT )); then
      # 75: barbs.sh stopped because the internet went away.
      if (( rc == 75 )) || { { (( rc != 0 )) || [[ "$DESKTOP_STATE" != "ok" ]]; } && ! is_online; }; then
        pauses=$((pauses + 1))
        if (( pauses <= 5 )) && pause_for_internet; then
          carry_wifi_profile "$target"
          continue
        fi
      elif (( rc == 0 )) && [[ "$DESKTOP_STATE" == "ok" ]]; then
        break
      fi
    fi
    leave="Command line"
    if [[ "$DESKTOP_STATE" == "ok" ]]; then leave="Finish without the rest"; fi
    text="The base system is installed. Setting up the desktop stopped early.
Try again carries on from there. Nothing will be erased."
    answer=0
    on_screen failure_menu "The desktop is not finished" "$text" yes "$leave" || answer=$?
    if (( answer == 0 )); then pauses=0; continue; fi
    if (( answer == 1 )) && [[ "$DESKTOP_STATE" == "ok" ]]; then
      # Leaving out some programs is fine; leaving out the settings (Bluetooth,
      # tap to click, folders, ...) is not. They need no internet.
      if [[ "$DESKTOP_SETUP" != "ok" ]]; then
        stage 4 "Finishing the settings"
        rm -f "$target/var/lib/pacman/db.lck"
        artix-chroot "$target" /bin/bash -c 'BARBS_SETUP_ONLY=1 bash /root/barbs.sh </dev/null' || note "the settings step ended early"
        read_desktop_status "$target/root/barbs-status"
      fi
    else
      DESKTOP_GAVE_UP=1; DESKTOP_STATE=incomplete
    fi
    break
  done
  trap 'exit 130' INT
  return 0
}

# install_exit: runs whenever the installer ends while output is hidden.
install_exit() {
  local rc=$? retry=no
  ticker_stop
  (( QUIET )) || return 0
  exec 1>&3 2>&4
  QUIET=0
  (( rc != 0 )) || return 0
  release_target
  # Starting over erases the disk again, so it is offered only while there is
  # no finished base system on it.
  if (( ! BASE_READY )) && [[ -f "$INSTALL_SELF" ]]; then retry=yes; fi
  if failure_menu "The install stopped" "It stopped during: ${CURRENT_STAGE:-getting ready}" "$retry"; then
    retry_install
  fi
  local again="To start again:   sh install.sh"
  if (( BASE_READY )); then again="The base system is installed. Starting over with sh install.sh erases it."; fi
  printf '\nThe install stopped during: %s\nTo read the log:  less %s\n%s\n' \
    "${CURRENT_STAGE:-getting ready}" "$INSTALL_NOTES" "$again"
}

# quiet_start: from here on, output goes to the log. Only with dialogs.
quiet_start() {
  tui_available || return 0
  : >> "$INSTALL_NOTES" 2>/dev/null || return 0
  exec 3>&1 4>&2
  exec >> "$INSTALL_NOTES" 2>&1
  QUIET=1
  trap install_exit EXIT
  # Ctrl+C and friends must end through install_exit with a failure, not
  # silently: bash would otherwise run the EXIT trap with a result of 0.
  trap 'exit 130' INT TERM HUP
}

# quiet_stop: give the screen back (before the finish screen).
quiet_stop() {
  ticker_stop
  if (( QUIET )); then exec 1>&3 2>&4; QUIET=0; fi
  return 0
}
### <<< progress helpers


# sh install.sh --demo: show every screen with canned data and stop. It runs
# before any check, package or disk command, so it is safe anywhere.
if [[ "${1:-}" == "--demo" ]]; then
  export AEGIX_DEMO=1 AEGIX_WIFI_DEMO=1
  choose_keyboard
  if demo_helper="$(find_wifi_helper)"; then bash "$demo_helper" --installer || true; fi
  guided_questions
  finish_screen ok 2 "$NEWUSER"
  exit 0
fi

### >>> keyring helpers (tested by tools/tests/test-install-keyring.sh)
# enable_keyring_login [PAM_DIR] [MODULE]: have the text login create and
# unlock the GNOME keyring with the login password. Without this, the first
# program that saves a secret (the browser, usually) pops up "Choose password
# for new keyring" on every fresh install. The lines are "optional": a login
# never fails because of the keyring. xprofile then connects the desktop
# session to the keyring that login started.
enable_keyring_login() {
  local dir="${1:-/etc/pam.d}" module="${2:-/usr/lib/security/pam_gnome_keyring.so}"
  [[ -f "$module" && -f "$dir/login" ]] || return 0
  if ! grep -q 'pam_gnome_keyring' "$dir/login"; then
    printf '%s\n' \
      'auth       optional     pam_gnome_keyring.so' \
      'session    optional     pam_gnome_keyring.so auto_start' >> "$dir/login"
  fi
  if [[ -f "$dir/passwd" ]] && ! grep -q 'pam_gnome_keyring' "$dir/passwd"; then
    printf '%s\n' 'password	optional	pam_gnome_keyring.so' >> "$dir/passwd"
  fi
  return 0
}
### <<< keyring helpers

### >>> autologin helpers (tested by tools/tests/test-install-autologin.sh)
# enable_autologin USER [CONF] [HOME_BASE] [PACMAN_CONF]: after the disk
# password, go straight to USER's desktop instead of asking to log in.
#
# The first console logs USER in by itself. With no login password typed there
# is nothing to unlock a keyring with, so USER gets a keyring that needs no
# password of its own; the encrypted disk is what protects it. The console
# settings file belongs to the runit package, so pacman is told to leave it
# alone on updates (it would silently bring the login prompt back).
enable_autologin() {
  local user="$1" conf="${2:-/etc/runit/sv/agetty-tty1/conf}" homes="${3:-/home}" pacconf="${4:-/etc/pacman.conf}" k LC_ALL=C
  [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || return 0
  [[ -f "$conf" ]] || return 0
  if ! grep -q -- '--autologin' "$conf"; then
    if grep -q 'GETTY_ARGS="--noclear"' "$conf"; then
      sed -i "s|GETTY_ARGS=\"--noclear\"|GETTY_ARGS=\"--noclear --autologin $user\"|" "$conf"
    else
      printf 'GETTY_ARGS="--noclear --autologin %s"\n' "$user" >> "$conf"
    fi
  fi
  if [[ -f "$pacconf" ]] && ! grep -q '^NoUpgrade.*agetty-tty1/conf' "$pacconf"; then
    sed -i '/^\[options\]/a NoUpgrade = etc/runit/sv/agetty-tty1/conf' "$pacconf"
  fi
  k="$homes/$user/.local/share/keyrings"
  if [[ -d "$homes/$user" ]] && ! ls "$k"/* >/dev/null 2>&1; then
    mkdir -p "$k"
    printf 'Default_keyring' > "$k/default"
    printf '[keyring]\ndisplay-name=Default keyring\nctime=0\nmtime=0\nlock-on-idle=false\nlock-after=false\n' > "$k/Default_keyring.keyring"
    chmod 700 "$k"; chmod 600 "$k/default" "$k/Default_keyring.keyring"
    chown -R "$user:" "$homes/$user/.local" || true
  fi
  return 0
}
# autologin_is_set USER CONF: the first console really will log USER in.
autologin_is_set() { grep -qE -- "^[^#]*--autologin $1([^a-z0-9_-]|\$)" "$2" 2>/dev/null; }
### <<< autologin helpers

### -------------------------------
### sanity checks (live ISO env)
### -------------------------------
# Check for root
if [[ $EUID -ne 0 ]]; then
  error_exit "This script must be run as root"
fi

# After "Try again" the keyboard is already chosen and loaded.
if [[ "${AEGIX_RETRY:-0}" != 1 ]]; then choose_keyboard; fi
battery_warning

# Check for internet; offline, offer Wi-Fi
ensure_online
set_clock

# Install required tools not in base ISO
if tui_available; then
  TERM="$(box_term)" whiptail --backtitle "Aegix Linux installer" --title "Aegix Linux" --infobox -- "Getting ready..." 7 40 || true
  pacman -Sy --noconfirm parted cryptsetup btrfs-progs >> "$INSTALL_NOTES" 2>&1 \
    || { command -v parted && command -v cryptsetup && command -v mkfs.btrfs; } >> "$INSTALL_NOTES" 2>&1 \
    || error_exit "Could not download the tools the installer needs. Details: $INSTALL_NOTES"
else
  log "Installing required packages..."
  pacman -Sy --noconfirm parted cryptsetup btrfs-progs || error_exit "Failed to install required packages"
fi

# Now check for everything we need
need parted; need lsblk; need sed; need awk; need cryptsetup; need mkfs.fat
need basestrap; need fstabgen; need artix-chroot; need mkinitcpio; need cmp

### -------------------------------
### detect boot mode
### -------------------------------
if [[ -d /sys/firmware/efi ]]; then
  BOOT_MODE="uefi"
  log "Detected UEFI boot mode"
else
  BOOT_MODE="bios"
  log "Detected legacy BIOS boot mode"
fi

### -------------------------------
### config (edit if you like)
### -------------------------------
FS_TYPE=${FS_TYPE:-btrfs}        # btrfs or ext4
ESP_SIZE_MIB=${ESP_SIZE_MIB:-512}
HOST_TZ_DEFAULT=${HOST_TZ_DEFAULT:-America/New_York}
LOCALE_DEFAULT=${LOCALE_DEFAULT:-en_US.UTF-8}
KEYMAP_DEFAULT=${KEYMAP_DEFAULT:-us}
BOOTLABEL=${BOOTLABEL:-Aegix}
ROOT_MAPPER_NAME=${ROOT_MAPPER_NAME:-cryptroot}
AEGIX_BASE_URL="https://aegixlinux.org"


### -------------------------------
### the questions: disk, name, passwords, computer name, time zone
### -------------------------------
# Disk encryption is mandatory on Aegix: it is part of the distro's identity,
# not an option.
USE_LUKS=y
LOCALE="${LOCALE:-$LOCALE_DEFAULT}"
AUTOLOGIN="${AUTOLOGIN:-yes}"

if tui_available; then
  guided_questions
else
  # Typed questions, for a system without whiptail (install.sh fetched on its
  # own onto another live ISO).
  log "Detecting block devices..."
  # Identities first, then the list the person reads: a disk swapped after
  # this point no longer matches, and is refused before anything is written.
  declare -A DEV_IDS=()
  for dev in $(lsblk -dpno NAME | grep -E "/dev/(nvme|sd|vd|mmcblk)" || true); do DEV_IDS[$dev]="$(disk_id "$dev")"; done
  mapfile -t DEV_CHOICES < <(lsblk -dpno NAME,SIZE,MODEL | grep -E "/dev/(nvme|sd|vd|mmcblk)" || true)
  (( ${#DEV_CHOICES[@]} )) || error_exit "No suitable disks found."

  printf "\nAvailable disks:\n"; printf "  %s\n" "${DEV_CHOICES[@]}"; printf "\n"
  mapfile -t DEV_NAMES < <(printf '%s\n' "${DEV_CHOICES[@]}" | awk '{print $1}')
  choose_disk selected_device "${DEV_NAMES[@]}"
  DISK_ID="${DEV_IDS[$selected_device]:-}"
  check_same_disk

  prompt_hostname HOSTNAME aegix
  prompt_username NEWUSER aegix
  prompt_password USERPASS "Password for $NEWUSER"
  prompt_password ROOTPASS "Password for root (admin tasks)"
  read -rp "Timezone [$HOST_TZ_DEFAULT]: " HOST_TZ; HOST_TZ=${HOST_TZ:-$HOST_TZ_DEFAULT}
  prompt_password LUKS_PASS "Disk password (it encrypts your disk; you type it at every start)"
fi

quiet_start
stage 1 "Preparing the disk"
release_target
check_released

### -------------------------------
### download installation files
### -------------------------------
# Use a known working directory so curl -LO --connect-timeout 10 --max-time 90 lands files predictably
WORK_DIR="$(mktemp -d)"
cd "$WORK_DIR"
log "Gathering BARBS, program list, and backgrounds in ${WORK_DIR}..."
# Prefer the copies baked into this ISO (they match the ISO's skel and package
# set exactly); fall back to the website only when the ISO copy is absent.
for f in barbs.sh aegix-programs.csv; do
  if [[ -f "/root/$f" ]]; then
    cp "/root/$f" . || error_exit "Could not read $f from the USB stick. Nothing was erased."
    log "Using $f from ISO"
  else
    curl -fL --connect-timeout 10 --max-time 90 -o "$f" "${AEGIX_BASE_URL}/$f" || rm -f "$f"
  fi
done
# Without these there is no desktop: find out now, while nothing is erased.
setup_files_ok . || error_exit "Could not get the desktop setup files. Nothing was erased."
curl -L --connect-timeout 10 --max-time 90 -o aegix-bg.jpg ${AEGIX_BASE_URL}/images/ndh_aurora_mason.jpg || warn "Failed to download desktop background"
curl -LO --connect-timeout 10 --max-time 90 ${AEGIX_BASE_URL}/images/mt-aso-penguin.png || warn "Failed to download GRUB background"

### -------------------------------
### partitioning (by boot mode)
### -------------------------------
ESP_END_MIB=$((1 + ESP_SIZE_MIB))
# One parted command for the whole table: with several, a disk swapped between
# them would get the rest.
if [[ "$BOOT_MODE" == "uefi" ]]; then
  log "Partitioning $selected_device (GPT, ESP ${ESP_SIZE_MIB}MiB)..."
  table=(mklabel gpt mkpart ESP fat32 1MiB "${ESP_END_MIB}MiB" set 1 esp on)
else
  log "Partitioning $selected_device (msdos, boot ${ESP_SIZE_MIB}MiB)..."
  table=(mklabel msdos mkpart primary fat32 1MiB "${ESP_END_MIB}MiB" set 1 boot on)
fi
table+=(mkpart primary "${ESP_END_MIB}MiB" 100%)
mark_erased
check_same_disk
parted -s -a optimal "$selected_device" "${table[@]}"

# choose partition names based on device type
if [[ "$selected_device" =~ (nvme|mmcblk) ]]; then
  boot_partition="${selected_device}p1"
  root_partition="${selected_device}p2"
else
  boot_partition="${selected_device}1"
  root_partition="${selected_device}2"
fi

sleep 2

log "Formatting boot partition as FAT32..."
check_same_disk
mkfs.fat -F32 -n EFI "$boot_partition"

### -------------------------------
### root filesystem (LUKS -> FS or plain FS)
### -------------------------------
if [[ "$USE_LUKS" =~ ^[Yy]$ ]]; then
  log "Setting up LUKS on $root_partition..."
  check_same_disk
  printf "%s" "$LUKS_PASS" | cryptsetup luksFormat --type luks2 "$root_partition" -q --batch-mode --pbkdf argon2id --iter-time 3000 --use-urandom --label AEGIX_ROOT --cipher aes-xts-plain64 --key-size 512 --hash sha512
  printf "%s" "$LUKS_PASS" | cryptsetup open "$root_partition" "$ROOT_MAPPER_NAME" -q --key-file -
  MAPPED_ROOT="/dev/mapper/${ROOT_MAPPER_NAME}"
else
  MAPPED_ROOT="$root_partition"
fi

case "$FS_TYPE" in
  ext4)
    log "Creating ext4 filesystem on $MAPPED_ROOT..."
    mkfs.ext4 -L ROOT "$MAPPED_ROOT";;
  btrfs)
    need mkfs.btrfs
    log "Creating btrfs filesystem on $MAPPED_ROOT..."
    mkfs.btrfs -f -L ROOT "$MAPPED_ROOT"
    ;;
  *) error_exit "Unsupported FS_TYPE: $FS_TYPE";;
esac

### -------------------------------
### mount target
### -------------------------------
log "Mounting target filesystem..."
mkdir -p /mnt
if [[ "$FS_TYPE" == btrfs ]]; then
  mount "$MAPPED_ROOT" /mnt
  btrfs subvolume create /mnt/@
  btrfs subvolume create /mnt/@home
  umount /mnt
  mount -o relatime,space_cache=v2,ssd,compress=lzo,subvol=@ "$MAPPED_ROOT" /mnt
  mkdir -p /mnt/home
  mount -o relatime,space_cache=v2,ssd,compress=lzo,subvol=@home "$MAPPED_ROOT" /mnt/home
else
  mount "$MAPPED_ROOT" /mnt
fi
mkdir -p /mnt/boot
mount "$boot_partition" /mnt/boot

### -------------------------------
### base system install
### -------------------------------
stage 2 "Installing the base system" tick
log "Installing base system (Aegix/Artix + runit)..."
PKGS_BASE=(base base-devel linux linux-lts linux-firmware grub efibootmgr sudo vim neovim nano less man-db man-pages xorg-server xorg-xinit go zsh)
PKGS_FS=(dosfstools e2fsprogs btrfs-progs)
PKGS_MISC=(openssh cryptsetup lvm2 brightnessctl htop networkmanager inetutils)
PKGS_RUNIT=(runit elogind-runit networkmanager-runit openssh-runit openntpd openntpd-runit cronie cronie-runit lvm2-runit)

install_base /mnt "${PKGS_BASE[@]}" "${PKGS_FS[@]}" "${PKGS_MISC[@]}" "${PKGS_RUNIT[@]}"

carry_wifi_profile /mnt

### -------------------------------
### fstab
### -------------------------------
stage 3 "Configuring your system"
log "Generating fstab..."
fstabgen -U /mnt >> /mnt/etc/fstab

# Get UUIDs for bootloader and crypttab configuration
ROOT_UUID=$(blkid -s UUID -o value "$root_partition")
ESP_UUID=$(blkid -s UUID -o value "$boot_partition")

# Add crypttab for LUKS
if [[ "$USE_LUKS" =~ ^[Yy]$ ]]; then
  log "Configuring crypttab..."
  echo "${ROOT_MAPPER_NAME} UUID=${ROOT_UUID} none luks" >> /mnt/etc/crypttab
fi

# Seed the target's /etc/skel from this ISO's skel (the pipeline-synced Aegix
# dotfiles). useradd -m in barbs then populates the user's home from it, making
# the ISO the single source of truth for the desktop experience. The gohan
# repo remains a published mirror, not the installer's source.
if [[ -d /etc/skel/.config ]]; then
  log "Seeding target /etc/skel from ISO skel..."
  cp -aT /etc/skel /mnt/etc/skel || warn "Failed to seed /etc/skel (barbs will fall back to gohan clone)"
fi

# Record which ISO this system was installed from. Invaluable when a bug report
# has to be tied back to an exact build.
if [[ -f /etc/aegix-release ]]; then
  cp /etc/aegix-release /mnt/etc/aegix-release
  echo "AEGIX_INSTALL_DATE=$(date -Is)" >> /mnt/etc/aegix-release
  log "Recorded install provenance in /etc/aegix-release"
fi

# Copy BARBS files and backgrounds to new system
log "Copying BARBS and backgrounds to new system..."
for f in barbs.sh aegix-programs.csv; do
  { cp "$WORK_DIR/$f" /mnt/root/ && cmp -s "$WORK_DIR/$f" "/mnt/root/$f"; } || error_exit "Could not copy $f to the new system"
done
[[ -f "$WORK_DIR/aegix-bg.jpg" ]] && cp "$WORK_DIR/aegix-bg.jpg" /mnt/root/aegix-bg.jpg || warn "Failed to copy desktop background"
[[ -f "$WORK_DIR/mt-aso-penguin.png" ]] && cp "$WORK_DIR/mt-aso-penguin.png" /mnt/root/ || warn "Failed to copy GRUB background"

### >>> uefi boot helper (tested by tools/tests/test-uefi-boot.sh)
# install_uefi_boot DISK LABEL ESP_DIR BOOT_DIR: install GRUB on partition 1 of
# DISK and make sure the firmware can find it.
#
# grub-install (2.16) only looks at the NAME of existing firmware boot entries:
# if one called LABEL exists it leaves it alone, even when it points at a disk
# layout that is gone. Reinstalling on the same machine then "succeeds" and
# never boots. So the entry is managed here, and a copy of GRUB also goes to
# the standard fallback path, which firmware tries when no entry works.
install_uefi_boot() {
  local disk="$1" label="$2" esp="$3" bootdir="$4" part uuid num rest guid attached
  part="${disk}1"; [[ "$disk" =~ (nvme|mmcblk) ]] && part="${disk}p1"
  uuid="$(blkid -p -s PART_ENTRY_UUID -o value "$part")"
  # blkid reads the disks directly. lsblk would print nothing here: inside the
  # install chroot there is no udev database for it to consult.
  attached="$(blkid -c /dev/null -s PARTUUID -o value)"

  grub-install --target=x86_64-efi --efi-directory="$esp" --boot-directory="$bootdir" \
    --bootloader-id="$label" --recheck --no-nvram
  mkdir -p "$esp/EFI/BOOT"
  cp "$esp/EFI/$label/grubx64.efi" "$esp/EFI/BOOT/BOOTX64.EFI"

  # Drop entries with our name that point at this disk (about to be recreated)
  # or at a partition no attached disk has. Another disk's Aegix is kept.
  while read -r num rest; do
    guid="$(sed -n 's/.*GPT,\([0-9a-fA-F-]\{36\}\).*/\1/p' <<< "$rest" | tr 'A-F' 'a-f')"
    if [[ -z "$guid" || "$guid" == "$uuid" ]] || ! grep -qix "$guid" <<< "$attached"; then
      efibootmgr -q -b "$num" -B || true
    fi
  done < <(efibootmgr -v 2>/dev/null | sed -n "s/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} ${label}\t\(.*\)/\1 \2/p")

  efibootmgr -q -c -d "$disk" -p 1 -L "$label" -l "\\EFI\\${label}\\grubx64.efi" || true

  if efibootmgr -v 2>/dev/null | grep -i "GPT,$uuid" | grep -qi "$label"; then
    echo "Boot entry '$label' points at this disk."
  else
    echo "WARNING: the firmware did not accept a boot entry. Aegix should still start from the fallback path." >&2
  fi
}
### <<< uefi boot helper

### -------------------------------
### chroot configuration
### -------------------------------

# Export all variables needed in chroot
export HOSTNAME NEWUSER USERPASS ROOTPASS HOST_TZ LOCALE KEYMAP XKB_LAYOUT XKB_VARIANT XKB_OPTIONS AUTOLOGIN
export FS_TYPE USE_LUKS ROOT_MAPPER_NAME ROOT_UUID ESP_UUID BOOTLABEL selected_device BOOT_MODE
export BARBS_USER="$NEWUSER"

log "Entering chroot for system config..."
artix-chroot /mnt /bin/bash -euo pipefail << CHROOT_EOF
set -euo pipefail
log() { printf "\n\033[1;32m[chroot] %s\033[0m\n" "\$*"; }
$(declare -f install_uefi_boot)
$(declare -f xorg_keyboard_conf)
$(declare -f clock_when_online)

# shell variables passed through env from outer script
: "\${HOSTNAME:?}" "\${NEWUSER:?}" "\${USERPASS:?}" "\${ROOTPASS:?}" "\${HOST_TZ:?}" "\${LOCALE:?}" "\${KEYMAP:?}" "\${FS_TYPE:?}" "\${USE_LUKS:?}" "\${ROOT_MAPPER_NAME:?}" "\${ROOT_UUID:?}" "\${ESP_UUID:?}" "\${BOOTLABEL:?}" "\${BOOT_MODE:?}"

log "Locale, time, hostname..."
echo "KEYMAP=\${KEYMAP}" > /etc/vconsole.conf
mkdir -p /etc/X11/xorg.conf.d
xorg_keyboard_conf "\${XKB_LAYOUT:-us}" "\${XKB_VARIANT:-}" "\${XKB_OPTIONS:-}" > /etc/X11/xorg.conf.d/00-keyboard.conf
sed -i "s/^#\(\${LOCALE//\//\/}\)/\1/" /etc/locale.gen || true
echo "\${LOCALE} UTF-8" >> /etc/locale.gen
locale-gen
echo "LANG=\${LOCALE}" > /etc/locale.conf
ln -sf "/usr/share/zoneinfo/\${HOST_TZ}" /etc/localtime
hwclock --systohc

echo "\${HOSTNAME}" > /etc/hostname
cat > /etc/hosts <<EOF
127.0.0.1   localhost
::1         localhost
127.0.1.1   \${HOSTNAME}.localdomain \${HOSTNAME}
EOF

log "Initramfs hooks (encrypt if needed)..."
# mkinitcpio hooks
if [[ "\${USE_LUKS}" =~ ^[Yy]$ ]]; then
  sed -i 's/^HOOKS=.*/HOOKS=(base udev autodetect modconf block keyboard keymap encrypt filesystems fsck)/' /etc/mkinitcpio.conf
else
  sed -i 's/^HOOKS=.*/HOOKS=(base udev autodetect modconf block filesystems keyboard fsck)/' /etc/mkinitcpio.conf
fi
mkinitcpio -P

log "Users and passwords..."
echo "root:\${ROOTPASS}" | chpasswd
useradd -m -G "${NEWUSER_GROUPS}" -s /bin/zsh "\${NEWUSER}"
echo "\${NEWUSER}:\${USERPASS}" | chpasswd
sed -i 's/^# %wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' /etc/sudoers

log "Enabling runit services (NetworkManager, sshd, openntpd, cronie, dbus, elogind)..."
ln -sf /etc/runit/sv/dbus /etc/runit/runsvdir/default/
ln -sf /etc/runit/sv/elogind /etc/runit/runsvdir/default/
ln -sf /etc/runit/sv/NetworkManager /etc/runit/runsvdir/default/
ln -sf /etc/runit/sv/sshd /etc/runit/runsvdir/default/
ln -sf /etc/runit/sv/openntpd /etc/runit/runsvdir/default/
ln -sf /etc/runit/sv/cronie /etc/runit/runsvdir/default/

# openntpd starts before Wi-Fi is up: set the clock once it is.
clock_when_online /etc/NetworkManager/dispatcher.d/50-aegix-clock

# Store the time (set_clock has corrected it) in the hardware clock.
log "Syncing system clock..."
hwclock --systohc --utc || true

log "GRUB configuration..."
# Kernel command line configuration
if [[ "\${USE_LUKS}" =~ ^[Yy]$ ]]; then
  # Enable GRUB cryptodisk support for LUKS
  if grep -q '^#\?GRUB_ENABLE_CRYPTODISK' /etc/default/grub 2>/dev/null; then
    sed -i 's/^#\?GRUB_ENABLE_CRYPTODISK.*/GRUB_ENABLE_CRYPTODISK=y/' /etc/default/grub
  else
    echo 'GRUB_ENABLE_CRYPTODISK=y' >> /etc/default/grub
  fi
  # Use UUID of the physical LUKS container; GRUB unlocks to /dev/mapper/\${ROOT_MAPPER_NAME}
  sed -i "s|^GRUB_CMDLINE_LINUX=.*|GRUB_CMDLINE_LINUX=\"cryptdevice=UUID=\${ROOT_UUID}:\${ROOT_MAPPER_NAME} root=/dev/mapper/\${ROOT_MAPPER_NAME}\"|" /etc/default/grub
else
  # Non-encrypted: use filesystem UUID directly
  sed -i "s|^GRUB_CMDLINE_LINUX=.*|GRUB_CMDLINE_LINUX=\"root=UUID=\${ROOT_UUID}\"|" /etc/default/grub
fi

# Aegix branding
sed -i 's/GRUB_DISTRIBUTOR="Artix"/GRUB_DISTRIBUTOR="Aegix"/' /etc/default/grub

# GRUB background image
if [[ -f /root/mt-aso-penguin.png ]]; then
  mkdir -p /boot/grub
  cp /root/mt-aso-penguin.png /boot/grub/
  sed -i "s|^#GRUB_BACKGROUND=.*|GRUB_BACKGROUND=\"/boot/grub/mt-aso-penguin.png\"|" /etc/default/grub
fi

# Boot timeout and cosmetics
sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=14/' /etc/default/grub

# Two kernels: linux is the default, linux-lts is the fallback for when a
# kernel update will not boot. Without GRUB_TOP_LEVEL, grub-mkconfig sorts
# linux-lts first and makes it the default. GRUB_DISABLE_SUBMENU lists both at
# the top of the menu, so the fallback is one arrow key away, not in a submenu.
grep -q '^GRUB_TOP_LEVEL=' /etc/default/grub || echo 'GRUB_TOP_LEVEL="/boot/vmlinuz-linux"' >> /etc/default/grub
if grep -q '^#\?GRUB_DISABLE_SUBMENU=' /etc/default/grub; then
  sed -i 's/^#\?GRUB_DISABLE_SUBMENU=.*/GRUB_DISABLE_SUBMENU=y/' /etc/default/grub
else
  echo 'GRUB_DISABLE_SUBMENU=y' >> /etc/default/grub
fi

# Keep firmware tools (Setup, Boot Menu, Diagnostics...) out of our boot menu.
echo 'GRUB_DISABLE_BOOTNEXT=true' >> /etc/default/grub

# Install GRUB based on boot mode
if [[ "\${BOOT_MODE}" == "uefi" ]]; then
  install_uefi_boot "\${selected_device}" "\${BOOTLABEL}" /boot /boot
else
  grub-install --target=i386-pc "\${selected_device}"
fi

grub-mkconfig -o /boot/grub/grub.cfg

log "Done inside chroot."
CHROOT_EOF
# Set for good now; no later program needs to inherit them.
export -n USERPASS ROOTPASS LUKS_PASS

# The desktop, in a stage of its own so that it can be resumed.
desktop_stage /mnt

# The login settings. Without a usable desktop there is nothing to go straight
# to; and if they fail, the closing screen must not promise it.
[[ "$DESKTOP_STATE" == "ok" ]] || AUTOLOGIN=no
login_settings() {
  artix-chroot /mnt /bin/bash -euo pipefail << LOGIN_EOF
$(declare -f enable_keyring_login)
$(declare -f enable_autologin)
# The desktop stage installed gnome-keyring: unlock it at login.
enable_keyring_login
# Straight to the desktop after the disk password, when that was chosen.
if [[ "\${AUTOLOGIN}" == "yes" ]]; then enable_autologin "\${NEWUSER}"; fi
LOGIN_EOF
}
login_settings || login_settings || warn "Could not finish the login settings"
# The closing screen describes what the new system will really do.
AUTOLOGIN=no
if autologin_is_set "$NEWUSER" /mnt/etc/runit/sv/agetty-tty1/conf; then AUTOLOGIN=yes; fi

# Fix fstab for timeshift compatibility if using btrfs
if [[ "$FS_TYPE" == "btrfs" ]]; then
  note "Fixing fstab for timeshift compatibility"
  sed -i 's/subvolid=[0-9]*,//' /mnt/etc/fstab
fi

### -------------------------------
### wrap up
### -------------------------------
note "Syncing and unmounting"
# Keep the install log on the new system (root only).
if cp "$INSTALL_NOTES" /mnt/var/log/aegix-install.log 2>/dev/null; then chmod 600 /mnt/var/log/aegix-install.log || true; fi
sync
umount -R /mnt || true
quiet_stop

# Left for the command line from the desktop menu: that menu already explained.
if (( DESKTOP_GAVE_UP )) && tui_available; then
  printf '\nThe base system is installed, but the desktop is not ready.\nTo read the log:  less %s\nTo start over (this erases the disk again):  sh install.sh\n' "$INSTALL_NOTES"
  exit 1
fi
finish_screen "$DESKTOP_STATE" "$DESKTOP_FAILED" "$NEWUSER" || exit 1
