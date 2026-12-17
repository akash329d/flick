#!/bin/zsh
# Draws docs/screenshot.png and docs/screenshot-dark.png with made-up windows (nothing from this Mac's screen).
set -euo pipefail
cd "${0:A:h}/../.."
B=$(mktemp -d)
swiftc -O -parse-as-library -emit-module -emit-library -static -module-name SwitcherCore \
  -emit-module-path "$B" -o "$B/libSwitcherCore.a" Sources/SwitcherCore/*.swift
swiftc -O -I "$B" -L "$B" -lSwitcherCore -o "$B/screenshot" scripts/screenshot/main.swift \
  Sources/Flick/Tiles.swift Sources/Flick/WindowTracker.swift Sources/Flick/AX.swift Sources/Flick/PrivateAPI.swift
mkdir -p docs
"$B/screenshot" docs/screenshot.png
"$B/screenshot" docs/screenshot-dark.png --dark
rm -rf "$B"
