#!/usr/bin/env python3
"""Post-build Info.plist patch for the iOS 13 Signal port.

1. Reported version spoof: chat.signal.org answers 499 for Signal-iOS/7.5.0.x
   (verified Dec 2026) and 401 for anything >= 7.7x. currentAppVersion is
   "<CFBundleShortVersionString>.<CFBundleVersion>" and that string is what goes
   into the User-Agent, so bumping these two keys gets us past the kill switch.
2. BuildDetails timestamp is refreshed so debug settings/logs look sane; the real
   expiry defeat is the AppVersion.swift patch (buildDate = now every launch).
"""
import plistlib, sys, datetime

import os
# REPORT_AS is a full 4-part Signal version "A.B.C.D". Signal reads it back as
# CFBundleShortVersionString "A.B.C" + "." + CFBundleVersion "D", so split on the
# LAST dot. (A plain .split(".")[:2] turned 7.96.0.1377 into "7"/"96" -> UA
# "Signal-iOS/7.96", and an empty workflow input must fall back to the default.)
_raw = (os.environ.get("REPORT_AS") or "7.96.0.1377").strip()
if len(_raw.split(".")) != 4 or not all(x.isdigit() for x in _raw.split(".")):
    sys.exit("REPORT_AS must be a 4-part numeric version like 7.96.0.1377, got %r" % _raw)
REPORT_AS = tuple(_raw.rsplit(".", 1))

def patch(path, ext_ver=None):
    with open(path, "rb") as f:
        p = plistlib.load(f)
    p["CFBundleShortVersionString"], p["CFBundleVersion"] = ext_ver or REPORT_AS
    now = datetime.datetime.now(datetime.timezone.utc)
    p["BuildDetails"] = {
        "SignalCommit": "jb-port",
        "XCodeVersion": "reported-as-%s" % REPORT_AS[0],
        "DateTime": now.strftime("%a %b %d %H:%M:%S UTC %Y"),
        "Timestamp": now.timestamp(),
    }
    p["MinimumOSVersion"] = "13.0"
    # Jailbroken-only niceties: keep the socket warm while backgrounded.
    modes = set(p.get("UIBackgroundModes", []))
    p["UIBackgroundModes"] = sorted(modes | {"audio", "fetch", "remote-notification", "voip", "processing"})
    p["BGTaskSchedulerPermittedIdentifiers"] = ["MessageFetchBGRefreshTask"]
    # PORT: uicache -p registers Signal as a system app. SpringBoard creates a notification
    # section (the Settings > Signal > Notifications switch) for a system app only when its
    # Info.plist has this key; without it requestAuthorization returns false with no prompt.
    p["SBAppUsesLocalNotifications"] = True
    with open(path, "wb") as f:
        plistlib.dump(p, f)
    print("patched", path, "->", p["CFBundleShortVersionString"], p["CFBundleVersion"])


def fix_framework_identifiers(app):
    """Frameworks built from dev pods can ship an Info.plist with no CFBundleIdentifier;
    installd rejects the whole bundle for it and UIKit aborts at launch (SIGABRT in
    GraphicsServices). Give every framework a stable identifier."""
    import glob, os as _os
    fixed = 0
    for plist in glob.glob(_os.path.join(app, "**", "*.framework", "Info.plist"), recursive=True):
        try:
            with open(plist, "rb") as f:
                d = plistlib.load(f)
        except Exception as e:
            print("unreadable", plist, e)
            continue
        if d.get("CFBundleIdentifier"):
            continue
        name = _os.path.basename(_os.path.dirname(plist))[:-len(".framework")]
        d["CFBundleIdentifier"] = "org.whispersystems.signal.framework." + name
        _os.chmod(plist, 0o644)
        with open(plist, "wb") as f:
            plistlib.dump(d, f)
        fixed += 1
        print("identifier injected:", name)
    print("frameworks fixed:", fixed)
    return 0

if __name__ == "__main__":
    if sys.argv[1] == "--frameworks":
        sys.exit(fix_framework_identifiers(sys.argv[2]))
    patch(sys.argv[1])
