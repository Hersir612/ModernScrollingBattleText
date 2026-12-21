#!/usr/bin/env bash
# Headless behavioural tests: stub the Allods engine and run the addon on luajit.
#
# Every tests/*.lua except bootstrap.lua is a set and runs in its own luajit
# process (they share global state — mainForm, MikSBT, the config section — so
# they must not share an interpreter). bootstrap.lua is the shared mock surface
# and loader, not a set. Adding a set therefore needs no change here.
#
# Usage: scripts/test.sh [set.lua ...]   (from anywhere; default: every set)
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v luajit >/dev/null; then
    echo "error: luajit not installed (pacman -S luajit / apt install luajit)" >&2
    exit 127
fi

if [[ $# -gt 0 ]]; then
    SETS=("$@")
else
    SETS=()
    for f in tests/*.lua; do
        [[ "$(basename "$f")" == "bootstrap.lua" ]] && continue
        SETS+=("$f")
    done
fi

for f in "${SETS[@]}"; do
    echo "=== $f ==="
    luajit "$f"
done

echo
echo "ALL ${#SETS[@]} TEST SET(S) OK"
