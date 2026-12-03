#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
cache="${TMPDIR:-/tmp}/nmrstudio-modules-v1"
mkdir -p "$cache"
sources=()
for file in Sources/*.swift; do
    [[ "$file" == Sources/Studio.swift ]] || sources+=("$file")
done
xcrun swiftc -Onone -swift-version 5 -target arm64-apple-macos13.0 -module-cache-path "$cache" \
    "${sources[@]}" Tools/CheckSolventUI.swift -o .build/check-solvent-ui
for theme in light dark; do
    .build/check-solvent-ui --theme "$theme" --output ".build/ui-checks/solvent-$theme"
done
