#!/usr/bin/env bash
# Tests for install.sh, doctor.sh, uninstall.sh and the `doctor` and `setup`
# commands (needs `cargo build` first). They run on a copy of the scripts with
# a temporary HOME, an empty environment, no terminal, and a PATH that holds
# only stubs and basic tools, so nothing on the real system is touched.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${CARGO_TARGET_DIR:-$ROOT/target}/debug/copyninja"
command -v python3 >/dev/null || { echo "python3 is needed (it holds a socket open)."; exit 1; }
[[ -x "$APP" ]] || { echo "Run 'cargo build' first: $APP is missing."; exit 1; }
TMP="$(mktemp -d)"
trap 'kill "$SOCKETS_PID" 2>/dev/null; rm -rf "$TMP"' EXIT

# Sockets like ydotoold's (datagram): one that is listened on, a closed one,
# and one we may not write to. Tests link them into place.
mkdir -p "$TMP/sockets" "$TMP/run" "$TMP/tmp" "$TMP/proc"
python3 -c '
import os, signal, socket, sys
held = []
for name in ("dead", "denied", "live"):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    s.bind(sys.argv[1] + "/" + name)
    os.chmod(sys.argv[1] + "/" + name, 0o400 if name == "denied" else 0o600)
    s.close() if name == "dead" else held.append(s)
print("ready", flush=True)
signal.pause()' "$TMP/sockets" > "$TMP/sockets.log" &
SOCKETS_PID=$!
for _ in {1..50}; do [[ -s "$TMP/sockets.log" ]] && break; sleep 0.1; done
[[ -s "$TMP/sockets.log" ]] || { echo "Could not create the test sockets."; exit 1; }

REPO="$TMP/repo"; BIN="$TMP/bin"; WAYLAND_BIN="$TMP/wayland-bin"; OUT="$TMP/out"
mkdir -p "$REPO" "$BIN" "$WAYLAND_BIN"
cp "$ROOT/Cargo.toml" "$REPO/"
for script in install.sh doctor.sh uninstall.sh; do
    # Point the fixed system paths into the sandbox.
    sed "s#/dev/uinput#$TMP/uinput#g; s#/etc/#$TMP/etc/#g; s#/usr/lib#$TMP/usr/lib#g; s#== /usr/bin/#== $TMP/usr/bin/#" \
        "$ROOT/$script" > "$REPO/$script"
done

# ── Stubs ─────────────────────────────────────────────────────────────────
for tool in awk bash cat chmod cmp cp cut dirname du env grep gzip head id mkdir \
            mktemp mv rm sed seq sh sha256sum sort stat tail tar tr uname wc readlink touch; do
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
    *"enable --now copyninja"*) [ "\$DAEMON" = dead ] || : > '$TMP/started' ;;
    *show-environment*) [ -z "\$SESSION_SOCKET" ] || echo "YDOTOOL_SOCKET=\$SESSION_SOCKET" ;;
    *"enable --now ydotool"*)
        echo enable >> '$TMP/ydotool-changes'
        [ "\$YDOTOOL_UNIT" = yes ] || exit 1
        : > '$TMP/ydotool-started'; $(command -v ln) -f '$TMP/sockets/live' '$TMP/run/.ydotool_socket' ;;
    *unmask*|*stop*ydotool*|*restart*ydotool*) echo "\$*" >> '$TMP/ydotool-changes' ;;
    *LoadState*ydotool*|*ydotool*LoadState*)
        case "\$YDOTOOL_UNIT" in yes) load=loaded ;; masked) load=masked ;; *) load=not-found ;; esac
        active=inactive
        if [ "\$YDOTOOL_ACTIVE" = yes ] || [ -e '$TMP/ydotool-started' ]; then active=active; fi
        case "\$*" in *--value*) echo \$load ;; *) echo LoadState=\$load; echo ActiveState=\$active ;; esac ;;
    *is-active*copyninja*) [ "\$DAEMON" != dead ] && { [ "\$DAEMON" != stopped ] || [ -e '$TMP/started' ]; } ;;
    *"cat copyninja"*) [ "\$UNIT" != no ] || [ -e "\$HOME/.config/systemd/user/copyninja.service" ] ;;
    *is-active*ydotool*) [ "\$YDOTOOL_ACTIVE" = yes ] || [ -e '$TMP/ydotool-started' ] ;;
    *show*ydotool*) echo SubState=running ;;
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
# Just enough of gsettings: values are kept in \$HOME/.gsettings.
stub "$BIN/gsettings" <<'EOF'
#!/bin/sh
store="$HOME/.gsettings"; touch "$store"
case "$1" in
    set) grep -vF "$2 $3 " "$store" > "$store.new"; case "$4" in "["*) v="$4" ;; *) v="'$4'" ;; esac
         echo "$2 $3 $v" >> "$store.new"; mv "$store.new" "$store" ;;
    reset) grep -vF "$2 $3 " "$store" > "$store.new"; mv "$store.new" "$store" ;;
    get) line="$(grep -F "$2 $3 " "$store")"
         if [ -n "$line" ]; then echo "${line#"$2 $3 "}"; elif [ "$3" = custom-keybindings ]; then echo '@as []'; else echo "''"; fi ;;
esac
EOF
# RELEASE_SHA: missing | bad | ok
stub "$BIN/curl" <<EOF
#!/bin/sh
RELEASE_DIR='$TMP/release'
EOF
cat >> "$BIN/curl" <<'EOF'
out=/dev/null; prev=""
for arg; do [ "$prev" = -o ] && out="$arg"; prev="$arg"; done
case "$*" in
    *api.github.com*) echo "{\"tag_name\":\"v$RELEASE\",\"assets\":[{\"browser_download_url\":\"https://example.invalid/copyninja-$(uname -m)-unknown-linux-gnu.tar.gz\"}]}" ;;
    *.sha256*) case "$RELEASE_SHA" in
            ok)  hash="$(sha256sum "$RELEASE_DIR/app.tar.gz" | cut -d' ' -f1)" ;;
            bad) hash="$(seq 1 9 | sha256sum | cut -d' ' -f1)" ;;
            *)   exit 22 ;;
        esac
        echo "$hash  copyninja-$(uname -m)-unknown-linux-gnu.tar.gz" > "$out" ;;
    *) cp "$RELEASE_DIR/app.tar.gz" "$out" ;;
esac
EOF
# The released program: only the question install.sh asks it is real.
stub "$TMP/copyninja" <<< "#!/bin/sh
[ \"\$1\" != ydotool-socket ] || exec '$APP' ydotool-socket
echo 'copyninja 1.2.3'"
mkdir -p "$TMP/release" && tar -czf "$TMP/release/app.tar.gz" -C "$TMP" copyninja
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
# run SCRIPT HOME SESSION DESKTOP [VAR=value...] [-- ARGS...]
# SCRIPT is one of the scripts, or "app" for the built binary. There is no
# terminal, so nothing can be asked, unless TTY_ANSWERS holds what to type.
# SOCKET is the ydotoold socket in the default place: live, dead, denied or
# none. By default it is there when the unit is active.
run() {
    local script="$1" home="$2" session="$3" desktop="$4" path="$BIN" vars=() cmd
    shift 4
    while [[ $# -gt 0 && "$1" != "--" ]]; do vars+=("$1"); shift; done
    [[ $# -gt 0 ]] && shift
    [[ "$session" == x11 ]] || path="$WAYLAND_BIN:$BIN"
    mkdir -p "$home"
    local socket="${SOCKET:-live}"
    [[ -n "${SOCKET:-}" || " ${vars[*]} " != *" YDOTOOL_ACTIVE=no "* ]] || socket=none
    rm -f "$TMP/run/.ydotool_socket"
    [[ "$socket" == none ]] || ln "$TMP/sockets/$socket" "$TMP/run/.ydotool_socket"
    case "$script" in
        app)   cmd=("$APP" "$@") ;;
        piped) cmd=(bash "$TMP/piped.sh" "$@") ;;
        *)     cmd=(bash "$REPO/$script" "$@") ;;
    esac
    cmd=(env -i PATH="${EXTRA_PATH:+$EXTRA_PATH:}$path" HOME="$home" USER=tester LANG=C.UTF-8
        TMPDIR="$TMP" XDG_SESSION_TYPE="$session" XDG_CURRENT_DESKTOP="$desktop"
        DISPLAY=:9999 XDG_RUNTIME_DIR="$TMP/run" COPYNINJA_TEST_UINPUT="$TMP/uinput"
        COPYNINJA_TEST_ROOT="$TMP"
        DAEMON=ok YDOTOOL=1 YDOTOOL_UNIT=yes YDOTOOL_ACTIVE=yes GTK4=yes RELEASE="$VERSION"
        "${vars[@]}" "${cmd[@]}")
    if [[ -n "${TTY_ANSWERS:-}" ]]; then
        printf '%b' "$TTY_ANSWERS" | "$SCRIPT_TOOL" -qec "$(printf '%q ' "${cmd[@]}")" /dev/null > "$OUT" 2>&1
    else
        setsid -w "${cmd[@]}" < /dev/null > "$OUT" 2>&1
    fi
}
SCRIPT_TOOL="$(command -v script)"
# `curl … | bash`, from a folder that looks like a checkout but isn't ours.
mkdir -p "$TMP/decoy"; cp "$ROOT/Cargo.toml" "$TMP/decoy/"
printf 'cd "%s" && cat "%s" | bash -s -- "$@"\n' "$TMP/decoy" "$REPO/install.sh" > "$TMP/piped.sh"

healthy_home() {
    local home="$TMP/$1"
    mkdir -p "$home/.local/bin"
    ln -s "$APP" "$home/.local/bin/copyninja"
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
expect 'inactive daemon fails' not run doctor.sh "$H" x11 XFCE DAEMON=dead

H="$TMP/no-gtk"; mkdir -p "$H/.local/bin"
stub "$H/.local/bin/copyninja" <<< $'#!/bin/sh\necho "libgtk-4.so.1: cannot open shared object file" >&2\nexit 127'
expect 'a binary that cannot start fails' not run doctor.sh "$H" x11 XFCE
expect 'a binary that cannot start: names GTK 4 packages' says 'libgtk-4-1'
expect 'nothing installed fails' not run doctor.sh "$TMP/empty" x11 XFCE

H="$(healthy_home gnome)"
run install.sh "$H" wayland GNOME -- --shortcut
expect 'GNOME shortcut is found' run doctor.sh "$H" wayland GNOME
MISSED=0
for _ in 1 2 3 4 5; do
    run doctor.sh "$H" wayland GNOME
    says 'All checks passed' || MISSED=$((MISSED + 1))
done
expect '3 doctor finds an existing ydotool unit 5 times out of 5' [ "$MISSED" -eq 0 ]
run doctor.sh "$H" wayland GNOME YDOTOOL_ACTIVE=no
expect 'stopped ydotool unit: suggests enabling it' says 'systemctl --user enable --now ydotool.service'
run doctor.sh "$H" wayland GNOME YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect 'no ydotool unit: says so' says 'ydotool.service unit is not installed'
expect 'no ydotool unit: does not suggest enabling it' not says 'enable --now ydotool.service'
SOCKET=live run doctor.sh "$H" wayland GNOME YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect 'ydotoold started without a unit is accepted' says 'All checks passed'
run doctor.sh "$H" wayland GNOME YDOTOOL=0.1 YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect '9 doctor recognizes ydotool 0.1.x without --version' says 'All checks passed'

# ── The ydotoold socket ───────────────────────────────────────────────────
echo '# ydotoold socket'
# system_daemon SOCKET: root's ydotoold uses $TMP/run/ydotool.sock, which is
# live, dead or denied. RUNNING makes pgrep see it, as 1.3.0's doctor did.
CUSTOM="$TMP/run/ydotool.sock"
system_daemon() {
    ln -f "$TMP/sockets/$1" "$CUSTOM"
    mkdir -p "$TMP/proc/812"
    echo ydotoold > "$TMP/proc/812/comm"
    printf 'Name:\tydotoold\nUid:\t0\t0\t0\t0\n' > "$TMP/proc/812/status"
    printf '%s\0' /usr/bin/ydotoold "--socket-path=$CUSTOM" --socket-perm=0600 --socket-own=1000:1000 \
        > "$TMP/proc/812/cmdline"
}
MASKED=(YDOTOOL_UNIT=masked YDOTOOL_ACTIVE=no RUNNING=ydotoold)
rm -f "$TMP/ydotool-changes"

system_daemon live
expect 'reported PC: healthy' run doctor.sh "$H" wayland GNOME "${MASKED[@]}"
expect 'reported PC: names the socket it connected to' says "ydotoold answers on $CUSTOM"
mv "$TMP/uinput" "$TMP/uinput.away"
expect "reported PC: root's ydotoold needs no access to /dev/uinput from us" run doctor.sh "$H" wayland GNOME "${MASKED[@]}"
run install.sh "$TMP/install-reported" wayland GNOME "${MASKED[@]}"
expect 'reported PC: install.sh finds it' says "ydotoold already answers on $CUSTOM"
expect 'reported PC: install.sh asks for nothing' not says 'udev rule'
mv "$TMP/uinput.away" "$TMP/uinput"
run doctor.sh "$H" wayland GNOME YDOTOOL_ACTIVE=no -- --fix
expect 'reachable ydotoold, stopped unit: --fix has nothing to do' says 'Nothing to fix without root'
run install.sh "$TMP/install-reported" wayland GNOME YDOTOOL_ACTIVE=no
expect 'reachable ydotoold: the services are left alone' [ ! -e "$TMP/ydotool-changes" ]

for state in dead denied; do
    [[ "$state" == denied && "$(id -u)" == 0 ]] && continue # root may use any socket
    system_daemon "$state"
    expect "$state socket: fails, although ydotoold runs" not run doctor.sh "$H" wayland GNOME "${MASKED[@]}"
    case "$state" in
        dead) expect 'dead socket: says the unit is masked' says 'ydotool.service is masked'
              expect 'dead socket: says how to unmask it' says 'systemctl --user unmask ydotool.service' ;;
        denied) expect 'denied socket: says so' says "no permission to use ydotoold's socket $CUSTOM"
                expect 'denied socket: says how to get permission' says '--socket-own=' ;;
    esac
    run doctor.sh "$H" wayland GNOME "${MASKED[@]}" -- --fix
    expect "$state socket: --fix still fails" says 'failure(s)'
    run install.sh "$TMP/install-reported" wayland GNOME "${MASKED[@]}"
    expect "$state socket: install.sh explains the masked unit" says 'ydotool.service is masked, so it is left alone'
    expect "$state socket: the masked unit is left alone" [ ! -e "$TMP/ydotool-changes" ]
done

system_daemon live
WRONG="$TMP/sockets/dead"
expect 'dead YDOTOOL_SOCKET: fails' not run doctor.sh "$H" wayland GNOME YDOTOOL_SOCKET="$WRONG" SESSION_SOCKET="$WRONG"
expect 'dead YDOTOOL_SOCKET: says so' says "YDOTOOL_SOCKET is set, but no ydotoold is listening on $WRONG"
expect 'dead YDOTOOL_SOCKET: without it, one is found' says 'is found without it'
expect 'dead YDOTOOL_SOCKET: no difference to report' not says 'YDOTOOL_SOCKET differs'
expect 'YDOTOOL_SOCKET only in the shell: the session counts' run doctor.sh "$H" wayland GNOME YDOTOOL_SOCKET="$WRONG"
expect 'YDOTOOL_SOCKET only in the shell: says so' says "YDOTOOL_SOCKET differs: $WRONG in this shell, not set in the desktop session"
expect 'YDOTOOL_SOCKET only in the session: fails when dead' not run doctor.sh "$H" wayland GNOME SESSION_SOCKET="$WRONG"
expect 'YDOTOOL_SOCKET only in the session: says so' says "not set in this shell, $WRONG in the desktop session"
expect 'live YDOTOOL_SOCKET in both: healthy' run doctor.sh "$H" wayland GNOME YDOTOOL_SOCKET="$CUSTOM" SESSION_SOCKET="$CUSTOM"
expect 'live YDOTOOL_SOCKET in both: is the one used' says "ydotoold answers on $CUSTOM"
rm -r "$TMP/proc/812" "$CUSTOM"

mkdir -p "$H/.config/copyninja"
echo 'auto_paste = false' > "$H/.config/copyninja/config.toml"
expect 'auto_paste off: is no failure' run doctor.sh "$H" wayland GNOME
expect 'auto_paste off: warns' says 'auto_paste = false: picking a clip only copies it'
rm "$H/.config/copyninja/config.toml"

rm "$TMP/uinput"
expect '10 missing /dev/uinput fails' not run doctor.sh "$H" wayland GNOME YDOTOOL=0.1 YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect '10 missing /dev/uinput: gives the modprobe fix' says 'sudo modprobe uinput'
: > "$TMP/uinput"
mkdir -p "$H/.config/copyninja"
echo 'paste_mode = "terminal"' > "$H/.config/copyninja/config.toml"
run doctor.sh "$H" wayland GNOME
expect '10 paste_mode terminal: says why it is bad' says 'text editors and other GTK apps ignore it'
echo 'paste_mode = "normal"' > "$H/.config/copyninja/config.toml"
run doctor.sh "$H" wayland GNOME
expect '10 paste_mode normal: says why it is bad' says 'terminals ignore it'

# ── doctor --fix ──────────────────────────────────────────────────────────
echo '# doctor --fix'
H="$(healthy_home fix)"; mkdir -p "$H/.config/copyninja"
printf 'max_entries = 9 # mine\npaste_mode = "Terminal"\n' > "$H/.config/copyninja/config.toml"
chmod 644 "$H/.clipboard_history.json"
: > "$H/.clipboard_history.json.bak.1"; chmod 644 "$H/.clipboard_history.json.bak.1"
BROKEN=(DAEMON=stopped YDOTOOL_ACTIVE=no)
expect 'fix: broken setup fails first' not run doctor.sh "$H" wayland GNOME "${BROKEN[@]}"
expect 'fix: the plain doctor changes nothing' [ "$(stat -c %a "$H/.clipboard_history.json")" = 644 ]
expect 'fix: repairs everything that needs no root' run doctor.sh "$H" wayland GNOME "${BROKEN[@]}" -- --fix
expect 'fix: ends healthy' says 'All checks passed'
expect 'fix: history and backup are private' \
    [ "$(stat -c %a "$H/.clipboard_history.json" "$H/.clipboard_history.json.bak.1" | sort -u)" = 600 ]
expect 'fix: only paste_mode changed in the config' \
    [ "$(cat "$H/.config/copyninja/config.toml")" = $'max_entries = 9 # mine\npaste_mode = "auto"' ]
expect 'fix: GNOME shortcut set' grep -q "binding '<Shift><Super>v'" "$H/.gsettings"
rm -f "$TMP/started" "$TMP/ydotool-started"
expect 'fix: a daemon that keeps crashing stays a failure' not run app "$H" wayland GNOME DAEMON=dead -- doctor --fix
expect 'fix: says the daemon fix failed' says 'start the daemon: FAILED'

rm "$TMP/uinput"
BIN_ALL="$BIN"; mkdir -p "$TMP/no-xclip"; for tool in "$BIN"/*; do ln -s "$tool" "$TMP/no-xclip/"; done
rm "$TMP/no-xclip/xclip"; BIN="$TMP/no-xclip"
expect 'fix: root problems still fail' not run app "$H" wayland GNOME YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no -- doctor --fix
expect 'fix: prints the uinput command' says 'sudo modprobe uinput'
expect 'fix: prints the package command' says 'install with your package manager: xclip'
BIN="$BIN_ALL"; : > "$TMP/uinput"

for desktop in Hyprland sway i3; do
    case "$desktop" in
        Hyprland) file=.config/hypr/hyprland.conf ;;
        *) file=".config/$desktop/config" ;;
    esac
    H="$(healthy_home "fix-$desktop")"; mkdir -p "$(dirname "$H/$file")"; echo '# mine' > "$H/$file"
    run app "$H" wayland "$desktop" HYPR_VERSION=0.53.0 -- doctor
    expect "fix: $desktop: missing shortcut is reported" says 'no shortcut for the picker found'
    run app "$H" wayland "$desktop" HYPR_VERSION=0.53.0 -- doctor --fix
    expect "fix: $desktop: shortcut added" grep -q 'copyninja pick' "$H/$file"
    expect "fix: $desktop: ends healthy" says 'All checks passed'
done

H="$(healthy_home fix-lua)"; mkdir -p "$H/.config/hypr"; echo '-- mine' > "$H/.config/hypr/hyprland.lua"
run app "$H" wayland Hyprland HYPR_VERSION=0.57.0 -- doctor --fix
expect 'fix: Hyprland Lua: prints the lines' says 'hl.bind("SUPER + SHIFT + V"'
expect 'fix: Hyprland Lua: does not claim it is done' says 'set the shortcut: follow the steps printed above'
expect 'fix: Hyprland Lua: file unchanged' [ "$(cat "$H/.config/hypr/hyprland.lua")" = '-- mine' ]

# Same package names as install.sh, per distro.
echo '# packages'

mkdir -p "$TMP/no-notify"; for tool in "$BIN"/*; do ln -s "$tool" "$TMP/no-notify/"; done
rm "$TMP/no-notify/notify-send"
while read -r pm gtk notify; do
    mkdir -p "$TMP/$pm"; stub "$TMP/$pm/$pm" <<< $'#!/bin/sh\nexit 1'
    BIN_ALL="$BIN"; BIN="$TMP/no-notify"
    EXTRA_PATH="$TMP/$pm" run doctor.sh "$H" x11 XFCE
    expect "8 $pm: doctor suggests $notify" grep -qE "sudo $pm (install|-S) $notify\$" "$OUT"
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
run install.sh "$TMP/login" '' XFCE LOGIN_TYPE=x11
expect 'unset session type is detected with loginctl' says 'Detected session: x11 (XFCE)'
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
    SOCKET=none run install.sh "$TMP/install-kde" wayland KDE
    says 'ydotool.service already running' || MISSED=$((MISSED + 1))
done
expect '3 install finds an existing ydotool unit 5 times out of 5' [ "$MISSED" -eq 0 ]
expect 'KDE: prints the manual steps' says 'Meta+Shift+V'
run install.sh "$TMP/install-kde" wayland KDE YDOTOOL=0.1 YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect '9 install recognizes ydotool 0.1.x without --version' says 'no ydotoold service is needed'
run install.sh "$TMP/install-kde" wayland KDE YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
expect '9 ydotool 1.x without a unit: explains ydotoold' says 'ydotool 1.x needs ydotoold'
run install.sh "$TMP/install-kde" wayland KDE YDOTOOL=odd YDOTOOL_UNIT=no YDOTOOL_ACTIVE=no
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
    run uninstall.sh "$home" "$session" "$desktop" "$@" -- --yes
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
    run uninstall.sh "$H" wayland Hyprland -- --yes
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

# ── One-command install: curl … | bash ────────────────────────────────────
echo '# piped install'
rm -f "$TMP/cargo.log" "$TMP/started"
H="$TMP/piped"
expect 'piped: installs the verified release' run piped "$H" x11 XFCE RELEASE_SHA=ok
expect 'piped: checksum was verified' says 'SHA256 verified'
expect 'piped: binary and service are in place' [ -x "$H/.local/bin/copyninja" -a -f "$H/.config/systemd/user/copyninja.service" ]
expect 'piped: a newer or older release is fine without a checkout' run piped "$H" x11 XFCE RELEASE_SHA=ok RELEASE=9.9.9
for sha in missing bad; do
    H="$TMP/piped-$sha"
    expect "piped, checksum $sha: stops" not run piped "$H" x11 XFCE RELEASE_SHA="$sha"
    expect "piped, checksum $sha: says how to build instead" says 'git clone https://github.com/Yogesh190602/copyninjaa.git'
    expect "piped, checksum $sha: installed nothing" [ ! -e "$H/.local" -a ! -e "$H/.config" ]
done
expect 'piped: never builds the folder it runs in' [ ! -e "$TMP/cargo.log" ]
run piped "$TMP/piped-help" x11 XFCE -- --help
expect 'piped: --help shows usage' says 'Usage: install.sh'
expect 'piped: --help changes nothing' [ ! -e "$TMP/piped-help/.local" ]
expect 'unknown option fails' not run install.sh "$TMP/piped-help" x11 XFCE -- --bogus
head -c 20000 "$REPO/install.sh" > "$TMP/half.sh"
env -i PATH="$BIN" HOME="$TMP/half" bash < "$TMP/half.sh" > "$OUT" 2>&1
expect 'piped: a download cut off halfway does nothing' [ ! -e "$TMP/half" ]

# Questions: without a terminal the answer is no, even where the default is yes.
rm "$TMP/uinput"
run piped "$TMP/ask-none" wayland KDE RELEASE_SHA=ok YDOTOOL_ACTIVE=no
expect 'no terminal: the udev rule is skipped' says 'no terminal to ask on'
expect 'no terminal: sudo is not called' [ ! -e "$TMP/sudo.log" ]
TTY_ANSWERS='n\nn\n' run piped "$TMP/ask-no" wayland KDE RELEASE_SHA=ok YDOTOOL_ACTIVE=no
expect 'piped with a terminal: asks there' says 'Install the udev rule now (needs sudo)? [Y/n]'
expect 'piped with a terminal: "n" is respected' [ ! -e "$TMP/sudo.log" ]
expect 'piped with a terminal: installs' says 'Installation complete'
TTY_ANSWERS='\nn\n' run piped "$TMP/ask-yes" wayland KDE RELEASE_SHA=ok YDOTOOL_ACTIVE=no
expect 'piped with a terminal: Enter takes the default' grep -q 'sudo tee .*60-copyninja-uinput.rules' "$TMP/sudo.log"
rm -f "$TMP/sudo.log"
run piped "$TMP/ask-flag" wayland KDE RELEASE_SHA=ok YDOTOOL_ACTIVE=no -- --yes
expect '--yes: installs the udev rule' grep -q 'sudo tee .*60-copyninja-uinput.rules' "$TMP/sudo.log"
expect '--yes: never joins the input group' not grep -q usermod "$TMP/sudo.log"
rm -f "$TMP/sudo.log"; : > "$TMP/uinput"
BIN_ALL="$BIN"; BIN="$TMP/no-notify"
EXTRA_PATH="$TMP/apt-get" run piped "$TMP/ask-pkg" x11 XFCE RELEASE_SHA=ok
expect 'no terminal, missing package: installs nothing' [ ! -e "$TMP/sudo.log" -a ! -e "$TMP/ask-pkg/.local" ]
EXTRA_PATH="$TMP/apt-get" run piped "$TMP/ask-pkg" x11 XFCE RELEASE_SHA=ok -- --yes
expect '--yes: installs the missing package' grep -q 'sudo apt-get install -y libnotify-bin' "$TMP/sudo.log"
rm -f "$TMP/sudo.log"; BIN="$BIN_ALL"

# uninstall.sh works the same way.
H="$TMP/piped"; : > "$H/.clipboard_history.json"
printf 'cat "%s" | bash\n' "$REPO/uninstall.sh" > "$TMP/piped-uninstall.sh"
cp "$TMP/piped.sh" "$TMP/piped-install.sh"; cp "$TMP/piped-uninstall.sh" "$TMP/piped.sh"
run piped "$H" x11 XFCE
expect 'piped uninstall without a terminal: removes nothing' [ -x "$H/.local/bin/copyninja" ]
TTY_ANSWERS='y\nn\nn\n' run piped "$H" x11 XFCE
expect 'piped uninstall: removes the program' [ ! -e "$H/.local/bin/copyninja" ]
expect 'piped uninstall: "n" keeps the history' [ -e "$H/.clipboard_history.json" ]
head -c 6000 "$REPO/uninstall.sh" > "$TMP/half.sh"
cp "$TMP/piped-install.sh" "$TMP/piped.sh"; run piped "$H" x11 XFCE RELEASE_SHA=ok
env -i PATH="$BIN" HOME="$H" bash -s -- --yes < "$TMP/half.sh" > "$OUT" 2>&1
expect 'piped uninstall: a download cut off halfway does nothing' [ -x "$H/.local/bin/copyninja" ]

# ── Setup after installing a package ──────────────────────────────────────
echo '# setup'
H="$TMP/setup"; mkdir -p "$H/.config/hypr"; echo '# mine' > "$H/$CONF"
expect 'setup: works' run app "$H" wayland Hyprland HYPR_VERSION=0.53.0 UNIT=no -- setup
expect 'setup: shortcut runs this binary' grep -qF "exec, $(readlink -f "$APP") pick" "$H/$CONF"
expect 'setup: window rules' has_rules "$H/$CONF" "$NEW_RULES"
expect 'setup: writes a unit when no package has one' grep -qF "ExecStart=$(readlink -f "$APP") daemon" "$H/.config/systemd/user/copyninja.service"
expect 'setup: undo works' run app "$H" wayland Hyprland HYPR_VERSION=0.53.0 -- setup --undo
expect 'setup: undo restores the config' [ "$(cat "$H/$CONF")" = '# mine' ]
expect 'setup: undo removes the unit' [ ! -e "$H/.config/systemd/user/copyninja.service" ]

# As a package installs it: the unit in /usr/lib, and an older ./install.sh one.
mkdir -p "$TMP/usr/lib/systemd/user" "$TMP/usr/bin"; cp "$ROOT/packaging/copyninja.service" "$TMP/usr/lib/systemd/user/"
H="$TMP/packaged"; run install.sh "$H" x11 XFCE
expect 'packaged: starts from an ./install.sh unit' [ -e "$H/.config/systemd/user/copyninja.service" ]
expect 'packaged: setup works' run install.sh "$H" x11 XFCE COPYNINJA_BIN="$TMP/usr/bin/copyninja" -- --setup
expect 'packaged: the old unit no longer hides the package one' [ ! -e "$H/.config/systemd/user/copyninja.service" ]

# ── Pause and ignore_apps ─────────────────────────────────────────────────
echo '# privacy'
H="$(healthy_home privacy)"; mkdir -p "$H/.config/copyninja"
run app "$H" x11 XFCE -- pause 30
expect 'pause 30: says until when' grep -qE 'Recording is paused until ([0-9-]+ )?[0-9]{2}:[0-9]{2}\.' "$OUT"
run app "$H" x11 XFCE -- doctor
expect 'pause: the doctor mentions it' says 'recording is paused until'
expect 'pause: is not a problem' says 'All checks passed'
run app "$H" x11 XFCE -- pause
expect 'pause: without minutes lasts until resume' says 'Recording is paused until you resume it.'
expect 'pause: the file is private' [ "$(stat -c %a "$H/.clipboard_history.paused")" = 600 ]
expect 'resume: works' run app "$H" x11 XFCE -- resume
expect 'resume: works when not paused' run app "$H" x11 XFCE -- resume
expect 'resume: nothing left' [ ! -e "$H/.clipboard_history.paused" ]
expect 'pause 0 is refused' not run app "$H" x11 XFCE -- pause 0
echo 'ignore_apps = ["KeePassXC"]' > "$H/.config/copyninja/config.toml"
run app "$H" wayland KDE -- doctor
expect 'ignore_apps: warns where it cannot work' says "ignore_apps can't work for native Wayland apps on KDE"
run app "$H" x11 KDE -- doctor
expect 'ignore_apps: no warning on X11' says 'All checks passed'

echo '# safety'
expect 'sudo was never called' [ ! -e "$TMP/sudo.log" ]
expect 'ydotool never sent keys' [ ! -e "$TMP/keys-sent" ]
expect '5 README does not name the workspace folder' not grep -qE 'copyninja-(1-2-3|rs)' "$ROOT/README.md"

echo
if [[ "$FAILURES" -eq 0 ]]; then echo 'PASS'; else echo "$FAILURES failed"; exit 1; fi
