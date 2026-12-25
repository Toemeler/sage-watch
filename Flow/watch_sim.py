"""Creates a 40 mm watch simulator paired with an iPhone and prints its id on the last line."""
import json
import re
import subprocess


def simctl(*args):
    return subprocess.run(["xcrun", "simctl", *args], check=True, capture_output=True, text=True).stdout.strip()


def runtime(system):
    found = [r for r in json.loads(simctl("list", "runtimes", "-j"))["runtimes"] if r.get("isAvailable") and r["name"].startswith(system)]
    found.sort(key=lambda r: [int(n) for n in re.findall(r"\d+", r["version"])])
    print(system, [r["version"] for r in found])
    return found[-1]


def device(system, wishes):
    r = runtime(system)
    names = [d["name"] for d in r.get("supportedDeviceTypes", [])]
    print(names)
    pick = next((n for w in wishes for n in names if w in n), names[-1])
    print("using", pick)
    ident = next(d["identifier"] for d in r["supportedDeviceTypes"] if d["name"] == pick)
    return simctl("create", "flow " + pick, ident, r["identifier"])


watch = device("watchOS", ["SE 3 (40mm)", "SE (40mm)", "40mm"])
phone = device("iOS", ["iPhone 17", "iPhone 16", "iPhone"])
print("pair", simctl("pair", watch, phone))
print(watch)
