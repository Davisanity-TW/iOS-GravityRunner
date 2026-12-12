#!/bin/bash
set -euo pipefail

root="$(cd -- "$(/usr/bin/dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
scratch="$(/usr/bin/mktemp -d /private/tmp/tcai-search-check.XXXXXXXX)"
trap '/bin/rm -rf -- "$scratch"' EXIT

export TMPDIR="$scratch"
sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
/usr/bin/xcrun --sdk macosx swiftc -sdk "$sdk" -module-cache-path "$scratch/module-cache" \
    -O -parse-as-library \
    "$root/GravityRunforge/LevelDocument.swift" \
    "$root/GravityRunforge/RunSimulation.swift" \
    "$root/GravityRunforge/PlayabilityAnalyzer.swift" \
    "$root/checks/SearchChecks.swift" \
    -o "$scratch/search-checks"
"$scratch/search-checks"
