#!/bin/bash
set -euo pipefail

root="$(cd -- "$(/usr/bin/dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
scratch="$(/usr/bin/mktemp -d /private/tmp/tcai-playability-check.XXXXXXXX)"
trap '/bin/rm -f -- "$scratch/playability-checks"; /bin/rm -rf -- "$scratch/module-cache"; /bin/rmdir -- "$scratch"' EXIT

sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
/usr/bin/xcrun --sdk macosx swiftc -sdk "$sdk" -module-cache-path "$scratch/module-cache" \
    -O -parse-as-library \
    "$root/GravityRunforge/LevelDocument.swift" \
    "$root/GravityRunforge/RunSimulation.swift" \
    "$root/GravityRunforge/PlayabilityAnalyzer.swift" \
    "$root/checks/PlayabilityChecks.swift" \
    -o "$scratch/playability-checks"
"$scratch/playability-checks" "$root/GravityRunforge/SampleLevel.json"
