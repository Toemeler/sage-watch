#!/bin/bash
# The unit tests of the battery log on a Linux machine: an answer within a minute, without a Mac.
set -e
cd "$(dirname "$0")/.."
P=$(mktemp -d)
mkdir -p "$P/Sources/SageFlow" "$P/Tests/SageFlowTests"
cp Shared/FlowLog.swift "$P/Sources/SageFlow/"
cp Tests/FlowLogTests.swift "$P/Tests/SageFlowTests/"
cat > "$P/Package.swift" <<'E'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "SageFlow", targets: [.target(name: "SageFlow"), .testTarget(name: "SageFlowTests", dependencies: ["SageFlow"])])
E
docker run --rm -v "$P:/work" -w /work swift:6.2-noble swift test 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]|Test Case .* started" | tail -60
exit "${PIPESTATUS[0]}"
