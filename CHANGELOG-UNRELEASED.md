<!--
Changes that will ship in the NEXT Aegix ISO, newest at the top.

The contract:
- When a user-visible change lands, add one line here in (or beside) the
  commit that lands it. Write it for a user, not a developer.
- The site renders this file live at aegixlinux.org/#/releases as the
  "In development" section, straight from this branch. No site deploy needed.
- At release time the refresh-aegix-iso skill drains these entries into the
  GitHub release's "What's new" section and empties this file. Entries are
  written once, here, and never again.
- Plumbing (submodule bumps, mirror syncs, capture commits) does not get an
  entry. Site-only changes do not get an entry either: this file is the
  story of the ISO.
-->

- **A friendlier install**: the live USB opens with a Welcome box, and Start runs the installer. It asks for your keyboard layout first, so passwords are typed correctly. With no cable it lists nearby Wi-Fi networks to pick from (`sh aegix-wifi` does the same by hand), and the installed system remembers the network. The install ends on a clear screen: press Enter to turn the computer off, unplug the USB stick, turn it back on.
- **1080p screens are no longer oversized**: automatic scaling treated a 1080p laptop panel as HiDPI and scaled everything to 150%, so the dropdown terminal did not fit on screen. Screens 1920 pixels wide or less now stay at 100%. Sharper screens scale as before, and `aegix-dpi --set` still overrides.
- **Reinstalling now boots**: installing Aegix on a UEFI machine that already had Aegix left the firmware pointing at the old disk layout, so the new system never started. The installer now writes a correct boot entry every time and adds a standard fallback bootloader. The GRUB menu no longer lists firmware tools.
- Password menu (`passmenu-secure`) works on X11: it now opens in dmenu, and `--type` types with xdotool. It previously looked only for Wayland menus and could not start. The copied password now really is cleared from the clipboard after 45 seconds.
- `vpn`: keeps a session log that says why a connection dropped, and can stop idle timeouts with the new `vpn-keepalive` (set `VPN_KEEPALIVE_TARGETS` in the config).
- File manager: the trash now works in pcmanfm, removable drives mount from the sidebar, and right-click has a "Delete permanently" action that asks first.
