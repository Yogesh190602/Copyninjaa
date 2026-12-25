# Changelog

## [1.3.1] - 2026-12-25

### Fixed
- Auto-paste failed when `ydotoold` runs with its own `--socket-path` (for example as a system service) and `YDOTOOL_SOCKET` isn't set. The picker now finds the socket: `YDOTOOL_SOCKET` if set, then ydotool's default places, then the path a running `ydotoold` was started with
- ydotool is only used with a socket that belongs to you or root and that nobody else can replace, so another user's `/tmp/.ydotool_socket` never receives clip text
- `copyninja doctor` said "ydotoold running" whenever such a process existed. It now connects to the socket (without sending keys), and says what is wrong if it can't: not running, no permission, `YDOTOOL_SOCKET` pointing at a dead socket, or `ydotool.service` masked
- `copyninja doctor --fix` and `install.sh` leave the services alone when a usable `ydotoold` already answers, and never unmask a unit

### Added
- `copyninja doctor` warns when `auto_paste = false`, and when `YDOTOOL_SOCKET` differs between the shell and the desktop session

## [1.3.0] - 2026-12-25

### Added
- Install without cloning: `curl -fsSL https://raw.githubusercontent.com/Yogesh190602/copyninjaa/main/install.sh | bash`. Questions are asked on the terminal; `--yes` agrees up front, and without a terminal nothing that needs asking is done
- `copyninja doctor`: the health check is part of the program. `--fix` repairs what doesn't need root (services, history permissions, a bad `paste_mode`, a missing shortcut) and prints the commands that do; it never runs sudo. `doctor.sh` now just runs it
- `copyninja setup`: sets up the service, shortcut and window rules after installing a package; `--undo` reverts it
- `.deb` packages for Debian 12+ and Ubuntu 22.04+ (amd64, arm64) on each release, and PKGBUILDs for the AUR
- `copyninja pause [minutes]` and `copyninja resume` stop and continue recording; the picker shows it while paused
- `max_age_days` deletes unpinned clips after some days, from the backups and the sync folder too
- `ignore_apps` skips copies made in the listed apps. Works on Hyprland, Sway and X11; GNOME, KDE and other Wayland desktops don't reveal the focused window

### Changed
- `install.sh` and `uninstall.sh` read answers from the terminal instead of standard input; `uninstall.sh --yes` skips the questions and keeps your data
- Release binaries for arm64 are built on Ubuntu 22.04, so they run on older systems

## [1.2.3] - 2026-12-25

### Fixed
- `doctor.sh` detects sessions like the installer, checks required GTK4 and `notify-send` runtimes, treats session-optional tools as notes, and exits non-zero on failures
- `doctor.sh` and `install.sh` account for ydotool 0.1.x not needing a daemon; a missing `ydotool.service` unit is reported accurately
- `install.sh` checks that the CopyNinja daemon keeps running for 5 seconds instead of assuming it started, and shows its log otherwise
- `install.sh` verifies every prebuilt binary checksum and builds from source when a checksum is missing
- Hyprland 0.53+ gets the new window-rule syntax, and the rules an older installer wrote are converted without changing user-written lines
- Hyprland configured in Lua (`hyprland.lua` on 0.55+, always on 0.57+): `install.sh` prints the shortcut and window rule to paste instead of writing to `hyprland.conf`, which Hyprland ignores there
- Reinstalling on Hyprland, Sway or i3 leaves the config file unchanged
- KDE Plasma now has explicit shortcut setup instructions; README install paths and runtime descriptions are corrected

### Added
- CI checks formatting, clippy, Rust tests and shellcheck; release builds test first and include a native aarch64 runner
- MIT license

## [1.2.2] - 2026-10-15

### Changed
- On X11 and GNOME Wayland the daemon now waits for the X server to report clipboard changes (XFixes) instead of running `xclip` twice every 500 ms. Idle CPU use drops from about 4% of a core to zero, clips are stored within a few milliseconds instead of up to half a second later, quick successive copies are no longer missed, and copying the same text again moves it back to the top. Polling remains as a fallback when the X server lacks XFixes

## [1.2.1] - 2026-10-15

### Fixed
- Auto-paste did nothing in GNOME Text Editor and other GTK apps on GNOME Wayland. The focused window can't be identified there, and `install.sh` set `paste_mode = "terminal"`, which sends Ctrl+Shift+V. `paste_mode = "auto"` now pastes with Shift+Insert when the window is unknown (also putting the text in the primary selection, which terminals paste on Shift+Insert), so the same setting works in terminals and text editors
- `install.sh` no longer writes `paste_mode = "terminal"` on GNOME Wayland, and switches the config it generated before to `"auto"`; `doctor.sh` warns when GNOME Wayland is set to `"terminal"` or `"normal"`

## [1.2.0] - 2026-10-09

### Added
- Redesigned picker: the search field is the title bar and shows the clip count; search covers the full text, several words narrow the results, and matches are highlighted (the preview jumps to a match further in the text); text shows in monospace with ↵ marking line breaks; images get cached thumbnails with their dimensions and size; pin and delete buttons appear on hover; the footer shows keyboard shortcuts
- Themes: 13 built-in themes (`copyninja themes` lists them) and `theme = "auto"` to follow the system's light/dark setting, set under a new `[appearance]` config section along with per-color overrides, fonts, text size, window size and background opacity; `~/.config/copyninja/style.css` is applied on top for anything else
- Smarter previews: color codes show a swatch, links show their site, and file paths show the file names and folder
- Hovering a clip swaps its time for the pin and delete buttons
- Picker keys: ↑/↓ and Page Up/Page Down move the selection while typing in the search field; Escape clears the search before closing the picker
- `max_text_size_kb` config option (default: 1024)
- Sync now copies images (`sync_dir/images/`), syncs pins and unpins in both directions (the newest change wins), and deleting or clearing a clip removes it on every device
- Fallback to the ydotool 0.1.x key syntax shipped by Debian/Ubuntu
- `install.sh` supports apt, dnf and zypper as well as pacman
- `doctor.sh` checks for config problems, `/dev/uinput` access and history file permissions

### Changed
- Text is stored exactly as copied, including leading and trailing whitespace
- `install.sh` grants `/dev/uinput` access with a udev rule instead of adding the user to the `input` group (offered only as a fallback, with a warning)
- The systemd unit is also `WantedBy=default.target`, so the daemon starts at login on Hyprland, sway and i3
- New entries no longer duplicate their text in the legacy `text`/`preview` fields (old files still load)
- A bad or unknown config key is skipped with a warning; the rest of the config still applies
- `paste_mode` only accepts `auto`, `terminal` or `normal`
- Pressing the hotkey while the picker is open shows the existing window instead of opening a second one
- Building from source needs Rust 1.89 or newer

### Fixed
- Clipboard entries were lost when the daemon, picker and sync thread wrote the history at the same time; every change now holds a file lock
- Config errors were never logged, and one bad value reset every setting to its default
- `~` in config paths wasn't expanded
- `max_image_size_mb` was ignored, and copying a huge file in a file manager read it all into memory
- Sync: new copies weren't exported until another device wrote, imports ignored `max_entries`, pruned clips came back, deletions didn't reach other devices and were exported again, pins from other devices were dropped, and the sync folder grew forever
- Auto-paste did nothing on KDE Wayland
- Pasting an image whose file was missing pasted the previous clipboard contents
- Search only matched the first 100 characters of a clip
- Once pinned clips filled `max_entries`, every new copy was dropped
- Terminals with reverse-DNS app IDs (Ghostty, Ptyxis, WezTerm) weren't detected for `paste_mode = "auto"`
- The X11 watcher read the whole clipboard image twice a second; it now uses the selection timestamp when available
- The daemon could fail to find the display when started before the desktop session, and changed environment variables unsafely while other threads were running
- Re-running `install.sh` while the daemon was running failed with "Text file busy"; it now replaces the binary in place and restarts the daemon, so updating no longer needs an uninstall
- `install.sh` installed the latest GitHub release even when the checkout was newer; it now builds the checkout from source unless the release is the same version
- `install.sh` overwrote and could delete the user's `TMPDIR`; `uninstall.sh` could delete user config lines that followed the window rules
- A manually started release built the default branch instead of the requested tag

### Security
- History, backups and images are readable only by the user (0600 files, 0700 image directory)
- Clips that password managers mark as secret (`x-kde-passwordManagerHint`) are not stored
- The sync folder is treated as untrusted: entry names are validated and image paths are rebuilt locally, so a file in the shared folder can no longer make CopyNinja delete or overwrite other files
- The last-resort `ydotool type` fallback only types single-line ASCII text and never into a terminal, where a typed newline would run a command

## [1.1.0] - 2026-03-23

### Added
- Runtime TOML config file (`~/.config/copyninja/config.toml`)
  - `max_entries` — max clipboard history entries (default: 50)
  - `max_backups` — backup file count for recovery (default: 3)
  - `history_file` — custom history file path
  - `log_level` — logging verbosity (default: info)
  - `auto_paste` — enable/disable auto-paste after selection (default: true)
- `copyninja --version` flag
- Corrupt JSON recovery with automatic backup rotation
- Pinned entries now survive pruning (bug fix)

### Fixed
- Pinned entries could be evicted when history reached max_entries

## [1.0.0] - 2026-03-22

### Added
- Initial Rust rewrite from Python
- Clipboard monitoring daemon (Wayland + X11)
- GTK4 picker UI with search, pin, delete, clear-all
- Auto-paste via wtype/xdotool/ydotool fallback chain
- Systemd user service integration
- D-Bus interface for external clipboard entry submission
- Catppuccin Mocha dark theme
