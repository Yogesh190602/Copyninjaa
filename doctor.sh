#!/usr/bin/env bash
# doctor.sh — CopyNinja installation health check. Runs `copyninja doctor`,
# which has all the checks; options such as --fix are passed on.

for bin in "$HOME/.local/bin/copyninja" "$(command -v copyninja)"; do
    [[ -x "$bin" ]] || continue
    if ! problem="$("$bin" --version 2>&1)"; then
        echo "$bin can't start: $problem"
        echo "Usually GTK 4 is missing: install 'gtk4' (Arch, Fedora) or 'libgtk-4-1' (Debian, Ubuntu, openSUSE)."
        exit 1
    fi
    if ! "$bin" doctor --help &>/dev/null; then
        echo "$bin is older than 1.3.0 and has no doctor yet: re-run ./install.sh to update it."
        exit 1
    fi
    # shellcheck disable=SC2093  # the loop only looks for the first usable copy
    exec "$bin" doctor "$@"
done
echo "CopyNinja is not installed: run ./install.sh"
exit 1
