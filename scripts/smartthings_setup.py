"""One-time SmartThings sign-in for the watch's lamp switch (the way without the iPhone).

Steps (run with the pymobiledevice3 python, which can also copy the result onto the iPhone):

    python scripts/smartthings_setup.py app        # registers the personal SmartThings app (needs a token with Apps rights
                                                   # in out/smartthings-token.txt); keeps its id and secret in out/smartthings-app.json
    python scripts/smartthings_setup.py url        # prints the sign-in address: open it, sign in, allow; you land on
                                                   # httpbin.org, whose page shows "code"
    python scripts/smartthings_setup.py code XXXX  # swaps the code for the tokens -> out/smartthings.json
    python scripts/smartthings_setup.py push       # copies out/smartthings.json into Sage's Documents on the iPhone;
                                                   # the app passes it to the watch the next time it is opened
    python scripts/smartthings_setup.py test       # switches nothing: renews once and reads Tom's lamp

Only Tom's lamp goes in (the watch never switches the others). The tokens stay in out/ (not in git).
"""
import base64
import json
import secrets
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "out"
TOKEN = OUT / "smartthings-token.txt"
APP = OUT / "smartthings-app.json"
AUTH = OUT / "smartthings.json"
API = "https://api.smartthings.com/v1"
OAUTH = "https://api.smartthings.com/oauth"
REDIRECT = "https://httpbin.org/get"
SCOPES = ["r:devices:*", "x:devices:*"]
# the watch's lamp: its home-network address -> SmartThings name (matched by brightness, 29.11.2026)
LAMPS = {"192.168.0.71": "Tom"}


def http(url, data=None, headers=None, method=None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode(errors="replace")[:500]


def pat():
    return {"Authorization": "Bearer " + TOKEN.read_text().strip(), "Content-Type": "application/json"}


def app():
    body = {
        "appName": "sage-lamp-" + secrets.token_hex(4),
        "displayName": "Sage Lamp",
        "description": "Switches Tom's lamp from his Apple Watch",
        "appType": "API_ONLY",
        "classifications": ["CONNECTED_SERVICE"],
        "singleInstance": True,
        "oauth": {"clientName": "Sage Lamp", "scope": SCOPES, "redirectUris": [REDIRECT]},
    }
    code, r = http(API + "/apps", json.dumps(body).encode(), pat(), "POST")
    if code not in (200, 201):
        sys.exit(f"could not register the app ({code}): {r}")
    keep = {"appId": r["app"]["appId"], "clientId": r["oauthClientId"], "clientSecret": r["oauthClientSecret"]}
    APP.write_text(json.dumps(keep, indent=1))
    print("registered", keep["appId"], "->", APP)


def url():
    a = json.loads(APP.read_text())
    q = urllib.parse.urlencode({"client_id": a["clientId"], "response_type": "code", "redirect_uri": REDIRECT,
                                "scope": " ".join(SCOPES)})
    print(f"{OAUTH}/authorize?{q}")


def token_call(a, form):
    basic = base64.b64encode(f"{a['clientId']}:{a['clientSecret']}".encode()).decode()
    return http(OAUTH + "/token", urllib.parse.urlencode(form).encode(),
                {"Authorization": "Basic " + basic, "Content-Type": "application/x-www-form-urlencoded"}, "POST")


def devices(access):
    code, r = http(API + "/devices", headers={"Authorization": "Bearer " + access})
    if code != 200:
        sys.exit(f"could not list the lamps ({code}): {r}")
    by_label = {d.get("label"): d["deviceId"] for d in r["items"]}
    out = {ip: by_label[name] for ip, name in LAMPS.items() if name in by_label}
    if len(out) != len(LAMPS):
        sys.exit(f"lamp(s) not found in SmartThings: {set(LAMPS.values()) - set(by_label)}")
    return out


def code(c):
    a = json.loads(APP.read_text())
    status, r = token_call(a, {"grant_type": "authorization_code", "code": c, "redirect_uri": REDIRECT, "client_id": a["clientId"]})
    if status != 200:
        sys.exit(f"the code did not work ({status}): {r}")
    auth = {"clientId": a["clientId"], "clientSecret": a["clientSecret"], "accessToken": r["access_token"],
            "refreshToken": r["refresh_token"], "expires": time.time() + float(r.get("expires_in", 86400)),
            "issued": time.time(), "devices": devices(r["access_token"]), "labels": dict(LAMPS)}
    AUTH.write_text(json.dumps(auth, indent=1))
    print("signed in; lamp(s):", auth["labels"], "->", AUTH)


def test():
    auth = json.loads(AUTH.read_text())
    t = time.time()
    status, r = token_call(auth, {"grant_type": "refresh_token", "refresh_token": auth["refreshToken"], "client_id": auth["clientId"]})
    if status != 200:
        sys.exit(f"renewal failed ({status}): {r}")
    print(f"renewed in {int((time.time() - t) * 1000)} ms; new renewal token: {'yes' if r.get('refresh_token') != auth['refreshToken'] else 'no'}")
    auth.update(accessToken=r["access_token"], refreshToken=r.get("refresh_token", auth["refreshToken"]),
                expires=time.time() + float(r.get("expires_in", 86400)))
    AUTH.write_text(json.dumps(auth, indent=1))
    for ip, dev in auth["devices"].items():
        code_, s = http(f"{API}/devices/{dev}/components/main/capabilities/switch/status", headers={"Authorization": "Bearer " + auth["accessToken"]})
        print(ip, auth["labels"].get(ip), code_, s)


def push():
    """copies out/smartthings.json to Sage's Documents on the iPhone (USB or Wi-Fi), like pull_logs.py"""
    import asyncio
    sys.path.insert(0, str(Path(__file__).parent))
    import pull_logs as P
    from pymobiledevice3.services.house_arrest import HouseArrestService

    data = AUTH.read_bytes()

    async def put(lockdown):
        bundle = await P.sage_bundle(lockdown)
        afc = await HouseArrestService.create(lockdown, bundle, documents_only=True)
        try:
            await afc.set_file_contents("/Documents/smartthings.json", data)
        finally:
            await afc.close()
        print(f"{bundle}: smartthings.json copied; open Sage on the iPhone once so it reaches the watch")

    async def main():
        try:
            lockdown = await P.ipad_layout.connect(P.PHONE)
            print("via USB")
            return await put(lockdown)
        except ConnectionError:
            pass
        print("via Wi-Fi")
        async with P.ipad_wifi.tunnel(P.PHONE, P.UDID) as rsd:
            await put(rsd)

    loop = asyncio.SelectorEventLoop()
    asyncio.set_event_loop(loop)
    loop.run_until_complete(main())


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    {"app": app, "url": url, "push": push, "test": test}.get(cmd, lambda: code(sys.argv[2]) if cmd == "code" and len(sys.argv) > 2 else sys.exit(__doc__))()
