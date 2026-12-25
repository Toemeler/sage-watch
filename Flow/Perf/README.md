# Measuring what Sage Flow costs

Nothing here ends up in the normal app. The workflow `flow-perf.yml` runs on branches named `claude/flow-perf-*`.

| What | How | What it says |
|---|---|---|
| Picture calculation | `bench.sh`: old and new sources as a Mac program, on the same machine; commit message with `[mac]` | processor ms per frame and per step, and the difference of 56 pictures |
| The same without a Mac | `bench_linux.sh`: on an ARM Linux machine, ready within a minute; with every push | the same pictures; the times are those of a server chip |
| Running app | `simulator.sh`: 40 mm watch simulator; commit message with `[sim]`, and `[gpu]` for the graphics chip | processor ms per second, wake-ups, memory, display server; awake, always-on, Bearbeiten |
| Real watch | the app "Flow TEST"; commit message with `[test build]` | processor share, frames per second, milliwatts if the chip reports them, battery per hour |

The old version is always the commit in `BASE` (fd4cd57, the state of flow-face before the faster drawing).

Only the last line is about the watch. The others show how much less there is to calculate, not how much battery the watch saves.

## On the watch

"Flow TEST" has the same id as Sage Flow, so it takes its place. It has an orange sign at the top. Everything it counts stays on the watch.

**Short test, 75 seconds.** Tap the orange sign, then "Start". Keep the screen on (tap it when it dims). The numbers appear by themselves: the face as it is, the light frozen, and a try-out where the graphics chip makes the picture. The first minus the second is what the drawing costs.

**Battery comparison, two runs of at least 4 hours.** Same time of day, same brightness, both with Always On, no charging.

1. Tap the orange sign, then "Sage Flow". Wear the watch as usual. After 4 hours tap the sign, then "Stop".
2. Tap the orange sign, then "Apple's Flow", and press the crown. Use Apple's Flow in the same colour. After 4 hours open Flow TEST again, tap the sign, then "Stop".

A third run with "Light frozen" shows the workout session without the drawing.
