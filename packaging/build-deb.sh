#!/usr/bin/env bash
# build-deb.sh BINARY OUTPUT_DIR — build the .deb around an already built
# binary. Needs dpkg-deb, and dpkg-shlibdeps (dpkg-dev) for the library
# dependencies unless SHLIB_DEPENDS gives them.
set -euo pipefail

binary="$(readlink -f "$1")"
output="$(readlink -f "$2")"
cd "$(dirname "${BASH_SOURCE[0]}")/.."

version="$(sed -n 's/^version = "\([^"]*\)"/\1/p' Cargo.toml | head -n1)"
arch="${DEB_ARCH:-$(dpkg --print-architecture)}"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
root="$stage/root"

install -Dm755 "$binary" "$root/usr/bin/copyninja"
install -Dm644 packaging/copyninja.service "$root/usr/lib/systemd/user/copyninja.service"
install -Dm644 LICENSE "$root/usr/share/doc/copyninja/copyright"
install -Dm644 -t "$root/usr/share/doc/copyninja" README.md CHANGELOG.md

# The libraries (GTK 4, glibc) in the versions this binary was linked against.
if [[ -z "${SHLIB_DEPENDS:-}" ]]; then
    mkdir -p "$stage/debian"
    printf 'Source: copyninja\n\nPackage: copyninja\nArchitecture: any\n' > "$stage/debian/control"
    SHLIB_DEPENDS="$(cd "$stage" && dpkg-shlibdeps -O root/usr/bin/copyninja | sed -n 's/^shlibs:Depends=//p')"
    [[ -n "$SHLIB_DEPENDS" ]] || { echo "dpkg-shlibdeps found no dependencies" >&2; exit 1; }
fi

mkdir -p "$root/DEBIAN"
# ydotool is only recommended: some Debian releases don't have it.
cat > "$root/DEBIAN/control" <<CONTROL
Package: copyninja
Version: $version
Architecture: $arch
Maintainer: Yogesh <112334181+Yogesh190602@users.noreply.github.com>
Installed-Size: $(du -sk "$root/usr" | cut -f1)
Depends: $SHLIB_DEPENDS, bash, libnotify-bin, wl-clipboard, wtype, xclip, xdotool
Recommends: ydotool
Section: utils
Priority: optional
Homepage: https://github.com/Yogesh190602/Copyninjaa
Description: clipboard history manager for Wayland and X11
 Keeps a history of copied text and images and shows it in a GTK 4 picker
 with search, pinning, themes, automatic pasting and folder-based sync.
 .
 After installing, run "copyninja setup" as your normal user.
CONTROL
cat > "$root/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    if [ -z "$2" ]; then
        echo "Finish as your normal user (not root): copyninja setup"
        echo "Before removing the package:            copyninja setup --undo"
    else
        echo "Restart the daemon as your normal user: systemctl --user restart copyninja"
    fi
fi
POSTINST
chmod 755 "$root/DEBIAN/postinst"

# xz: older dpkg versions can't read Ubuntu's default, zstd.
dpkg-deb --root-owner-group -Zxz --build "$root" "$output/copyninja_${version}_$arch.deb"
