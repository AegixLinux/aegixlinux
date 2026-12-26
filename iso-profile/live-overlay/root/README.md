# Install Aegix Linux

The live USB opens a Welcome box. Press Enter on Start. If you chose Command
line, or the box is gone, start the installer by typing:

    sh install.sh

What happens next:

1. Pick your keyboard layout and test a few keys.
2. With no network cable, pick your Wi-Fi network from a list and type its
   password. The new system will remember it.
3. Answer the questions: the disk to install to, a computer name, a user
   name and passwords, and a disk password (encryption is mandatory on Aegix).
4. Wait. The rest is unattended.

## Before you start

    lsblk                # list disks; find your target, e.g. /dev/nvme0n1
    sh aegix-wifi        # join Wi-Fi by hand, any time

The installer needs the internet: it fetches the base system and the desktop
packages while it runs. A company network that asks for a username needs
`nmtui` instead of the list.

## What you get

Full-disk LUKS encryption, a btrfs root with subvolumes, runit as init, and
the Aegix desktop (dwm, st, dmenu, dwmblocks) built from source during the
install. Expect 20 to 60 minutes depending on your connection.

## When it finishes

The last screen says "Aegix Linux is installed!". Press Enter and the computer
turns off. When it is fully off, unplug the USB stick, then turn it back on.

## If something goes wrong

If the internet drops, the installer pauses, helps you reconnect, and carries
on by itself.

If a step fails, a box says which one and offers:

- Try again. In the first three steps this goes back to the summary with your
  answers kept, and the disk is prepared again. In the desktop step it carries
  on where it stopped: nothing is erased, finished programs are skipped.
- View log. The full log is /root/aegix-install.log, and is kept on the new
  system as /var/log/aegix-install.log.
- Command line.

Programs that could not be installed are listed on the new system in
/root/barbs-errors.log. Bring these files to https://aegixlinux.org or the
issue tracker and they will tell us exactly what broke.
