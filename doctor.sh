#!/usr/bin/env bash
# doctor.sh — CopyNinja installation health check.
# Run with: ./doctor.sh
# Safe to run any time. Non-destructive. Reports PASS/FAIL for each check
# and tells you exactly how to fix any failure. Exits 1 if anything failed.

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

FAIL_COUNT=0
WARN_COUNT=0

pass()  { echo -e "  ${GREEN}[OK]${NC}  $1"; }
fail()  { echo -e "  ${RED}[!!]${NC}  $1"; echo -e "        ${YELLOW}fix:${NC} $2"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
warn()  { echo -e "  ${YELLOW}[??]${NC}  $1"; echo -e "        ${YELLOW}note:${NC} $2"; WARN_COUNT=$((WARN_COUNT + 1)); }
note()  { echo "  [--]  $1"; }
check() { if eval "$2"; then pass "$1"; else fail "$1" "$3"; fi; }

# Package-manager-specific install hint for a package name.
PKG_MGR=""
for pm in pacman apt-get dnf zypper; do
    if command -v "$pm" &>/dev/null; then PKG_MGR="$pm"; break; fi
done
# Map a tool to this distro's package name (same names as install.sh).
pkg_name() {
    case "$PKG_MGR:$1" in
        apt-get:notify-send)         echo "libnotify-bin" ;;
        zypper:notify-send)          echo "libnotify-tools" ;;
        *:notify-send)               echo "libnotify" ;;
        apt-get:gtk4|zypper:gtk4)    echo "libgtk-4-1" ;;
        *:wl-paste)                  echo "wl-clipboard" ;;
        *)                           echo "$1" ;;
    esac
}
install_hint() {
    local pkg
    pkg="$(pkg_name "$1")"
    case "$PKG_MGR" in
        pacman)  echo "sudo pacman -S $pkg" ;;
        apt-get) echo "sudo apt-get install $pkg" ;;
        dnf)     echo "sudo dnf install $pkg" ;;
        zypper)  echo "sudo zypper install $pkg" ;;
        *)       echo "install the '$pkg' package with your package manager" ;;
    esac
}

# GTK4 runtime library (same check as install.sh).
gtk4_runtime_present() {
    local ldc lib
    for ldc in ldconfig /sbin/ldconfig /usr/sbin/ldconfig; do
        if command -v "$ldc" &>/dev/null; then
            [[ "$("$ldc" -p 2>/dev/null)" == *"libgtk-4.so.1"* ]] && return 0
            break
        fi
    done
    for lib in /usr/lib/libgtk-4.so.1 /usr/lib64/libgtk-4.so.1 /usr/lib/*-linux-gnu/libgtk-4.so.1; do
        [[ -e "$lib" ]] && return 0
    done
    pkg-config --exists gtk4 2>/dev/null
}

# Print "0.1", "1" or nothing (same check as install.sh). No ydotool release
# has --version, but only 0.1.x lists a "recorder" tool in its help and only
# 1.x mentions YDOTOOL_SOCKET.
ydotool_version() {
    case "$(ydotool help 2>&1)" in
        *YDOTOOL_SOCKET*) echo "1" ;;
        *recorder*)       echo "0.1" ;;
    esac
}

BIN="$HOME/.local/bin/copyninja"

echo ""
echo -e "${CYAN}=== CopyNinja install health check ===${NC}"
echo ""
echo -e "${CYAN}── Binary & service ──${NC}"

check "binary at ~/.local/bin/copyninja" \
      "[ -x \"$HOME/.local/bin/copyninja\" ]" \
      "re-run ./install.sh"

check "daemon active (systemctl --user)" \
      "systemctl --user is-active copyninja.service >/dev/null" \
      "systemctl --user start copyninja.service"

check "daemon enabled at login" \
      "systemctl --user is-enabled copyninja.service >/dev/null" \
      "systemctl --user enable copyninja.service"

echo ""
echo -e "${CYAN}── Config & keybinding ──${NC}"

SESSION="${XDG_SESSION_TYPE:-unknown}"
DESKTOP="${XDG_CURRENT_DESKTOP:-unknown}"

# If XDG vars aren't set (SSH, TTY, etc.), detect them the way install.sh does
if [[ "$SESSION" == "unknown" || "$SESSION" == "tty" ]]; then
    if command -v loginctl &>/dev/null; then
        GRAPHICAL_SESSION=$(loginctl list-sessions --no-legend 2>/dev/null \
            | awk '{print $1}' \
            | while read -r sid; do
                stype=$(loginctl show-session "$sid" -p Type --value 2>/dev/null)
                if [[ "$stype" == "wayland" || "$stype" == "x11" ]]; then
                    echo "$stype"
                    break
                fi
            done)
        if [[ -n "${GRAPHICAL_SESSION:-}" ]]; then
            SESSION="$GRAPHICAL_SESSION"
        fi
    fi
    if [[ "$SESSION" == "unknown" || "$SESSION" == "tty" ]]; then
        if pgrep -x "Hyprland|sway|mutter|kwin_wayland|weston" &>/dev/null; then
            SESSION="wayland"
        elif pgrep -x "Xorg|Xwayland|i3|openbox|xfwm4" &>/dev/null; then
            SESSION="x11"
        fi
    fi
fi

if [[ "$DESKTOP" == "unknown" ]]; then
    if pgrep -x "gnome-shell" &>/dev/null; then
        DESKTOP="GNOME"
    elif pgrep -x "Hyprland" &>/dev/null; then
        DESKTOP="Hyprland"
    elif pgrep -x "sway" &>/dev/null; then
        DESKTOP="sway"
    elif pgrep -x "i3" &>/dev/null; then
        DESKTOP="i3"
    elif pgrep -x "plasmashell" &>/dev/null; then
        DESKTOP="KDE"
    elif pgrep -x "xfce4-session" &>/dev/null; then
        DESKTOP="XFCE"
    fi
fi

echo "  session: $SESSION ($DESKTOP)"
if [[ "$SESSION" != "wayland" && "$SESSION" != "x11" ]]; then
    warn "could not detect the session type" "run this inside your desktop session; checking both the Wayland and X11 tools"
fi

if [[ "$SESSION" == "wayland" && "$DESKTOP" == *GNOME* ]]; then
    # GNOME hides the focused window, so only "auto" (Shift+Insert) pastes
    # into both terminals and text editors.
    MODE=$(grep -oE '^\s*paste_mode\s*=\s*"[a-z]+"' "$HOME/.config/copyninja/config.toml" 2>/dev/null \
        | head -1 | grep -oE '"[a-z]+"' | tr -d '"')
    case "$MODE" in
        terminal) warn "paste_mode = \"terminal\" (always Ctrl+Shift+V)" \
                       "text editors and other GTK apps ignore it — set paste_mode = \"auto\" to paste with Shift+Insert, which works in terminals too" ;;
        normal)   warn "paste_mode = \"normal\" (always Ctrl+V)" \
                       "terminals ignore it — set paste_mode = \"auto\" to paste with Shift+Insert, which works in text fields too" ;;
        *)        pass "paste_mode = auto (Shift+Insert: pastes in terminals and text fields)" ;;
    esac
fi

# The binary logs config problems (bad values, unknown keys) as WARN lines on
# stderr at startup — even for --version.
if [ -x "$BIN" ]; then
    CONFIG_WARNINGS=$(RUST_LOG=warn "$BIN" --version 2>&1 >/dev/null)
    if [ -n "$CONFIG_WARNINGS" ]; then
        warn "config has problems" "$(echo "$CONFIG_WARNINGS" | head -3 | tr '\n' ' ')— edit ~/.config/copyninja/config.toml"
    else
        pass "config parses cleanly"
    fi
fi

if command -v gsettings &>/dev/null && [[ "$DESKTOP" == *GNOME* ]]; then
    # Custom keybindings live under dynamic dconf paths — we have to query each one.
    FOUND_KEYBIND=""
    KEYBIND_PATHS=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings 2>/dev/null | tr -d "[]',")
    for path in $KEYBIND_PATHS; do
        cmd=$(gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${path}" command 2>/dev/null)
        if [[ "$cmd" == *"copyninja"* ]]; then
            FOUND_KEYBIND="$path"
            break
        fi
    done
    if [[ -n "$FOUND_KEYBIND" ]]; then
        BIND=$(gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${FOUND_KEYBIND}" binding 2>/dev/null | tr -d "'")
        pass "GNOME keybinding registered ($BIND)"
    else
        warn "GNOME keybinding not found" "re-run ./install.sh or bind manually"
    fi
fi

echo ""
echo -e "${CYAN}── Auto-paste prerequisites (Wayland) ──${NC}"

if [[ "$SESSION" != "x11" ]]; then
    if ! command -v ydotool &>/dev/null; then
        echo "  ydotool is not installed (see Required tools below)"
    elif [[ "$(ydotool_version)" == "0.1" ]]; then
        pass "ydotool 0.1.x (uses /dev/uinput directly, no daemon needed)"
    elif pgrep -x ydotoold &>/dev/null; then
        pass "ydotoold running"
    elif systemctl --user cat ydotool.service &>/dev/null; then
        check "ydotoold running (user service)" \
              "systemctl --user is-active ydotool.service >/dev/null" \
              "systemctl --user enable --now ydotool.service"
    else
        warn "ydotoold is not running, and the ydotool.service unit is not installed" \
             "ydotool 1.x needs it: start 'ydotoold' from your desktop's autostart"
    fi

    if [ -w /dev/uinput ]; then
        pass "/dev/uinput writable (ydotool can send keystrokes)"
    else
        fail "/dev/uinput NOT writable for $USER" \
             "re-run ./install.sh (installs a udev rule for /dev/uinput), then log out/in if it still fails"
    fi

    check "/dev/uinput exists" \
          "[ -e /dev/uinput ]" \
          "sudo modprobe uinput && echo uinput | sudo tee /etc/modules-load.d/copyninja-uinput.conf"
else
    echo "  skipped (not on Wayland)"
fi

echo ""
echo -e "${CYAN}── Required tools ──${NC}"

check "GTK4 runtime library"            "gtk4_runtime_present"            "$(install_hint gtk4)"
check "notify-send (notifications)"     "command -v notify-send &>/dev/null" "$(install_hint notify-send)"
check "xclip (X11 clipboard fallback)"  "command -v xclip &>/dev/null"    "$(install_hint xclip)"
check "xdotool (X11 paste)"             "command -v xdotool &>/dev/null"  "$(install_hint xdotool)"
if [[ "$SESSION" == "x11" ]]; then
    note "wl-paste, wtype and ydotool are only used on Wayland (not checked)"
else
    check "wl-paste (Wayland clipboard)"    "command -v wl-paste &>/dev/null" "$(install_hint wl-paste)"
    check "wtype (wlroots Wayland paste)"   "command -v wtype &>/dev/null"    "$(install_hint wtype)"
    check "ydotool (Wayland paste via uinput)" "command -v ydotool &>/dev/null" "$(install_hint ydotool)"
fi

echo ""
echo -e "${CYAN}── Runtime status ──${NC}"

if [ -x "$BIN" ]; then
    VERSION=$("$BIN" --version 2>/dev/null || echo "FAILED")
    echo "  version: $VERSION"
fi

if [ -f "$HOME/.clipboard_history.json" ]; then
    HIST_MODE=$(stat -c %a "$HOME/.clipboard_history.json" 2>/dev/null)
    if [ "$HIST_MODE" = "600" ]; then
        pass "history file is private (mode 600)"
    else
        warn "history file is readable by other users (mode ${HIST_MODE:-?})" \
             "the daemon tightens this on its next save; or run: chmod 600 ~/.clipboard_history.json*"
    fi
    if command -v python3 &>/dev/null; then
        ENTRY_COUNT=$(python3 -c "import json; print(len(json.load(open('$HOME/.clipboard_history.json'))))" 2>/dev/null || echo "?")
        echo "  clipboard entries captured: $ENTRY_COUNT"
    else
        SIZE=$(stat -c%s "$HOME/.clipboard_history.json" 2>/dev/null)
        echo "  history file size: ${SIZE} bytes"
    fi
else
    warn "no history file yet" "copy some text; it should appear within 1 second"
fi

echo ""
echo -e "${CYAN}── Recent daemon warnings/errors ──${NC}"
RECENT=$(journalctl --user -u copyninja --since "1 hour ago" --no-pager 2>/dev/null | grep -E 'WARN|ERROR' | tail -5)
if [ -z "$RECENT" ]; then
    echo "  (none in the last hour)"
else
    echo "  ${RECENT//$'\n'/$'\n'  }"
fi

echo ""
echo -e "${CYAN}=== Summary ===${NC}"
if [[ $FAIL_COUNT -eq 0 && $WARN_COUNT -eq 0 ]]; then
    echo -e "  ${GREEN}All checks passed. CopyNinja is healthy.${NC}"
elif [[ $FAIL_COUNT -eq 0 ]]; then
    echo -e "  ${YELLOW}$WARN_COUNT warning(s), no failures. Probably fine.${NC}"
else
    echo -e "  ${RED}$FAIL_COUNT failure(s), $WARN_COUNT warning(s). Fix the failures above.${NC}"
    echo ""
    echo "  After fixing /dev/uinput access or enabling ydotool, log out"
    echo "  and back in (or reboot) if the change does not apply right away."
fi
echo ""
[[ $FAIL_COUNT -eq 0 ]]
