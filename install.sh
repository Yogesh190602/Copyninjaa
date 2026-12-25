#!/usr/bin/env bash
# install.sh — One-shot installer for CopyNinja (Rust edition)
# Run as your normal user (NOT root), from a checkout or straight from GitHub:
#
#   curl -fsSL https://raw.githubusercontent.com/Yogesh190602/copyninjaa/main/install.sh | bash
#
# The binary embeds this script too: `copyninja setup` (after installing a
# package) and `copyninja doctor --fix` run its per-user steps.
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; CYAN='\033[0;36m'; NC='\033[0m'
info()  { echo -e "${GREEN}[✓]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[✗]${NC} $*"; exit 1; }
step()  { echo -e "${CYAN}[→]${NC} $*"; }


usage() {
    cat <<EOF
Usage: install.sh [--yes] [--help]

Installs CopyNinja for the current user: the binary in ~/.local/bin, the
systemd user service, the Super+Shift+V shortcut and the window rules.
Running it again upgrades in place.

  -y, --yes   Agree to installing missing packages and the /dev/uinput udev
              rule (both use sudo). Never adds you to the 'input' group.
  -h, --help  Show this help.

Without a terminal and without --yes, anything that would ask first is skipped.
Set COPYNINJA_BUILD_FROM_SOURCE=1 to build a checkout instead of downloading.
EOF
}

# ask QUESTION DEFAULT(y|n): true for yes. Reads the terminal rather than
# stdin, which is this script itself under `curl … | bash`. Without a
# terminal the answer is no, whatever the default.
ask() {
    local answer="" hint="[y/N]"
    [[ "$2" == "y" ]] && hint="[Y/n]"
    if [[ "$ASSUME_YES" == "1" ]]; then
        echo "$1 yes (--yes)"
        return 0
    fi
    if ! { : < /dev/tty; } 2>/dev/null; then
        echo "$1 no (no terminal to ask on; use --yes to agree)"
        return 1
    fi
    read -rp "$1 $hint " answer < /dev/tty || return 1
    [[ "${answer:-$2}" =~ ^[Yy] ]]
}

# ── Refuse to run as root ─────────────────────────────────────────────────
# CopyNinja installs a *user* systemd service and per-user keybindings/config.
# Running under sudo makes $HOME=/root (binary lands in /root/.local/bin) and
# `systemctl --user` fails with "$DBUS_SESSION_BUS_ADDRESS not defined" because
# root has no graphical user session bus. Run as your normal user — the script
# calls `sudo` itself only for the steps that genuinely need root.
refuse_root() {
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
            error "Don't run this with sudo. Re-run it as your normal user:

    ./install.sh

The script will prompt for sudo only when it needs to (installing packages,
adding you to the 'input' group)."
        else
            error "Don't run this as root. Log in as your normal desktop user and run:

    ./install.sh"
        fi
    fi
}

BINARY_NAME="copyninja"
GITHUB_REPO="Yogesh190602/copyninjaa"
# `copyninja setup` passes its own path; otherwise we install to ~/.local/bin.
INSTALL_DIR="$HOME/.local/bin"
BIN="${COPYNINJA_BIN:-$INSTALL_DIR/$BINARY_NAME}"
PACKAGE_UNIT="/usr/lib/systemd/user/copyninja.service"
PICK_CMD="$BIN pick"
COPYNINJA_MARKER="# CopyNinja keybinding"
COPYNINJA_RULES_MARKER="# CopyNinja window rules"
ASSUME_YES=0
INSTALLED_VERSION=""
BUILT_BINARY=""
GROUP_ADDED=0
UINPUT_CHANGED=0
UDEV_RULE="/etc/udev/rules.d/60-copyninja-uinput.rules"
MODULES_CONF="/etc/modules-load.d/copyninja-uinput.conf"

# The checkout this script belongs to, if any. Piped into bash there is none,
# whatever the current directory happens to hold.
HAVE_CHECKOUT=0
SCRIPT_DIR=""
SOURCE_VERSION=""
if [[ -f "${BASH_SOURCE[0]:-}" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if grep -qx 'name = "copyninja"' "$SCRIPT_DIR/Cargo.toml" 2>/dev/null; then
        HAVE_CHECKOUT=1
        SOURCE_VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$SCRIPT_DIR/Cargo.toml" | head -n1 || true)"
    fi
fi

# ── 0. Detect session ─────────────────────────────────────────────────────
detect_session() {
    SESSION_TYPE="${XDG_SESSION_TYPE:-unknown}"
    DESKTOP="${XDG_CURRENT_DESKTOP:-unknown}"

    # If XDG vars aren't set (SSH, TTY, etc.), detect from running processes
    if [[ "$SESSION_TYPE" == "unknown" || "$SESSION_TYPE" == "tty" ]]; then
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
                SESSION_TYPE="$GRAPHICAL_SESSION"
            fi
        fi
        if [[ "$SESSION_TYPE" == "unknown" || "$SESSION_TYPE" == "tty" ]]; then
            if pgrep -x "Hyprland|sway|mutter|kwin_wayland|weston" &>/dev/null; then
                SESSION_TYPE="wayland"
            elif pgrep -x "Xorg|Xwayland|i3|openbox|xfwm4" &>/dev/null; then
                SESSION_TYPE="x11"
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

    info "Detected session: $SESSION_TYPE ($DESKTOP)"

    if [[ "$SESSION_TYPE" != "wayland" && "$SESSION_TYPE" != "x11" ]]; then
        SESSION_TYPE="both"
    fi
}

# ── 1. Check runtime dependencies ─────────────────────────────────────────
# Detect the package manager so we can offer to install what's missing.
PKG_MGR=""
for pm in pacman apt-get dnf zypper; do
    if command -v "$pm" &>/dev/null; then
        PKG_MGR="$pm"
        break
    fi
done

# Map a logical dependency name to this distro's package name.
pkg_name() {
    case "$PKG_MGR:$1" in
        pacman:notify-send)          echo "libnotify" ;;
        apt-get:notify-send)         echo "libnotify-bin" ;;
        dnf:notify-send)             echo "libnotify" ;;
        zypper:notify-send)          echo "libnotify-tools" ;;
        pacman:gtk4|dnf:gtk4)        echo "gtk4" ;;
        apt-get:gtk4|zypper:gtk4)    echo "libgtk-4-1" ;;
        *:wl-paste)                  echo "wl-clipboard" ;;
        *)                           echo "$1" ;;
    esac
}

install_packages() {
    case "$PKG_MGR" in
        pacman)  sudo pacman -S --needed --noconfirm "$@" ;;
        apt-get) sudo apt-get update -qq || true
                 sudo apt-get install -y "$@" ;;
        dnf)     sudo dnf install -y "$@" ;;
        zypper)  sudo zypper install -y "$@" ;;
        *)       return 1 ;;
    esac
}

# GTK4 runtime library check. Only the shared library is needed to run the
# binary, so don't require the -dev/-devel package (pkg-config file).
gtk4_runtime_present() {
    local ldc out lib
    for ldc in ldconfig /sbin/ldconfig /usr/sbin/ldconfig; do
        if command -v "$ldc" &>/dev/null; then
            # Capture first: `ldconfig -p | grep -q` can trip pipefail via SIGPIPE.
            out="$("$ldc" -p 2>/dev/null || true)"
            if [[ "$out" == *"libgtk-4.so.1"* ]]; then
                return 0
            fi
            break
        fi
    done
    for lib in /usr/lib/libgtk-4.so.1 /usr/lib64/libgtk-4.so.1 /usr/lib/*-linux-gnu/libgtk-4.so.1; do
        [[ -e "$lib" ]] && return 0
    done
    pkg-config --exists gtk4 2>/dev/null
}

# The Rust binary has no Python/PyGObject dependency.
# Only external tools used at runtime need to be present.
check_dependencies() {
    step "Checking runtime dependencies…"

    MISSING=()

    # notify-send (used for the "auto-paste unavailable" notification)
    command -v notify-send &>/dev/null || MISSING+=("notify-send")

    # xclip + xdotool always needed (fallback for GNOME Wayland via XWayland + X11)
    command -v xclip   &>/dev/null || MISSING+=("xclip")
    command -v xdotool &>/dev/null || MISSING+=("xdotool")

    if [[ "$SESSION_TYPE" == "wayland" || "$SESSION_TYPE" == "both" ]]; then
        command -v wl-paste &>/dev/null || MISSING+=("wl-paste")
        command -v wtype    &>/dev/null || MISSING+=("wtype")
        # ydotool is the primary auto-paste path on GNOME and KDE Wayland.
        command -v ydotool  &>/dev/null || MISSING+=("ydotool")
    fi

    # GTK4 system library (needed by the Rust binary at runtime)
    gtk4_runtime_present || MISSING+=("gtk4")

    if [[ ${#MISSING[@]} -gt 0 ]]; then
        warn "Missing: ${MISSING[*]}"
        if [[ -z "$PKG_MGR" ]]; then
            error "No supported package manager found (pacman, apt-get, dnf, zypper).
Please install these manually, then re-run: ${MISSING[*]}
  (wl-paste comes from wl-clipboard, notify-send from libnotify, gtk4 is the GTK 4 runtime library)"
        fi

        PACKAGES_TO_INSTALL=()
        for dep in "${MISSING[@]}"; do
            PACKAGES_TO_INSTALL+=("$(pkg_name "$dep")")
        done
        # Deduplicate
        mapfile -t PACKAGES_TO_INSTALL < <(printf '%s\n' "${PACKAGES_TO_INSTALL[@]}" | sort -u)

        echo "Packages needed ($PKG_MGR): ${PACKAGES_TO_INSTALL[*]}"
        echo ""
        if ask "Install them now with $PKG_MGR (needs sudo)?" n; then
            install_packages "${PACKAGES_TO_INSTALL[@]}" \
                || error "Package installation failed. Install manually, then re-run: ${PACKAGES_TO_INSTALL[*]}"
            info "Dependencies installed."
        else
            error "Please install missing dependencies manually, then re-run."
        fi
    else
        info "All runtime dependencies found."
    fi
}

# ── 1b. Wayland auto-paste plumbing: /dev/uinput access + ydotoold ────────
# On GNOME Wayland (and KDE Wayland), wtype often gets its events dropped
# by the compositor, and auto-paste falls back to ydotool — which needs
# two things most distro `ydotool` packages do NOT set up for you:
#
#   1. Write access to /dev/uinput (to create the virtual keyboard)
#   2. ydotoold must be running (ydotool 1.x). The 0.1.x client used by
#      Debian/Ubuntu talks to uinput directly and does not need a daemon.
#
# Without these the user sees a "Auto-paste unavailable" toast and has
# no idea why. Fix it here, once.

# Grant the logged-in desktop user (via logind's uaccess ACL) access to
# /dev/uinput only. Must sort before 73-seat-late.rules, which applies the ACL.
install_uinput_rule() {
    step "Installing udev rule $UDEV_RULE…"
    if ! echo 'KERNEL=="uinput", SUBSYSTEM=="misc", TAG+="uaccess", OPTIONS+="static_node=uinput"' \
            | sudo tee "$UDEV_RULE" >/dev/null; then
        warn "Could not write $UDEV_RULE."
        return 1
    fi
    sudo modprobe uinput 2>/dev/null || warn "modprobe uinput failed (it may be built into the kernel)."
    echo uinput | sudo tee "$MODULES_CONF" >/dev/null || true
    sudo udevadm control --reload-rules || true
    sudo udevadm trigger --name-match=uinput 2>/dev/null \
        || sudo udevadm trigger --sysname-match=uinput 2>/dev/null \
        || true
    # udev applies the ACL asynchronously
    sudo udevadm settle 2>/dev/null || true
    UINPUT_CHANGED=1
    info "Installed $UDEV_RULE"
}

# Print "0.1", "1" or nothing. No ydotool release has --version, but only
# 0.1.x lists a "recorder" tool in its help and only 1.x mentions
# YDOTOOL_SOCKET. (src/picker/paste.rs just tries both key syntaxes, which
# would type into the focused window here.)
ydotool_version() {
    local help
    help="$(ydotool help 2>&1 || true)"
    case "$help" in
        *YDOTOOL_SOCKET*) echo "1" ;;
        *recorder*)       echo "0.1" ;;
    esac
}

# Print the socket of a ydotoold that auto-paste can use, if there is one. The
# program looks for it, so that this script, the picker and the doctor agree.
ydotoold_socket() {
    local socket
    socket="$("$BIN" ydotool-socket 2>/dev/null || true)"
    if [[ "$socket" == /* ]]; then echo "$socket"; fi
}

setup_ydotool() {
    if [[ "$SESSION_TYPE" == "wayland" || "$SESSION_TYPE" == "both" ]] && command -v ydotool &>/dev/null; then
        step "Configuring ydotool for auto-paste…"

        # A ydotoold that already answers has /dev/uinput open. Leave it and the
        # services alone, whoever runs it.
        local socket
        socket="$(ydotoold_socket)"
        if [[ -n "$socket" ]]; then
            info "ydotoold already answers on $socket — nothing to set up."
            return 0
        fi

        # /dev/uinput access first — ydotoold can't start without it.
        if [[ -w /dev/uinput ]]; then
            info "/dev/uinput is writable — ydotool can send the paste keystroke."
        else
            echo "  ydotool needs write access to /dev/uinput to send the paste keystroke."
            echo "  CopyNinja can install a udev rule ($UDEV_RULE) that gives the"
            echo "  logged-in desktop user access to /dev/uinput only."
            echo "  (Adding you to the 'input' group would also work, but that lets every"
            echo "  program you run read all keyboards — a keylogging capability.)"
            if ask "  Install the udev rule now (needs sudo)?" y; then
                install_uinput_rule || true
            fi

            if [[ -w /dev/uinput ]]; then
                info "/dev/uinput is now writable."
            else
                warn "/dev/uinput is still not writable for $USER."
                echo "  Fallback: add $USER to the 'input' group."
                echo "  WARNING: the 'input' group lets ANY program you run read every keystroke"
                echo "  from every keyboard (a keylogging capability), not just write to /dev/uinput."
                # Risky, so --yes does not agree to it.
                if [[ "$ASSUME_YES" != "1" ]] && ask "  Add $USER to the 'input' group anyway (needs sudo)?" n; then
                    if [[ " $(id -nG "$USER" 2>/dev/null || true) " == *" input "* ]]; then
                        info "$USER is already in the 'input' group (log out and back in if it was added recently)."
                    elif sudo usermod -aG input "$USER"; then
                        GROUP_ADDED=1
                        info "Added $USER to 'input' group."
                    else
                        warn "Failed to add $USER to 'input' group — auto-paste via ydotool will fail."
                        echo "  Run manually: sudo usermod -aG input $USER"
                    fi
                else
                    warn "Skipped — auto-paste via ydotool may not work. CopyNinja will still copy to the clipboard."
                fi
            fi
        fi

        # ydotool 0.1.x (notably Debian/Ubuntu) talks directly to uinput.
        YDOTOOL_VERSION="$(ydotool_version)"
        if [[ "$YDOTOOL_VERSION" == "0.1" ]]; then
            info "ydotool 0.1.x uses /dev/uinput directly; no ydotoold service is needed."
        elif [[ "$(systemctl --user show -p LoadState --value ydotool.service 2>/dev/null || true)" == "masked" ]]; then
            warn "ydotoold can't be reached, and ydotool.service is masked, so it is left alone."
            echo "  To use it: systemctl --user unmask ydotool.service && systemctl --user enable --now ydotool.service"
            echo "  'copyninja doctor' explains the other ways."
        # Not `list-unit-files | grep -q`: that can trip pipefail via SIGPIPE.
        elif systemctl --user cat ydotool.service &>/dev/null; then
            if ! systemctl --user is-active ydotool.service &>/dev/null; then
                systemctl --user enable --now ydotool.service 2>&1 | tail -1 || true
                if systemctl --user is-active ydotool.service &>/dev/null; then
                    info "Enabled and started ydotool.service (user unit)."
                else
                    warn "Failed to start ydotool.service — auto-paste via ydotool may not work."
                    echo "  Check: journalctl --user -u ydotool -n 20"
                fi
            elif [[ "$UINPUT_CHANGED" == "1" ]]; then
                systemctl --user restart ydotool.service || true
                info "Restarted ydotool.service to pick up /dev/uinput access."
            else
                info "ydotool.service already running."
            fi
        else
            if [[ "$YDOTOOL_VERSION" == "1" ]]; then
                warn "ydotool 1.x needs ydotoold, but no ydotool.service unit exists."
            else
                warn "Could not tell the ydotool version, and no ydotool.service unit exists. ydotool 1.x needs ydotoold:"
            fi
            echo "  Run 'ydotoold' in a terminal to start it now, then add 'ydotoold' to"
            echo "  your compositor's autostart for future logins (keep client and daemon"
            echo "  on the same YDOTOOL_SOCKET, if you set a custom socket path)."
            echo "  Auto-paste will use wtype/xdotool where available until ydotoold is running."
        fi
    fi
}

# ── 2. Acquire binary: prefer prebuilt from GitHub, fall back to source ───
get_binary() {
    BUILT_BINARY=""

    # Map `uname -m` to Rust target triples for release asset naming.
    ARCH="$(uname -m)"
    case "$ARCH" in
        x86_64|amd64)  RUST_TARGET="x86_64-unknown-linux-gnu" ;;
        aarch64|arm64) RUST_TARGET="aarch64-unknown-linux-gnu" ;;
        *)             RUST_TARGET="" ;;
    esac

    # Allow the user to skip the download entirely.
    if [[ "${COPYNINJA_BUILD_FROM_SOURCE:-0}" == "1" ]]; then
        warn "COPYNINJA_BUILD_FROM_SOURCE=1 set — skipping prebuilt binary download."
    elif [[ -z "$RUST_TARGET" ]]; then
        warn "No prebuilt binary available for architecture '$ARCH'."
    elif ! command -v curl &>/dev/null; then
        warn "curl not found — cannot download prebuilt binary."
    else
        step "Looking for prebuilt binary on GitHub ($GITHUB_REPO)…"

        # Ask the GitHub API for the latest release. Unauthenticated requests are
        # rate-limited to 60/hour/IP — enough for a one-shot install script.
        # The whole block is wrapped in `|| true` at each step because
        # `set -e -o pipefail` would otherwise abort the script whenever grep
        # finds no match (e.g. the repo has no releases yet).
        API_URL="https://api.github.com/repos/$GITHUB_REPO/releases/latest"
        RELEASE_JSON="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$API_URL" 2>/dev/null || true)"

        ASSET_NAME="copyninja-$RUST_TARGET.tar.gz"
        ASSET_URL=""
        RELEASE_TAG=""
        if [[ -n "$RELEASE_JSON" ]]; then
            # Extract the download URL for our asset from the JSON. Fragile but
            # avoids a jq dependency for the install script.
            ASSET_URL="$(printf '%s' "$RELEASE_JSON" \
                | grep -oE "\"browser_download_url\"[[:space:]]*:[[:space:]]*\"[^\"]*$ASSET_NAME\"" 2>/dev/null \
                | sed -E 's/.*"([^"]+)"$/\1/' \
                | head -n1 || true)"
            RELEASE_TAG="$(printf '%s' "$RELEASE_JSON" \
                | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' 2>/dev/null \
                | sed -E 's/.*"([^"]+)"$/\1/' \
                | head -n1 || true)"
        fi

        # Only use the release if it's the same version as this checkout.
        # Otherwise re-running install.sh after updating the code would quietly
        # install the older release instead.
        SKIP_RELEASE=""
        if [[ -n "$ASSET_URL" && -n "$SOURCE_VERSION" && "${RELEASE_TAG#v}" != "$SOURCE_VERSION" ]]; then
            if command -v cargo &>/dev/null; then
                info "Latest release is ${RELEASE_TAG:-unknown}, but this checkout is v$SOURCE_VERSION — building it from source."
                ASSET_URL=""
                SKIP_RELEASE=1
            else
                warn "Latest release is ${RELEASE_TAG:-unknown}, but this checkout is v$SOURCE_VERSION and Rust isn't installed to build it."
                warn "Installing the release for now. Install Rust (https://rustup.rs) and re-run ./install.sh to get v$SOURCE_VERSION."
            fi
        fi

        if [[ -n "$ASSET_URL" ]]; then
            info "Found release $RELEASE_TAG → $ASSET_NAME"
            # Not named TMPDIR: that would overwrite (and later delete) the user's
            # exported TMPDIR, breaking the cargo fallback build.
            DL_DIR="$(mktemp -d)"
            trap 'rm -rf "$DL_DIR"' EXIT

            if curl -fsSL --retry 2 -o "$DL_DIR/$ASSET_NAME" "$ASSET_URL"; then
                # Never install a downloaded binary without a verified checksum.
                SHA_URL="${ASSET_URL}.sha256"
                if curl -fsSL -o "$DL_DIR/$ASSET_NAME.sha256" "$SHA_URL" 2>/dev/null; then
                    if (cd "$DL_DIR" && sha256sum -c "$ASSET_NAME.sha256" >/dev/null 2>&1); then
                        info "SHA256 verified."
                    else
                        warn "SHA256 mismatch — refusing to install this binary."
                        rm -rf "$DL_DIR"
                        BUILT_BINARY=""
                    fi
                else
                    warn "SHA256 checksum unavailable — refusing to install this binary."
                    rm -f "$DL_DIR/$ASSET_NAME"
                fi

                if [[ -f "$DL_DIR/$ASSET_NAME" ]]; then
                    tar -xzf "$DL_DIR/$ASSET_NAME" -C "$DL_DIR" || true
                    CANDIDATE="$DL_DIR/$BINARY_NAME"

                    # Sanity-check: the binary must actually run on this system.
                    # If glibc is too old, `--version` will fail — we detect that
                    # and fall back to source build transparently.
                    if [[ -x "$CANDIDATE" ]] && "$CANDIDATE" --version &>/dev/null; then
                        BUILT_BINARY="$CANDIDATE"
                        info "Prebuilt binary works on this system — skipping source build."
                    else
                        warn "Prebuilt binary won't run here (likely glibc mismatch)."
                        BUILT_BINARY=""
                    fi
                fi
            else
                warn "Download failed."
            fi
        elif [[ -z "$SKIP_RELEASE" ]]; then
            warn "No release found (or no asset for $RUST_TARGET)."
        fi
    fi

    # Fall back to a local source build if the download path didn't succeed.
    if [[ -z "$BUILT_BINARY" ]]; then
        if [[ "$HAVE_CHECKOUT" != "1" ]]; then
            error "No usable prebuilt CopyNinja for this system (see the message above), and there is no source checkout to build from.
Build it from source instead (needs Rust, https://rustup.rs):

    git clone https://github.com/$GITHUB_REPO.git copyninjaa
    cd copyninjaa && ./install.sh"
        fi

        step "Building CopyNinja from source (release mode)…"

        if ! command -v cargo &>/dev/null; then
            error "Rust toolchain not found. Install via: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"
        fi

        # Building (unlike running) needs the GTK4 development files + pkg-config.
        if ! pkg-config --exists gtk4 2>/dev/null; then
            case "$PKG_MGR" in
                pacman)  BUILD_PKGS="gtk4 pkgconf base-devel" ;;
                apt-get) BUILD_PKGS="libgtk-4-dev pkg-config build-essential" ;;
                dnf)     BUILD_PKGS="gtk4-devel pkgconf-pkg-config gcc" ;;
                zypper)  BUILD_PKGS="gtk4-devel pkg-config gcc" ;;
                *)       BUILD_PKGS="" ;;
            esac
            if [[ -z "$BUILD_PKGS" ]]; then
                error "Building from source needs the GTK4 development files (gtk4.pc), pkg-config and a C compiler. Install them, then re-run."
            fi
            warn "Building from source needs GTK4 development files: $BUILD_PKGS"
            if ask "Install them now with $PKG_MGR (needs sudo)?" n; then
                read -ra BUILD_PKG_LIST <<< "$BUILD_PKGS"
                install_packages "${BUILD_PKG_LIST[@]}" \
                    || error "Package installation failed. Install manually, then re-run: $BUILD_PKGS"
                info "Build dependencies installed."
            else
                error "Please install: $BUILD_PKGS, then re-run."
            fi
        fi

        cd "$SCRIPT_DIR"
        cargo build --release 2>&1 | tail -3
        BUILT_BINARY="$SCRIPT_DIR/target/release/$BINARY_NAME"

        if [[ ! -f "$BUILT_BINARY" ]]; then
            error "Build failed — binary not found at $BUILT_BINARY"
        fi
    fi

    info "Binary ready: $(du -h "$BUILT_BINARY" | cut -f1)"
}

# ── 3. Install binary ─────────────────────────────────────────────────────
# Re-running install.sh upgrades in place, no uninstall needed.
install_binary() {
    step "Installing binary to $INSTALL_DIR…"
    mkdir -p "$INSTALL_DIR"
    TARGET_BIN="$BIN"
    PREVIOUS_VERSION=""
    if [[ -x "$TARGET_BIN" ]]; then
        PREVIOUS_VERSION="$("$TARGET_BIN" --version 2>/dev/null | awk '{print $2}' || true)"
    fi

    # Copy next to the target, then rename over it. Writing into the existing
    # file fails with "Text file busy" while the daemon is running from it; a
    # rename just swaps the file, and the daemon picks up the new one when it's
    # restarted below.
    NEW_BIN="$INSTALL_DIR/.$BINARY_NAME.new.$$"
    if ! cp "$BUILT_BINARY" "$NEW_BIN" || ! chmod 755 "$NEW_BIN" || ! mv -f "$NEW_BIN" "$TARGET_BIN"; then
        rm -f "$NEW_BIN"
        error "Could not install $TARGET_BIN (is the disk full or the folder read-only?)"
    fi
    INSTALLED_VERSION="$("$TARGET_BIN" --version 2>/dev/null | awk '{print $2}' || true)"
    if [[ -z "$PREVIOUS_VERSION" ]]; then
        info "Installed copyninja ${INSTALLED_VERSION:-?}."
    elif [[ "$PREVIOUS_VERSION" == "$INSTALLED_VERSION" ]]; then
        info "Reinstalled copyninja $INSTALLED_VERSION."
    else
        info "Upgraded copyninja $PREVIOUS_VERSION → ${INSTALLED_VERSION:-?}."
    fi

    # Clean up legacy Python scripts if present
    if [[ -f "$INSTALL_DIR/clipdaemon.py" ]]; then
        rm -f "$INSTALL_DIR/clipdaemon.py"
        rm -f "$INSTALL_DIR/clippick.py"
        info "Removed legacy Python scripts."
    fi
}

# ── 4. Systemd user service ───────────────────────────────────────────────
# Same as packaging/copyninja.service, except for the path.
write_unit() {
    local exec_start="$BIN"
    [[ "$BIN" == "$HOME/"* ]] && exec_start="%h/${BIN#"$HOME/"}"
    mkdir -p "$SYSTEMD_DIR"

    cat > "$SYSTEMD_DIR/copyninja.service" <<EOF
[Unit]
Description=CopyNinja — Clipboard History Daemon
Documentation=https://github.com/Yogesh190602/Copyninjaa
PartOf=graphical-session.target
After=graphical-session.target

[Service]
Type=simple
ExecStart=$exec_start daemon
Restart=on-failure
RestartSec=3s
Environment=RUST_LOG=info

[Install]
# default.target: plain Hyprland/sway/i3 never activate graphical-session.target,
# and the daemon waits for the display itself (retry loop).
WantedBy=default.target graphical-session.target
EOF
}

# A Type=simple service counts as running the moment it is started, so also
# require it to stay up for 5 seconds with the same PID and restart count.
daemon_stays_up() {
    local first="" _try
    daemon_state() {
        systemctl --user show copyninja.service -p SubState -p MainPID -p NRestarts 2>/dev/null || true
    }
    for _try in {1..10}; do
        first="$(daemon_state)"
        [[ "$first" == *"SubState=running"* ]] && break
        sleep 1
    done
    [[ "$first" == *"SubState=running"* ]] || return 1
    for _try in {1..5}; do
        sleep 1
        [[ "$(daemon_state)" == "$first" ]] || return 1
    done
}

setup_service() {
    step "Installing systemd user service…"
    SYSTEMD_DIR="$HOME/.config/systemd/user"
    if [[ "$BIN" == /usr/bin/* && -f "$PACKAGE_UNIT" ]]; then
        # A unit left by an earlier ./install.sh would hide the package's one.
        if grep -qxF 'ExecStart=%h/.local/bin/copyninja daemon' "$SYSTEMD_DIR/copyninja.service" 2>/dev/null; then
            rm -f "$SYSTEMD_DIR/copyninja.service"
            info "Removed the old $SYSTEMD_DIR/copyninja.service; the package has its own."
        fi
    else
        write_unit
    fi

    systemctl --user daemon-reload
    # reenable (not enable) so existing installs pick up the new WantedBy= symlinks.
    systemctl --user reenable copyninja.service
    systemctl --user restart copyninja.service || true

    if daemon_stays_up; then
        info "Daemon is active and enabled on login."
    else
        warn "The daemon did not keep running after the restart. Recent service logs:"
        journalctl --user -u copyninja.service -n 12 --no-pager 2>/dev/null || true
        warn "Inspect the logs above, fix the reported problem, then run: systemctl --user restart copyninja.service"
    fi

    if [[ "$SESSION_TYPE" != "wayland" && "$SESSION_TYPE" != "x11" ]]; then
        info "Note: Daemon will auto-detect the display and start monitoring once a graphical session is available."
    fi
}

# ── 4b. GNOME Wayland: update the old default config ──────────────────────
# Older versions wrote a config forcing paste_mode = "terminal" on GNOME
# Wayland: Ctrl+Shift+V, which text editors ignore. "auto" now pastes with
# Shift+Insert when the focused window can't be identified, which works in
# terminals and text fields alike, so swap that generated block for one using
# it. A config the user wrote or edited is left alone.
update_old_config() {
    CONFIG_FILE="$HOME/.config/copyninja/config.toml"
    OLD_GNOME_CONFIG=$(cat <<'EOF'
# CopyNinja config — created by install.sh for GNOME Wayland.
#
# On GNOME Wayland, Mutter does not expose the focused window class to
# external apps (org.gnome.Shell.Introspect is locked down, xdotool
# returns "(null)" for native Wayland windows). This means paste_mode
# cannot auto-detect whether the focused window is a terminal, so it
# would silently default to Ctrl+V — which terminals ignore.
#
# "terminal" forces Ctrl+Shift+V, which works in all terminals and in
# most browsers (as paste-without-formatting). It does NOT work in GTK
# text fields, VS Code, or LibreOffice — change to "normal" if you
# mainly paste into those apps instead. Images always use Ctrl+V
# regardless of this setting.
paste_mode = "terminal"
EOF
    )
    NEW_GNOME_CONFIG=$(cat <<'EOF'
# CopyNinja config — see the README for every option.
#
# GNOME Wayland doesn't tell other apps which window is focused, so "auto"
# pastes with Shift+Insert there: it works in terminals and in text fields.
# Use "terminal" (always Ctrl+Shift+V) or "normal" (always Ctrl+V) to force
# one shortcut. Images always paste with Ctrl+V.
paste_mode = "auto"
EOF
    )
    OLD_LINES=$(printf '%s\n' "$OLD_GNOME_CONFIG" | wc -l)
    if [[ -f "$CONFIG_FILE" && "$(head -n "$OLD_LINES" "$CONFIG_FILE")" == "$OLD_GNOME_CONFIG" ]]; then
        NEW_CONFIG="$CONFIG_FILE.new.$$"
        if { printf '%s\n' "$NEW_GNOME_CONFIG"; tail -n +"$((OLD_LINES + 1))" "$CONFIG_FILE"; } > "$NEW_CONFIG" \
            && mv -f "$NEW_CONFIG" "$CONFIG_FILE"; then
            info "Updated $CONFIG_FILE: paste_mode \"terminal\" → \"auto\" (Shift+Insert pastes in terminals and text editors)."
        else
            rm -f "$NEW_CONFIG"
            warn "Could not update $CONFIG_FILE. Change paste_mode to \"auto\" so pasting works in text editors too."
        fi
    fi
}

# ── 5. Shortcut and window rules (DE-specific) ────────────────────────────
setup_gnome_keybinding() {
    if ! command -v gsettings &>/dev/null; then
        warn "gsettings not found — skipping GNOME keybinding setup."
        return
    fi
    step "Setting Super+Shift+V keybinding (GNOME)…"
    CUSTOM_PATH="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings"

    EXISTING=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings 2>/dev/null || echo "@as []")
    FOUND_SLOT=""
    for path_entry in $(echo "$EXISTING" | tr -d "[]',"); do
        slot_name=$(gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${path_entry}" name 2>/dev/null)
        if [[ "$slot_name" == "'Clipboard History'" ]]; then
            FOUND_SLOT="$path_entry"
            break
        fi
    done

    if [[ -n "$FOUND_SLOT" ]]; then
        NEW_PATH="$FOUND_SLOT"
    else
        SLOT=0
        while [[ "$EXISTING" == *"custom${SLOT}/"* ]]; do
            SLOT=$((SLOT + 1))
        done
        NEW_PATH="${CUSTOM_PATH}/custom${SLOT}/"

        if [[ "$EXISTING" == "@as []" ]]; then
            NEW_LIST="['${NEW_PATH}']"
        else
            NEW_LIST="${EXISTING%]}, '${NEW_PATH}']"
        fi
        gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "$NEW_LIST"
    fi

    gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${NEW_PATH}" name 'Clipboard History'
    gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${NEW_PATH}" command "$PICK_CMD"
    gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${NEW_PATH}" binding '<Shift><Super>v'
    info "Keybinding set: Super+Shift+V → copyninja pick"
}

setup_wm_keybinding() {
    local config_file="$1"
    local bind_line="$2"

    if [[ ! -f "$config_file" ]]; then
        warn "Config file not found: $config_file — skipping keybinding setup."
        echo "  Add this line manually: $bind_line"
        return
    fi

    if grep -qF "$COPYNINJA_MARKER" "$config_file" 2>/dev/null; then
        # Replace the line after the marker where it is, so reinstalling
        # gives the same file. `cat >` keeps symlinked dotfiles intact.
        local tmp
        tmp="$(mktemp)"
        BIND_LINE="$bind_line" awk -v marker="$COPYNINJA_MARKER" '
            skip { skip = 0; next }
            { print }
            index($0, marker) { print ENVIRON["BIND_LINE"]; skip = 1 }
        ' "$config_file" > "$tmp" && cat "$tmp" > "$config_file"
        rm -f "$tmp"
        info "Updated the keybinding in $config_file"
        return
    fi

    {
        echo ""
        echo "$COPYNINJA_MARKER"
        echo "$bind_line"
    } >> "$config_file"
    info "Keybinding added to $config_file"
}

# setup_wm_window_rules FILE OLD_RULES RULE...
# OLD_RULES: lines an earlier install may have written for this window
# manager, one per line. They are replaced along with RULE itself.
setup_wm_window_rules() {
    local config_file="$1" old_rules="$2" new_rules
    shift 2
    new_rules="$(printf '%s\n' "$@")"

    if [[ ! -f "$config_file" ]]; then
        return
    fi

    if grep -qxF "$COPYNINJA_RULES_MARKER" "$config_file" 2>/dev/null; then
        # Replace only our exact lines, and only in the block after our marker
        # (it ends at a blank line). Everything else is the user's.
        local tmp
        tmp="$(mktemp)"
        OLD_RULES="$old_rules" NEW_RULES="$new_rules" awk -v marker="$COPYNINJA_RULES_MARKER" '
            BEGIN {
                n = split(ENVIRON["OLD_RULES"] "\n" ENVIRON["NEW_RULES"], lines, "\n")
                for (i = 1; i <= n; i++) if (lines[i] != "") ours[lines[i]] = 1
            }
            $0 == marker          { print; print ENVIRON["NEW_RULES"]; block = 1; next }
            $0 == ""              { block = 0 }
            block && ($0 in ours) { next }
            { print }
        ' "$config_file" > "$tmp" && cat "$tmp" > "$config_file"
        rm -f "$tmp"
        info "Updated the window rules in $config_file"
        return
    fi

    {
        echo ""
        echo "$COPYNINJA_RULES_MARKER"
        echo "$new_rules"
    } >> "$config_file"
    info "Window rules added to $config_file"
}

# ── Hyprland: which config file and which syntax ──────────────────────────
# 0.55+ loads hyprland.lua and ignores hyprland.conf when both exist
# (https://hypr.land/news/26_lua/); 0.57 dropped hyprland.conf altogether
# (https://hypr.land/news/update57/). We don't edit Lua code, since it may be
# split into modules: we print the lines to paste instead.
HYPR_CONF="$HOME/.config/hypr/hyprland.conf"
HYPR_LUA="$HOME/.config/hypr/hyprland.lua"
HYPR_MINOR=""   # 0.53.1 → 53; empty when unknown
HYPR_USES_LUA=0
detect_hyprland() {
    if [[ "$DESKTOP" == *[Hh]yprland* ]]; then
        HYPR_VERSION="$(hyprctl version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n1 || true)"
        case "$HYPR_VERSION" in
            "")  ;;
            0.*) HYPR_MINOR="${HYPR_VERSION#0.}" ;;
            *)   HYPR_MINOR=999 ;;
        esac
        if (( ${HYPR_MINOR:-0} >= 57 )) || { [[ -e "$HYPR_LUA" ]] && (( ${HYPR_MINOR:-55} >= 55 )); }; then
            HYPR_USES_LUA=1
        fi
    fi
}

# Syntax: https://wiki.hypr.land/0.55.0/Configuring/Basics/Binds/ and
# https://wiki.hypr.land/0.55.0/Configuring/Basics/Window-Rules/
print_hypr_lua() {
    if [[ -e "$HYPR_LUA" ]]; then
        warn "This Hyprland is configured in Lua, which install.sh does not edit."
        echo "  Add these lines to $HYPR_LUA (once):"
    else
        warn "This Hyprland no longer reads hyprland.conf, only hyprland.lua, which you don't have yet."
        echo "  Once your config is moved to $HYPR_LUA, add these lines to it:"
    fi
    cat <<EOF

hl.bind("SUPER + SHIFT + V", hl.dsp.exec_cmd("$PICK_CMD"))
hl.window_rule({
    match = { class = "^(com.copyninja.picker)$" },
    float = true,
    dim_around = true,
    stay_focused = true,
    border_size = 0,
})

EOF
}

setup_shortcut() {
    case "$DESKTOP" in
        *GNOME*)
            setup_gnome_keybinding
            ;;
        *Hyprland*|*hyprland*)
            if [[ "$HYPR_USES_LUA" == "1" ]]; then
                print_hypr_lua
            else
                setup_wm_keybinding "$HYPR_CONF" "bind = SUPER SHIFT, V, exec, $PICK_CMD"
            fi
            ;;
        *sway*|*Sway*)
            setup_wm_keybinding \
                "$HOME/.config/sway/config" \
                "bindsym Mod4+Shift+v exec $PICK_CMD"
            ;;
        *i3*|*I3*)
            setup_wm_keybinding \
                "$HOME/.config/i3/config" \
                "bindsym Mod4+Shift+v exec $PICK_CMD"
            ;;
        *KDE*|*Plasma*)
            echo "  KDE Plasma shortcut setup (Plasma 5 and 6):"
            echo "    1. Open System Settings → Shortcuts → Add New → Command or Script."
            echo "    2. Set the command to: $PICK_CMD"
            echo "    3. Assign Meta+Shift+V and apply."
            ;;
        *)
            warn "Automatic keybinding setup not supported for '$DESKTOP'."
            echo "  Please bind Super+Shift+V to this command manually:"
            echo "  $PICK_CMD"
            ;;
    esac
}

setup_window_rules() {
    case "$DESKTOP" in
        *Hyprland*|*hyprland*)
            # Window rule syntax changed in 0.53:
            # https://wiki.hypr.land/0.53.0/Configuring/Window-Rules/
            HYPR_RULES_OLD=(
                'windowrulev2 = float, class:^(com.copyninja.picker)$'
                'windowrulev2 = dimaround, class:^(com.copyninja.picker)$'
                'windowrulev2 = stayfocused, class:^(com.copyninja.picker)$'
                'windowrulev2 = noborder, class:^(com.copyninja.picker)$'
            )
            HYPR_RULES_NEW=(
                'windowrule = float on, match:class ^(com.copyninja.picker)$'
                'windowrule = dim_around on, match:class ^(com.copyninja.picker)$'
                'windowrule = stay_focused on, match:class ^(com.copyninja.picker)$'
                'windowrule = border_size 0, match:class ^(com.copyninja.picker)$'
            )
            HYPR_RULES_ALL="$(printf '%s\n' "${HYPR_RULES_OLD[@]}" "${HYPR_RULES_NEW[@]}")"
            if [[ "$HYPR_USES_LUA" == "1" ]]; then
                :  # printed with the keybinding above
            elif [[ -z "$HYPR_MINOR" ]]; then
                warn "Could not detect the Hyprland version; leaving window rules unchanged. Re-run ./install.sh inside Hyprland."
            elif (( HYPR_MINOR >= 53 )); then
                setup_wm_window_rules "$HYPR_CONF" "$HYPR_RULES_ALL" "${HYPR_RULES_NEW[@]}"
            else
                setup_wm_window_rules "$HYPR_CONF" "$HYPR_RULES_ALL" "${HYPR_RULES_OLD[@]}"
            fi
            ;;
        *sway*|*Sway*)
            setup_wm_window_rules \
                "$HOME/.config/sway/config" "" \
                'for_window [app_id="com.copyninja.picker"] floating enable, border none'
            ;;
        *i3*|*I3*)
            setup_wm_window_rules \
                "$HOME/.config/i3/config" "" \
                'for_window [class="com.copyninja.picker"] floating enable, border none'
            ;;
    esac
}

print_summary() {
    echo ""
    info "Installation complete!"
    echo ""
    echo "  Binary:         $BIN (v${INSTALLED_VERSION:-?}, $(du -h "$BIN" | cut -f1))"
    echo "  Daemon status:  systemctl --user status copyninja"
    echo "  Live logs:      journalctl --user -u copyninja -f"
    echo "  History file:   ~/.clipboard_history.json"
    echo ""
    if [[ "$(command -v copyninja || true)" == "$BIN" ]]; then
        echo "  Health check:   copyninja doctor"
    else
        echo "  Health check:   $BIN doctor"
    fi
    echo ""
    echo "  Usage:"
    echo "    - Copy text normally, it will be saved automatically"
    echo "    - Press Super+Shift+V to open picker"
    echo "    - Click on any entry to copy and auto-paste"
    echo ""

    if [[ "$GROUP_ADDED" == "1" ]]; then
        warn "IMPORTANT — you were just added to the 'input' group."
        warn "Group membership does not apply to the current session."
        warn "Auto-paste via ydotool WILL NOT WORK until you either:"
        echo "    • reboot, OR"
        echo "    • log out and log back in, OR"
        echo "    • run 'newgrp input' in each shell you want to test from"
        echo ""
        info "Everything else is ready. Enjoy CopyNinja after your next login!"
    else
        info "Everything is ready — no logout needed. Enjoy CopyNinja!"
    fi
}

# Everything runs from here, so a download cut off halfway does nothing.
main() {
    local mode="install"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -y|--yes)   ASSUME_YES=1 ;;
            -h|--help)  usage; return 0 ;;
            # Used by the binary: the per-user steps only, which never use sudo.
            --setup)    mode="setup" ;;
            --shortcut) mode="shortcut" ;;
            *)          usage >&2; error "Unknown option: $1" ;;
        esac
        shift
    done

    refuse_root
    detect_session
    if [[ "$mode" == "install" ]]; then
        if [[ "$SESSION_TYPE" == "both" ]]; then
            warn "Could not detect session type. Proceeding anyway — installing both Wayland and X11 tools."
        fi
        check_dependencies
        get_binary
        install_binary
        setup_ydotool
    fi
    if [[ "$mode" != "shortcut" ]]; then
        setup_service
        update_old_config
    fi
    detect_hyprland
    setup_shortcut
    setup_window_rules
    case "$mode" in
        install) print_summary ;;
        setup)   info "Setup complete. Run 'copyninja doctor' to check that everything works." ;;
    esac
}

main "$@"; exit
