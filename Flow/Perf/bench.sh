#!/bin/bash
# Times the picture calculation: the sources of the baseline commit, then the ones of this commit, on the same machine.
set -e
cd "$(dirname "$0")/.."
. Perf/files.sh
rm -rf perf-out
sources "$BASE" perf-out/base-src; sources "$FACE" perf-out/face-src
sed -i '' -e 's/private //' perf-out/base-src/FlowRenderer.swift
# The old version guesses the background between two places wherever the colour fringe is small. This copy of it calculates
# every pixel, like Apple's formula and like the new version.
mkdir perf-out/exact-src && cp perf-out/base-src/* perf-out/exact-src/
sed -i '' -e 's/moved > 0.25 ? 1 : 0/1/' perf-out/exact-src/FlowRenderer.swift
grep -q '? 1 : 0' perf-out/exact-src/FlowRenderer.swift && { echo "the exact copy is not exact"; exit 1; }
SDK=$(xcrun --sdk macosx --show-sdk-path); T=arm64-apple-macos15
# the programs are built at the same time, and measured one after the other
xcrun swiftc -O -wmo -target $T -sdk "$SDK" $(drawing perf-out/base-src) Perf/adapter_base.swift Perf/bench.swift -parse-as-library -module-name Old -o perf-out/bench-base & A=$!
xcrun swiftc -O -wmo -target $T -sdk "$SDK" $(drawing perf-out/exact-src) Perf/adapter_base.swift Perf/bench.swift -parse-as-library -module-name Exact -o perf-out/bench-exact & C=$!
{ xcrun clang -O3 -Wall -target $T -isysroot "$SDK" -c Shared/FlowCore.c -o perf-out/FlowCore.o &&
  xcrun swiftc -O -wmo -target $T -sdk "$SDK" -D LIGHT_MODE -import-objc-header Shared/FlowCore.h $(drawing Shared) perf-out/FlowCore.o Perf/adapter_new.swift Perf/bench.swift \
    -parse-as-library -module-name New -o perf-out/bench-new; } & B=$!
{ xcrun clang -O3 -Wall -target $T -isysroot "$SDK" -c perf-out/face-src/FlowCore.c -o perf-out/FlowCoreFace.o &&
  xcrun swiftc -O -wmo -target $T -sdk "$SDK" -import-objc-header perf-out/face-src/FlowCore.h $(drawing perf-out/face-src) perf-out/FlowCoreFace.o Perf/adapter_new.swift Perf/bench.swift \
    -parse-as-library -module-name Face -o perf-out/bench-face; } & D=$!
wait $A; wait $B; wait $C; wait $D
measure
