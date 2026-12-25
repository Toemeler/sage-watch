#!/bin/bash
# Times the picture calculation: the sources of the baseline commit, and the ones of this commit when they differ.
set -e
BASE=e88c2d3cedb391c5dcf6d4177e36fcce04a81bcd
cd "$(dirname "$0")/.."
rm -rf perf-out && mkdir -p perf-out/base-src
for f in $(git ls-tree --name-only "$BASE" Shared/); do git show "$BASE:Flow/$f" > "perf-out/base-src/$(basename "$f")"; done
R=perf-out/base-src/FlowRenderer.swift
sed -i '' -e 's/private struct FlowTable/struct FlowTable/' -e 's/private var table/var table/' \
  -e 's/private func spread/func spread/' -e 's/private func background/func background/' -e 's/private func digits/func digits/' "$R"
SDK=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -O -wmo -target arm64-apple-macos15 -sdk "$SDK" perf-out/base-src/*.swift Perf/adapter_base.swift Perf/bench.swift -parse-as-library -o perf-out/bench-base
echo "### before ($(echo $BASE | cut -c1-7))"
perf-out/bench-base perf-out/pictures-base perf-out/base.md
if [ -f Perf/adapter_new.swift ]; then
  xcrun clang -O3 -target arm64-apple-macos15 -isysroot "$SDK" -c Shared/FlowCore.c -o perf-out/FlowCore.o
  xcrun swiftc -O -wmo -target arm64-apple-macos15 -sdk "$SDK" -import-objc-header Shared/FlowCore.h Shared/*.swift perf-out/FlowCore.o Perf/adapter_new.swift Perf/bench.swift -parse-as-library -o perf-out/bench-new
  echo "### now"
  perf-out/bench-new perf-out/pictures-new perf-out/new.md
  # once more in the other order: shows how much the machine itself varies
  echo "### before, second time"; perf-out/bench-base perf-out/pictures-base perf-out/base2.md
  python3 Perf/compare.py perf-out/pictures-base perf-out/pictures-new perf-out/compare.md
fi
