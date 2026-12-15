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
- **One key for the system menu**: `Super + Backspace` (lock, renew dwm, reboot, shut down). The duplicate `Super + Shift + Backspace` and `Super + Shift + Q` are unbound, and the font and cursor tools now say to renew dwm from that menu.
- **Keys match the `Super + F1` guide again**: `Super + R` opens the lf file manager and `Super + Shift + R` opens htop, as documented (both had drifted to programs a fresh install doesn't have). `Super + C`, `Super + F6`, `F7` and `F8` (chat, torrents, mail sync) are unbound; the guide now lists the Wi-Fi menu on `Super + Shift + W` and no longer mentions the removed keys.
- **`Super + F2`** shows "Coming soon": Aegix's own tutorial videos will live there.
- **Special character picker** (`Super + Shift + \``): 243 characters, up from 88, each with a name and search tags, so typing `acute`, `arrow` or `euro` finds what you want. Contributed from Mason's machine. The terminal version, `special-chars`, reads the same tagged list.
- **Leaner `~/.local/bin`**: removed 14 unused scripts. Seven Wayland-era AppImage helpers (`aegix-appimage` itself stays and still adds AppImages to the app menu), the duplicate emoji pickers `emojimenu-aegix`, `rofi-emoji` and `aegix-emoji` (`dmenuunicode` on `Super + \`` stays), the duplicate time zone tools `aegix-timezone-switcher`, `eastern-time` and `pacific-time` (`dmenu-tz-switcher`, from the clock and the menu, stays), and `ploop`, an old VPN keep-alive.
- **The modifier key is called Super everywhere**: the `Super + F1` guide, the dwm README and aegixlinux.org used to call it Ultra.
- **LTS fallback kernel**: new installs get `linux-lts` alongside `linux`. Both appear at the top of the GRUB menu, with `linux` as the default, so if a kernel update ever fails to boot, the long-term-support kernel is one arrow key away instead of a trip to a rescue USB.
