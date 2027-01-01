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

- **Notes and reminders on one key.** Press Super+R and type. Plain text becomes a note; "remind me to call home tomorrow at 3pm" becomes a reminder that stays on screen until you answer it. The file manager moved to Super+Shift+R; for the system monitor, type `htop` in a terminal.
- **Your computer can read to you.** Super+E opens `ear`: paste text or a link, or open a PDF, and listen. Super+C pauses and continues. Email moved to Super+Shift+E. The voices run on your own computer; the first time, `ear` offers to download them (about 400 MB).
- **Find any Claude session.** Super+/ opens one window with your Claude sessions from the terminal and the desktop app. Type to search everything that was said, and press Enter to open it. It keeps its index on your own computer.
- **The right time from the start.** A computer whose own clock is wrong now gets the right time during the install, and again whenever it goes online. On Wi-Fi it used to stay wrong.
- **Try again.** If an install step fails, you can try again with your answers kept, read the log, or go to the command line. A desktop setup that stopped carries on where it was, and nothing is erased.
- **Lost internet no longer ruins an install.** The installer pauses, helps you reconnect, and carries on.
- **The built-in guide explains Mod.** Super+F1 now says that Super and Mod are the same key.
- **The touchpad key works.** It turns the touchpad on and off, with a short notification. The `touchpad` command does the same.
