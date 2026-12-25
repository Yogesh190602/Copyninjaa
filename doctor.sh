#!/usr/bin/env bash
# CopyNinja installation health check. Safe and non-destructive.
set -uo pipefail

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
FAIL_COUNT=0; WARN_COUNT=0
pass() { echo -e "  ${GREEN}[OK]${NC}  $1"; }
fail() { echo -e "  ${RED}[!!]${NC}  $1"; echo -e "        ${YELLOW}fix:${NC} $2"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
warn() { echo -e "  ${YELLOW}[??]${NC}  $1"; echo -e "        ${YELLOW}note:${NC} $2"; WARN_COUNT=$((WARN_COUNT + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "$3"; fi; }

PKG_MGR=""
for pm in pacman apt-get dnf zypper; do if command -v "$pm" &>/dev/null; then PKG_MGR="$pm"; break; fi; done
install_hint() {
    local package="$1"
    case "$PKG_MGR" in
        pacman) echo "sudo pacman -S $package" ;;
        apt-get) echo "sudo apt-get install $package" ;;
        dnf) echo "sudo dnf install $package" ;;
        zypper) echo "sudo zypper install $package" ;;
        *) echo "install '$package' with your package manager" ;;
    esac
}

SESSION="${XDG_SESSION_TYPE:-unknown}"; DESKTOP="${XDG_CURRENT_DESKTOP:-unknown}"
if [[ "$SESSION" == unknown || "$SESSION" == tty ]]; then
    if command -v loginctl &>/dev/null; then
        DETECTED="$(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}' | while read -r sid; do
            stype=$(loginctl show-session "$sid" -p Type --value 2>/dev/null)
            if [[ "$stype" == wayland || "$stype" == x11 ]]; then echo "$stype"; break; fi
        done)"
        [[ -n "$DETECTED" ]] && SESSION="$DETECTED"
    fi
    if [[ "$SESSION" == unknown || "$SESSION" == tty ]]; then
        if pgrep -x 'Hyprland|sway|mutter|kwin_wayland|weston' &>/dev/null; then SESSION=wayland
        elif pgrep -x 'Xorg|Xwayland|i3|openbox|xfwm4' &>/dev/null; then SESSION=x11; fi
    fi
fi
if [[ "$DESKTOP" == unknown ]]; then
    if pgrep -x gnome-shell &>/dev/null; then DESKTOP=GNOME
    elif pgrep -x Hyprland &>/dev/null; then DESKTOP=Hyprland
    elif pgrep -x sway &>/dev/null; then DESKTOP=sway
    elif pgrep -x i3 &>/dev/null; then DESKTOP=i3
    elif pgrep -x plasmashell &>/dev/null; then DESKTOP=KDE
    elif pgrep -x xfce4-session &>/dev/null; then DESKTOP=XFCE; fi
fi

gtk4_runtime_present() {
    local output library linker
    for linker in ldconfig /sbin/ldconfig /usr/sbin/ldconfig; do
        if command -v "$linker" &>/dev/null; then
            output=$("$linker" -p 2>/dev/null || true)
            [[ "$output" == *libgtk-4.so.1* ]] && return 0
            break
        fi
    done
    for library in /usr/lib/libgtk-4.so.1 /usr/lib64/libgtk-4.so.1 /usr/lib/*-linux-gnu/libgtk-4.so.1; do
        [[ -e "$library" ]] && return 0
    done
    pkg-config --exists gtk4 2>/dev/null
}

BIN="$HOME/.local/bin/copyninja"
echo; echo -e "${CYAN}=== CopyNinja install health check ===${NC}"
echo -e "${CYAN}── Binary & service ──${NC}"
check "binary at ~/.local/bin/copyninja" "[ -x \"$BIN\" ]" "re-run ./install.sh"
check "daemon active (systemctl --user)" "systemctl --user is-active copyninja.service >/dev/null" "systemctl --user start copyninja.service"
check "daemon enabled at login" "systemctl --user is-enabled copyninja.service >/dev/null" "systemctl --user enable copyninja.service"

echo; echo -e "${CYAN}── Session & runtime requirements ──${NC}"
echo "  session: $SESSION ($DESKTOP)"
check "GTK4 runtime library" "gtk4_runtime_present" "$(install_hint gtk4)"
check "notify-send (desktop notifications)" "command -v notify-send &>/dev/null" "$(install_hint libnotify)"
check "xclip (X11 clipboard fallback)" "command -v xclip &>/dev/null" "$(install_hint xclip)"
check "xdotool (X11 paste)" "command -v xdotool &>/dev/null" "$(install_hint xdotool)"
if [[ "$SESSION" == wayland ]]; then
    check "wl-paste (Wayland clipboard)" "command -v wl-paste &>/dev/null" "$(install_hint wl-clipboard)"
    check "wtype (Wayland paste fallback)" "command -v wtype &>/dev/null" "$(install_hint wtype)"
    if command -v ydotool &>/dev/null; then
        YDTOOL_VERSION="$(ydotool --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n1 || true)"
        if [[ "$YDTOOL_VERSION" == 0.* ]]; then
            pass "ydotool $YDTOOL_VERSION uses direct uinput access (no daemon required)"
        elif systemctl --user list-unit-files 2>/dev/null | grep -q '^ydotool\.service'; then
            check "ydotoold running (user service)" "systemctl --user is-active ydotool.service >/dev/null" "systemctl --user enable --now ydotool.service"
        else
            warn "ydotool.service unit is not installed" "run 'ydotoold' in a terminal to start it now, then add 'ydotoold' to compositor autostart for future logins; keep client and daemon on the same YDOTOOL_SOCKET if customized"
        fi
    else
        fail "ydotool (Wayland uinput paste fallback)" "$(install_hint ydotool)"
    fi
    if [[ -w /dev/uinput ]]; then pass "/dev/uinput writable"; else warn "/dev/uinput is not writable" "run ./install.sh to add the udev access rule, then log out and back in"; fi
    if [[ -e /dev/uinput ]]; then pass "/dev/uinput exists"; else warn "/dev/uinput does not exist" "the kernel uinput module may be unavailable; other paste fallbacks can still work"; fi
elif [[ "$SESSION" == x11 ]]; then
    warn "wl-paste is optional on X11" "Wayland clipboard tools are not needed in this session"
    warn "wtype is optional on X11" "Wayland keyboard tools are not needed in this session"
    warn "ydotool is optional on X11" "uinput paste tools are not needed in this session"
else
    warn "Could not identify X11 or Wayland session" "set XDG_SESSION_TYPE or log into a graphical session to check session-specific tools"
fi

if [[ -x "$BIN" ]]; then
    CONFIG_WARNINGS=$(RUST_LOG=warn "$BIN" --version 2>&1 >/dev/null || true)
    if [[ -n "$CONFIG_WARNINGS" ]]; then warn "config has problems" "$(echo "$CONFIG_WARNINGS" | head -3 | tr '\n' ' ')— edit ~/.config/copyninja/config.toml"; else pass "config parses cleanly"; fi
    echo "  version: $($BIN --version 2>/dev/null || echo FAILED)"
fi
if [[ "$SESSION" == wayland && "$DESKTOP" == *GNOME* ]]; then
    MODE=$(grep -oE '^\s*paste_mode\s*=\s*"[a-z]+"' "$HOME/.config/copyninja/config.toml" 2>/dev/null | head -1 | grep -oE '"[a-z]+"' | tr -d '"')
    case "$MODE" in
        terminal) warn 'paste_mode = "terminal" (always Ctrl+Shift+V)' 'set paste_mode = "auto" so GTK editors and terminals can paste' ;;
        normal) warn 'paste_mode = "normal" (always Ctrl+V)' 'set paste_mode = "auto" so terminals can paste' ;;
        *) pass 'paste_mode = auto (Shift+Insert for unknown focused windows)' ;;
    esac
fi
if command -v gsettings &>/dev/null && [[ "$DESKTOP" == *GNOME* ]]; then
    FOUND_KEYBIND=""
    KEYBIND_PATHS=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings 2>/dev/null | tr -d "[]',")
    for path in $KEYBIND_PATHS; do
        cmd=$(gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${path}" command 2>/dev/null)
        if [[ "$cmd" == *copyninja* ]]; then FOUND_KEYBIND="$path"; break; fi
    done
    if [[ -n "$FOUND_KEYBIND" ]]; then
        BIND=$(gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${FOUND_KEYBIND}" binding 2>/dev/null | tr -d "'")
        pass "GNOME keybinding registered ($BIND)"
    else
        warn "GNOME keybinding not found" "re-run ./install.sh or bind manually"
    fi
fi
if [[ -f "$HOME/.clipboard_history.json" ]]; then
    HIST_MODE=$(stat -c %a "$HOME/.clipboard_history.json" 2>/dev/null || true)
    if [[ "$HIST_MODE" == 600 ]]; then pass "history file is private (mode 600)"; else warn "history file permissions are ${HIST_MODE:-unknown}" "run chmod 600 ~/.clipboard_history.json"; fi
else
    warn "no history file yet" "copy some text; it should appear within 1 second"
fi
RECENT=$(journalctl --user -u copyninja --since '1 hour ago' --no-pager 2>/dev/null | grep -E 'WARN|ERROR' | tail -5 || true)
if [[ -z "$RECENT" ]]; then
    echo '  recent daemon warnings/errors: none'
else
    while IFS= read -r line; do echo "  $line"; done <<< "$RECENT"
fi
echo; echo -e "${CYAN}=== Summary ===${NC}"
if [[ $FAIL_COUNT -eq 0 && $WARN_COUNT -eq 0 ]]; then echo -e "  ${GREEN}All checks passed. CopyNinja is healthy.${NC}"
elif [[ $FAIL_COUNT -eq 0 ]]; then echo -e "  ${YELLOW}$WARN_COUNT warning(s), no failures. Probably fine.${NC}"
else echo -e "  ${RED}$FAIL_COUNT failure(s), $WARN_COUNT warning(s). Fix the failures above.${NC}"; fi
echo
[[ $FAIL_COUNT -eq 0 ]]
