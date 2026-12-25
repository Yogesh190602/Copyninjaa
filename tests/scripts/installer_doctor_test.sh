#!/usr/bin/env bash
# Tests for install.sh, doctor.sh and uninstall.sh. They run on a copy of the
# scripts with a temporary HOME, an empty environment and a PATH that holds
# only stubs and basic tools, so nothing on the real system is touched.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

REPO="$TMP/repo"; BIN="$TMP/bin"; WAYLAND_BIN="$TMP/wayland-bin"; OUT="$TMP/out"
mkdir -p "$REPO" "$BIN" "$WAYLAND_BIN"
cp "$ROOT/Cargo.toml" "$REPO/"
for script in install.sh doctor.sh uninstall.sh; do
    # Point the fixed system paths into the sandbox.
    sed "s#/dev/uinput#$TMP/uinput#g; s#/etc/#$TMP/etc/#g; s#/usr/lib#$TMP/usr/lib#g" \
        "$ROOT/$script" > "$REPO/$script"
done

# ── Stubs ─────────────────────────────────────────────────────────────────
for tool in awk bash cat chmod cmp cp cut dirname du env grep gzip head id mkdir \
            mktemp mv python3 rm sed seq sh sha256sum sort stat tail tar tr uname wc; do
    ln -s "$(command -v "$tool")" "$BIN/$tool"
done
stub() { cat > "$1"; chmod +x "$1"; }

for tool in notify-send xclip xdotool; do stub "$BIN/$tool" <<< $'#!/bin/sh\nexit 0'; done
for tool in wl-paste wtype; do stub "$WAYLAND_BIN/$tool" <<< $'#!/bin/sh\nexit 0'; done
stub "$BIN/sleep" <<< $'#!/bin/sh\nexit 0'
stub "$BIN/pkg-config" <<< $'#!/bin/sh\n[ "$GTK4" != no ]'
stub "$BIN/ldconfig" <<< $'#!/bin/sh\n[ "$GTK4" = no ] || echo libgtk-4.so.1'
stub "$BIN/journalctl" <<< $'#!/bin/sh\necho "stub daemon log"'
stub "$BIN/pgrep" <<< $'#!/bin/sh\nfor name; do :; done\n[ "$name" = "$RUNNING" ]'
stub "$BIN/sudo" <<< "#!/bin/sh
echo \"sudo \$*\" >> '$TMP/sudo.log'
exit 1"
stub "$BIN/hyprctl" <<< $'#!/bin/sh\n[ -n "$HYPR_VERSION" ] && echo "Hyprland $HYPR_VERSION built from branch v$HYPR_VERSION"'
stub "$BIN/loginctl" <<'EOF'
#!/bin/sh
case "$1" in
    list-sessions) echo '42 user seat0' ;;
    show-session) echo "$LOGIN_TYPE" ;;
esac
EOF
# DAEMON: ok | dead | crash (runs, then dies) | flap (restarts between polls)
stub "$BIN/systemctl" <<EOF
#!/bin/sh
count='$TMP/show-count'
case "\$*" in
    *restart*copyninja*) rm -f "\$count" ;;
    *is-active*copyninja*) [ "\$DAEMON" != dead ] ;;
    *is-active*ydotool*) [ "\$YDOTOOL_ACTIVE" = yes ] ;;
    *show*copyninja*)
        n=\$(cat "\$count" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "\$count"
        sub=running; restarts=0; pid=100
        case "\$DAEMON" in
            dead) sub=failed; pid=0 ;;
            crash) [ \$n -lt 3 ] || { sub=auto-restart; pid=0; } ;;
            flap) [ \$n -lt 3 ] || { restarts=1; pid=200; } ;;
        esac
        case "\$*" in
            *--value*) echo \$sub ;;
            *) echo "MainPID=\$pid"; echo "NRestarts=\$restarts"; echo "SubState=\$sub" ;;
        esac ;;
    *cat*ydotool.service*) [ "\$YDOTOOL_UNIT" = yes ] ;;
    # Long output after the match: \`| grep -q\` dies of SIGPIPE under pipefail.
    *list-unit-files*) [ "\$YDOTOOL_UNIT" = yes ] && echo 'ydotool.service enabled'; exec seq 1 200000 ;;
esac
EOF
# Neither ydotool 0.1.x nor 1.x knows --version; their help text differs
# (Client/ydotool.cpp at v0.1.8, Client/ydotool.c at v1.0.4).
stub "$WAYLAND_BIN/ydotool" <<EOF
#!/bin/sh
case "\$YDOTOOL:\$1" in
    *:key|*:type) echo "\$*" >> '$TMP/keys-sent' ;;
    0.1:help) printf 'Usage: ydotool <cmd> <args>\nAvailable commands:\n  recorder\n  type\n  mousemove\n  key\n  click\n' >&2; exit 1 ;;
    0.1:*) printf "ydotool: Unknown tool: \$1\nRun 'ydotool help' if you want a tools list\n" >&2; exit 1 ;;
    1:help) printf 'Usage: ydotool <cmd> <args>\nAvailable commands:\n  click\n  mousemove\n  type\n  key\n  debug\n  bakers\nUse environment variable YDOTOOL_SOCKET to specify daemon socket.\n' ;;
    1:*) printf "ydotool: Unknown command: \$1\nRun 'ydotool help' if you want a command list\n"; exit 1 ;;
    *) exit 1 ;;
esac
EOF
stub "$BIN/curl" <<'EOF'
#!/bin/sh
case "$*" in
    *api.github.com*) echo "{\"tag_name\":\"v$RELEASE\",\"assets\":[{\"browser_download_url\":\"https://example.invalid/copyninja-$(uname -m)-unknown-linux-gnu.tar.gz\"}]}" ;;
    *.sha256*) exit 22 ;;
    *) while [ $# -gt 0 ]; do if [ "$1" = -o ]; then : > "$2"; fi; shift; done ;;
esac
EOF
stub "$TMP/copyninja" <<< $'#!/bin/sh\necho "copyninja 1.2.3"'
stub "$BIN/cargo" <<EOF
#!/bin/sh
echo "\$*" >> '$TMP/cargo.log'
mkdir -p target/release && cp '$TMP/copyninja' target/release/copyninja
EOF

# ── Helpers ───────────────────────────────────────────────────────────────
FAILURES=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; FAILURES=$((FAILURES + 1)); }
# expect NAME COMMAND...: the command must succeed.
expect() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
not() { ! "$@"; }
says() { grep -qF -- "$1" "$OUT"; }
count() { grep -cF -- "$1" "$2"; }
same_count() { [[ "$(count "$2" "$3")" -eq "$1" ]]; }

VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n1)"
# run SCRIPT HOME SESSION DESKTOP [VAR=value...]
run() {
    local script="$1" home="$2" session="$3" desktop="$4" path="$BIN"
    shift 4
    [[ "$session" == x11 ]] || path="$WAYLAND_BIN:$BIN"
    mkdir -p "$home"
    env -i PATH="${EXTRA_PATH:+$EXTRA_PATH:}$path" HOME="$home" USER=tester LANG=C.UTF-8 \
        TMPDIR="$TMP" XDG_SESSION_TYPE="$session" XDG_CURRENT_DESKTOP="$desktop" \
        DAEMON=ok YDOTOOL=1 YDOTOOL_UNIT=yes YDOTOOL_ACTIVE=yes GTK4=yes RELEASE="$VERSION" \
        "$@" bash "$REPO/$script" < "${ANSWERS:-$TMP/no}" > "$OUT" 2>&1
}
printf 'n\n%.0s' {1..20} > "$TMP/no"
printf 'y\nn\nn\nn\n' > "$TMP/uninstall-answers"

healthy_home() {
    local home="$TMP/$1"
    mkdir -p "$home/.local/bin"
    cp "$TMP/copyninja" "$home/.local/bin/copyninja"
    echo '[{"id":1},{"id":2}]' > "$home/.clipboard_history.json"
    chmod 600 "$home/.clipboard_history.json"
    echo "$home"
}
: > "$TMP/uinput"

RULE_CLASS='^(com.copyninja.picker)$'
OLD_RULES="windowrulev2 = float, class:$RULE_CLASS
windowrulev2 = dimaround, class:$RULE_CLASS
windowrulev2 = stayfocused, class:$RULE_CLASS
windowrulev2 = noborder, class:$RULE_CLASS"
NEW_RULES="windowrule = float on, match:class $RULE_CLASS
windowrule = dim_around on, match:class $RULE_CLASS
windowrule = stay_focused on, match:class $RULE_CLASS
windowrule = border_size 0, match:class $RULE_CLASS"
# has_rules FILE RULES: the CopyNinja lines in FILE are exactly RULES.
has_rules() { [[ "$(grep -F 'com.copyninja.picker' "$1")" == "$2" ]]; }

# ── doctor.sh ─────────────────────────────────────────────────────────────
echo '# doctor.sh'
H="$(healthy_home x11)"
expect '7 healthy X11 exits 0' run doctor.sh "$H" x11 XFCE
expect '7 healthy X11 ends with "All checks passed"' says 'All checks passed'
expect '7 X11 names the optional tools' says 'ydotool'
expect '10 clipboard entry count is shown' says 'clipboard entries captured: 2'
run doctor.sh "$H" '' XFCE LOGIN_TYPE=x11
expect 'unset session type is detected with loginctl' says 'session: x11 (XFCE)'
expect 'missing GTK4 fails' not run doctor.sh "$H" x11 XFCE GTK4=no
expect 'inactive daemon fails' not run doctor.sh "$H" x11 XFCE DAEMON=dead

H="$(healthy_home gnome)"
MISSED=0
for _ in 1 2 3 4 5; do
    run doctor.sh "$H" wayland GNOME
    says 'All checks passed' && not says 'not installed' || MISSED=$((MISSED + 1))
done
expect '3 doctor finds an existing ydotool unit 5 times out of 5' [ "$MISSED" -eq 0 ]
run doctor.sh "$H" wayland GNOME YDOTOOL_ACTIVE=no
expect 'stopped ydotool unit: suggests enabling it' says 'systemctl --user enable --now ydotool.service'
run doctor.sh "$H" wayland GNOME YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect 'no ydotool unit: says so' says 'ydotool.service unit is not installed'
expect 'no ydotool unit: does not suggest enabling it' not says 'enable --now ydotool.service'
run doctor.sh "$H" wayland GNOME YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no RUNNING=ydotoold
expect 'ydotoold started without a unit is accepted' says 'All checks passed'
run doctor.sh "$H" wayland GNOME YDOTOOL=0.1 YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect '9 doctor recognizes ydotool 0.1.x without --version' says 'All checks passed'

rm "$TMP/uinput"
expect '10 missing /dev/uinput fails' not run doctor.sh "$H" wayland GNOME
expect '10 missing /dev/uinput: gives the modprobe fix' says 'sudo modprobe uinput'
: > "$TMP/uinput"
mkdir -p "$H/.config/copyninja"
echo 'paste_mode = "terminal"' > "$H/.config/copyninja/config.toml"
run doctor.sh "$H" wayland GNOME
expect '10 paste_mode terminal: says why it is bad' says 'text editors and other GTK apps ignore it'
echo 'paste_mode = "normal"' > "$H/.config/copyninja/config.toml"
run doctor.sh "$H" wayland GNOME
expect '10 paste_mode normal: says why it is bad' says 'terminals ignore it'

# Same package names as install.sh, per distro.
mkdir -p "$TMP/no-notify"; for tool in "$BIN"/*; do ln -s "$tool" "$TMP/no-notify/"; done
rm "$TMP/no-notify/notify-send"
while read -r pm gtk notify; do
    mkdir -p "$TMP/$pm"; stub "$TMP/$pm/$pm" <<< $'#!/bin/sh\nexit 1'
    BIN_ALL="$BIN"; BIN="$TMP/no-notify"
    EXTRA_PATH="$TMP/$pm" run doctor.sh "$H" x11 XFCE GTK4=no
    expect "8 $pm: doctor suggests $gtk" grep -qE "install $gtk\$|-S $gtk\$" "$OUT"
    expect "8 $pm: doctor suggests $notify" grep -qE "install $notify\$|-S $notify\$" "$OUT"
    EXTRA_PATH="$TMP/$pm" run install.sh "$TMP/home-$pm" x11 XFCE GTK4=no
    expect "8 $pm: install.sh uses the same names" grep -qE "Packages needed \($pm\): $gtk $notify\$" "$OUT"
    BIN="$BIN_ALL"
done <<'EOF'
pacman gtk4 libnotify
apt-get libgtk-4-1 libnotify-bin
dnf gtk4 libnotify
zypper libgtk-4-1 libnotify-tools
EOF

# ── install.sh: daemon, build, ydotool ────────────────────────────────────
echo '# install.sh'
H="$TMP/install-x11"
expect 'X11 install works' run install.sh "$H" x11 XFCE
expect 'missing checksum: refuses the prebuilt binary' says 'SHA256 checksum unavailable'
expect 'missing checksum: builds from source' [ -x "$H/.local/bin/copyninja" ]
expect '6 no job limit for users' not grep -q -- '-j' "$TMP/cargo.log"
expect 'healthy daemon is reported as active' says 'Daemon is active'
for daemon in dead crash flap; do
    run install.sh "$H" x11 XFCE DAEMON="$daemon"
    expect "4 daemon $daemon: not reported as active" not says 'Daemon is active'
    expect "4 daemon $daemon: shows the log" says 'stub daemon log'
done

MISSED=0
for _ in 1 2 3 4 5; do
    run install.sh "$TMP/install-kde" wayland KDE
    says 'ydotool.service already running' || MISSED=$((MISSED + 1))
done
expect '3 install finds an existing ydotool unit 5 times out of 5' [ "$MISSED" -eq 0 ]
expect 'KDE: prints the manual steps' says 'Meta+Shift+V'
run install.sh "$TMP/install-kde" wayland KDE YDOTOOL=0.1 YDOTOOL_UNIT=no
expect '9 install recognizes ydotool 0.1.x without --version' says 'no ydotoold service is needed'
run install.sh "$TMP/install-kde" wayland KDE YDOTOOL_UNIT=no
expect '9 ydotool 1.x without a unit: explains ydotoold' says 'ydotool 1.x needs ydotoold'
run install.sh "$TMP/install-kde" wayland KDE YDOTOOL=odd YDOTOOL_UNIT=no
expect '9 unknown ydotool version: no empty version printed' not grep -q 'ydotool  ' "$OUT"
expect '9 unknown ydotool version: says it is unknown' says 'Could not tell'
expect '3 no pipe into grep -q left in the scripts' \
    not grep -nE '^[^#]*\| *grep +-[a-zA-Z]*q' "$ROOT/install.sh" "$ROOT/doctor.sh" "$ROOT/uninstall.sh"

# ── install.sh + uninstall.sh: window manager configs ─────────────────────
echo '# window managers'
# reinstall NAME SESSION DESKTOP CONFIG RULES [VAR=value...]: install three
# times and uninstall; the file must stay the same, then return to the original.
reinstall() {
    local name="$1" session="$2" desktop="$3" rules="$5" home="$TMP/wm-$1" file
    file="$home/$4"
    shift 5
    mkdir -p "$(dirname "$file")"
    printf '# my config\nmy own line\n' > "$file"
    cp "$file" "$TMP/original"
    expect "$name: first install" run install.sh "$home" "$session" "$desktop" "$@"
    expect "$name: rules are right" has_rules "$file" "$rules"
    cp "$file" "$TMP/first"
    expect "$name: second install" run install.sh "$home" "$session" "$desktop" "$@"
    expect "$name: second install gives the same file" cmp "$TMP/first" "$file"
    run install.sh "$home" "$session" "$desktop" "$@"
    expect "$name: third install gives the same file" cmp "$TMP/first" "$file"
    ANSWERS="$TMP/uninstall-answers" run uninstall.sh "$home" "$session" "$desktop" "$@"
    expect "$name: uninstall restores the original" cmp "$TMP/original" "$file"
}
reinstall '1 sway' wayland sway .config/sway/config \
    'for_window [app_id="com.copyninja.picker"] floating enable, border none'
reinstall '1 i3' x11 i3 .config/i3/config \
    'for_window [class="com.copyninja.picker"] floating enable, border none'
CONF=.config/hypr/hyprland.conf
reinstall '2 Hyprland 0.52' wayland Hyprland "$CONF" "$OLD_RULES" HYPR_VERSION=0.52.1
reinstall '2 Hyprland 0.53' wayland Hyprland "$CONF" "$NEW_RULES" HYPR_VERSION=0.53.0
reinstall '2 Hyprland 0.56, .conf only' wayland Hyprland "$CONF" "$NEW_RULES" HYPR_VERSION=0.56.0

# Hyprland lines in a sway config are the user's, even next to our marker.
H="$TMP/sway-hypr-lines"; mkdir -p "$H/.config/sway"
printf '# CopyNinja window rules\n%s\n' "$OLD_RULES" > "$H/.config/sway/config"
run install.sh "$H" wayland sway
expect '1 sway: Hyprland migration never runs' same_count 4 windowrulev2 "$H/.config/sway/config"

H="$TMP/upgrade"; mkdir -p "$H/.config/hypr"
USER_RULE='windowrulev2 = float, class:^(user.window)$'
USER_COPY="windowrulev2 = float, class:$RULE_CLASS"
printf '%s\n\n# mine\n' "$USER_COPY" > "$H/$CONF"
run install.sh "$H" wayland Hyprland HYPR_VERSION=0.52.1
echo "$USER_RULE" >> "$H/$CONF"
for _ in 1 2; do run install.sh "$H" wayland Hyprland HYPR_VERSION=0.53.0; done
expect '2 upgrade 0.52 to 0.53: exactly one set, user copy kept' has_rules "$H/$CONF" "$USER_COPY
$NEW_RULES"
expect '2 upgrade 0.52 to 0.53: user rule after ours kept' same_count 1 "$USER_RULE" "$H/$CONF"
expect '2 upgrade 0.52 to 0.53: one shortcut' same_count 1 'copyninja pick' "$H/$CONF"

# ── Hyprland Lua config ───────────────────────────────────────────────────
LUA=.config/hypr/hyprland.lua
# prints_lua HOME: the exact lines to paste are in the output.
prints_lua() {
    says "hl.bind(\"SUPER + SHIFT + V\", hl.dsp.exec_cmd(\"$1/.local/bin/copyninja pick\"))" \
        && says "match = { class = \"$RULE_CLASS\" }" && says 'float = true' \
        && says 'dim_around = true' && says 'stay_focused = true' && says 'border_size = 0'
}
for setup in lua both; do
    H="$TMP/hypr-$setup"; mkdir -p "$H/.config/hypr"
    echo '-- my lua config' > "$H/$LUA"
    [[ "$setup" == lua ]] || printf '# my config\n' > "$H/$CONF"
    cp -r "$H/.config/hypr" "$TMP/hypr-$setup-before"
    expect "11 $setup: install works" run install.sh "$H" wayland Hyprland HYPR_VERSION=0.55.0
    expect "11 $setup: prints the Lua lines" prints_lua "$H"
    expect "11 $setup: changes no Hyprland file" diff -r "$TMP/hypr-$setup-before" "$H/.config/hypr"
    # Same choice when the version can't be read.
    run install.sh "$H" wayland Hyprland
    expect "11 $setup, unknown version: prints the Lua lines" prints_lua "$H"
    echo 'hl.bind("SUPER + SHIFT + V", hl.dsp.exec_cmd("copyninja pick"))' >> "$H/$LUA"
    cp "$H/$LUA" "$TMP/pasted.lua"
    ANSWERS="$TMP/uninstall-answers" run uninstall.sh "$H" wayland Hyprland
    expect "11 $setup: uninstall names hyprland.lua" says 'hyprland.lua'
    expect "11 $setup: uninstall leaves hyprland.lua alone" cmp "$TMP/pasted.lua" "$H/$LUA"
done
# Hyprland before 0.55 ignores hyprland.lua.
H="$TMP/hypr-early-lua"; mkdir -p "$H/.config/hypr"; : > "$H/$LUA"; : > "$H/$CONF"
run install.sh "$H" wayland Hyprland HYPR_VERSION=0.54.0
expect '11 both, 0.54: hyprland.conf is used' has_rules "$H/$CONF" "$NEW_RULES"
# Hyprland 0.57 no longer reads hyprland.conf at all.
H="$TMP/hypr-057"; mkdir -p "$H/.config/hypr"; echo '# my config' > "$H/$CONF"
run install.sh "$H" wayland Hyprland HYPR_VERSION=0.57.0
expect '11 .conf only, 0.57: prints the Lua lines' prints_lua "$H"
expect '11 .conf only, 0.57: says the config must move to Lua first' says 'Once your config is moved'
expect '11 .conf only, 0.57: hyprland.conf unchanged' same_count 0 copyninja "$H/$CONF"

echo '# safety'
expect 'sudo was never called' [ ! -e "$TMP/sudo.log" ]
expect 'ydotool never sent keys' [ ! -e "$TMP/keys-sent" ]
expect '5 README does not name the workspace folder' not grep -qE 'copyninja-(1-2-3|rs)' "$ROOT/README.md"

echo
if [[ "$FAILURES" -eq 0 ]]; then echo 'PASS'; else echo "$FAILURES failed"; exit 1; fi
