#!/bin/bash
# Times the picture calculation: the sources of the baseline commit, then the ones of this commit, on the same machine.
set -e
BASE=e88c2d3cedb391c5dcf6d4177e36fcce04a81bcd
cd "$(dirname "$0")/.."
rm -rf perf-out && mkdir -p perf-out/base-src
for f in $(git ls-tree --name-only "$BASE" Shared/); do git show "$BASE:Flow/$f" > "perf-out/base-src/$(basename "$f")"; done
R=perf-out/base-src/FlowRenderer.swift
sed -i '' -e 's/private struct FlowTable/struct FlowTable/' -e 's/private var table/var table/' \
  -e 's/private func spread/func spread/' -e 's/private func background/func background/' -e 's/private func digits/func digits/' "$R"
SDK=$(xcrun --sdk macosx --show-sdk-path); T=arm64-apple-macos15
# both programs are built at the same time, and measured one after the other
xcrun swiftc -O -wmo -target $T -sdk "$SDK" perf-out/base-src/*.swift Perf/adapter_base.swift Perf/bench.swift -parse-as-library -module-name Old -o perf-out/bench-base & A=$!
{ xcrun clang -O3 -Wall -target $T -isysroot "$SDK" -c Shared/FlowCore.c -o perf-out/FlowCore.o &&
  xcrun swiftc -O -wmo -target $T -sdk "$SDK" -import-objc-header Shared/FlowCore.h Shared/*.swift perf-out/FlowCore.o Perf/adapter_new.swift Perf/bench.swift \
    -parse-as-library -module-name New -o perf-out/bench-new; } & B=$!
wait $A; wait $B
echo "### before"; perf-out/bench-base perf-out/pictures-base perf-out/before.md
echo "### now"; perf-out/bench-new perf-out/pictures-new perf-out/now.md
echo "### difference of the pictures"; python3 Perf/compare.py perf-out/pictures-base perf-out/pictures-new perf-out/compare.md
