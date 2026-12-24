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

# Aegix colours for every installer screen (whiptail reads NEWT_COLORS): black
# background, magenta borders, cyan titles, yellow-on-orange highlights. Keep this line the
# same in install.sh, aegix-wifi and aegix-live-start (a test checks). To try
# others: docs/installer-palette.html in the AEGIX_AGENTIC notebook.
export NEWT_COLORS="${NEWT_COLORS:-root=lightgray,black window=lightgray,black border=magenta,black title=brightcyan,black textbox=lightgray,black listbox=gray,black actsellistbox=yellow,brown button=yellow,brown compactbutton=cyan,black entry=white,blue shadow=gray,black}"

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
# Only when the check cannot be reached at all does a plain ping decide.
is_online() {
  local body
  if body="$(curl -sS -m 6 http://ping.archlinux.org/nm-check.txt 2>/dev/null)"; then
    [[ "$body" == "NetworkManager is online"* ]]
    return
  fi
  ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1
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
            --yesno -- "Plug in a network cable, then choose Check again." 8 60; then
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

### >>> finish helpers (tested by tools/tests/test-install-finish.sh)
INSTALL_NOTES="${AEGIX_INSTALL_NOTES:-/root/aegix-install.log}"
# note TEXT: record a technical step in the log without showing it.
note() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$INSTALL_NOTES" 2>/dev/null || true; }

# read_desktop_status FILE: sets DESKTOP_STATE (ok|incomplete) and
# DESKTOP_FAILED from what barbs.sh reported. No file means it never finished.
read_desktop_status() {
  DESKTOP_STATE=incomplete; DESKTOP_FAILED=0
  [[ -r "$1" ]] || return 0
  [[ "$(sed -n 's/^desktop=//p' "$1" | head -n 1)" == "ok" ]] && DESKTOP_STATE=ok
  DESKTOP_FAILED="$(sed -n 's/^failed=//p' "$1" | head -n 1 | tr -cd '0-9')"
  DESKTOP_FAILED="${DESKTOP_FAILED:-0}"
  return 0
}

# finish_screen DESKTOP FAILED USERNAME: the last thing the user sees.
# Returns 1 when the desktop is not usable (and then does not power off).
finish_screen() {
  local state="$1" failed="${2:-0}" user="$3" title body
  if [[ "$state" == "ok" ]]; then
    title="Aegix Linux is installed!"
    body="$(printf '%s\n' \
      '1. Press Enter. Your computer will turn off.' \
      '2. When it is fully off, unplug the USB stick.' \
      '3. Turn it back on and enjoy your new system.' \
      '' \
      'First it will ask for your disk password, then' \
      "you log in as: $user")"
    if (( failed > 0 )); then
      body+="$(printf '\n%s' \
      '' \
      'Some extra programs could not be installed.' \
      'The list is in /root/barbs-errors.log on your' \
      'new system.')"
    fi
  else
    title="The desktop setup did not finish"
    body="$(printf '%s\n' \
      'The base system is installed, but the Aegix desktop is not ready.' \
      '' \
      'The details are in /root/barbs-errors.log on the new system.' \
      '' \
      'Press Enter to go to the command line.')"
  fi

  if tui_available; then
    if [[ "$state" == "ok" ]]; then
      whiptail --title "$title" --ok-button "Turn off now" --msgbox -- "$body" 18 64 || true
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

# sh install.sh --demo: show every screen with canned data and stop. It runs
# before any check, package or disk command, so it is safe anywhere.
if [[ "${1:-}" == "--demo" ]]; then
  export AEGIX_DEMO=1 AEGIX_WIFI_DEMO=1
  choose_keyboard
  if demo_helper="$(find_wifi_helper)"; then bash "$demo_helper" --installer || true; fi
  finish_screen ok 2 demo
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

### -------------------------------
### sanity checks (live ISO env)
### -------------------------------
# Check for root
if [[ $EUID -ne 0 ]]; then
  error_exit "This script must be run as root"
fi

choose_keyboard

# Check for internet; offline, offer Wi-Fi
ensure_online

# Install required tools not in base ISO
log "Installing required packages..."
pacman -Sy --noconfirm parted cryptsetup btrfs-progs || error_exit "Failed to install required packages"

# Now check for everything we need
need parted; need lsblk; need sed; need awk; need cryptsetup; need mkfs.fat
need basestrap; need fstabgen; need artix-chroot; need mkinitcpio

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

### -------------------------------
### pick target disk
### -------------------------------
log "Detecting block devices..."
mapfile -t DEV_CHOICES < <(lsblk -dpno NAME,SIZE,MODEL | grep -E "/dev/(nvme|sd|vd|mmcblk)" || true)
(( ${#DEV_CHOICES[@]} )) || error_exit "No suitable disks found."

printf "\nAvailable disks:\n"; printf "  %s\n" "${DEV_CHOICES[@]}"; printf "\n"
mapfile -t DEV_NAMES < <(printf '%s\n' "${DEV_CHOICES[@]}" | awk '{print $1}')
choose_disk selected_device "${DEV_NAMES[@]}"

### -------------------------------
### basic questions
### -------------------------------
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
prompt_username() {
  local __var="$1" __default="$2" __name __g
  while :; do
    IFS= read -rp "Username to create [$__default]: " __name || _prompt_eof
    __name=${__name:-$__default}
    if [[ ! "$__name" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
      echo "Use lowercase letters, digits, '_' or '-', starting with a letter or '_'." >&2
      continue
    fi
    if (( ${#__name} > 32 )); then
      echo "Usernames can be at most 32 characters." >&2
      continue
    fi
    if [[ "$__name" == root || ",$NEWUSER_GROUPS," == *",$__name,"* ]] \
       || { __g=$(getent passwd "$__name" | cut -d: -f3) && (( __g < 1000 )); } \
       || { __g=$(getent group  "$__name" | cut -d: -f3) && (( __g < 1000 )); }; then
      echo "'$__name' is already a system account or group, pick another." >&2
      continue
    fi
    break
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
    [[ "$__host" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] && break
    echo "Use letters, digits and '-' (1 to 63 chars, not starting or ending with '-')." >&2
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

prompt_hostname HOSTNAME aegix
prompt_username NEWUSER aegix
prompt_password USERPASS "Password for $NEWUSER"
prompt_password ROOTPASS "Password for root"
read -rp "Timezone [$HOST_TZ_DEFAULT]: " HOST_TZ; HOST_TZ=${HOST_TZ:-$HOST_TZ_DEFAULT}
read -rp "Locale to enable [$LOCALE_DEFAULT]: " LOCALE; LOCALE=${LOCALE:-$LOCALE_DEFAULT}

# LUKS is mandatory on Aegix. Full-disk encryption is part of the distro's
# identity, not an option. (If you don't want LUKS, don't install Aegix.)
USE_LUKS=y
while :; do
  read -rsp "LUKS passphrase (required): " LUKS_PASS; echo
  read -rsp "Confirm LUKS passphrase: " LUKS_PASS2; echo
  [[ -n "$LUKS_PASS" && "$LUKS_PASS" == "$LUKS_PASS2" ]] && break
  echo "Passphrases empty or mismatched, try again."
done

### -------------------------------
### download installation files
### -------------------------------
# Use a known working directory so curl -LO lands files predictably
WORK_DIR="$(mktemp -d)"
cd "$WORK_DIR"
log "Gathering BARBS, program list, and backgrounds in ${WORK_DIR}..."
# Prefer the copies baked into this ISO (they match the ISO's skel and package
# set exactly); fall back to the website only when the ISO copy is absent.
if [[ -f /root/barbs.sh ]]; then
  cp /root/barbs.sh . && log "Using barbs.sh from ISO"
else
  curl -LO ${AEGIX_BASE_URL}/barbs.sh || warn "Failed to download barbs.sh (will skip desktop environment)"
fi
if [[ -f /root/aegix-programs.csv ]]; then
  cp /root/aegix-programs.csv . && log "Using aegix-programs.csv from ISO"
else
  curl -LO ${AEGIX_BASE_URL}/aegix-programs.csv || warn "Failed to download aegix-programs.csv"
fi
curl -L -o aegix-bg.jpg ${AEGIX_BASE_URL}/images/ndh_aurora_mason.jpg || warn "Failed to download desktop background"
curl -LO ${AEGIX_BASE_URL}/images/mt-aso-penguin.png || warn "Failed to download GRUB background"

### -------------------------------
### partitioning (by boot mode)
### -------------------------------
ESP_END_MIB=$((1 + ESP_SIZE_MIB))

if [[ "$BOOT_MODE" == "uefi" ]]; then
  log "Partitioning $selected_device (GPT, ESP ${ESP_SIZE_MIB}MiB)..."
  parted -s -a optimal "$selected_device" mklabel gpt
  parted -s -a optimal "$selected_device" mkpart ESP fat32 1MiB ${ESP_END_MIB}MiB
  parted -s "$selected_device" set 1 esp on
else
  log "Partitioning $selected_device (msdos, boot ${ESP_SIZE_MIB}MiB)..."
  parted -s -a optimal "$selected_device" mklabel msdos
  parted -s -a optimal "$selected_device" mkpart primary fat32 1MiB ${ESP_END_MIB}MiB
  parted -s "$selected_device" set 1 boot on
fi
parted -s -a optimal "$selected_device" mkpart primary ${ESP_END_MIB}MiB 100%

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
mkfs.fat -F32 -n EFI "$boot_partition"

### -------------------------------
### root filesystem (LUKS -> FS or plain FS)
### -------------------------------
if [[ "$USE_LUKS" =~ ^[Yy]$ ]]; then
  log "Setting up LUKS on $root_partition..."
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
log "Installing base system (Aegix/Artix + runit)..."
PKGS_BASE=(base base-devel linux linux-lts linux-firmware grub efibootmgr sudo vim neovim nano less man-db man-pages xorg-server xorg-xinit go zsh)
PKGS_FS=(dosfstools e2fsprogs btrfs-progs)
PKGS_MISC=(openssh cryptsetup lvm2 brightnessctl htop networkmanager inetutils)
PKGS_RUNIT=(runit elogind-runit networkmanager-runit openssh-runit openntpd openntpd-runit cronie cronie-runit lvm2-runit)

basestrap /mnt "${PKGS_BASE[@]}" "${PKGS_FS[@]}" "${PKGS_MISC[@]}" "${PKGS_RUNIT[@]}"

carry_wifi_profile /mnt

### -------------------------------
### fstab
### -------------------------------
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
[[ -f "$WORK_DIR/barbs.sh" ]] && cp "$WORK_DIR/barbs.sh" /mnt/root/ || warn "Failed to copy barbs.sh"
[[ -f "$WORK_DIR/aegix-programs.csv" ]] && cp "$WORK_DIR/aegix-programs.csv" /mnt/root/ || warn "Failed to copy aegix-programs.csv"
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
export HOSTNAME NEWUSER USERPASS ROOTPASS HOST_TZ LOCALE KEYMAP XKB_LAYOUT XKB_VARIANT XKB_OPTIONS
export FS_TYPE USE_LUKS ROOT_MAPPER_NAME ROOT_UUID ESP_UUID BOOTLABEL selected_device BOOT_MODE
export BARBS_USER="$NEWUSER" BARBS_PASS="$USERPASS"

log "Entering chroot for system config..."
artix-chroot /mnt /bin/bash -euo pipefail << CHROOT_EOF
set -euo pipefail
log() { printf "\n\033[1;32m[chroot] %s\033[0m\n" "\$*"; }
$(declare -f install_uefi_boot)
$(declare -f xorg_keyboard_conf)
$(declare -f enable_keyring_login)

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

# Make openntpd wait for network before starting
printf '#!/bin/sh\nip route get 1.1.1.1 >/dev/null 2>&1\n' > /etc/runit/sv/openntpd/check
chmod +x /etc/runit/sv/openntpd/check

# Sync system clock (ntpd -s is deprecated, use direct date correction)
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

# Run BARBS if available
if [[ -f /root/barbs.sh ]]; then
  log "Running BARBS for desktop environment setup..."
  bash /root/barbs.sh || log "BARBS failed or was cancelled. Check /root/barbs-errors.log for details."
else
  log "BARBS not found. Skipping desktop environment setup."
  log "You can download and run barbs.sh manually after rebooting."
fi

# The desktop stage installed gnome-keyring: unlock it at login.
enable_keyring_login

log "Done inside chroot."
CHROOT_EOF

# Fix fstab for timeshift compatibility if using btrfs
if [[ "$FS_TYPE" == "btrfs" ]]; then
  note "Fixing fstab for timeshift compatibility"
  sed -i 's/subvolid=[0-9]*,//' /mnt/etc/fstab
fi

### -------------------------------
### wrap up
### -------------------------------
read_desktop_status /mnt/root/barbs-status
note "Syncing and unmounting"
sync
umount -R /mnt || true

finish_screen "$DESKTOP_STATE" "$DESKTOP_FAILED" "$NEWUSER" || exit 1
