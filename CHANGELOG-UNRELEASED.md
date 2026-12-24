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
- **No more keyring popup**: on a fresh install, the first program that saved a secret (usually the browser) asked you to "Choose password for new keyring". The keyring is now created and unlocked with your login password when you log in.
- **Brave starts dark**: programs that ask the desktop whether you prefer dark (Brave, newer GTK programs) were told "no preference" on a fresh install and came up light. The desktop now says "prefer dark" until you choose otherwise.
- **Notifications keep their size**: with the NVIDIA driver on the new X server, notifications could come up three times too big after login. They now size themselves from the same setting as everything else.
- **A slip at the disk question no longer ends the install**: pressing Enter, a typo, or typing `yes` in lowercase used to stop the installer. It now asks again, and says nothing was erased. It also refuses a partition name where a whole disk is needed.
- **The calendar stays open**: clicking the date in the status bar opens a calendar in the middle of the screen, and it now stays there while you page through months or use other windows. To close it, click the date again, press Escape, or use its Close button. Fresh installs now include the calendar program: until now, clicking the date on a new install did nothing.
- **The installer has Aegix colours**: black background, magenta borders, cyan titles and warm yellow highlights, on every screen from the Welcome box to the finish.
- **The calendar matches your wallpaper**: it takes its colours from the same palette pywal builds from the wallpaper, and falls back to the GTK theme when there is none.
- **The installer's questions are guided screens now**: pick the disk from a list that says what each one is and what is on it (the USB stick you started from is never offered), then your name, one password for everything, a computer name and a time zone. A summary screen shows every choice with two buttons, Install and Change something, and nothing is erased until you confirm "Erase and install". The word LUKS is gone: it is your disk password, and it unlocks your encrypted disk.
- **A calmer, friendlier install**: once your questions are answered, the screen shows one box per step ("Step 2 of 4: Installing the base system", with the time spent) and the technical output goes to a log, which is kept on the new system at `/var/log/aegix-install.log`. If something fails, a box says in which step and shows the end of the log. While the desktop is set up you get tips for your first day, the finish screen lists three keys to try first and makes a sound, the Welcome box carries the Aegix logo, and a laptop on battery is asked to plug in.
- **Tidier keys and tools**: `Super + Scroll Lock` now works on a fresh install (screenkey, which shows the keys you press, is installed). The touchpad on/off keys that called a missing program are gone, and so are the torrent helper scripts.
- **Larger notifications**: wider, with bigger text.
- **Straight to your desktop**: after the disk password, a new install now opens your desktop without asking you to log in as well. The disk password is what protects the computer. If you would rather log in too, choose "Change something" on the summary screen; picking separate passwords switches it on for you.
