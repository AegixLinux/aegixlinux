# Aegix Linux live ISO: greet the first login on each terminal.
# The first console gets the Welcome box that starts the installer; every
# other terminal (second console, ssh) gets the banner.
if { [ -t 0 ] || [ -n "${AEGIX_TTY:-}" ]; } && [ -z "$AEGIX_WELCOMED" ]; then
    export AEGIX_WELCOMED=1
    _aegix_bin="${AEGIX_BIN_DIR:-/usr/local/bin}"
    if [ "${AEGIX_TTY:-$(tty 2>/dev/null)}" = /dev/tty1 ] && [ -x "$_aegix_bin/aegix-live-start" ]; then
        "$_aegix_bin/aegix-live-start"
    elif [ -x "$_aegix_bin/aegix-welcome" ]; then
        "$_aegix_bin/aegix-welcome"
    fi
    unset _aegix_bin
fi
