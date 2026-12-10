# Sage Data (data-lab branch)

A test build with only data, no watch face or other design: it gets as much data as it can off the Apple Watch, sends it to the iPhone, records it there and shows it.

- **Watch:** the probe starts with the app and runs in the background. The screen is a grid of dots, one per data source: green while it delivers, red when it does not. A Mind & Body workout session keeps it recording in the background. The workout is discarded and never saved to Health. It records:
  - device motion at 50 Hz: acceleration, gravity, rotation, attitude (no compass or magnetic field: they cost power and nothing used them)
  - barometer, pedometer (steps, distance, floors, cadence, pace, pause/resume) and motion activity
  - a GPS fix every minute while you move, every 3 minutes while you stay (enough for the places)
  - every Health sample the watch holds, from 24 h back and then live, limited to what an Apple Watch SE 3 records: 29 quantity types, 10 category types, heartbeat series with beat-to-beat times, and workouts
  - live workout heart rate and energy
  - the watch's own status every 30 s: battery, temperature state, Low Power, Water Lock, wrist, app state, free space
- **Asleep (night mode):** from the moment the watch sees you fall asleep until the alarm (by night, and during a nap), it records only the accelerometer at 50 Hz (`probe-accel`), the heart rate and Health. Device motion (the gyroscope), GPS and the barometer are off, so the lamp gestures are off too; the lamp button and the complication still work. The event log shows each switch ("power").
- **Transfer:** CSV files in 10-minute chunks, compressed, through WatchConnectivity file transfers. They are resent until the iPhone has them. Live values go to the iPhone once a second only while the iPhone app is open: it asks for them every 10 s.
- **No loss:**
  - every line reaches the watch's disk within 5 s (events at once)
  - a workout session ended or failed is restarted within 5 s
  - after a crash or relaunch, the gap is filled from the system's background accelerometer log (50 Hz, kept 3 days) and its activity history
  - Health is backfilled from the last moment the probe recorded, up to 7 days
  - the iPhone keeps any file it cannot unpack
  - every launch, session change and gap is in the event log
- **iPhone:** one screen, the data lab:
  - every live value, with a chart of its history
  - the wrist's acceleration waveform
  - a log of every live snapshot, as a JSONL file you can share
  - every received run, with charts and the newest rows for each stream, and a zip to share
  - everything is also in Files › On My iPhone › Sage

## Build

Every push to `data-lab` (and `main`) runs GitHub Actions on macOS. It runs the unit tests, builds an unsigned `Sage.ipa` with the watch app embedded, and attaches it to a release. The Xcode project is generated from `project.yml` by XcodeGen.

## Install

The app uses the same bundle ID as Sage on `main`, so installing this IPA with SideStore replaces Sage. Install a `main` build to get the face back.
