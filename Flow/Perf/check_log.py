# Did the watch app keep its battery log in the simulator? Prints sums only: check_log.py <flow-log.csv>
import sys, collections
lines = [l for l in open(sys.argv[1], encoding="utf-8").read().split("\n") if l]
rows = [l.split(",") for l in lines if not l.startswith("#")]
assert rows and all(len(r) == 13 for r in rows), "damaged lines"
numbers = [int(r[0]) for r in rows]
assert numbers == list(range(numbers[0], numbers[0] + len(rows))), "the numbers have holes"
awake, still, hidden, processor = (sum(float(r[i]) for r in rows) for i in (5, 6, 7, 8))
pictures = sum(int(r[9]) for r in rows)
print(f"{len(rows)} lines, {sum(map(len, lines)) // len(lines)} bytes each:", dict(collections.Counter(r[2] for r in rows)))
print(f"awake {awake:.0f} s, always-on {still:.0f} s, hidden {hidden:.0f} s, processor {processor:.1f} s, {pictures} pictures")
assert rows[0][2] == "start" and all(r[3] for r in rows), "no start or no battery level"
# the last whole minute: the app was open and drew
r = rows[-1]
last = f"{r[2]}, awake {r[5]} s, {r[9]} pictures, processor {r[8]} s"
print("last line:", last)
assert r[2] == "tick" and 50 < float(r[5]) < 70 and int(r[9]) > 300 and float(r[8]) > 0, "the last minute is wrong: " + last
assert awake > 60 and pictures > 0
