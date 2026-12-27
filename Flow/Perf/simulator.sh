#!/bin/bash
# What the running app costs on the 40 mm watch simulator, seen from the outside: simulator.sh <watch id> <old commit>
# Before (the old commit) and now (this commit), in turns on the same machine, every state twice, to see how much the numbers wander.
# Processor time of a Mac, not of a watch.
set -o pipefail
W=$1; BASE=${2:-fd4cd57}
ID=dev.sage.flow.watchkitapp
NOW="$PWD"; OUT="$NOW/perf-out/sim"; METER="$NOW/perf-out/pmeter"; mkdir -p "$OUT"
FLAGS="COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO"
xcrun clang -O2 Perf/pmeter.c -o "$METER"

build() { # label, folder, more settings
  local label=$1 folder=$2; shift 2
  (cd "$folder" && xcodebuild build-for-testing -project SageFlow.xcodeproj -scheme SageFlowWatch -destination "id=$W" \
    -derivedDataPath "$OUT/../build-$label" $FLAGS "$@" | xcbeautify --quiet) > "$OUT/build-$label.log" 2>&1 \
    || { echo "::error::$label does not build"; cat "$OUT/build-$label.log"; return 1; }
}
copy() { # label, commit: that version in its own folder, with the tools it needs to be measured
  git worktree add -f "$NOW/../../flow-$1" "$2" >/dev/null 2>&1 || return 1
  cp WatchUITests/PerfUITests.swift "$NOW/../../flow-$1/Flow/WatchUITests/"
  # the only change to the app, and only where it is missing: the always-on switch for the simulator
  grep -q flow.alwaysOn "$NOW/../../flow-$1/Flow/Watch/FlowApp.swift" || git show 0570947:Flow/Watch/FlowApp.swift > "$NOW/../../flow-$1/Flow/Watch/FlowApp.swift"
  (cd "$NOW/../../flow-$1/Flow" && xcodegen generate --quiet)
}
folder() { [ "$1" = now ] && echo "$NOW" || echo "$NOW/../../flow-$1/Flow"; }

VERSIONS="before now"
xcodegen generate --quiet
copy before "$BASE" || exit 1
for v in $VERSIONS; do build $v "$(folder $v)" & done; wait
ls "$OUT"/../build-now/Build/Products >/dev/null || exit 1

measure() { # state, label, process, seconds
  local extra="" q=$(ps -axo pid=,comm= | awk '$2 ~ "SimRenderServer$" {print $1; exit}')
  [ -n "$3" ] || { echo "| $1, $2 | not running |" | tee -a "$OUT/states.md"; return; }
  [ -n "$q" ] && extra="$1,_$2,_display_server=$q"
  "$METER" "$4" "$1,_$2=$3" $extra | tee -a "$OUT/states.md"
  # the screenshot shows that the app was still in this state
  xcrun simctl io "$W" screenshot "$OUT/$1-$2.png" >/dev/null 2>&1
  sample "$3" 3 -file "$OUT/sample-$1-$2.txt" >/dev/null 2>&1
}
install() { # label
  xcrun simctl terminate "$W" $ID 2>/dev/null
  xcrun simctl install "$W" "$(find "$OUT/../build-$1/Build/Products" -name SageFlowWatch.app -maxdepth 3 | head -1)"
}
launch() { # state, label, seconds, arguments
  local state=$1 label=$2 seconds=$3; shift 3
  install "$label"
  local pid=$(xcrun simctl launch "$W" $ID -flow.noWorkout YES "$@" | awk '{print $NF}')
  sleep 8
  measure "$state" "$label" "$pid" "$seconds"
}
editor() { # label, number
  install "$1"
  local log="$OUT/uitest-$1-$2.log"
  (cd "$(folder $1)" && TEST_RUNNER_FLOW_HOLD=1 exec xcodebuild test-without-building -project SageFlow.xcodeproj -scheme SageFlowWatch \
    -destination "id=$W" -derivedDataPath "$OUT/../build-$1" -only-testing:FlowWatchUITests/PerfUITests > "$log" 2>&1) & local t=$!
  for i in $(seq 180); do grep -q "FLOW editor open" "$log" 2>/dev/null && break; kill -0 $t 2>/dev/null || break; sleep 1; done
  sleep 3
  measure "Bearbeiten-$2" "$1" "$(pgrep -f 'SageFlowWatch.app/SageFlowWatch' | head -1)" 20
  xcrun simctl terminate "$W" $ID 2>/dev/null; kill $t 2>/dev/null; wait $t 2>/dev/null
}

printf "| state, version | processor ms per s | app code | system | wake-ups per s | from deep idle | memory MB |\n|---|---|---|---|---|---|---|\n" > "$OUT/states.md"
# The simulated iPhone lacks the iPhone half of the app and has the watch delete ours after about five minutes (see flow.yml).
# The meter counts only the app and the display server, so this loop is not in the numbers.
(while sleep 1; do pkill -9 -x appconduitd; done) > /dev/null 2>&1 &
trap "kill $! 2> /dev/null" EXIT
launch warm-up now 3
for n in 1 2; do
  for v in $VERSIONS; do launch awake-$n $v 20; done
  # one minute change is always inside 60 s
  for v in $VERSIONS; do launch always-on-$n $v 60 -flow.alwaysOn YES; done
  for v in $VERSIONS; do editor $v $n; done
done
cat "$OUT/states.md"
