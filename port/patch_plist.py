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
_env = os.environ.get("REPORT_AS", "7.96.0.1377").split(".")
REPORT_AS = (_env[0], _env[1] if len(_env) > 1 else "1")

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
    with open(path, "wb") as f:
        plistlib.dump(p, f)
    print("patched", path, "->", p["CFBundleShortVersionString"], p["CFBundleVersion"])

if __name__ == "__main__":
    patch(sys.argv[1])
