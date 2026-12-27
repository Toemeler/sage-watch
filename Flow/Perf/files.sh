# For bench.sh and bench_linux.sh.

# The files the drawing needs, as far as that version has them. The rest of the app (lamp, switch, Keychain, Focus, log) stays
# out: it is not measured here, and much of it only exists on Apple's systems.
drawing() {
  local f
  for f in FlowColors FlowField FlowGlass FlowLight FlowMotion FlowOutlines FlowRenderer FlowShapes FlowLamp LightDesign LightMotion LightPicture; do
    if [ -f "$1/$f.swift" ]; then echo "$1/$f.swift"; fi
  done
}

# sources <commit> <folder>: the shared files of an older version
sources() {
  local f
  mkdir -p "$2"
  for f in $(git ls-tree --name-only "$1" Shared/); do git show "$1:Flow/$f" > "$2/$(basename "$f")"; done
}

# the first version, before the faster drawing, and the last one before the light mode and the battery log
BASE=fd4cd57 FACE=236d86c

# measure: every program after the other; the two that are nearly the same twice, in turns, to see how much the times wander
measure() {
  echo "### before the faster drawing"; perf-out/bench-base perf-out/pictures-base perf-out/before.md
  echo "### now"; perf-out/bench-new perf-out/pictures-new perf-out/now.md
  echo "### before the light mode and the battery log"; perf-out/bench-face perf-out/pictures-face perf-out/face.md
  echo "### now, again"; perf-out/bench-new perf-out/pictures-new perf-out/now-2.md
  echo "### before the light mode and the battery log, again"; perf-out/bench-face perf-out/pictures-face perf-out/face-2.md
  echo "### difference of the pictures: before the light mode and the battery log"
  python3 Perf/compare.py perf-out/pictures-face perf-out/pictures-new perf-out/compare-face.md
  echo "### difference of the pictures: before the faster drawing"
  python3 Perf/compare.py perf-out/pictures-base perf-out/pictures-new perf-out/compare.md
  perf-out/bench-exact perf-out/pictures-exact
  echo "### difference to the old version with every background pixel calculated"
  python3 Perf/compare.py perf-out/pictures-exact perf-out/pictures-new perf-out/compare-exact.md
}
