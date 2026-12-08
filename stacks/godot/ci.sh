#!/usr/bin/env bash
# CI for the godot stack (run by the repo's ci.yml from the repo root).
# Runs GUT tests in tests/acceptance/ with headless Godot. The repo needs the GUT addon
# at addons/gut/ and its project.godot at the repo root.
# Set GODOT_VERSION in ci.yml (env) to pin a different Godot release.
set -euo pipefail
GODOT_VERSION="${GODOT_VERSION:-4.7.2}"

if [ ! -f addons/gut/gut_cmdln.gd ]; then
  echo "::error::GUT addon not found at addons/gut/"
  exit 1
fi

tmp=$(mktemp -d)
curl -sSL -o "$tmp/godot.zip" \
  "https://github.com/godotengine/godot/releases/download/${GODOT_VERSION}-stable/Godot_v${GODOT_VERSION}-stable_linux.x86_64.zip"
unzip -q "$tmp/godot.zip" -d "$tmp"
godot="$tmp/Godot_v${GODOT_VERSION}-stable_linux.x86_64"

# First import builds the class cache GUT needs; its exit code is unreliable, test run reports real errors
"$godot" --headless --path . --import || true
"$godot" --headless --path . -s addons/gut/gut_cmdln.gd \
  -gdir=res://tests/acceptance -ginclude_subdirs -gexit
