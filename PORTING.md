# Signal for iOS 13 — jailbroken port

A rebuild of **Signal-iOS 7.5.0.11** (upstream tag, AGPL-3.0) that runs on iOS 13.x and
keeps working against Signal's live servers, for an iPhone SE 1st gen (A9, iOS 13.2.3).

Everything here is built from the official source tree; the only changes are the four
port patches below. No proprietary app binary is redistributed.

## Why a rebuild instead of the App Store build

Signal requires iOS 15 today, and the App Store only ever served 7.5.0 to iOS 13
devices. That build is dead in two independent ways:

| kill switch | where it lives | how this port defeats it |
|---|---|---|
| server 499 "version deprecated" | `chat.signal.org`, keyed on the `User-Agent` version | `CFBundleShortVersionString`/`CFBundleVersion` are rewritten at build time to a version the server still accepts (verified: 7.5.0 → 499, ≥7.7x → 401/200) |
| 90-day self-expiry | `AppExpiry.defaultExpirationDate = buildDate + 90d`, `buildDate` read from `Info.plist:BuildDetails.Timestamp` | `AppVersion.swift` patched to set `buildDate = Date()` every launch, so the port never expires and never needs a plist edit in Filza |

Version gate probe (curl, `GET chat.signal.org/v1/accounts/whoami`):

```
Signal-iOS/7.5.0.11  -> 499
Signal-iOS/7.60.0.0  -> 499
Signal-iOS/7.80.0.0  -> 401 (accepted)
Signal-iOS/7.96.0.1377 -> 401 (accepted; the spoof target)
```

## Patches

1. `SignalServiceKit/Util/AppVersion.swift` — `buildDate` is always "now".
   Kills the 90-day expiry permanently. No ON/OFF switch, no maintenance.
2. `port/patch_plist.py` — applied to all three bundles post-build: fresh `BuildDetails`,
   `MinimumOSVersion` forced to 13.0, background modes (`audio`, `fetch`,
   `remote-notification`, `voip`, `processing`) and `BGTaskSchedulerPermittedIdentifiers`
   ensured. Signal already ships these; forcing them means a future tag can't regress it.
3. `port/*.entitlements` — App Store entitlement set with a fixed fake team prefix
   (`JB00000001`): `aps-environment=production`, uninterrupted-VoIP push, shared app
   group `group.org.whispersystems.signal`, shared keychain group, associated domains.
   Push needs these *and* AppSync Unified.
4. Bundle id is left as `org.whispersystems.signal`, so APNs topics, `signal://` links,
   keychain defaults and the app-group name all match what the server expects.

## Build

`.github/workflows/build.yml` — macOS runner, `pod install`, `xcodebuild archive`
unsigned, patches, ad-hoc `codesign` with the entitlements above, IPA artifact.
Run via `gh workflow run port-build`.

`port/make_deb.py` wraps the signed `.app` in a `.deb` (Applications/ layout) so it can be
installed from Sileo/Filza/zebra as a rootful tweak, with no 7-day certificate.

## Install (on device)

1. Jailbreak with a bootstrap that provides **AppSync Unified** (needed for fakesigned
   binaries *and* for APNs on iOS 13) — e.g. unc0ver/checkra1n + AppSync from cydia.akemi.ai.
2. Remove any existing Signal (same bundle id would collide).
3. Install the `.deb` (or the `.ipa` via Filza) and respring.
4. Open Signal, register the number, allow notifications. Push will only work once
   AppSync is present; without it the app still works foreground-only.
5. Optional: keep-alive daemon is loaded by the `.deb` postinst; disable it with
   `touch /var/mobile/Library/Preferences/com.justin.signalkeepalive.disabled`.

## Efficiency notes

- 7.5.0 is the last branch with an iOS 13 deployment target, so nothing is emulated.
- Background delivery is APNs → `SignalNSE` (decrypts + syncs while the app is
  suspended), plus `BGTaskScheduler` for the periodic fetch. The daemon only restarts
  the app after a jetsam/crash (rate limited, 10 min).
- arm64 only (`EXCLUDED_ARCHS=armv7`), bitcode off — smallest and fastest for A9.

## Known limits

- Server-side behaviour can change again; if the server raises its floor past 7.96,
  re-run the build with a newer `report_as`.
- Calls (RingRTC 2.39.2) work but are the most version-sensitive part.
- Backup/device-transfer paths assume recent iOS APIs; they're untested here.