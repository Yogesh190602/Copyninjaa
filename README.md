# CopyNinja

A lightweight clipboard history manager for Linux desktops (Wayland & X11). Provides a **Super+Shift+V** clipboard panel — similar to Windows 11 — with a native GTK4 UI, search, pin, delete, and auto-paste.

Supports **text and images**, **cross-device sync**, and a **runtime config file**.

## Installation

| Distro | Install |
|--------|---------|
| **Any** (Arch, Fedora, openSUSE, Debian, Ubuntu, …) | the one-line install below |
| **Debian 12+, Ubuntu 22.04+** | the `.deb` from the [latest release](https://github.com/Yogesh190602/Copyninjaa/releases/latest) |
| **Arch** | the one-line install; AUR packages are prepared in [`packaging/aur`](packaging/aur) but not published yet |

### One line, any distro

```bash
curl -fsSL https://raw.githubusercontent.com/Yogesh190602/copyninjaa/main/install.sh | bash
```

Run it as your normal user. It installs the latest release to `~/.local/bin`, starts the daemon and sets the Super+Shift+V shortcut. It asks before installing missing packages (`pacman`, `apt`, `dnf` or `zypper`) or changing anything that needs `sudo`; without a terminal to ask on, it skips those. To agree up front, or to see the options:

```bash
curl -fsSL https://raw.githubusercontent.com/Yogesh190602/copyninjaa/main/install.sh | bash -s -- --yes
curl -fsSL https://raw.githubusercontent.com/Yogesh190602/copyninjaa/main/install.sh | bash -s -- --help
```

### Debian and Ubuntu package

Download the `.deb` for your machine (`amd64` or `arm64`), then:

```bash
sudo apt install ./copyninja_*.deb
copyninja setup        # as your normal user: service, shortcut, window rules
```

On GNOME and KDE Wayland, run `copyninja doctor --fix` afterwards: auto-paste needs access to `/dev/uinput`, and it prints the command for that. Some Debian releases have no `ydotool` package; there, clips on GNOME and KDE Wayland are copied but not pasted automatically.

### From source

```bash
git clone https://github.com/Yogesh190602/copyninjaa.git
cd copyninjaa
./install.sh
```

What `install.sh` does:
1. **Acquire the binary** — tries to download a prebuilt binary from the latest [GitHub Release](https://github.com/Yogesh190602/Copyninjaa/releases) matching your architecture (`x86_64` / `aarch64`), and installs it only after its SHA256 file verifies. In a checkout it builds from source instead when the release is another version or unusable (force that with `COPYNINJA_BUILD_FROM_SOURCE=1 ./install.sh`); without a checkout it stops and says so.
2. Install to `~/.local/bin/copyninja`
3. Set up the systemd user service (starts at login on every desktop, including plain Hyprland/Sway/i3)
4. Configure the Super+Shift+V keybinding for your DE. KDE Plasma displays exact manual steps because its global shortcut storage varies between Plasma versions and existing custom shortcuts. When Hyprland is configured in Lua (`hyprland.lua` on 0.55+, always on 0.57+), it prints the lines to paste instead of editing your code.
5. On **Wayland**, offer to install a udev rule giving your desktop session write access to `/dev/uinput`, which `ydotool` needs to send the paste keystroke. This grants access to `/dev/uinput` only; the old approach of joining the `input` group would let every program read all keyboards, so it's only offered as a fallback.
6. If an older version of the installer created `~/.config/copyninja/config.toml` on GNOME Wayland with `paste_mode = "terminal"`, switch it to `"auto"` (see [Paste mode](#paste-mode) below). A config you wrote or edited yourself is left alone.

### Update

Run the same install command again. It replaces the program in place, even while the daemon is running, restarts the daemon and keeps your history, config and shortcut. After updating a package, restart the daemon: `systemctl --user restart copyninja`.

### Uninstall

```bash
./uninstall.sh                                        # from a checkout, or:
curl -fsSL https://raw.githubusercontent.com/Yogesh190602/copyninjaa/main/uninstall.sh | bash

copyninja setup --undo && sudo apt remove copyninja   # the package
```

### Dependencies

The installer and the packages take care of these.

| Package | Purpose | Arch Linux |
|---------|---------|------------|
| `gtk4` | UI framework | `sudo pacman -S gtk4` |
| `wl-clipboard` | Wayland clipboard access | `sudo pacman -S wl-clipboard` |
| `wtype` | Wayland auto-paste | `sudo pacman -S wtype` |
| `xclip` | X11 clipboard access | `sudo pacman -S xclip` |
| `xdotool` | X11 auto-paste | `sudo pacman -S xdotool` |
| `ydotool` | GNOME Wayland auto-paste | `sudo pacman -S ydotool` |
| `libnotify` | Notifications | `sudo pacman -S libnotify` |
| `rustup` | Rust toolchain (only to build from source, Rust 1.89+) | `sudo pacman -S rustup && rustup default stable` |

## Health check

If something doesn't work, start here:

```bash
copyninja doctor          # check, and explain each problem
copyninja doctor --fix    # also repair what doesn't need root
```

It checks the daemon, config, shortcut, auto-paste, required tools and history file permissions, and exits with 1 when something failed. `--fix` starts and enables the services, makes the history private, sets a bad `paste_mode` back to `"auto"` and adds a missing shortcut. It never runs `sudo`: commands that need root are printed for you to run. (`./doctor.sh` in a checkout runs the same checks.)

## Privacy

CopyNinja has no network access of its own, and history and images are readable only by you, but they are **not encrypted**. Copies that password managers mark as secret (KeePassXC, KDE Wallet) are never stored.

**Pause.** Nothing is recorded until you resume, not even after a restart. The picker shows a notice with a Resume button.

```bash
copyninja pause           # until you resume
copyninja pause 30        # for 30 minutes
copyninja resume
```

**Delete old clips.** Off by default; pinned clips are kept. The time counts from when a clip was last copied or unpinned.

```toml
max_age_days = 7
```

**Ignore apps.** Copies made while one of these apps is focused are not even read:

```toml
ignore_apps = ["KeePassXC", "signal"]
```

Use the window class or app ID, in any case; for names like `org.keepassxc.KeePassXC` the last part is enough. `hyprctl activewindow`, `swaymsg -t get_tree` or `xdotool getactivewindow getwindowclassname` shows it. The clipboard doesn't say which app a copy comes from, so this goes by the focused window and **only works where that is visible**:

| Desktop | `ignore_apps` |
|---------|---------------|
| Hyprland, Sway, any X11 session | Works |
| GNOME Wayland, KDE Wayland, other Wayland compositors | **Does not work** for native Wayland apps: the desktop hides which window is focused, so their copies are stored as usual. Only apps running through XWayland can be recognized. Use `copyninja pause` instead |

A copy made by an app in the background, or right before switching windows, counts for the window that is focused at that moment.

**With sync:** ignored and paused copies are never written to the shared folder. While paused, a device takes in no new clips from the others (deletions still arrive) and catches up within a minute of resuming. Clips that get too old are also removed from the shared folder, but other devices keep their copy until their own `max_age_days` says otherwise, so set the same value everywhere. `ignore_apps` likewise applies to the device where the copy is made.

Restart the daemon after changing these settings: `systemctl --user restart copyninja`.

## Features

- **Clipboard monitoring** — event-driven everywhere: `wl-paste --watch` on wlroots compositors and KDE, X11 change notifications (XFixes) on X11 and on GNOME Wayland through XWayland. No polling, so it costs nothing while idle
- **Text & image support** — captures both text and images (PNG, JPEG, WebP, GIF, BMP) from clipboard
- **GTK4 picker** — keyboard-first, full-text search with highlighted matches, image thumbnails, color swatches for color codes, and tidy previews for links and file paths
- **Themes** — 13 built-in themes (Catppuccin, Tokyo Night, Dracula, Nord, Gruvbox, Rosé Pine, Adwaita), `auto` light/dark switching, custom colors, fonts, size and transparency, plus your own `style.css`
- **Pin entries** — keep frequently used snippets at the top (protected from pruning)
- **Auto-paste** — pastes into the previously focused window after selection (configurable)
- **Terminal-aware** — uses Ctrl+Shift+V in terminals, Ctrl+V elsewhere, and Shift+Insert (which pastes in both) where the focused window can't be identified, like on GNOME Wayland
- **Deduplication** — duplicate content is moved to the top, not stored twice
- **Cross-device sync** — optional file-based sync via Syncthing, Nextcloud, or any cloud folder
- **Crash recovery** — automatic backup rotation, recovers from corrupt history files
- **Private by default** — history and images are readable only by you; copies marked secret by password managers (KeePassXC, KDE Wallet) are never stored. [Pause recording](#privacy), delete old clips automatically, or ignore apps
- **Runtime config** — TOML config file, no rebuild needed to change settings; a bad setting is skipped with a warning instead of resetting everything
- **Multi-DE support** — GNOME, KDE, Hyprland, Sway, i3, and more
- **Systemd integration** — auto-starts on login, restarts on failure
- **Release builds** — GitHub Actions builds and publishes binaries for tagged releases

## Architecture

```
Daemon (copyninja daemon)             Picker (copyninja pick)
 - monitors clipboard (text + images)  - reads ~/.clipboard_history.json
 - detects MIME types automatically     - shows text previews & image thumbnails
 - deduplicates via MD5 hash           - copies selected entry to clipboard
 - stores entries as JSON              - auto-pastes via wtype/xdotool/ydotool
 - runs as systemd user service        - invoked by Super+Shift+V keybinding
 - optional sync watcher               - writes tombstones for sync deletes
```

**Auto-paste fallback chain** (the shortcut sent depends on [`paste_mode`](#paste-mode)):

| Priority | Tool | Environment |
|----------|------|-------------|
| 1 | `ydotool key` | **GNOME Wayland first** (Mutter drops `wtype` events — uinput bypasses it) |
| 2 | `wtype` | wlroots Wayland (Hyprland, Sway) |
| 3 | `xdotool` | X11 sessions, and XWayland windows on Wayland (skipped on GNOME Wayland — triggers Remote Desktop dialog) |
| 4 | `ydotool key` | Other Wayland compositors, e.g. KDE (uinput fallback) |
| 5 | `ydotool type` | Last resort, only for single-line plain-ASCII text and never into terminals (typing a newline would run a command) |
| 6 | Copy-only + notification | If all tools unavailable |

## Usage

The daemon starts automatically on login. Open the picker with **Super+Shift+V**.

### Picker Keybindings

| Key | Action |
|-----|--------|
| Type anything | Search the full text of every clip (several words narrow the results) |
| `↑` / `↓`, `Page Up` / `Page Down` | Move the selection |
| `Enter` or click | Copy & auto-paste the selected clip |
| `Ctrl+P` | Pin / unpin the selected clip |
| `Ctrl+D` | Delete the selected clip |
| `Ctrl+L` | Clear history (press again to confirm; pinned clips are kept) |
| `Escape` | Clear the search, or close the picker |

Hovering a clip shows its pin and delete buttons. Pressing the hotkey while the picker is open brings the existing window back instead of opening a second one.

### Service Commands

```bash
systemctl --user status copyninja       # Check daemon status
systemctl --user restart copyninja      # Restart daemon
journalctl --user -u copyninja -f       # Live logs
copyninja --version                      # Show version
copyninja doctor                         # Installation health check
```

### D-Bus Interface

Add entries programmatically:

```bash
dbus-send --session /com/copyninja/Daemon com.copyninja.Daemon.NewEntry string:"Some text"
```

## Configuration

Create `~/.config/copyninja/config.toml` to customize settings. All fields are optional — missing fields use defaults.

```toml
max_entries = 50          # Max clipboard history entries
max_backups = 3           # Number of backup files for crash recovery
log_level = "info"        # Logging: error, warn, info, debug
auto_paste = true         # Auto-paste after selecting an entry
paste_mode = "auto"       # Paste shortcut: "auto", "terminal", or "normal"
max_image_size_mb = 10    # Larger images are not saved
max_text_size_kb = 1024   # Larger text is not saved
max_age_days = 0          # Delete unpinned clips after this many days (0 = never)
ignore_apps = []          # Don't store copies from these apps, see Privacy

# Optional: cross-device sync
[sync]
enabled = false
sync_dir = ""             # e.g. "~/Syncthing/copyninja"
```

`~` is expanded in paths. A setting with a bad value or an unknown name is skipped (the rest still applies) and reported in the daemon log (`journalctl --user -u copyninja`) and by `copyninja doctor`. The picker reads the config each time it opens; restart the daemon after changing settings it uses (`max_entries`, `history_file`, sync, …).

| Setting | Default | Description |
|---------|---------|-------------|
| `max_entries` | 50 | Maximum clipboard history entries (pinned entries are never pruned) |
| `max_backups` | 3 | Backup file count for crash recovery |
| `history_file` | `~/.clipboard_history.json` | History file path |
| `log_level` | `info` | Log verbosity |
| `auto_paste` | `true` | Auto-paste after selection |
| `paste_mode` | `"auto"` | Paste shortcut mode — see [Paste mode](#paste-mode) below |
| `image_dir` | `~/.local/share/copyninja/images/` | Image storage directory |
| `max_image_size_mb` | 10 | Max image size to capture (MB) |
| `max_text_size_kb` | 1024 | Max text size to capture (KB) |
| `sync.enabled` | `false` | Enable cross-device sync |
| `sync.sync_dir` | _(empty)_ | Path to sync folder |
| `appearance.*` | see [Appearance](#appearance) | Theme, colors, fonts, size, opacity |

### Appearance

Pick a theme and fine-tune the picker under `[appearance]`. Run `copyninja themes` to list the built-in themes.

```toml
[appearance]
theme = "catppuccin-mocha"   # or "auto" to follow your system's light/dark setting
dark_theme = "catppuccin-mocha"   # used by "auto"
light_theme = "catppuccin-latte"  # used by "auto"
font = ""                    # interface font, e.g. "Inter" ("" = system font)
mono_font = "monospace"      # font for clip text, e.g. "JetBrains Mono"
font_size = 13               # base text size in pixels (8–32)
width = 460                  # window size in pixels
height = 580
opacity = 1.0                # 0.5–1.0; below 1.0 the background turns translucent

# Override any color of the chosen theme
[appearance.colors]
accent = "#89b4fa"
```

| Theme | Kind |
|-------|------|
| `catppuccin-mocha` *(default)*, `catppuccin-macchiato`, `catppuccin-frappe` | dark |
| `catppuccin-latte` | light |
| `tokyo-night`, `dracula`, `nord`, `gruvbox-dark`, `rose-pine`, `adwaita-dark` | dark |
| `gruvbox-light`, `rose-pine-dawn`, `adwaita` | light |
| `auto` | `dark_theme` or `light_theme`, following the system setting |

Colors you can override: `background` (window), `bar` (search bar and footer), `border` (dividers), `surface` (search field, selected clip, key caps), `surface_strong` (hovered buttons), `text`, `subtext` (secondary text on the selected clip), `muted` (times, hints, placeholders), `accent` (selection edge, focus ring, search highlights), `pin` and `danger`. Use `#rgb` or `#rrggbb`.

For anything else, create `~/.config/copyninja/style.css`. It's GTK CSS, applied on top of the theme. Every rule should start with `window.copyninja`. These classes are available:

| Selector | What it styles |
|----------|----------------|
| `.topbar`, `entry.search-field` | Search bar and field |
| `list.clips > row.clip`, `row.clip:selected` | A clip, and the selected one |
| `row.section`, `.section-label` | "Pinned" / "Recent" headings |
| `.clip-text` | Text previews (monospace) |
| `.clip-title`, `.clip-sub`, `.clip-meta`, `.clip-time` | Titles, link addresses and folders, details, times |
| `.thumb`, `.pin-mark` | Image thumbnails, the pin mark |
| `button.row-action`, `.pinned`, `.delete` | Pin and delete buttons |
| `.footer`, `.key`, `.hint`, `.status`, `button.clear` | Footer |
| `.empty-icon`, `.empty-title`, `.empty-body` | Empty and no-match messages |

Theme colors are available in `style.css` as `@cn_background`, `@cn_accent`, and so on. For example:

```css
window.copyninja list.clips > row.clip:selected { box-shadow: inset 4px 0 @cn_accent; }
window.copyninja .clip-text { font-size: 13px; }
```

The picker reads the config and `style.css` each time it opens, so changes show up the next time you press Super+Shift+V.

### Paste mode

Controls which keyboard shortcut the auto-paste simulates:

| Value | Shortcut | When to use |
|-------|----------|-------------|
| `"auto"` *(default)* | Detects the focused window — `Ctrl+Shift+V` in terminals, `Ctrl+V` elsewhere, `Shift+Insert` when the window can't be identified | Everyone, unless one of the cases below applies |
| `"terminal"` | Always `Ctrl+Shift+V` | You only ever paste into terminals |
| `"normal"` | Always `Ctrl+V` | You never paste into terminals |

#### GNOME Wayland

On **GNOME Wayland** (and for native Wayland windows on KDE), other apps can't find out which window is focused: Mutter doesn't expose it, `xdotool` returns `(null)`, and `org.gnome.Shell.Introspect.GetWindows` is blocked (`AccessDenied`). So `"auto"` can't tell a terminal from a text editor there.

Instead it pastes with **`Shift+Insert`**, which works in both:

- GTK (GNOME Text Editor, gedit, …), Qt, Firefox, Chromium, Electron apps (VS Code, Slack), LibreOffice and JetBrains IDEs paste the clipboard with `Shift+Insert`.
- Terminals (Ghostty, GNOME Console, GNOME Terminal, Ptyxis, kitty, Alacritty, foot, WezTerm, Konsole) paste the *primary selection* with `Shift+Insert`, so CopyNinja puts the text in the primary selection too. (This replaces whatever text you last highlighted with the mouse.)

Images always paste with `Ctrl+V`, the only shortcut that pastes image data.

Leave `paste_mode = "auto"` on GNOME. Older versions of `install.sh` set `"terminal"` there, which sends `Ctrl+Shift+V` and doesn't paste into text editors and other GTK apps; re-running `./install.sh` switches that generated config back to `"auto"`, and `copyninja doctor` tells you if a mode other than `"auto"` is set.

On **wlroots compositors** (Hyprland, Sway) and **X11 sessions**, the focused window is detected, so `"auto"` uses `Ctrl+V` or `Ctrl+Shift+V` as appropriate.

## Cross-Device Sync

CopyNinja supports syncing clipboard history across machines using any file-sync tool (Syncthing, Nextcloud, Dropbox, etc.).

### Setup

1. Create a shared folder (e.g. `~/Syncthing/copyninja`)
2. Add to your config:
   ```toml
   [sync]
   enabled = true
   sync_dir = "~/Syncthing/copyninja"
   ```
3. Restart the daemon: `systemctl --user restart copyninja`
4. Repeat on other machines

### How it works

- Each clipboard entry is a JSON file in `sync_dir/entries/`, written as soon as you copy, pin or unpin it. Images are copied to `sync_dir/images/`
- Deleting a clip (or clearing history) writes a tombstone in `sync_dir/deleted/`, which removes it on every device. Copying the same thing again later brings it back
- When devices disagree (pinned on one, unpinned on another) the most recent change wins
- Each device keeps its newest `max_entries` clips, and the shared folder is trimmed to match; tombstones expire after 30 days
- Everything read from the folder is validated, so a synced file can never make CopyNinja read or delete files outside its own directories

## Desktop Environment Support

| DE | Clipboard | Auto-paste | Keybinding |
|----|-----------|------------|------------|
| Hyprland | wl-paste | wtype | Auto-configured in `hyprland.conf`; for `hyprland.lua`, paste the lines `install.sh` prints |
| Sway | wl-paste | wtype | Auto-configured |
| GNOME (Wayland) | wl-paste | ydotool | Auto-configured |
| KDE (Wayland) | wl-paste | ydotool | Manual: System Settings → Shortcuts → Add New → Command or Script; set command to `copyninja pick` and shortcut to Meta+Shift+V |
| i3 (X11) | xclip | xdotool | Auto-configured |
| XFCE (X11) | xclip | xdotool | Manual |

## Project Structure

```
copyninjaa/
├── src/
│   ├── main.rs              # CLI entry point
│   ├── doctor.rs             # `copyninja doctor`: checks and --fix
│   ├── setup.rs              # `copyninja setup`: runs the embedded install.sh
│   ├── config.rs             # TOML config loading with defaults
│   ├── content.rs            # ClipContent enum (Text/Image)
│   ├── storage.rs            # History storage, backup rotation, dedup, pruning
│   ├── sync.rs               # Cross-device sync (export, import, tombstones, watcher)
│   ├── theme.rs              # Built-in color themes, resolving [appearance]
│   ├── ydotool.rs            # Finds a usable ydotoold socket, for auto-paste and the doctor
│   ├── daemon/
│   │   ├── mod.rs            # Daemon orchestration + retry loop
│   │   ├── session.rs        # Wayland/X11 session detection
│   │   ├── source.rs         # Focused app, for ignore_apps
│   │   ├── wayland.rs        # wl-paste --watch + MIME type detection
│   │   ├── x11.rs            # XFixes change events + xclip reads + MIME type detection
│   │   └── dbus.rs           # D-Bus service
│   └── picker/
│       ├── mod.rs            # Picker entry point
│       ├── app.rs            # GTK4 UI, search, keybindings, image thumbnails
│       ├── paste.rs          # Auto-paste fallback chain + image clipboard
│       ├── preview.rs        # Row previews, search highlighting, clip kinds
│       └── css.rs            # Stylesheet generated from the theme
├── Cargo.toml
├── CHANGELOG.md
├── packaging/               # systemd unit, .deb and AUR files
├── install.sh
├── doctor.sh
└── uninstall.sh
```

## Development

```bash
cargo build --release        # Build
cargo test                   # Run the unit tests
cargo build && bash tests/scripts/installer_doctor_test.sh   # Script tests, in a sandbox
bash tests/scripts/packaging_test.sh                         # Packaging tests
cargo clippy                 # Lint
cargo fmt                    # Format
```

Release binaries and `.deb` packages are built by GitHub Actions (`.github/workflows/release.yml`) when a `v*` tag is pushed. Afterwards, `updpkgsums` fills in the checksums of the AUR packages.

## Known Limitations

- **GNOME Wayland window detection** — the focused window can't be identified without a shell extension, so auto-paste uses `Shift+Insert` there and also sets the primary selection. An app that doesn't paste on `Shift+Insert` needs `paste_mode = "normal"` (or `"terminal"`). See [Paste mode](#paste-mode) for details.
- **GNOME/KDE Wayland auto-paste** — requires write access to `/dev/uinput`. ydotool 1.x also requires a running daemon; 0.1.x (used by Debian/Ubuntu) uses uinput directly. `install.sh` sets up udev access and enables `ydotool.service` when the unit exists. If auto-paste still shows "Auto-paste is unavailable", run `copyninja doctor`, which connects to `ydotoold` without sending keys; if you used the `input` group fallback, log out and back in.
- **`ydotoold` with its own socket** — a `ydotoold` started as a system service works too, without setting `YDOTOOL_SOCKET`: CopyNinja finds the `--socket-path` it was started with. The socket must belong to you or root and let you connect (`ydotoold --socket-own=$(id -u):$(id -g)`). If `YDOTOOL_SOCKET` is set in your desktop session, only that socket is used.
- **Image auto-paste** — always fires `Ctrl+V` regardless of `paste_mode`, since `Ctrl+Shift+V` and `Shift+Insert` never paste images in any common app. Pasting works in browsers, image editors (GIMP, Inkscape), document apps (LibreOffice), etc. Terminals cannot accept image paste.
- **File-manager image copy** — Ctrl+C on an image file in Nautilus/Files/Nemo/Thunar/Dolphin puts a file URI in the clipboard, not image bytes. CopyNinja detects this, reads the file, and stores it as a proper image entry.
- **Sync and `max_entries`** — each device trims the shared folder to its own `max_entries`, so use the same limit on every synced device

## License

MIT
