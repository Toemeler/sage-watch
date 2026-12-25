#!/bin/bash
# What the running app costs on the 40 mm watch simulator, seen from the outside: simulator.sh <watch id> <before|now>
# Processor time per second (ms), wake-ups per second, memory. A Mac processor, not a watch.
set -o pipefail
W=$1; NAME=$2; OUT="$PWD/perf-out/sim-$NAME"; mkdir -p "$OUT"
ID=dev.sage.flow.watchkitapp
xcrun clang -O2 Perf/pmeter.c -o perf-out/pmeter
METER="$PWD/perf-out/pmeter"
if [ "$NAME" = before ]; then
  BASE=e88c2d3cedb391c5dcf6d4177e36fcce04a81bcd
  rm -rf ../../flow-base && git worktree add -f ../../flow-base "$BASE" >/dev/null 2>&1
  cp WatchUITests/PerfUITests.swift ../../flow-base/Flow/WatchUITests/
  # the only change to the old version: the same always-on switch for the simulator
  cp Watch/FlowApp.swift ../../flow-base/Flow/Watch/FlowApp.swift
  cd ../../flow-base/Flow
fi
xcodegen generate --quiet
xcodebuild build-for-testing -project SageFlow.xcodeproj -scheme SageFlowWatch -destination "id=$W" -derivedDataPath build-perf \
  COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO | xcbeautify --quiet
APP=$(find build-perf/Build/Products -name SageFlowWatch.app -maxdepth 3 | head -1)
xcrun simctl install "$W" "$APP"
render() { ps -axo pid=,comm= | awk -v n="$1" '$2 ~ n"$" {print $1; exit}'; }
state() { # name, launch arguments
  local label=$1; shift
  xcrun simctl terminate "$W" $ID 2>/dev/null; sleep 2
  local pid=$(xcrun simctl launch "$W" $ID -flow.noWorkout YES "$@" | awk '{print $NF}')
  sleep 12
  measure "$label" "$pid"
}
measure() {
  local label=$1 pid=$2 extra=""
  for p in backboardd SimRenderServer Carousel; do local q=$(render $p); [ -n "$q" ] && extra="$extra $label:_$p=$q"; done
  "$METER" ${SECONDS_FOR:-25} "$label:_app=$pid" $extra | tee -a "$OUT/states.md"
  sample "$pid" 5 -file "$OUT/sample-$label.txt" >/dev/null 2>&1
  xcrun simctl io "$W" screenshot "$OUT/$label.png" >/dev/null 2>&1
}
printf '| state and process | processor ms per s | app code | system | wake-ups per s | from deep idle | memory MB |\n|---|---|---|---|---|---|---|\n' > "$OUT/states.md"
state awake
# 60 s: exactly one minute change is inside
SECONDS_FOR=60 state always-on -flow.alwaysOn YES
xcrun simctl terminate "$W" $ID 2>/dev/null
TEST_RUNNER_FLOW_HOLD=1 xcodebuild test-without-building -project SageFlow.xcodeproj -scheme SageFlowWatch -destination "id=$W" -derivedDataPath build-perf \
  -only-testing:FlowWatchUITests/PerfUITests > "$OUT/uitest.log" 2>&1 &
T=$!
for i in $(seq 60); do grep -q "FLOW editor open" "$OUT/uitest.log" && break; sleep 2; done
sleep 4
measure editing "$(pgrep -f 'SageFlowWatch.app/SageFlowWatch' | head -1)"
wait $T || tail -20 "$OUT/uitest.log"
cat "$OUT/states.md"
