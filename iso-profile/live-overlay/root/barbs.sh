#!/bin/bash
#
# Beach Automation Routine for Building Systems (BARBS)
# by Timothy Beach
# +-+-+-+-+-+-+-+-+-+-+-+-+-+-+
# |A|e|g|i|x|L|i|n|u|x|.|o|r|g|
# +-+-+-+-+-+-+-+-+-+-+-+-+-+-+
# License: GNU GPLv3
# VERSION: 20260304.1

# Exit on error
set -e

#==============================================================================
# CONFIGURATION
#==============================================================================

# Repository URLs and paths
DOT_FILES_REPO="https://github.com/aegixlinux/gohan.git"
REPO_BRANCH="main"
AUR_HELPER="yay"

# Set temporary directory for downloaded files
TMP_DIR="/tmp"
PROGRAMS_CSV="${TMP_DIR}/aegix-programs.csv"

# Set terminal for child processes
export TERM=ansi

# Title on the progress boxes. Under install.sh the user never asked for
# "BARBS", they are setting up their desktop.
BOX_TITLE="BARBS Installation"
if [ -n "${BARBS_USER:-}" ]; then
    BOX_TITLE="Step 4 of 4: setting up your desktop"
    # install.sh hides technical output in a log, so draw the progress boxes
    # straight on the terminal.
    whiptail() { command whiptail "$@" > /dev/tty 2>/dev/null || command whiptail "$@"; }
fi

### >>> plain words (tested by tools/tests/test-install-friendly.sh)
# How the progress boxes describe what they do. Run on its own, BARBS says how
# each program is installed. Under install.sh the person is setting up a
# desktop for the first time, and the method means nothing to them.
WORD_GIT=" via \`git\` and \`make\`"
WORD_AUR=" from the AUR"
WORD_PIP="the Python package "
WORD_HELPER="an AUR helper"
WORD_KEYS="Refreshing Arch Keyring..."
WORD_REPOS="Enabling Arch Repositories..."
if [ -n "${BARBS_USER:-}" ]; then
    WORD_GIT=""; WORD_AUR=""; WORD_PIP=""
    WORD_HELPER="a helper for installing more programs"
    WORD_KEYS="Checking that downloads are genuine..."
    WORD_REPOS="Adding places to download programs from..."
fi
### <<< plain words

### >>> install tips (tested by tools/tests/test-install-friendly.sh)
# desktop_tip N: a short hint to show while package N installs. Each tip stays
# for a few packages. Every one is a real Aegix shortcut.
desktop_tip() {
    case $(( ($1 / 6) % 8 )) in
        0) echo "Tip: Super + Enter opens a terminal." ;;
        1) echo "Tip: Super + D starts any program by name." ;;
        2) echo "Tip: Super + F1 shows the built-in guide." ;;
        3) echo "Tip: Super + Q closes the window you are in." ;;
        4) echo "Tip: Super + W opens the web browser." ;;
        5) echo "Tip: Super + Shift + W opens the Wi-Fi menu." ;;
        6) echo "Tip: Super + Backspace locks, restarts or shuts down." ;;
        7) echo "Tip: Click the date in the top bar for a calendar." ;;
    esac
}
# tip_line: the tip for the current package, only when install.sh runs us.
tip_line() {
    [ -n "${BARBS_USER:-}" ] || return 0
    printf '\\n\\n%s (Super is the Windows key.)' "$(desktop_tip "${n:-0}")"
}
### <<< install tips

# Output log file
LOG_FILE="/root/barbs-output.log"
ERROR_LOG="/root/barbs-errors.log"
INSTALL_LOG="/root/barbs-install.log"

#==============================================================================
# UTILITY FUNCTIONS
#==============================================================================

# Display error message and exit
error() {
    printf "%s\n" "$1" >&2
    exit 1
}

# Log a message to the console
log_message() {
    echo "[$(date "+%Y-%m-%d %H:%M:%S")] $1"
}

### >>> status helpers (tested by tools/tests/test-barbs-status.sh)
# install.sh reads the result from /root/barbs-status to decide what its
# closing screen says: "installed" only when the desktop can actually start.
failed_packages=()
# ok once finish_setup has run to its end.
SETUP_STATE=incomplete

# desktop_usable USER: X, the suckless programs and the user's X config exist.
desktop_usable() {
    local c
    for c in Xorg startx dwm st dmenu dwmblocks; do
        command -v "$c" >/dev/null 2>&1 || return 1
    done
    [ -f "${BARBS_HOME_BASE:-/home}/$1/.config/x11/xinitrc" ]
}

# write_status USER FILE
write_status() {
    local state=incomplete failed="${#failed_packages[@]}" missing
    if desktop_usable "$1"; then state=ok; fi
    # Under install.sh, count what is really missing: this run may have ended
    # before it got to the rest of the list.
    if [ -n "${BARBS_USER:-}" ] && declare -F missing_programs >/dev/null; then
        missing="$(missing_programs)"
        failed="$(printf '%s' "$missing" | grep -c . || true)"
        [ -z "$missing" ] || printf 'NOT INSTALLED: %s\n' $missing >> "${ERROR_LOG:-/dev/null}"
    fi
    printf 'desktop=%s\nfailed=%s\nsetup=%s\n' "$state" "$failed" "$SETUP_STATE" > "$2"
}

# status_on_exit USER FILE: report the result however the script ends. This
# script runs with "set -e", so a late, harmless failure would otherwise leave
# no report, and install.sh would call a finished desktop unfinished.
status_on_exit() {
    # shellcheck disable=SC2064
    trap "write_status '$1' '$2'" EXIT
}
### <<< status helpers

### >>> resume helpers (tested by tools/tests/test-install-recovery.sh)
# Under install.sh this script can be run again after a lost connection or a
# failure. Finished programs are recorded here and skipped the next time.
BARBS_DONE="${BARBS_DONE:-/root/barbs-done}"
BARBS_LIST="${BARBS_LIST:-/root/aegix-programs.csv}"
already_done() { [ -n "${BARBS_USER:-}" ] && grep -qxF -- "$1" "$BARBS_DONE" 2>/dev/null; }
mark_done() { [ -z "${BARBS_USER:-}" ] || printf '%s\n' "$1" >> "$BARBS_DONE"; }

# Same check as is_online in install.sh (a test compares them). Names must
# resolve in here too: changing networks can leave this chroot with the old
# network's name server. Stopping helps then, because install.sh starts us
# again with the current one.
net_online() {
  local body
  if body="$(curl -sS -m 6 http://ping.archlinux.org/nm-check.txt 2>/dev/null)"; then
    [[ "$body" == "NetworkManager is online"* ]]
    return
  fi
  ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1 || return 1
  timeout 10 getent hosts archlinux.org >/dev/null 2>&1 || timeout 10 getent hosts github.com >/dev/null 2>&1
}

# missing_programs: every program on the list that is not installed yet.
missing_programs() {
    local t p rest
    [ -r "$BARBS_LIST" ] || return 0
    while IFS=, read -r t p rest; do
        [ -z "$p" ] || already_done "$t,$p" || printf '%s\n' "$p"
    done < "$BARBS_LIST"
}

# stop_on_ctrl_c: pacman and others catch Ctrl+C and end normally, so without
# this the script would lose one program and carry on with the next.
stop_on_ctrl_c() { trap 'exit 130' INT; }

# net_back: true when the internet works, or comes back within half a minute.
net_back() {
    local start=$SECONDS
    while ! net_online; do
        [ $((SECONDS - start)) -lt "${AEGIX_NET_WAIT:-30}" ] || return 1
        whiptail --title "${BOX_TITLE:-}" --infobox "The internet connection dropped. Waiting for it to come back..." 8 70
        sleep 1
    done
}

# install_program TAG PROGRAM COMMENT
install_program() {
    case "$1" in
        "A") aur_repo_install "$2" "$3" ;;
        "G") git_make_install "$2" "$3" ;;
        "P") pip_install "$2" "$3" ;;
        *) official_repo_install "$2" "$3" ;;
    esac
}

# stop_offline: end with 75, which tells install.sh to bring the internet back
# and run us again. write_status reports what is missing.
stop_offline() {
    log_message "The internet connection was lost. Stopping here."
    exit 75
}
### <<< resume helpers

#==============================================================================
# PACKAGE MANAGEMENT FUNCTIONS
#==============================================================================

# git never asks for a name or password here, and gives up on a download that
# has stalled for a minute, so a dropped connection is noticed.
GIT_LIMITS=(GIT_TERMINAL_PROMPT=0 GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=60)
# Under install.sh the AUR packages skip their own test suites: those ran when
# the package was made, and for a big program they double the compile time.
AUR_FLAGS=()
[ -z "${BARBS_USER:-}" ] || AUR_FLAGS=(--mflags=--nocheck)

# AUR packages download their sources with curl, which waits for ever by
# default when the connection dies halfway. install.sh can only pause once
# something has failed. This writes a makepkg configuration, for this install
# only, that gives up after half a minute without data.
MAKEPKG_LIMITS="${MAKEPKG_LIMITS:-/tmp/aegix-makepkg.conf}"
limit_downloads() {
    cat > "$MAKEPKG_LIMITS" << 'LIMITS'
source /etc/makepkg.conf
for _f in /etc/makepkg.conf.d/*.conf; do [ -r "$_f" ] && source "$_f"; done
DLAGENTS=("${DLAGENTS[@]/ -o %o/ --connect-timeout 20 --speed-limit 1000 --speed-time 30 -o %o}")
LIMITS
    chmod 644 "$MAKEPKG_LIMITS"
    GIT_LIMITS+=("MAKEPKG_CONF=$MAKEPKG_LIMITS")
}
git_as_user() { sudo -u "${user_name}" env "${GIT_LIMITS[@]}" git "$@"; }

# Install a package using pacman
pacman_install() {
    pacman --noconfirm --needed -S "$1" >> "${LOG_FILE}" 2>&1
}

# Refresh package keys based on init system
refresh_keys() {
    case "$(readlink -f /sbin/init)" in
        *systemd*)
            whiptail --infobox "$WORD_KEYS" 7 50
            pacman --noconfirm -S archlinux-keyring >> "${LOG_FILE}" 2>&1
            ;;
        *)
            whiptail --infobox "$WORD_REPOS" 7 50

            # Remove [community] section if it exists
            if grep -q "^\[community\]" /etc/pacman.conf; then
                whiptail --infobox "Removing [community] section from pacman.conf..." 7 60
                # Delete the [community] section and the Include line that follows it
                sed -i '/^\[community\]/,/^Include = \/etc\/pacman.d\/mirrorlist-arch$/d' /etc/pacman.conf
                log_message "Removed [community] section from pacman.conf"
            fi

            if ! grep -q "^\[universe\]" /etc/pacman.conf; then
                cat << EOF >> /etc/pacman.conf
[universe]
Server = https://universe.artixlinux.org/\$arch
Server = https://mirror1.artixlinux.org/universe/\$arch
Server = https://mirror.pascalpuffke.de/artix-universe/\$arch
Server = https://mirrors.qontinuum.space/artixlinux-universe/\$arch
Server = https://mirror1.cl.netactuate.com/artix/universe/\$arch
Server = https://ftp.crifo.org/artix-universe/\$arch
Server = https://artix.sakamoto.pl/universe/\$arch
EOF
                pacman -Sy --noconfirm >> "${LOG_FILE}" 2>&1
            fi

            pacman --noconfirm --needed -S artix-keyring artix-archlinux-support >> "${LOG_FILE}" 2>&1

            # Only add extra repository, skip community
            for repo in extra; do
                grep -q "^\[$repo\]" /etc/pacman.conf ||
                    echo "[$repo]
Include = /etc/pacman.d/mirrorlist-arch" >> /etc/pacman.conf
            done

            pacman -Sy >> "${LOG_FILE}" 2>&1
            pacman-key --populate archlinux >> "${LOG_FILE}" 2>&1
            ;;
    esac
}

# Manually install AUR helper
manual_install() {
    pacman -Qq "$1" && return 0

    whiptail --infobox "Installing \"$1\", ${WORD_HELPER}..." 7 60
    sudo -u "${user_name}" mkdir -p "${src_repo_dir}/$1"

    git_as_user -C "${src_repo_dir}" clone --depth 1 --single-branch \
        --no-tags -q "https://aur.archlinux.org/$1.git" "${src_repo_dir}/$1" ||
        {
            cd "${src_repo_dir}/$1" || return 1
            git_as_user pull --force origin HEAD
        }

    cd "${src_repo_dir}/$1" || exit 1
    sudo -u "${user_name}" env "${GIT_LIMITS[@]}" makepkg --noconfirm -si >> "${LOG_FILE}" 2>&1 || return 1
}

# Install from official repositories
official_repo_install() {
    log_message "[$n/$user_program_count] Installing official package: $1" | tee -a "${INSTALL_LOG}"
    whiptail --title "$BOX_TITLE" --infobox "Installing \`$1\` ($n of $user_program_count). $1 $2$(tip_line)" 12 70

    if pacman_install "$1"; then
        log_message "SUCCESS: $1" | tee -a "${INSTALL_LOG}"
        return 0
    else
        log_message "FAILED: $1" | tee -a "${INSTALL_LOG}" "${ERROR_LOG}"
        return 1
    fi
}

# Install from a git repository with make
git_make_install() {
    program_name="${1##*/}"
    program_name="${program_name%.git}"
    dir="${src_repo_dir}/${program_name}"

    log_message "[$n/$user_program_count] Installing git+make package: $program_name from $1" | tee -a "${INSTALL_LOG}"
    whiptail --title "$BOX_TITLE" \
        --infobox "Installing \`$program_name\` ($n of $user_program_count)${WORD_GIT}. $(basename "$1") $2$(tip_line)" 12 70

    git_as_user -C "${src_repo_dir}" clone --depth 1 --single-branch \
        --no-tags -q "$1" "${dir}" >> "${LOG_FILE}" 2>&1 ||
        {
            cd "${dir}" || return 1
            git_as_user pull --force origin HEAD >> "${LOG_FILE}" 2>&1
        }

    cd "${dir}" || exit 1

    if make >> "${LOG_FILE}" 2>&1 && make install >> "${LOG_FILE}" 2>&1; then
        log_message "SUCCESS: $program_name" | tee -a "${INSTALL_LOG}"
        cd /tmp || return 1
        return 0
    else
        log_message "FAILED: $program_name (git+make)" | tee -a "${INSTALL_LOG}" "${ERROR_LOG}"
        cd /tmp || return 1
        return 1
    fi
}

# Install from AUR
aur_repo_install() {
    log_message "[$n/$user_program_count] Installing AUR package: $1" | tee -a "${INSTALL_LOG}"
    whiptail --title "$BOX_TITLE" \
        --infobox "Installing \`$1\` ($n of $user_program_count)${WORD_AUR}. $1 $2$(tip_line)" 12 70

    if echo "${aur_installed_packages}" | grep -q "^$1$"; then
        log_message "SKIPPED: $1 (already installed)" | tee -a "${INSTALL_LOG}"
        return 0
    fi

    if sudo -u "${user_name}" env "${GIT_LIMITS[@]}" ${AUR_HELPER} -S --noconfirm "${AUR_FLAGS[@]}" "$1" >> "${LOG_FILE}" 2>&1; then
        log_message "SUCCESS: $1" | tee -a "${INSTALL_LOG}"
        return 0
    else
        log_message "FAILED: $1 (AUR)" | tee -a "${INSTALL_LOG}" "${ERROR_LOG}"
        return 1
    fi
}

# Install Python packages with pip
pip_install() {
    log_message "[$n/$user_program_count] Installing pip package: $1" | tee -a "${INSTALL_LOG}"
    whiptail --title "$BOX_TITLE" \
        --infobox "Installing ${WORD_PIP}\`$1\` ($n of $user_program_count). $1 $2$(tip_line)" 12 70

    [ -x "$(command -v "pip")" ] || pacman_install python-pip >> "${LOG_FILE}" 2>&1

    if yes | pip install "$1" >> "${LOG_FILE}" 2>&1; then
        log_message "SUCCESS: $1" | tee -a "${INSTALL_LOG}"
        return 0
    else
        log_message "FAILED: $1 (pip)" | tee -a "${INSTALL_LOG}" "${ERROR_LOG}"
        return 1
    fi
}

# Process the program list and install programs
installation_loop() {
    # Copy or download the program list
    if [ -f "${user_programs_to_install}" ]; then
        cp "${user_programs_to_install}" "${PROGRAMS_CSV}"
    else
        curl -Ls "${user_programs_to_install}" | sed '/^#/d' > "${PROGRAMS_CSV}"
    fi

    user_program_count=$(wc -l < "${PROGRAMS_CSV}")
    aur_installed_packages=$(pacman -Qqm)

    log_message "========================================" | tee -a "${INSTALL_LOG}"
    log_message "Starting installation of $user_program_count packages" | tee -a "${INSTALL_LOG}"
    log_message "========================================" | tee -a "${INSTALL_LOG}"

    n=0
    failed_packages=()

    while IFS=, read -r tag program comment; do
        n=$((n + 1))

        # Clean up comment formatting if needed
        if echo "$comment" | grep -q "^\".*\"$"; then
            comment="$(echo "$comment" | sed -E "s/(^\"|\"$)//g")"
        fi

        already_done "$tag,$program" && continue

        case "$tag" in
            "A") kind="AUR" ;;
            "G") kind="GIT" ;;
            "P") kind="PIP" ;;
            *) kind="OFFICIAL" ;;
        esac

        # Try to install, continue on failure but track it. When the failure is
        # a lost connection, every program after it would fail too: wait for
        # the internet, or stop so install.sh can bring it back.
        if install_program "$tag" "$program" "$comment"; then
            mark_done "$tag,$program"
        elif [ -n "${BARBS_USER:-}" ] && { ! net_online || [ "$kind" = "OFFICIAL" ]; }; then
            # Repository packages get a second try even when the internet is
            # there: a short dropout may already be over.
            net_back || stop_offline
            if install_program "$tag" "$program" "$comment"; then
                mark_done "$tag,$program"
            else
                failed_packages+=("$kind: $program")
            fi
        else
            failed_packages+=("$kind: $program")
        fi
    done < "${PROGRAMS_CSV}"

    log_message "========================================" | tee -a "${INSTALL_LOG}"
    log_message "Installation loop complete" | tee -a "${INSTALL_LOG}"

    if [ ${#failed_packages[@]} -gt 0 ]; then
        log_message "FAILED PACKAGES (${#failed_packages[@]}):" | tee -a "${INSTALL_LOG}" "${ERROR_LOG}"
        for pkg in "${failed_packages[@]}"; do
            log_message "  - $pkg" | tee -a "${INSTALL_LOG}" "${ERROR_LOG}"
        done
        log_message "Check ${ERROR_LOG} for details" | tee -a "${INSTALL_LOG}"
    else
        log_message "All packages installed successfully!" | tee -a "${INSTALL_LOG}"
    fi
    log_message "========================================" | tee -a "${INSTALL_LOG}"
}

#==============================================================================
# CONFIGURATION FUNCTIONS
#==============================================================================

# Install configuration files from git repository
gohan_install() {
    whiptail --infobox "Downloading and installing config files..." 7 60

    # Determine which branch to use
    [ -z "$3" ] && branch="main" || branch="${REPO_BRANCH}"

    # Create temporary directory
    dir=$(mktemp -d)

    # Create destination directory if it doesn't exist
    [ ! -d "$2" ] && mkdir -p "$2"

    # Set ownership
    chown "${user_name}:wheel" "$dir" "$2"

    # Clone repository
    git_as_user -C "${src_repo_dir}" clone --depth 1 \
        --single-branch --no-tags -q --recursive -b "$branch" \
        --recurse-submodules "$1" "$dir"

    # Copy files to destination
    sudo -u "${user_name}" cp -rfT "$dir" "$2"
}

# Install NeoVim plugins
vim_plugin_install() {
    whiptail --infobox "Installing neovim plugins..." 7 60

    mkdir -p "/home/${user_name}/.config/nvim/autoload"
    curl -Lsf --connect-timeout 10 --max-time 90 "https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim" > "/home/${user_name}/.config/nvim/autoload/plug.vim" ||
        { rm -f "/home/${user_name}/.config/nvim/autoload/plug.vim"; return 1; }
    chown -R "${user_name}:wheel" "/home/${user_name}/.config/nvim"
    timeout 300 sudo -u "${user_name}" nvim --headless +"PlugInstall --sync" +qa < /dev/null
}

#==============================================================================
# USER MANAGEMENT FUNCTIONS
#==============================================================================

# Prompt for new username and password
get_user_and_pw() {
    user_name=$(whiptail --inputbox "Enter a username for logging into your Aegix graphical environment." 10 60 3>&1 1>&2 2>&3 3>&1) || exit 1

    while ! echo "$user_name" | grep -q "^[a-z_][a-z0-9_-]*$"; do
        user_name=$(whiptail --nocancel --inputbox "The username you entered is not valid. Provide a username beginning with a letter, with only lowercase letters, - or _." 10 60 3>&1 1>&2 2>&3 3>&1)
    done

    pass1=$(whiptail --nocancel --passwordbox "Enter a passphrase for that user." 10 60 3>&1 1>&2 2>&3 3>&1)
    pass2=$(whiptail --nocancel --passwordbox "Retype your passphrase." 10 60 3>&1 1>&2 2>&3 3>&1)

    while ! [ "$pass1" = "$pass2" ]; do
        unset pass2
        pass1=$(whiptail --nocancel --passwordbox "Passphrases do not match.\\n\\nTry again." 10 60 3>&1 1>&2 2>&3 3>&1)
        pass2=$(whiptail --nocancel --passwordbox "Retype your passphrase." 10 60 3>&1 1>&2 2>&3 3>&1)
    done
}

# Check if user already exists
user_check() {
    ! { id -u "$user_name" >> "${LOG_FILE}" 2>&1; } ||
        whiptail --title "WARNING" --yes-button "CONTINUE" \
            --no-button "No wait..." \
            --yesno "The user \`$user_name\` already exists on this system. Proceeding will OVERWRITE any conflicting user configuration for this user.\\n\\nUser $user_name's password will also be updated to what you just entered." 14 70
}

# Add user and set password
add_user_and_pw() {
    whiptail --infobox "Adding user \"$user_name\"..." 7 50

    useradd -m -g wheel -s /bin/zsh "$user_name" >> "${LOG_FILE}" 2>&1 ||
        usermod -a -G wheel "$user_name" && mkdir -p /home/"$user_name" && chown "$user_name":wheel /home/"$user_name"

    # Supplementary groups the Aegix desktop actually needs. Without `video`
    # the backlight (/sys/class/backlight/*/brightness, root:video 664) is
    # unwritable and brightness controls silently need root; the others cover
    # TTY/seat access, serial devices, printing, and removable media. Added
    # only when the group exists, since group sets vary across installs.
    for grp in video tty seat input audio uucp lp plugdev storage network; do
        getent group "$grp" >/dev/null 2>&1 &&
            usermod -a -G "$grp" "$user_name" >> "${LOG_FILE}" 2>&1
    done
    log_message "Added $user_name to desktop groups: $(id -nG "$user_name" 2>/dev/null)"

    export src_repo_dir="/home/$user_name/.local/src"
    mkdir -p "$src_repo_dir"
    chown -R "$user_name":wheel "$(dirname "$src_repo_dir")"

    echo "$user_name:$pass1" | chpasswd
    unset pass1 pass2
}

#==============================================================================
# DIALOG FUNCTIONS
#==============================================================================

# Display welcome message
welcome_message() {
    whiptail --title "aegixlinux.org" \
        --msgbox "                    Welcome to BARBS!\\n\\n                    B - Beach \\n                    A - Automation \\n                    R - Routine for \\n                    B - Building \\n                    S - Systems.\\n\\nIf you made it here from the Aegix install.sh script, your base system is installed. We're now inside a chroot, and you're ready to commence with BARBS to set up a graphical environment.\\n\\nBARBS can also be run standalone, in some cases, on top of other distros." 21 60
}

# Display pre-installation message
pre_install_message() {
    whiptail --title "Ready?" --yes-button "Let's go!" \
        --no-button "No. Cancel BARBS!" \
        --yesno "Time to get up and stretch a bit.\\n\\nBARBS is about to run its lengthy installation routines.\\n\\nWe'll keep you notified how it's going along the way." 13 60 || {
        clear
        exit 1
    }
}

# Display completion message
finale() {
    whiptail --title "All done!" \
        --msgbox "Congrats! You're done with BARBS.\\n\\nIf you got here the traditional route from install.sh, you'll be returned to your nice, new system.\\n\\nOn reboot, log in on TTY1 and dwm will start automatically.\\n\\nEnjoy\\nAegix" 16 90
}

#==============================================================================
# SYSTEM CONFIGURATION FUNCTIONS
#==============================================================================

# Configure system locale to use 24-hour time format
configure_24hour_time() {
    whiptail --infobox "Configuring system to use 24-hour time format..." 7 60

    # Generate en_DK BEFORE pointing LC_TIME at it. The stock /etc/locale.gen
    # ships every locale commented out, so an unanchored grep for the entry
    # matches the "#en_DK.UTF-8 UTF-8" line and wrongly concludes it is already
    # enabled: the locale never gets generated, and every program that calls
    # setlocale() strictly (rofi, among others) then dies on startup.
    if ! locale -a 2>/dev/null | grep -qi '^en_DK\.utf8$'; then
        sed -i 's/^#[[:space:]]*en_DK\.UTF-8 UTF-8/en_DK.UTF-8 UTF-8/' /etc/locale.gen
        grep -q '^en_DK\.UTF-8 UTF-8' /etc/locale.gen ||
            echo "en_DK.UTF-8 UTF-8" >> /etc/locale.gen
        locale-gen >> "${LOG_FILE}" 2>&1 || true
    fi

    # Only adopt the 24-hour locale if it actually exists now. A missing
    # LC_TIME costs 12-hour clocks; a broken one costs the whole desktop.
    if locale -a 2>/dev/null | grep -qi '^en_DK\.utf8$'; then
        grep -qx "LC_TIME=en_DK.UTF-8" /etc/locale.conf 2>/dev/null ||
            echo "LC_TIME=en_DK.UTF-8" >> /etc/locale.conf
        log_message "System configured to use 24-hour time format"
    else
        log_message "WARNING: en_DK.UTF-8 unavailable; leaving LC_TIME unset" | tee -a "${ERROR_LOG}"
    fi
}

# Configure pacman and makepkg settings
configure_pacman() {
    grep -q "ILoveCandy" /etc/pacman.conf || sed -i "/#VerbosePkgLists/a ILoveCandy" /etc/pacman.conf
    sed -Ei "s/^#(ParallelDownloads).*/\1 = 5/;/^#Color$/s/#//" /etc/pacman.conf
    sed -i "s/-j2/-j$(nproc)/;/^#MAKEFLAGS/s/^#//" /etc/makepkg.conf
}

# Setup user directories and files
setup_user_directories() {
    mkdir -p /home/$user_name/Downloads
    mkdir -p /home/$user_name/Documents
    mkdir -p /home/$user_name/Pictures
    mkdir -p /home/$user_name/Music
    mkdir -p /home/$user_name/Videos/obs
    mkdir -p /home/$user_name/code
    # AppImages have a documented home so users have somewhere obvious to put
    # them; the README explains the format and aegix-appimage.
    mkdir -p /home/$user_name/Applications

    # Copy background image to user's home if available
    # The skel may already provide the Aegix default wallpaper (MT_FUJI via the
    # ISO pipeline); only fall back to the downloaded background when absent.
    if [ -f /root/aegix-bg.jpg ] && [ ! -s "/home/$user_name/.local/share/bg" ]; then
        mkdir -p /home/$user_name/.local/share
        cp /root/aegix-bg.jpg /home/$user_name/.local/share/bg
    else
        log_message "User-selected background does not exist."
    fi

    chown -R $user_name:wheel /home/$user_name
}

# Configure touchpad for tap to click
configure_touchpad() {
    if [ -f /etc/X11/xorg.conf.d/40-libinput.conf ]; then return 0; fi
    cat > /etc/X11/xorg.conf.d/40-libinput.conf << EOF
Section "InputClass"
        Identifier "libinput touchpad catchall"
        MatchIsTouchpad "on"
        MatchDevicePath "/dev/input/event*"
        Driver "libinput"
        # Enable left mouse button by tapping
        Option "Tapping" "on"
EndSection
EOF
}

# Disable terminal beep
disable_terminal_beep() {
    if lsmod | grep "pcspkr" &> /dev/null; then
        log_message "pcspkr module is loaded, removing..."
        rmmod pcspkr || true
        echo "blacklist pcspkr" > /etc/modprobe.d/nobeep.conf
    else
        log_message "pcspkr module is not loaded, moving on..."
    fi
}

# Configure DBUS for runit
configure_dbus() {
    mkdir -p /var/lib/dbus/
    [ -s /var/lib/dbus/machine-id ] || dbus-uuidgen > /var/lib/dbus/machine-id
    # Guarded so login shells inside a running session reuse its bus
    # instead of each starting (and leaking) a new dbus-daemon.
    cat > /etc/profile.d/dbus.sh <<'DBUSEOF'
# Start a D-Bus session bus for this login, unless one is already set.
# Login shells opened inside a desktop session (terminals, apps resolving
# their environment) inherit the session's bus; starting another one for
# each of them leaks a dbus-daemon per shell. A value of "disabled:" means
# the caller turned the bus off on purpose, so it is left alone too.
if [ -z "$DBUS_SESSION_BUS_ADDRESS" ] && command -v dbus-launch >/dev/null 2>&1; then
	export $(dbus-launch)
fi
DBUSEOF
}

# Setup sudo configuration
configure_sudo() {
    echo "%wheel ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/barbs-temp
    echo "%wheel ALL=(ALL) NOPASSWD: ALL" >> /etc/sudoers
    echo "Defaults editor=/usr/bin/nvim" > /etc/sudoers.d/02-barbs-visudo-editor
    chmod 440 /etc/sudoers.d/02-barbs-visudo-editor
}

#==============================================================================
# MAIN EXECUTION
#==============================================================================

# finish_setup: everything that is not a program: the user's files, services,
# clock, touchpad, sudo. Safe to run more than once.
finish_setup() {
    local problems=0
    # Install configuration files. When the target /etc/skel carries the Aegix
    # dotfiles (seeded from the ISO by install.sh), useradd -m has already
    # populated the home and gohan is not consulted: the ISO is the single
    # source of truth. The gohan clone remains only as a fallback for running
    # BARBS standalone on a system without the Aegix skel.
    if [ ! -e "/home/${user_name}/.config/x11/xinitrc" ]; then
        gohan_install "${DOT_FILES_REPO}" "/home/${user_name}" "${REPO_BRANCH}"
        rm -rf "/home/${user_name}/.git/" "/home/${user_name}/README.md" "/home/${user_name}/LICENSE" "/home/${user_name}/FUNDING.yml"
    fi

    # Install NeoVim plugins if needed
    # (never in a settings-only run: that may well be offline)
    [ "${BARBS_SETUP_ONLY:-0}" != 1 ] && [ ! -s "/home/${user_name}/.config/nvim/autoload/plug.vim" ] &&
        { vim_plugin_install || log_message "WARNING: the neovim plugins were not installed" | tee -a "${ERROR_LOG}"; }

    # Additional system configuration
    disable_terminal_beep
    configure_24hour_time
    chsh -s /bin/zsh "${user_name}" >> "${LOG_FILE}" 2>&1

    # Create necessary user directories
    sudo -u "${user_name}" mkdir -p "/home/${user_name}/.cache/zsh/"
    sudo -u "${user_name}" mkdir -p "/home/${user_name}/.config/abook/"
    sudo -u "${user_name}" mkdir -p "/home/${user_name}/.config/mpd/playlists/"

    # Configure DBUS
    configure_dbus

    # Enable the Bluetooth service now that bluez-runit is installed, so the
    # blueman tray applet works from first boot. Guarded: skipped silently on
    # a system without the service directory.
    if [ -d /etc/runit/sv/bluetoothd ]; then
        ln -sf /etc/runit/sv/bluetoothd /etc/runit/runsvdir/default/
        log_message "Enabled bluetoothd runit service" | tee -a "${INSTALL_LOG}"
    else
        log_message "NOT FINISHED: Bluetooth is not installed" | tee -a "${ERROR_LOG}"
        problems=1
    fi

    # Configure touchpad
    configure_touchpad

    # Setup user directories and files
    setup_user_directories

    # Aegix keeps wheel passwordless by design: this is a single-user
    # workstation distro where the desktop itself (statusbar actions, power
    # controls, package tooling) is expected to act without a password prompt.
    # Move it out of /etc/sudoers into a dedicated drop-in so it survives
    # sudo package upgrades and is obvious to anyone auditing the system.
    log_message "Installing permanent NOPASSWD sudo for wheel..."
    # Checked before it replaces the temporary rule, so there is always one.
    # (sudo ignores files in that folder with a dot in the name.)
    rm -f /etc/sudoers.d/01-aegix-wheel.new
    printf '%%wheel ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/01-aegix-wheel.new
    chmod 440 /etc/sudoers.d/01-aegix-wheel.new
    if visudo -cf /etc/sudoers.d/01-aegix-wheel.new >> "${LOG_FILE}" 2>&1; then
        mv -f /etc/sudoers.d/01-aegix-wheel.new /etc/sudoers.d/01-aegix-wheel
        rm -f /etc/sudoers.d/barbs-temp
        sed -i '/%wheel ALL=(ALL) NOPASSWD: ALL/d' /etc/sudoers
    else
        log_message "NOT FINISHED: the sudo settings were not accepted" | tee -a "${ERROR_LOG}"
        rm -f /etc/sudoers.d/01-aegix-wheel.new
        problems=1
    fi

    if [ "$problems" = 0 ]; then SETUP_STATE=ok; fi
}

main() {
    # Take the password out of the environment before anything is started.
    local given_pass="${BARBS_PASS:-}"
    unset BARBS_PASS

    # Initialize log files. A resumed run adds to the full logs; the error log
    # always describes the last run.
    if [ -z "${BARBS_USER:-}" ]; then
        > "${LOG_FILE}"
        > "${INSTALL_LOG}"
    fi
    > "${ERROR_LOG}"

    log_message "BARBS v20260304.1 - Enhanced Logging Version" | tee -a "${INSTALL_LOG}"
    log_message "Log files: ${LOG_FILE}, ${ERROR_LOG}, ${INSTALL_LOG}" | tee -a "${INSTALL_LOG}"

    # install.sh asks for just the settings when the person finishes without
    # some of the programs.
    if [ -n "${BARBS_USER:-}" ] && [ "${BARBS_SETUP_ONLY:-0}" = 1 ]; then
        user_name="${BARBS_USER}"
        status_on_exit "${user_name}" /root/barbs-status
        stop_on_ctrl_c
        finish_setup
        return 0
    fi

    # Download program list if needed
    if [ ! -f "/root/aegix-programs.csv" ]; then
        log_message "Downloading program list..."
        curl -Lf --connect-timeout 10 --max-time 90 https://aegixlinux.org/aegix-programs.csv -o /root/aegix-programs.csv
    fi
    user_programs_to_install="/root/aegix-programs.csv"

    # If called from install.sh, use pre-set user credentials
    if [ -n "${BARBS_USER:-}" ] && [ -n "$given_pass" ]; then
        log_message "Running from install.sh, using pre-configured user: ${BARBS_USER}"
        user_name="${BARBS_USER}"
        pass1="$given_pass"
        status_on_exit "${user_name}" /root/barbs-status
        stop_on_ctrl_c
    else
        # Standalone mode: prompt for user info
        welcome_message || error "User exited."
        get_user_and_pw || error "User exited."
        user_check || error "User exited."
        pre_install_message || error "User exited."
    fi

    # System preparation
    refresh_keys || error "Error refreshing keyring. Consider doing so manually."

    # Install required base packages
    log_message "Installing required base packages..."
    for pkg in curl ca-certificates base-devel git zsh; do
        whiptail --title "Installing Required Packages" \
            --infobox "Installing \`$pkg\` which is required to install and configure other programs." 8 70
        pacman_install "$pkg"
    done

    # User setup
    add_user_and_pw || error "Error adding username and/or password."

    # System configuration
    configure_sudo
    configure_pacman
    [ -z "${BARBS_USER:-}" ] || limit_downloads

    # Install AUR helper
    manual_install ${AUR_HELPER} || error "Failed to install AUR helper."

    # Install user programs
    installation_loop

    finish_setup

    # Display completion message (install.sh shows its own closing screen)
    [ -n "${BARBS_USER:-}" ] || finale
}

# Execute main function
main
