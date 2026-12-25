#!/usr/bin/env bash
# Tests for the packaging files. Builds a .deb around a stub binary when
# dpkg-deb is available, and checks the PKGBUILDs when makepkg is.
# Installs nothing.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAILURES=0
expect() {
    local name="$1"; shift
    if "$@"; then echo "ok   $name"; else echo "FAIL $name"; FAILURES=$((FAILURES + 1)); fi
}
VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n1)"
AUR="$ROOT/packaging/aur"

for pkg in copyninja copyninja-bin; do
    expect "$pkg: same version as Cargo.toml" grep -qx "pkgver=$VERSION" "$AUR/$pkg/PKGBUILD"
    expect "$pkg: checksums are never skipped" bash -c "! grep -q SKIP '$AUR/$pkg/PKGBUILD'"
    if command -v makepkg >/dev/null; then
        cp -r "$AUR/$pkg" "$TMP/$pkg"
        (cd "$TMP/$pkg" && makepkg --printsrcinfo > new)
        expect "$pkg: .SRCINFO is up to date" cmp "$TMP/$pkg/new" "$AUR/$pkg/.SRCINFO"
    else
        echo "skip $pkg: no makepkg"
    fi
done
expect "both AUR packages have the same install message" \
    cmp "$AUR/copyninja/copyninja.install" "$AUR/copyninja-bin/copyninja.install"

if command -v dpkg-deb >/dev/null; then
    printf '#!/bin/sh\necho stub\n' > "$TMP/stub"
    expect "deb: builds" env SHLIB_DEPENDS="libgtk-4-1 (>= 4.6)" DEB_ARCH=amd64 \
        "$ROOT/packaging/build-deb.sh" "$TMP/stub" "$TMP"
    deb="$TMP/copyninja_${VERSION}_amd64.deb"
    dpkg-deb --contents "$deb" > "$TMP/contents"
    for file in usr/bin/copyninja usr/lib/systemd/user/copyninja.service \
                usr/share/doc/copyninja/copyright usr/share/doc/copyninja/README.md; do
        expect "deb: contains $file" grep -qF " ./$file" "$TMP/contents"
    done
    expect "deb: everything belongs to root" bash -c "! grep -v 'root/root' '$TMP/contents'"
    expect "deb: the program is executable" grep -q '^-rwxr-xr-x .*usr/bin/copyninja$' "$TMP/contents"
    expect "deb: version" [ "$(dpkg-deb -f "$deb" Version)" = "$VERSION" ]
    expect "deb: depends on GTK 4 and the clipboard tools" \
        grep -q 'libgtk-4-1.*libnotify-bin.*wl-clipboard' <(dpkg-deb -f "$deb" Depends)
    dpkg-deb -e "$deb" "$TMP/control"
    expect "deb: first install names the setup command" \
        grep -q 'copyninja setup' <("$TMP/control/postinst" configure)
    expect "deb: an upgrade says to restart the daemon" \
        grep -q 'systemctl --user restart copyninja' <("$TMP/control/postinst" configure 1.0)
else
    echo "skip deb: no dpkg-deb"
fi

echo
if [[ "$FAILURES" -eq 0 ]]; then echo PASS; else echo "$FAILURES failed"; exit 1; fi
