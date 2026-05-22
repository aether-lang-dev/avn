#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Paul Hammant
#
# Build the avnsync-tray companion against the system-installed
# aether-ui. This wraps the same compile+link the aether-ui
# `aether-ui-build` helper does — avnsync-tray is NOT built by aeb
# because aeb's aether.program builder doesn't model aether-ui's
# external-lib `--lib` + GTK4 pkg-config cflags + platform-source
# link line (see README.md). The avnsync / avnserver / avn binaries
# are still aeb-built; only this UI companion uses this script.
#
# Usage:  ./build.sh            # → ./avnsync-tray
#         ./build.sh /out/path  # → /out/path
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$SCRIPT_DIR/avnsync-tray}"

if ! command -v aether-ui-build >/dev/null 2>&1; then
    echo "Error: aether-ui-build not found on PATH." >&2
    echo "  Install aether-ui first: (cd ~/scm/AetherThings/aether-ui && ./install.sh)" >&2
    exit 1
fi

# aether-ui-build handles platform detection (GTK4 / AppKit / Win32),
# the aether_ui `--lib` resolution, and the platform-source link line.
exec aether-ui-build "$SCRIPT_DIR/main.ae" "$OUT"
