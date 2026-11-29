## Sage Data (data-lab test build)

Only data, no face or other design. The watch's probe records every sensor and Health type the watch has and sends it to the iPhone. The iPhone shows it live and keeps every run.

**Install:** add `Sage.ipa` in SideStore, then install the watch app from the Watch app on iPhone (My Watch › Available Apps). This replaces Sage; install a `main` build to get the face back.

**Use:** open the app on the watch; the probe starts by itself. Each dot is one data source: green works, red does not. Allow Health, Motion and Location when asked.

**Lamp:** the watch switches only Tom's lamp (button on the watch screen, the lamp gestures, and the "Lamp" complication on the watch face). Through the iPhone when it is reachable, else through SmartThings (set up once with `scripts/smartthings_setup.py`), so it also works with the iPhone off.

**Wake up** (iPhone › Wake up): every night the watch wakes you after 4 sleep cycles counted from when you fall asleep, at 06:30 at the latest, at a light moment in the 30 minutes before (you stir, or your heart rate rises). Tom's lamp brightens from warm and dim to bright over 30 minutes up to then. Stop: the big Stop button, double tap, or a hard shake. "Test: the morning in one minute" tries it.
