#!/bin/bash
# What the running app costs on the 40 mm watch simulator, seen from the outside: simulator.sh <watch id> <state>
# If the branch with the proposal for the shared files is there, it is measured as a third version.
# state: awake, always-on, editing or graphics-chip (this version with the processor and with the try-out). The old and the new version are measured one after the other on the same machine;
# the states run as separate jobs at the same time. Processor time of a Mac, not of a watch.
set -o pipefail
W=$1; STATE=$2
ID=dev.sage.flow.watchkitapp
BASE=fd4cd57
HERE="$PWD"; OUT="$HERE/perf-out/sim-$STATE"; METER="$HERE/perf-out/pmeter"; mkdir -p "$OUT"
FLAGS="COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO"
xcrun clang -O2 Perf/pmeter.c -o "$METER"

OLD="$HERE/../../flow-base"
git worktree add -f "$OLD" "$BASE" >/dev/null 2>&1
cp WatchUITests/PerfUITests.swift "$OLD/Flow/WatchUITests/"
# the only change to the old version: the same always-on switch for the simulator
cp Watch/FlowApp.swift "$OLD/Flow/Watch/FlowApp.swift"

MORE=(); [ "$STATE" = graphics-chip ] && MORE=(SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG FLOW_METER")
build() { # folder: both versions are built at the same time
  (cd "$1" && xcodegen generate --quiet && xcodebuild build-for-testing -project SageFlow.xcodeproj -scheme SageFlowWatch \
    -destination "id=$W" -derivedDataPath build-perf $FLAGS "${MORE[@]}" | xcbeautify --quiet)
}
PROPOSAL=origin/claude/flow-perf-5076d2-shared-files
NEXT="$HERE/../../flow-next"
if [ "$STATE" != graphics-chip ] && git worktree add -f "$NEXT" "$PROPOSAL" >/dev/null 2>&1; then
  build "$NEXT/Flow" > "$OUT/build-proposal.log" 2>&1 & C=$!
else
  C=""
fi
if [ "$STATE" = graphics-chip ]; then
  OLD="$HERE/.."   # the same app, drawn by the processor
  true & A=$!
else
  build "$OLD/Flow" > "$OUT/build-before.log" 2>&1 & A=$!
fi
build "$HERE" > "$OUT/build-now.log" 2>&1 & B=$!
wait $A || { cat "$OUT/build-before.log"; exit 1; }
wait $B || { cat "$OUT/build-now.log"; exit 1; }
[ -n "$C" ] && { wait $C || { cat "$OUT/build-proposal.log"; C=""; }; }

measure() { # label, process, seconds
  local extra="" q=$(ps -axo pid=,comm= | awk '$2 ~ "SimRenderServer$" {print $1; exit}')
  [ -n "$q" ] && extra="$1:_display_server=$q"
  "$METER" "$3" "$1:_app=$2" $extra | tee -a "$OUT/states.md"
  sample "$2" 4 -file "$OUT/sample-$1.txt" >/dev/null 2>&1
  xcrun simctl io "$W" screenshot "$OUT/$1.png" >/dev/null 2>&1
}
run() { # label, folder
  cd "$2"
  xcrun simctl terminate "$W" $ID 2>/dev/null
  xcrun simctl install "$W" "$(find build-perf/Build/Products -name SageFlowWatch.app -maxdepth 3 | head -1)"
  if [ "$STATE" = editing ]; then
    TEST_RUNNER_FLOW_HOLD=1 xcodebuild test-without-building -project SageFlow.xcodeproj -scheme SageFlowWatch -destination "id=$W" \
      -derivedDataPath build-perf -only-testing:FlowWatchUITests/PerfUITests > "$OUT/uitest-$1.log" 2>&1 & local t=$!
    for i in $(seq 120); do xcrun simctl spawn "$W" launchctl list 2>/dev/null | grep -q "$ID" && break; sleep 1; done
    sleep 12   # the test holds, taps and then waits
    measure "$1" "$(pgrep -f 'SageFlowWatch.app/SageFlowWatch' | head -1)" 25
    kill $t 2>/dev/null; wait $t 2>/dev/null
  else
    local arguments=() seconds=25
    # one minute change is always inside 60 s
    [ "$STATE" = always-on ] && arguments=(-flow.alwaysOn YES) && seconds=60
    [ "$STATE" = graphics-chip ] && [ "$1" = now ] && arguments=(-flow.gpu YES)
    local pid=$(xcrun simctl launch "$W" $ID -flow.noWorkout YES "${arguments[@]}" | awk '{print $NF}')
    sleep 8
    measure "$1" "$pid" $seconds
  fi
}
printf "| $STATE | processor ms per s | app code | system | wake-ups per s | from deep idle | memory MB |\n|---|---|---|---|---|---|---|\n" > "$OUT/states.md"
run before "$OLD/Flow"
run now "$HERE"
[ -n "$C" ] && run proposal "$NEXT/Flow"
cat "$OUT/states.md"
