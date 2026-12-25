#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FAKE="$TMP/bin"; mkdir -p "$FAKE"
export TEST_MODE=active HYPR_VERSION='Hyprland, tag 0.52.1'
cat > "$FAKE/systemctl" <<'STUB'
#!/bin/sh
case "$*" in
  *list-unit-files*) [ "${YDOTOL_SERVICE:-no}" = yes ] && echo 'ydotool.service enabled' ;;
  *is-active*copyninja.service*) [ "${TEST_MODE:-active}" = active ] ;;
  *is-active*ydotool.service*) [ "${YDTOOL_ACTIVE:-no}" = yes ] ;;
  *SubState*) echo running ;;
  *) exit 0 ;;
esac
STUB
cat > "$FAKE/loginctl" <<'STUB'
#!/bin/sh
case "$*" in
  *list-sessions*) echo '42 user seat0' ;;
  *show-session*) echo "${LOGIN_TYPE:-x11}" ;;
esac
STUB
cat > "$FAKE/ldconfig" <<'STUB'
#!/bin/sh
echo 'libgtk-4.so.1'
STUB
for cmd in notify-send xclip xdotool wl-paste wtype; do printf '#!/bin/sh\nexit 0\n' > "$FAKE/$cmd"; done
cat > "$FAKE/ydotool" <<'STUB'
#!/bin/sh
echo "${YDTOOL_VERSION:-1.0.0}"
STUB
cat > "$FAKE/hyprctl" <<'STUB'
#!/bin/sh
echo "$HYPR_VERSION"
STUB
cat > "$FAKE/curl" <<'STUB'
#!/bin/sh
case "$*" in
  *api.github.com*) echo '{"tag_name":"v1.2.3","assets":[{"browser_download_url":"https://example.invalid/copyninja-x86_64-unknown-linux-gnu.tar.gz"}]}' ;;
  *.sha256*) exit 22 ;;
  *) while [ "$#" -gt 0 ]; do if [ "$1" = -o ]; then shift; : > "$1"; exit 0; fi; shift; done ;;
esac
STUB
cat > "$FAKE/cargo" <<'STUB'
#!/bin/sh
mkdir -p target/release
printf '#!/bin/sh\necho "copyninja 1.2.3"\n' > target/release/copyninja
chmod +x target/release/copyninja
STUB
printf '#!/bin/sh\necho 1K\n' > "$FAKE/du"
printf '#!/bin/sh\necho "stub daemon failure from test"\n' > "$FAKE/journalctl"
chmod +x "$FAKE"/*
for cmdpath in /usr/bin/*; do
  name="${cmdpath##*/}"
  [[ -e "$FAKE/$name" || "$name" == wtype || "$name" == ydotool ]] || ln -s "$cmdpath" "$FAKE/$name"
done
export PATH="$FAKE"
fail() { echo "FAIL: $*" >&2; exit 1; }
doctor() { HOME="$1" XDG_SESSION_TYPE="$2" XDG_CURRENT_DESKTOP="$3" "$ROOT/doctor.sh" >"$TMP/doctor.out" 2>&1; }

H="$TMP/home-x11"; mkdir -p "$H/.local/bin"; cp "$FAKE/cargo" "$H/.local/bin/copyninja"; chmod +x "$H/.local/bin/copyninja"
doctor "$H" x11 XFCE || { cat "$TMP/doctor.out"; fail 'X11 doctor unexpectedly failed'; }
grep -q 'wtype is optional on X11' "$TMP/doctor.out" || fail 'X11 optional note missing'
! grep -Eq '\[!!\].*(wl-paste|wtype|ydotool)' "$TMP/doctor.out" || fail 'X11 reported Wayland tools as failures'
doctor "$H" '' XFCE || fail 'loginctl-detected X11 doctor failed'
grep -q 'session: x11 (XFCE)' "$TMP/doctor.out" || fail 'unset session type was not detected via loginctl'

H="$TMP/home-gnome"; mkdir -p "$H/.local/bin"; cp "$FAKE/cargo" "$H/.local/bin/copyninja"; chmod +x "$H/.local/bin/copyninja"
printf '#!/bin/sh\nexit 0\n' > "$FAKE/wtype"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "${YDTOOL_VERSION:-1.0.0}"\n' > "$FAKE/ydotool"
chmod +x "$FAKE/wtype" "$FAKE/ydotool"
doctor "$H" wayland GNOME || fail 'GNOME Wayland doctor unexpectedly failed'
grep -q 'ydotool.service unit is not installed' "$TMP/doctor.out" || fail 'doctor did not explain absent service unit'
TEST_MODE=failed YDTOOL_VERSION=1.0.0 doctor "$H" wayland GNOME && fail 'doctor returned success for inactive daemon'
grep -q 'unit is not installed' "$TMP/doctor.out" || fail 'doctor absent-unit note missing'
! grep -q 'enable --now ydotool.service' "$TMP/doctor.out" || fail 'doctor suggested enabling missing unit'
TEST_MODE=active YDTOOL_VERSION=0.1.8 doctor "$H" wayland GNOME || fail 'ydotool 0.1.x check failed'
grep -q 'no daemon required' "$TMP/doctor.out" || fail 'ydotool 0.1.x fallback not recognized'

run_install() {
  local version="$1" home="$2"
  mkdir -p "$home/.config/hypr"
  [[ -f "$home/.config/hypr/hyprland.conf" ]] || echo 'bind = SUPER, X, exec, echo user' > "$home/.config/hypr/hyprland.conf"
  HYPR_VERSION="$version" HOME="$home" USER=tester XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=Hyprland \
    COPYNINJA_BUILD_FROM_SOURCE=0 bash "$ROOT/install.sh" <<< $'n\nn\n' >"$TMP/install.out" 2>&1 || { cat "$TMP/install.out"; fail "install failed for $version"; }
}
H="$TMP/home-old"; run_install 'Hyprland, tag 0.52.1' "$H"
grep -q '^windowrulev2 = float, class:' "$H/.config/hypr/hyprland.conf" || fail 'pre-0.53 syntax missing'
H="$TMP/home-new"; run_install 'Hyprland, tag 0.53.0' "$H"
grep -q '^windowrule = float on, match:class ' "$H/.config/hypr/hyprland.conf" || fail '0.53 syntax missing'
grep -q 'SHA256 checksum unavailable' "$TMP/install.out" || fail 'missing checksum did not warn'
[[ -x "$H/.local/bin/copyninja" ]] || fail 'source fallback did not install fake built binary'
run_install 'Hyprland, tag 0.53.0' "$H"
[[ "$(grep -c '^windowrule = float on, match:class ' "$H/.config/hypr/hyprland.conf")" -eq 1 ]] || fail 'second install duplicated modern rule'
grep -q 'bind = SUPER, X, exec, echo user' "$H/.config/hypr/hyprland.conf" || fail 'user-authored keybinding changed'
TEST_MODE=failed run_install 'Hyprland, tag 0.53.0' "$H"
grep -q 'Daemon did not become stable' "$TMP/install.out" || fail 'installer claimed success for failing daemon'
grep -q 'stub daemon failure from test' "$TMP/install.out" || fail 'installer omitted daemon log tail'

H="$TMP/home-migrate"; mkdir -p "$H/.config/hypr"
cat > "$H/.config/hypr/hyprland.conf" <<'CONF'
# CopyNinja window rules
windowrulev2 = float, class:^(com.copyninja.picker)$
windowrulev2 = dimaround, class:^(com.copyninja.picker)$
windowrulev2 = stayfocused, class:^(com.copyninja.picker)$
windowrulev2 = noborder, class:^(com.copyninja.picker)$
windowrulev2 = float, class:^(user.window)$
CONF
run_install 'Hyprland, tag 0.53.0' "$H"
grep -q '^windowrule = float on, match:class ' "$H/.config/hypr/hyprland.conf" || fail 'legacy rules not migrated'
grep -qF 'windowrulev2 = float, class:^(user.window)$' "$H/.config/hypr/hyprland.conf" || { cat "$H/.config/hypr/hyprland.conf"; fail 'user-authored rule changed'; }
echo 'PASS: X11, GNOME Wayland, ydotool 0.1.x/no-unit, daemon failure, Hyprland 0.52/0.53, checksum fallback, migration and repeat install'
