# Measuring what Sage Flow costs

Nothing here ends up in the normal app. The workflow `flow-perf.yml` runs on branches named `claude/flow-perf-*`.

| What | How | What it says |
|---|---|---|
| Picture calculation | `bench.sh`: old and new sources as a Mac program, on the same machine; commit message with `[mac]` | processor ms per frame and per step, and the difference of 56 pictures |
| The same without a Mac | `bench_linux.sh`: on an ARM Linux machine, ready within a minute; with every push | the same pictures; the times are those of a server chip |
| Battery log | `log_linux.sh`: its unit tests on Linux; with every push | whether sums, charging, restarts, size limit and damaged files are right |
| Running app | `simulator.sh`: 40 mm watch simulator; commit message with `[sim]`, `[sim log]` (compared with the app before the battery log) or `[sim face]` (before the light mode and the battery log) | processor ms per second, wake-ups, memory, display server; awake, always-on, Bearbeiten |

The old versions are the commits in `files.sh`: `BASE` (fd4cd57, before the faster drawing) and `FACE` (236d86c, before the light mode and
the battery log). `files.sh` also names the files the drawing needs. A new file of the app does not belong there unless the drawing uses it.

None of these is about the battery of the watch. They show how much less there is to calculate.

## On the watch

The app keeps a battery log by itself (`FlowLog.swift`, `FlowLogger.swift`). The iPhone app shows a summary and shares the file.

A line is written when the app starts, comes, goes, wakes up or goes into always-on; otherwise at most every 5 minutes (hidden: 10), or
when the battery shows another value. Each line holds the time, the battery, charging or not, the seconds awake, in always-on and in the
background, processor seconds, pictures, memory, whether the workout session runs, and the build. Nothing about health, motion or place.

"Ohne Sage Flow" are the times in which the app was not running. After a press on the crown the workout session goes on; that is counted
on its own ("im Hintergrund"). For a fair comparison end Sage Flow in the app switcher.

## Tried and left out

- **Graphics chip.** watchOS gives apps only SpriteKit for this. In the simulator the try-out took as much as the drawing now does
  (app and display server together 95 instead of 98 ms per second), probably because the light must be copied over for every picture. Its picture stayed black there. Removed.
- **Glass colours without the way through memory** (more shuffling inside the vector unit): slower, 0.42 instead of 0.38 ms.
