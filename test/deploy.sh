#!/usr/bin/env bash
# Dev loop: copy the working tree into the plugins directory and reload.
# `omarchy plugin add` installs a real directory, so testing against one
# rules out symlink-only behaviour.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$HOME/.config/omarchy/plugins/io.github.sohail900.airlock"
rm -rf "$DEST"
mkdir -p "$DEST"
cp -r "$SRC"/*.qml "$SRC"/*.js "$SRC"/manifest.json "$SRC"/bin "$DEST"/
omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
