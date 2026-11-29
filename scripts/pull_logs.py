"""Pulls Sage's data from the iPhone to this PC over USB or Wi-Fi (no app change, no cable needed).

Copies Documents/ProbeLive (the live log) and Documents/Recordings (every run's CSV files) into
out/phone/, only files that are new or changed in size. Run with the pymobiledevice3 venv of the
ipad-mirror-control skill (it holds the iPhone's Wi-Fi pairing):

    <pmd3 python> scripts/pull_logs.py [--only ProbeLive|Recordings] [--out DIR]
"""
import argparse
import asyncio
import os
import posixpath
import sys
from pathlib import Path

SKILL = Path.home() / ".claude" / "skills" / "ipad-mirror-control" / "scripts"
sys.path.insert(0, str(SKILL))

import ipad_layout  # noqa: E402  (the skill's USB connect)
import ipad_wifi  # noqa: E402  (the skill's Wi-Fi tunnel)
from pymobiledevice3.services.house_arrest import HouseArrestService  # noqa: E402
from pymobiledevice3.services.installation_proxy import InstallationProxyService  # noqa: E402

PHONE = "iPhone von Tom"
UDID = "00008110-001455393628201E"
BUNDLE_PREFIX = "dev.sage.companion"
ROOT = Path(__file__).resolve().parent.parent


async def sage_bundle(lockdown):
    """SideStore adds its team id to the bundle id (dev.sage.companion.XXXXXXXXXX)."""
    async with InstallationProxyService(lockdown) as proxy:
        apps = await proxy.get_apps(application_type="User")
    ids = [b for b in apps if b == BUNDLE_PREFIX or (b.startswith(BUNDLE_PREFIX + ".") and "watchkitapp" not in b)]
    if not ids:
        raise SystemExit("Sage is not installed on the iPhone (or the iPad answered: is the iPhone on the same Wi-Fi?)")
    return sorted(ids, key=len)[0]


async def walk(afc, top):
    """(remote path, size) of every file below `top`"""
    out = []
    try:
        names = await afc.listdir(top)
    except Exception:
        return out
    for name in names:
        if name in (".", ".."):
            continue
        full = posixpath.join(top, name)
        try:
            info = await afc.stat(full)
        except Exception:
            continue                    # gone meanwhile (the app replaced or deleted it)
        if info.get("st_ifmt") == "S_IFDIR":
            out += await walk(afc, full)
        else:
            out.append((full, int(info.get("st_size", 0))))
    return out


async def pull(lockdown, folders, dest, match=None):
    bundle = await sage_bundle(lockdown)
    afc = await HouseArrestService.create(lockdown, bundle, documents_only=True)
    copied, skipped, total = 0, 0, 0
    try:
        for folder in folders:
            for remote, size in await walk(afc, f"/Documents/{folder}"):
                if match and not any(m in remote for m in match):
                    continue
                local = dest / Path(remote.removeprefix("/Documents/"))
                if local.exists() and local.stat().st_size == size:
                    skipped += 1
                    continue
                local.parent.mkdir(parents=True, exist_ok=True)
                try:
                    data = await afc.get_file_contents(remote)
                except Exception as error:
                    print(f"  skipped {remote}: {error}")
                    continue
                tmp = local.with_suffix(local.suffix + ".part")
                tmp.write_bytes(data)
                os.replace(tmp, local)
                copied += 1
                total += len(data)
                print(f"  {remote.removeprefix('/Documents/')}  {len(data) / 1e6:.2f} MB", flush=True)
    finally:
        await afc.close()
    print(f"{bundle}: {copied} copied ({total / 1e6:.1f} MB), {skipped} already here -> {dest}")


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", choices=["ProbeLive", "Recordings"])
    ap.add_argument("--out", default=str(ROOT / "out" / "phone"))
    ap.add_argument("--match", nargs="*", help="only files whose path contains one of these (e.g. gesture)")
    args = ap.parse_args()
    folders = [args.only] if args.only else ["ProbeLive", "Recordings"]
    dest = Path(args.out)
    try:
        lockdown = await ipad_layout.connect(PHONE)
        print("via USB")
        await pull(lockdown, folders, dest, args.match)
        return
    except ConnectionError:
        pass
    print("via Wi-Fi")
    async with ipad_wifi.tunnel(PHONE, UDID) as rsd:
        await pull(rsd, folders, dest, args.match)


if __name__ == "__main__":
    loop = asyncio.SelectorEventLoop()      # Windows: the default Proactor loop breaks pymobiledevice3's DTX/AFC
    asyncio.set_event_loop(loop)
    loop.run_until_complete(main())
