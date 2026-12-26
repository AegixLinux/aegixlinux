# fake-tui.sh: shared test helpers. Source it from a test script.
#
# Provides a temp dir $T, a $FAKE_BIN directory to put first on PATH, and a
# fake whiptail in it. The fake draws on stdout like the real one, logs its arguments to $FAKE_TUI_LOG and takes
# its answer from the next line of $FAKE_TUI_SCRIPT, written "exitcode|text"
# (text goes to stderr, as whiptail does). Message and info boxes need no
# answer and return 0. An exhausted script answers 255, like the Escape key.
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
FAKE_BIN="$T/bin"; mkdir -p "$FAKE_BIN"
export T FAKE_BIN FAKE_TUI_LOG="$T/tui.log" FAKE_TUI_SCRIPT="$T/tui.script"
: > "$FAKE_TUI_LOG"; : > "$FAKE_TUI_SCRIPT"

cat > "$FAKE_BIN/whiptail" <<'X'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_TUI_LOG"
# The real whiptail draws the screen on stdout. A dialog whose stdout is being
# captured would vanish and corrupt the captured value: make that visible.
printf '\033[2J<SCREEN>\n'
case " $* " in *" --msgbox "*|*" --infobox "*|*" --textbox "*) exit 0 ;; esac
line="$(head -n 1 "$FAKE_TUI_SCRIPT")"
[ -n "$line" ] || exit 255
sed -i 1d "$FAKE_TUI_SCRIPT"
printf '%s' "${line#*|}" >&2
exit "${line%%|*}"
X
chmod +x "$FAKE_BIN/whiptail"

# fake NAME 'body': put an executable fake command in $FAKE_BIN
fake() { printf '#!/bin/bash\n%s\n' "$2" > "$FAKE_BIN/$1"; chmod +x "$FAKE_BIN/$1"; }
# tui_script LINE...: the answers the next dialogs get, in order
tui_script() { : > "$FAKE_TUI_LOG"; printf '%s\n' "$@" > "$FAKE_TUI_SCRIPT"; }
# tui_saw TEXT: true when some dialog shown since tui_script contained TEXT
tui_saw() { grep -qF -- "$1" "$FAKE_TUI_LOG"; }

TESTS_RUN=0 TESTS_FAILED=0
# ok LABEL CONDITION...: CONDITION is evaluated as a shell command
ok() {
    local label="$1"; shift
    TESTS_RUN=$((TESTS_RUN + 1))
    if eval "$*"; then echo "  ok   $label"; else echo "  FAIL $label"; TESTS_FAILED=$((TESTS_FAILED + 1)); fi
}
finish() { echo; echo "$TESTS_RUN asserts, $TESTS_FAILED failed"; [ "$TESTS_FAILED" -eq 0 ]; }
