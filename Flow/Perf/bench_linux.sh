#!/bin/bash
# The same as bench.sh on an ARM Linux machine, for the days when no Mac is free. The pictures count, and by what factor
# the time changes; the milliseconds are those of a server chip, not of an Apple one.
set -e
BASE=fd4cd57
cd "$(dirname "$0")/.."
rm -rf perf-out && mkdir -p perf-out/base-src
for f in $(git ls-tree --name-only "$BASE" Shared/); do git show "$BASE:Flow/$f" > "perf-out/base-src/$(basename "$f")"; done
sed -i -e 's/private //' perf-out/base-src/FlowRenderer.swift
# Linux has another copy-free name for the picture data
sed -i -e 's/data: bytes as CFData/dataInfo: nil, data: UnsafeRawPointer(bitPattern: 16)!, size: 0, releaseData: { _, _, _ in }/' \
  -e 's/CGImageAlphaInfo.noneSkipLast.rawValue/5/' perf-out/base-src/FlowRenderer.swift
cat > perf-out/build.sh <<'B'
set -e
plain() { ls "$1"/*.swift | grep -v -e EditSizes -e FlowEngine -e FlowMeter; }
swiftc --version 2>&1 | head -1
swiftc -O -wmo -parse-as-library -emit-module -module-name CoreGraphics -emit-object -o perf-out/cg.o -emit-module-path perf-out/CoreGraphics.swiftmodule Perf/linux/CoreGraphics.swift
O="-O -wmo -swift-version 5 -static-stdlib -parse-as-library -I perf-out perf-out/cg.o Perf/linux/Clock.swift Perf/bench.swift"
swiftc $O $(plain perf-out/base-src) Perf/adapter_base.swift -module-name Old -o perf-out/bench-base & A=$!
{ clang -O3 -Wall -c Shared/FlowCore.c -o perf-out/FlowCore.o &&
  swiftc $O -import-objc-header Shared/FlowCore.h $(plain Shared) perf-out/FlowCore.o Perf/adapter_new.swift -module-name New -o perf-out/bench-new; } & B=$!
wait $A; wait $B
B
docker run --rm -v "$PWD:/work" -w /work swift:6.2-noble bash perf-out/build.sh
echo "### before"; perf-out/bench-base perf-out/pictures-base perf-out/before.md
echo "### now"; perf-out/bench-new perf-out/pictures-new perf-out/now.md
echo "### difference of the pictures"; python3 Perf/compare.py perf-out/pictures-base perf-out/pictures-new perf-out/compare.md
