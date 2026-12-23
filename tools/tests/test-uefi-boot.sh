#!/usr/bin/env bash
# Tests for install_uefi_boot in install.sh, with fake firmware tools.
# Covers the 2026-12-22 bug: reinstalling left a boot entry pointing at the
# previous disk layout, so the machine never booted.
# Usage: ./test-uefi-boot.sh   (exit 0 = all asserts pass)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL="$HERE/../../iso-profile/live-overlay/root/install.sh"
fn="$(awk '/^### >>> uefi boot helper/,/^### <<< uefi boot helper/' "$INSTALL")"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
NEW=11111111-1111-1111-1111-111111111111; GONE=22222222-2222-2222-2222-222222222222; OTHER=33333333-3333-3333-3333-333333333333
cat > "$T/bin/blkid" <<X
#!/bin/sh
case "\$*" in *PART_ENTRY_UUID*) echo $NEW ;; *) printf '$NEW\n$OTHER\n' ;; esac
X
# In the install chroot lsblk has no udev database and prints nothing.
printf '#!/bin/sh\n' > "$T/bin/lsblk"
cat > "$T/bin/grub-install" <<'X'
#!/bin/sh
echo "$*" >> "$T/grub.log"
for a; do case $a in --efi-directory=*) e=${a#*=};; --bootloader-id=*) i=${a#*=};; esac; done
mkdir -p "$e/EFI/$i"; echo grub > "$e/EFI/$i/grubx64.efi"
X
cat > "$T/bin/efibootmgr" <<'X'
#!/bin/bash
db="$T/nvram"; [ -n "${NO_NVRAM:-}" ] && exit 2
case " $* " in
  *" -B "*) while [ "$1" != -b ]; do shift; done; sed -i "/^Boot$2/d" "$db" ;;
  *" -c "*) while [ $# -gt 0 ]; do case $1 in -d) d=$2;; -L) L=$2;; esac; shift; done
            echo "$d" > "$T/disk"; printf 'Boot00AA* %s\tHD(1,GPT,11111111-1111-1111-1111-111111111111,0x800,0x100000)/File(x)\n' "$L" >> "$db" ;;
  *) cat "$db" ;;
esac
X
chmod +x "$T"/bin/*; export T
n=0 bad=0
ok() { n=$((n+1)); if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; bad=$((bad+1)); fi; }
entry() { printf 'Boot%s* %s\tHD(1,GPT,%s,0x800,0x100000)/File(x)\n' "$1" "$2" "$3"; }
run() { rm -rf "$T/esp" "$T/grub.log"; mkdir "$T/esp"; PATH="$T/bin:$PATH" bash -c "set -euo pipefail; $fn
install_uefi_boot '$1' Aegix '$T/esp' '$T/esp'" > "$T/out" 2>&1; }

{ entry 0000 Aegix $GONE; entry 0001 Aegix $OTHER; entry 0002 "Aegix Other" $GONE; entry 0003 Windows $GONE; } > "$T/nvram"
run /dev/nvme0n1; rc=$?
ok "succeeds"                               "[ $rc = 0 ]"
ok "stale entry removed"                    "! grep -q '^Boot0000' '$T/nvram'"
ok "entry for another attached disk kept"   "grep -q '^Boot0001' '$T/nvram'"
ok "similarly named entry kept"             "grep -q '^Boot0002' '$T/nvram'"
ok "unrelated entry kept"                   "grep -q '^Boot0003' '$T/nvram'"
ok "new entry points at this disk"          "grep -q '^Boot00AA.*$NEW' '$T/nvram'"
ok "entry created on the right disk"        "[ \"\$(cat '$T/disk')\" = /dev/nvme0n1 ]"
ok "fallback bootloader present"            "cmp -s '$T/esp/EFI/BOOT/BOOTX64.EFI' '$T/esp/EFI/Aegix/grubx64.efi'"
ok "grub-install told to leave firmware"    "grep -q -- --no-nvram '$T/grub.log'"
run /dev/sda; ok "re-run leaves one entry for this disk" "[ \$(grep -c $NEW '$T/nvram') = 1 ]"
export NO_NVRAM=1; rc=0; run /dev/sda || rc=$?; unset NO_NVRAM
ok "read-only firmware: still installs"     "[ $rc = 0 ] && [ -f '$T/esp/EFI/BOOT/BOOTX64.EFI' ]"
ok "read-only firmware: warns"              "grep -q WARNING '$T/out'"
echo; echo "$n asserts, $bad failed"; [ $bad = 0 ]
