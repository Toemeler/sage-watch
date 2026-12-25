#!/bin/bash
# Times the picture calculation: the sources of the baseline commit, then the ones of this commit, on the same machine.
set -e
BASE=fd4cd57
cd "$(dirname "$0")/.."
rm -rf perf-out && mkdir -p perf-out/base-src
for f in $(git ls-tree --name-only "$BASE" Shared/); do git show "$BASE:Flow/$f" > "perf-out/base-src/$(basename "$f")"; done
sed -i '' -e 's/private //' perf-out/base-src/FlowRenderer.swift
plain() { grep -L "import UIKit" "$1"/*.swift; }   # a Mac program has no UIKit
SDK=$(xcrun --sdk macosx --show-sdk-path); T=arm64-apple-macos15
# both programs are built at the same time, and measured one after the other
xcrun swiftc -O -wmo -target $T -sdk "$SDK" $(plain perf-out/base-src) Perf/adapter_base.swift Perf/bench.swift -parse-as-library -module-name Old -o perf-out/bench-base & A=$!
{ xcrun clang -O3 -Wall -target $T -isysroot "$SDK" -c Shared/FlowCore.c -o perf-out/FlowCore.o &&
  xcrun swiftc -O -wmo -target $T -sdk "$SDK" -import-objc-header Shared/FlowCore.h $(plain Shared) perf-out/FlowCore.o Perf/adapter_new.swift Perf/bench.swift \
    -parse-as-library -module-name New -o perf-out/bench-new; } & B=$!
wait $A; wait $B
echo "### before"; perf-out/bench-base perf-out/pictures-base perf-out/before.md
echo "### now"; perf-out/bench-new perf-out/pictures-new perf-out/now.md
echo "### difference of the pictures"; python3 Perf/compare.py perf-out/pictures-base perf-out/pictures-new perf-out/compare.md
