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
   groups `group.org.whispersystems.signal.group` (the one the code uses, see
   post-mortem below) and `group.org.whispersystems.signal`, shared keychain group,
   associated domains.
   Push needs these *and* AppSync Unified.
4. Bundle id is left as `org.whispersystems.signal`, so APNs topics, `signal://` links,
   keychain defaults and the app-group name all match what the server expects.

## Launch-crash post-mortem (Dec 2026)

The first packaged builds installed fine and then died at launch, every time, right
after `DeviceTransferService launchCleanup()`. It was **not** the version spoof and not
the `buildDate` patch. There were two independent packaging bugs, and the second only
showed up once the first was fixed.

### 1. SIGTRAP: app group id mismatch (entitlements)

```
0 Signal  MainAppContext.appSharedDataDirectoryPath()      brk #1 (force-unwrap of nil)
1 Signal  @objc thunk for the above
2 SignalServiceKit  +[OWSFileSystem appSharedDataDirectoryPath]
```
`MainAppContext.swift` does
`FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: TSConstants.applicationGroup)!`.
`TSConstants.applicationGroup` is `"group." + OWSBundleIDPrefix + ".signal.group"`, i.e.
**`group.org.whispersystems.signal.group`** (that's upstream's real group, see
`Signal/Signal-AppStore.entitlements`). The port entitlements only granted
`group.org.whispersystems.signal`, so the container lookup returned nil and Swift trapped.

Fix: `port/{signal,nse,sae}.entitlements` now grant `group.org.whispersystems.signal.group`
(the code's group, and where the database lives) and keep `group.org.whispersystems.signal`.
CI asserts both are present.

### 2. SIGSEGV at 0x0: back-deployed Swift Concurrency never loaded (signing)

Once the group was fixed, launch got further and segfaulted inside libswiftCore under
`__swift_instantiateConcreteTypeFromMangledName`. The failing mangled type decodes to
`…<Task<(), any Error>?>`, whose `$sScTMn` (Task descriptor) import was bound to NULL.
iOS 13 has no system Swift Concurrency, so the app weak-links
`@rpath/libswift_Concurrency.dylib` and Xcode embeds it in `Frameworks/`. CI's ad-hoc
re-sign loop only matched `*.framework`, so the dylib kept its toolchain signature
(no `CS_ADHOC`, no CMS blob). On Odyssey the kernel only hands ad-hoc code to the
patched amfid, so it refused the dylib outright:
```
AMFI: '/Applications/Signal.app/Frameworks/libswift_Concurrency.dylib': Unrecoverable CT signature issue, bailing out.
```
The load is weak, so dyld carried on silently. That's why there's no dyld error, only a
NULL deref later. (Procursus `ldid -S` on the device does *not* fix it: ldid doesn't set
`CS_ADHOC` either. It has to be `codesign -s -`.)

Fix: CI signs `*.dylib` as well as `*.framework` in every `Frameworks/` dir. CI now fails the
build if any embedded Mach-O lacks `(adhoc)`, or if an `@rpath/*.dylib` dependency isn't embedded.

Caveat: after a crash, Signal's own guard shows "Signal crashed last launch" on the next
launch (`preflightError: lastAppLaunchCrashed`) and stays up *without* running the normal
launch. "The process stayed alive" is therefore not proof. Check the log for
`launchApp`/onboarding and the absence of that preflight line.

### Smaller fixes found on the way

- `port/patch_plist.py`: the `REPORT_AS` split kept only the first two dot-fields
  (`7.96.0.1377` became `"7"`/`"96"`, so the UA read `Signal-iOS/7.96`). It now splits on the last dot,
  falls back to the default for an empty workflow input, and refuses non-4-part values.
  The `report_as=7.5.0.11` bisect run was built with this bug (it reported `7.5`), so its result says
  nothing about the spoof.
- Keepalive (`signalkeepalive.sh`): this device's `uiopen` needs `--bundleid`. A bare
  `uiopen <id>` exits 0 and does nothing, so the daemon never relaunched anything.
  Manual launch: `uiopen --bundleid org.whispersystems.signal`.

### Debugging without a Mac

`atos` isn't available on Windows. The SignalServiceKit symbol table (ObjC + exported Swift)
plus a capstone disassembly around the PC was enough to name frames. Device syslog
(`pymobiledevice3 syslog live`) is what showed the AMFI rejection. The `.ips` alone never would have.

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

## Runtime-compatibility patches (iOS 13 vs a 2026 toolchain)

The build toolchain is Xcode 16.4, whose Swift is far newer than iOS 13's runtime. Three
things are needed for the app to survive dyld and the first launch:

- **Use the phone's own Swift runtime; embed only Xcode's back-deployed Concurrency.**
  Every target builds with a 13.0 deployment target, so the binaries link
  `/usr/lib/swift/*` and only *weak*-import runtime entry points newer than 5.1. Do not
  embed a `libswiftCore` or any overlay. See post-mortem 3 below for why this was tried and
  why it can't work.
- **Every embedded Mach-O must be ad-hoc signed.** Frameworks were signed but loose
  dylibs were not, so AMFI rejected the concurrency dylib and its weak load vanished.
- **libswift_Concurrency must be linked strongly.** Being ad-hoc signed isn't enough on
  Odyssey: jailbreakd only trust-caches an executable's `LC_LOAD_DYLIB` dependencies.
  `port/strong_link_concurrency.py` rewrites the weak load before signing. See post-mortem 4.
- **Frameworks need `CFBundleIdentifier`.** Pods built as development pods can ship an
  Info.plist without one; installd refuses the whole bundle (`MissingBundleIdentifier`)
  and UIKit aborts at launch (SIGABRT in GraphicsServices). Identifiers are injected
  before signing.

`MinimumOSVersion` is 13.0, so nothing new is used beyond it; keep the `arm64` filter.

### 3. dyld abort: embedded stdlib + overlays carved from the dyld cache (Dec 3)

After fixes 1 and 2 the CI went down a third path: embed a swift.org 5.10.1 `libswiftCore`,
repoint every `/usr/lib/swift` load to `@rpath`, then (to avoid two runtimes) bundle the
phone's own Foundation/UIKit/... overlays extracted from its dyld shared cache. Run 66
installed and died in dyld every launch, before any app code ran:
```
Termination Description: DYLD, Library not loaded: @rpath/libswiftCallKit.dylib
  ... libswiftCallKit.dylib: mmap() errno=22 at address=0x11775F850 ... segment=__DATA_CONST
```
The extracted dylibs kept their shared-cache segment addresses (not page-aligned
relative to each other), hence EINVAL. `tools/fix_vmaddr.py` (commit 779e1b8) made the
segments contiguous, but that only moves the load-command numbers. The code and data inside
are still laid out for the cache: in the "fixed" `libswiftCallKit` all 158 `ADRP`
instructions target cache addresses (`0x1b7...`, `0x1c7...`) outside the image, `__got`
holds pre-bound pointers into the OS `libswiftCore` (`0x18d9...`), and there is no rebase
info. Cache-extracted dylibs are not relocatable. Even once mapped, they would jump into
unmapped memory. And their GOT points back at the OS runtime anyway.

It was also never needed. Checked against the 13.2.3 cache (`ipsw dyld macho ... -n`):
every *strong* import of every Mach-O in the app (`Signal`, both extensions, all pods,
against `libswiftCore` and all 30 overlays) is exported by the OS. The only gaps are weak,
availability-guarded symbols (`swift_stdlib_isStackAllocationSafe`,
`swift_willThrowTypedImpl`, iOS 14+ overlay API). The SIGSEGVs blamed on "missing
`swift_getTypeByMangledName`", which started the detour, are the ones in post-mortem 2: they
predate the concurrency-signing fix. A side effect also broke Concurrency:
`cp libswift*.dylib` from the 5.10.1 toolchain overwrote Xcode's back-deploy
`libswift_Concurrency.dylib` (`swift-5.5/iphoneos`, built for the 5.1 runtime) with one
built for 5.10 (`SDK=17.2`).

Fix: CI no longer downloads or embeds any stdlib/overlay, keeps the `/usr/lib/swift` load
commands and rpath, keeps Xcode's embedded `libswift_Concurrency.dylib` (ad-hoc signed),
and fails the build if a `libswift*` other than `_Concurrency` or `Combine.framework` is
embedded. `port/overlays/` (Apple binaries, which shouldn't be in this repo anyway) and
`tools/fix_vmaddr.py` are removed, along with the page-padding step that existed only for them.

### 4. SIGSEGV at 0x0 again: weak-linked Concurrency is never trust-cached (Dec 3)

Run 68 (`3f34c66`) got through dyld, then crashed on every launch with the same signature
as post-mortem 2: SIGSEGV at 0x0 in libswiftCore, under
`__swift_instantiateConcreteTypeFromMangledName` <- `MessageSender.init()` <-
`AppSetup.start` <- `AppDelegate.launchApp`. The type was `AtomicValue<Task<(), any Error>?>`
(`$s16SignalServiceKit11AtomicValueCyScTyyts5Error_pGSgGMD`), and `libswift_Concurrency.dylib`
was missing from the crash report's binary images. The syslog showed the dylib, now correctly
ad-hoc signed, still refused:
```
AMFI: '.../Signal.app/Frameworks/libswift_Concurrency.dylib' is adhoc signed.
AMFI: '...libswift_Concurrency.dylib': unsuitable CT policy 0 for this platform/device, rejecting signature.
AMFI: code signature validation failed.
```
Every other ad-hoc framework (GRDB, SignalServiceKit, ...) loaded without an AMFI line. Tested
on the device, changing one variable at a time:

| change to the installed app | result |
| --- | --- |
| dylib re-signed: single SHA-256 CodeDirectory, no CMS wrapper | rejected ("no CMS blob? / Unrecoverable CT") |
| dylib re-signed: single SHA-256 CD + empty CMS wrapper (same shape as GRDB) | rejected (adhoc / CT policy 0) |
| ...and signing identifier `com.apple.dt.runtime.swiftConcurrency` -> `org.signal.*` | rejected |
| **main executable: `LC_LOAD_WEAK_DYLIB` -> `LC_LOAD_DYLIB` for the dylib**, dylib exactly as CI built it | **loads; onboarding screen; no crash, no AMFI lines** |

Root cause: Odyssey's `jailbreakd` (via `pspawn_payload`) adds the cdhashes of a spawned
executable's `LC_LOAD_DYLIB` dependencies to the trust cache. It skips weak loads.
libswift_Concurrency is the only embedded library that Swift links weakly (back-deployment),
so it's the only one the kernel ever validates by itself. An ad-hoc signature fails that
validation. dyld drops a weak load that fails, so the problem only shows up later as NULL `Task` metadata.

Fix: `port/strong_link_concurrency.py` changes that one load command (cmd id only, same
layout) in `Signal`, `SignalNSE` and `SignalShareExtension` before signing, and CI fails the
build if any of them still weak-links it. iOS 13 has no system Concurrency, so the strong
link changes nothing except that a missing dylib now fails loudly in dyld rather than as a
NULL deref. The signature-shape experiments above are not needed and were not kept.

### 5. Linked-device mode, and registration hanging on the VoIP token (Dec 3)

The port is meant to be a **linked device** (scan the QR from the primary phone), which
upstream only offers on iPad or internal builds. `FeatureFlags.linkedPhones` is now `true` and
an unregistered app opens into the linking (QR) flow. The splash's mode-switch button still
leads to phone-number registration.

Both flows call `PushRegistrationManager.requestPushTokens`. On iOS < 15 (no NSE path) that waits
for a PushKit VoIP token with no timeout. On the device, callservicesd refuses the
fakesigned app's VoIP registration:
```
callservicesd: Not registering bundle ID <private> because it is not entitled (1) or no APS connection exists for the environment (0)
```
So `didUpdate credentials` never fires and registration sat on a spinner after
`registerForVoipPushToken()` forever (seen live: `submitE164` then nothing). The regular APNs
token is issued fine. The VoIP promise now times out after 10 s and resolves `nil`, so the
server registers the device with only the APNs token. Consequence: no VoIP wake-ups on iOS
13, so background delivery relies on regular pushes plus the keep-alive daemon.

### Testing note

`FBSOpenApplicationErrorDomain code 7 (Locked)`. While the phone is locked, *nothing*
launches over USB — `uiopen -b <id>` returns 0 and does nothing, including for Settings
and Safari. Unlock first, or read `/var/mobile/Library/Logs/signalkeepalive.log`, which
records each relaunch attempt and whether it failed while locked.

### Post-mortem 6: "Failed to link your device — an unknown error occurred"

The QR scan reached the iPhone, which then rejected the provisioning message:
`invalidProvisionMessage("missing master key from provisioning message")`. Since late 2024
upstream primaries no longer fill `ProvisionMessage.masterKey` (13) or the string `aci`/`pni`
(8/10); those numbers are now `reserved`. They send:

| field | type | meaning |
|---|---|---|
| 15 `accountEntropyPool` | string, 64 chars of `[0-9a-z]` | root secret; the master key is derived from it |
| 17 `aciBinary` / 18 `pniBinary` | 16 bytes | the account's ACI / PNI UUIDs |
| 14, 16, 19 | bytes | ephemeral backup key, media root key, auth credential salt (unused here) |

`ProvisioningCipher.decrypt` now walks the proto's unknown fields (SwiftProtobuf keeps their
raw encoding) and uses them when the legacy fields are absent. The master key is derived the
way libsignal's `AccountEntropyPool::derive_svr_key` does it:
HKDF-SHA256(ikm = the 64 ASCII bytes, no salt, info = `20240801_SIGNAL_SVR_MASTER_KEY`, 32 bytes).

The next step would have failed too. Signal-Server's `DeviceCapability.SPARSE_POST_QUANTUM_RATCHET`
(`"spqr"`) has `requireForNewDevices` and `preventDowngrade`, so `PUT v1/devices/link`
(and `PUT v1/devices/capabilities`) answers 409 when it's missing. `AccountAttributes.Capabilities`
now declares `spqr: true`. **Caveat:** libsignal 0.42 has no SPQR. In libsignal's design, peers
start mixing SPQR keys only once both sides have exchanged SPQR chunks, and this device never
sends any, so its sessions should stay on the classic (PQXDH + double ratchet) path. Whether real
messages to and from this linked device decrypt has to be checked on the device.

### Post-mortem 7: linked, but no contacts, no lookups, and a dead network

With the device linked (build 72), the log showed five more places where 7.5 no longer matches
the current service and primaries.

1. **Storage Service records undecryptable.** Current manifests carry `recordIkm`
   (`ManifestRecord` field 4). When it's present, every record is encrypted with
   HKDF-SHA256(recordIkm, no salt, `"20240801_SIGNAL_STORAGE_SERVICE_ITEM_"` + raw item id, 32)
   instead of a master-key derivation. 7.5 logged "Item decryption failed, clearing storage
   service keys", **deleted its master key**, and asked the primary to resend it. Fix:
   `PortRecordIkm` remembers field 4 from every decrypted manifest (unknown fields), and
   `fetchItems` decrypts with the derived key. If this launch hasn't seen a manifest yet, it
   fetches one first, so it never falls back to the wrong key and wipes the master key again.
2. **Keys sync ignored.** The primary's reply to that request carries only
   `SyncMessage.Keys.accountEntropyPool` (field 3); `master`/`storageService` (2/1) are now
   reserved. `processIncomingKeysSyncMessage` now derives the master key from the pool.
3. **Storage Service writes blocked on linked devices.** `StorageService.updateManifest`
   refuses outright unless this is the primary. A 7.5 write would drop every field and record
   type it doesn't know, and re-key records without `recordIkm`, damaging the contacts, groups
   and settings all of the account's devices sync from. Checked in the log of the first linked
   run: only `GET manifest` and `PUT v1/storage/read` were ever sent, no writes.
4. **Sealed-sender socket host gone.** `ud-chat.signal.org` no longer resolves (-1003 every 5 s).
   The server serves unauthenticated websockets on `chat.signal.org/v1/websocket/`, so
   `mainServiceUnidentifiedURL` points there.
5. **Contact discovery ("Server error" on New chat).**
   - The CDSI enclave `0f6fd79c…` was retired (`wss://cdsi.signal.org/v1/<id>/discovery`
     → 404). `TSConstants` now uses `15637fa1…` (libsignal `ENCLAVE_ID_CDSI_PROD`).
   - libsignal 0.42 then rejected the attestation: "TCB contains unmitigated unaccepted advisory
     ids: [INTEL-SA-00615]". Its acceptable-advisory map is keyed by enclave ID, and an unknown ID
     gets an empty list. The map lives in `__DATA_CONST`, but the lookup is compiled to inline
     movz/movk compares, so patching the table did nothing (verified on device).
     `port/patch_libsignal_cdsi.py` rewrites those immediates plus every raw copy of the old ID
     (the table key and libsignal-net's production CDSI config) to the current enclave. That
     grants exactly what current libsignal grants it (00615, 00657). CI runs it before signing
     and asserts it with `--check`. Verified on device: attestation passed.
   - After attestation passed, every lookup (twice, on device) left the whole app's URLSession
     traffic timing out (-1001; chat socket "Ping didn't get a response") until relaunch. The
     phone itself could still reach chat/cdsi/storage over TCP, and a SIGABRT thread dump of the
     stalled app showed no blocked thread: main, NSURLConnectionLoader and the workers were all
     idle in mach_msg. So it's inside iOS 13's CFNetwork, which had the first
     URLSessionWebSocketTask, not a Signal deadlock. `ContactDiscoveryV2Operation.perform` now
     uses libsignal's own `Net.cdsiLookup` (Rust websocket + TLS), keeping the token/prevE164s
     persistence and error mapping.

Also seen and left alone: `GET /v1/config` is 404 (upstream moved to `/v2/config`); remote config
stays at its defaults. `PUT v1/profile` is 422 from this client, so it can't overwrite the
profile, which is the right outcome for a linked device.

### Post-mortem 8: linked and synced, but no messages: libsignal 0.42 vs current sealed sender

After re-linking on build 73, the iPhone decrypted the synced contact store (26 records, no
errors). Messages still went nowhere: a Note-to-Self from the Android never arrived, and the app
looped on `LibSignalClient.SignalError` code 6 (`protobufError`) right after every
`GET v1/certificate/delivery`.

**Sealed-sender certificates.** Signal-Server's `CertificateGenerator` now always writes the sender
UUID as 16 raw bytes (`Certificate.uuidBytes`, field 7). It may also reference the server
certificate by ID (`signer.id`, field 8) instead of embedding it (field 5). libsignal 0.42 requires
the string `senderUuid` (6) and an embedded signer, so it can parse neither its own certificate
(no sending) nor any incoming sealed-sender message (almost all receiving). On top of that,
current clients trust **two** production sealed-sender roots: `BXu6QIKV…` (2019, the only one 7.5
knows) and `BUkY0I+9…`, which signs server certificate 3.

That can't be binary-patched, so CI now builds libsignal v0.42.0 from source with
`port/libsignal/v0.42.0-port.patch` (Podfile: `pod 'LibSignalClient', path: 'libsignal'`):

- `SenderCertificate::deserialize` accepts `uuidBytes` and `signer.id`. IDs 2 and 3 are resolved
  from the same known-certificate table current libsignal uses. A referenced certificate is
  validated against the trust root exactly like an embedded one, so the table grants no trust.
- `SenderCertificate::validate` also accepts the current production root, but only when the app
  passed the 2019 production root. That's the same pair upstream iOS, Android and Desktop trust.
- The CDSI enclave change from post-mortem 7 moves into the source (`cds2.rs` advisories,
  `constants.rs`). The binary patch step is gone, and the CI assertion now checks the built
  library for the current enclave and trust root.
- CI drops build_ffi.sh's C-side `-flto=full`: Xcode 16 clang bitcode is unreadable by the pinned
  nightly-2024-01-08 Rust (LLVM 17), which fails with "Invalid attribute group entry".
  Rust keeps fat LTO.
- `cargo test -p libsignal-protocol --lib sealed_sender` runs in CI, with a new test for the
  current encoding (ID 3 signer, byte UUID, a zero signature still rejected via both roots).

**Contact records.** Current primaries write `ContactRecord.aciBinary`/`pniBinary` (25/26) and
may leave the string `aci`/`pni` empty. 7.5 logged "Can't merge record with invalid identifiers:
hasAci? false hasPni? false" for every contact. `StorageServiceContact` now falls back to the
binary fields.

Still open: CDSI's post-quantum Noise handshake (`Noise_NKhfs_25519+Kyber1024`, required by the
current enclave; 0.42 speaks only `Noise_NK_25519`), so lookup by phone number still fails.

### Post-mortem 9: the "identified" websocket was anonymous, so nothing was received

On build 75, sealed-sender sends to a contact succeeded (`PUT v1/messages` 200 on the
unidentified socket). But every request on the *identified* socket returned 401
(`GET v1/profile/<self>`, `GET v2/keys/<self>/1` for the sync transcript), while the same calls
over REST succeeded, and incoming messages never arrived (endless `MessageProcessingTimeoutError`).
7.5 authenticates the websocket upgrade with `?login=&password=` query items. The current server
ignores those and opens the socket unauthenticated, so it never pushes the message queue.

Fix: `OWSChatConnection` sends `Authorization: Basic base64(login:password)` instead. Because
`URLSession` may drop `Authorization` from `httpAdditionalHeaders` (which is how
`SSKWebSocketNative` forwards headers), `OWSURLSession.webSocketTask` puts it on the task's own
`URLRequest`. The proxy caveat that made 7.5 avoid a URLRequest only matters for censorship
circumvention.

Follow-up (build 76 → 77): building the websocket task from a `URLRequest` (so the header sits on
the request) broke the socket. iOS 13 then does default server-trust evaluation without asking
the session delegate, so Signal's privately rooted chat certificate fails with -1202. Back to
`webSocketTask(with: URL)`. The Authorization header reaches the upgrade request through
`configuration.httpAdditionalHeaders`, which `SSKWebSocketNative` already fills from the request.

### Post-mortem 10: SPQR, or why current Signal discarded everything the iPhone sent

With the websocket authenticated, sends reached the server (200), but recipients never showed
them. The user's own Android showed "Chat session refreshed" in Note to Self, meaning it had
received the iPhone's message and failed to decrypt it. Current libsignal (`ratchet.rs`) creates
every session with the Sparse Post-Quantum Ratchet required:

    min_version: spqr::Version::V1, // Require that all clients speak SPQR

libsignal 0.42 predates SPQR, so its messages are rejected and it can't read theirs either.
That's also why the server demands the `spqr` capability at linking (post-mortem 6).

`port/libsignal/v0.42.0-port.patch` backports SPQR into 0.42, mirroring current libsignal
(SparsePostQuantumRatchet v1.7.0):

- **Handshake:** PQXDH expands 96 bytes instead of 64. HKDF output is prefix-stable, so root
  and chain keys are unchanged, and bytes 64..96 are the SPQR auth key. The initial state is
  built as current libsignal does: V1, min V1, A2B for the initiator and B2A for the recipient,
  max_jump unlimited for same-identity sessions. Pre-Kyber (v3) sessions get an empty state.
- **Wire and storage:** `SignalMessage.pq_ratchet` (5), covered by the existing MAC, and
  `SessionStructure.pq_ratchet_state` (15).
- **Keys:** each message's SPQR key is the HKDF salt for `WhisperMessageKeys`. Skipped message
  keys are stored as seeds (`MessageKey.seed`, 5), because their SPQR key only arrives with
  the late message. SPQR state is committed only after MAC check and decryption succeed.
- **Old sessions:** a v4 session without SPQR state reports `has_usable_sender_chain == false`
  (Swift `hasCurrentState`), so the app fetches a fresh bundle and builds an SPQR session.
- **Toolchain:** Rust 1.88 (spqr's MSRV) instead of nightly-2024-01-08. `time` is bumped to
  0.3.36 in CI because 0.3.34 doesn't compile on Rust 1.80 or newer. The 1 KB session-record
  size test is raised to 8 KB, since SPQR state is a few KB; current libsignal dropped the check.

Verification: workflow `libsignal-test` (Linux, ~5 min) runs 0.42's whole test suite with the
patch, then `port/libsignal/interop`. That program links the patched 0.42 and current libsignal
(pinned commit) into one binary. Each side starts a session to the other, for both a
same-account device and a contact, and they exchange 120 rounds with bursts and out-of-order
delivery. Current libsignal rejects any non-SPQR session, so passing proves SPQR is active.

Verified on build 78 (Dec 4): the identified socket connects without -1202, `PUT v1/messages`
over it returns 200, and the server pushes `PUT /api/v1/message` requests to it. The -1202
seen right after installing 78 came from build 76 still running.

### Post-mortem 11: messages arrive but "Invalid source.", plus `/v1/config` 404

With the socket authenticated (build 78), incoming envelopes reached the app and then every one
failed in `ValidatedIncomingEnvelope.validateSource` with "Invalid source.". The same cause
produced 744 "Missing serverGuid." asserts in `MessageProcessor.isDuplicateOf`. So Note to Self
from the phone, sync transcripts and delivery/read receipts were all dropped.
Current Signal-Server's `Envelope` reserves the old string fields `server_guid` (9),
`source_service_id` (11), `destination_service_id` (13) and `updated_pni` (15). It sends binary
`source_service_id` (19, service-id binary), `destination_service_id` (20), `server_guid` (21,
16-byte UUID) and `updated_pni` (22, 16-byte UUID) instead. 7.5's proto doesn't declare those,
so SwiftProtobuf keeps them in `unknownFields`.

Fix: the four accessors and `has*` checks of `SSKProtoEnvelope` (generated `SSKProto.swift`)
fall back to `PortCompat.envelopeBinaryField(_:of:as:)`, which reads the field from
`unknownFields` and returns the string form 7.5 used (service-id string via libsignal
`ServiceId.parseFrom(serviceIdBinary:)`, lowercase UUID, plain PNI UUID). `asBuilder()` copies
through the same accessors, so envelopes the decrypter rebuilds carry the string fields.
Persisted envelope bytes keep `unknownFields`, so retried envelopes parse the same way.

`/v1/config` is gone (404 on every launch). `GET /v2/config` returns
`{"config": {"name": "value"}}` with string values. `getRemoteConfig` now uses it and passes every
entry as `.value`. `RemoteConfigManager` turns a known is-enabled flag's `"true"`/`"false"` into a
Bool. `ios.clientExpiration` is skipped on purpose: it is the server's minimum version for
current iOS releases and would expire this 7.5-based port.

Verified on build 79: identified envelopes now process (no more "Invalid source." after the
update), and read-receipt, call-log and typing syncs from the Android arrive.

### Post-mortem 12: messages sent from the Android never appear on the iPhone (Dec 4)

Symptom: a message typed on the primary Android (to a contact, or Note to Self) didn't show
up on the iPhone. Replies from the contact did. The log showed every `sync [sentTranscript]`
failing with "Neither a group ID nor recipient address found!" / "Couldn't parse transcript."

Cause: the same move as the Envelope (post-mortem 11), inside the content. Current clients
put the recipient of `SyncMessage.Sent` in `destinationServiceIdBinary` (12) instead of the
string `destinationServiceId` (7). Current `SignalService.proto` has a binary twin for most
string ACI/service-id fields.

Fix: the generated accessors and `has*` checks fall back to the binary field, through
`PortCompat.binaryField(_:of:as:)`, the generic form of `envelopeBinaryField`:

| Message | string field | binary field |
|---|---|---|
| `SyncMessage.Sent` | destinationServiceId (7) | 12 |
| `Sent.UnidentifiedDeliveryStatus` | destinationServiceId (3) | 6 |
| `Sent.StoryMessageRecipient` | destinationServiceId (1) | 5 |
| `SyncMessage.Read` / `Viewed` / `ViewOnceOpen` | senderAci (3) | 4 |
| `SyncMessage.MessageRequestResponse` | threadAci (2) | 5 |
| `DataMessage.Quote` | authorAci (5) | 8 |
| `DataMessage.Reaction` | targetAuthorAci (4) | 6 |
| `DataMessage.StoryContext` | authorAci (1) | 3 |
| `Verified` | destinationAci (5) | 6 |
| `ContactDetails` | aci (9) | 13 |
| `BodyRange` | mentionAci (3) | 5 |

Not covered: the repeated `Blocked.acisBinary` (the block list also arrives through Storage
Service) and the newer sync types 7.5 doesn't know about (DeleteForMe and others).

Also: `GET /v1/devices` no longer sends `created` (it sends an encrypted `createdAtCiphertext`),
so decoding the device list failed on every refresh ("Unable to parse devices response.").
`created` is now optional and falls back to `lastSeen`.

Verified on build 80: messages sent from the Android, and Note to Self, appear on the iPhone.

### Post-mortem 13: calls fail at once, and attachment/story uploads fail (Dec 5)

Calls: every call (voice or video) failed before ringing with
`HTTP 404 ... /v1/accounts/turn`. The TURN relay endpoint moved to `GET /v2/calling/relays`,
which returns `{"relays": [{"username", "password", "urls", "urlsWithIps", "hostname", "ttl"}]}`.
`turnServerInfoRequest` now uses it, and `getTurnServerInfo` reads the first relay (falling back
to the top-level dictionary). Only the hostname `urls` are used; `urlsWithIps` (IP URLs with
`hostname` for TLS) is ignored.

Uploads: `GET /v4/attachments/form/upload` returned 400 for every attachment, including story
images. The server now requires `?uploadLength=<encrypted size>` (the form is capped at that
size). `allocAttachmentRequestV4` became `allocAttachmentRequestV4WithUploadLength:`, called with
`localMetadata.encryptedDataLength`.

### Post-mortem 14: no notification permission, and every update resprang the phone (Dec 5)

Signal showed its "turn on notifications" banner, but Settings > Signal had no Notifications
switch. The log said "User denied notification permission" without a prompt ever appearing.
`/var/mobile/Library/BulletinBoard/VersionedSectionInfo.plist` had no section for Signal.
Sileo, also a system app in `/Applications`, does have one. The difference is
`SBAppUsesLocalNotifications` in Sileo's Info.plist. `uicache -p` registers Signal as a system
app, and SpringBoard only creates a notification section for a system app that declares this
key. `patch_plist.py` now sets it on the app's Info.plist.

`postinst` ended with `killall -9 SpringBoard`. That resprang the phone on every update, which
locked it. Removed; `uicache -p` is enough for LaunchServices to see the new bundle.

Verified on the device (hand-patched build 81): the permission prompt appears and the log says
"User granted notification permission".

Warning for hand edits on the device: after changing anything in the bundle, re-sign with
`ldid -S<entitlements> -Iorg.whispersystems.signal Signal`. Without `-I`, ldid sets the signing
identifier to the file name (`Signal`). iOS then treats it as another app: a different data
container, CallKit failing every call with `com.apple.CallKit.error.requesttransaction` code 1
(unentitled), and no VoIP push token.

### Post-mortem 15: calls ring for a split second on the other phone, then show as missed (Dec 5)

After the TURN fix the offer and ICE candidates were sent fine (`/v2/calling/relays` 200), but
the callee's phone flashed the call and logged a missed call, and no answer or hangup ever came
back. The port uses RingRTC v2.39.2 (the Podfile's prebuild). Current RingRTC changed two
things that 2.39 depends on:

* v2.75 removed `ConnectionParametersV4.receive_video_codecs` (field 4, "legacy bidirectional
  codecs") in favour of `encode_only_video_codecs` (6) and `decode_only_video_codecs` (7).
  2.39 puts its codecs only in field 4, so a current client sees an offer with no video codecs
  and fails it. A current client's answer, likewise, has nothing in field 4.
* v2.59 removed the old RTP-data SSRCs (1001/2001). Accept, hangup and the other in-call
  messages travel on RTP data, and current clients only accept SSRC `0xD`. 2.39 already
  receives on `0xD` but sends on the old ones.

Fix: `port/ringrtc/v2.39.2-port.patch` adds fields 6/7 to `signaling.proto` and fills both with
our codec list. When field 4 is empty it reads the remote list from 7 (else 6). It sends RTP data
on `NEW_RTP_DATA_SSRC`. Only the Rust library changes. The build step "Rebuild libringrtc" builds
it for `aarch64-apple-ios` with the pinned toolchain and replaces the prebuilt
`Pods/SignalRingRTC/out/release/libringrtc/aarch64-apple-ios/libringrtc.a`. WebRTC stays prebuilt.
v2.49 also removed "unencrypted audio header" support (WebRTC side); not addressed unless the
audio fails once calls connect.

### Post-mortem 16: notifications say only "You may have new messages" (Dec 5)

With permission granted, pushes arrived, but the notification service extension's log showed
`GET /v1/messages` -> 404 and it finished with nothing. That text is the push's placeholder,
shown when the extension doesn't replace it. The REST message fetch was removed from the
server; messages are delivered only over the authenticated websocket. 7.5 already has the
websocket path for extensions (behind `FeatureFlags.deprecateREST`).
`OWSChatConnection.canAppUseSocketsToMakeRequests` now also returns true in the NSE. With the
websocket, `MessageFetcherJob.run()` only asks for the socket to open (`didReceivePush`), so
`NotificationService.fetchAndProcessMessages` now waits for
`messageFetcherJob.waitForFetchingComplete()` (socket open and the server's `queue/empty`)
before it waits for processing.
On the device this worked once the old extension process was killed (it outlives an update);
postinst now runs `killall SignalNSE`.

### Post-mortem 17: decrypted notifications not allowed; placeholder stays (Dec 5)

With messages decrypted, posting the real notification failed with `UNErrorDomain Code=1
"Notifications are not allowed for this application"`. As a system app (uicache -p),
SpringBoard checks an extension's notifications against the section named by its
`application-identifier` entitlement, and the NSE had `JB00000001.org.whispersystems.signal.SignalNSE`,
which has no section and no permission. `port/nse.entitlements` now uses the app's id,
`JB00000001.org.whispersystems.signal` (the code-signing identifier stays `...SignalNSE`).
Verified on the device by re-signing the NSE by hand: decrypted notifications appeared.

The push's own placeholder still appeared on top: 7.5 hides it by returning empty content,
which only works with Apple's notification-filtering entitlement (iOS 13.3+, not available
here). `NotificationService` now removes delivered notifications whose trigger is a
`UNPushNotificationTrigger` (Signal's own are local), 1 s and 3 s after completing, and again
when the next push arrives.

### Post-mortem 18: incoming voice calls never ring unless Signal is open (Dec 5)

Current Signal-Server sends no VoIP pushes (APNSender has only ALERT and BACKGROUND), and
before iOS 14.5 the NSE can't hand a call to CallKit (`reportNewIncomingVoIPPushPayload`).
The NSE consumes and acknowledges the offer, stores it with `CallMessageRelay` for the main
app, and stock 7.5 only processes that store when a VoIP push arrives, so the call was lost.
(Video calls "worked" only because Signal was in the foreground.)

- **Main app** (`PushRegistrationManager`, PORT section): processes relayed call messages at
  launch and on the Darwin notification `org.whispersystems.signal.port.callrelay`, with early
  ring, so CallKit rings. It writes `port-app-state` (active/background) and, on the
  notification, `port-call-ack` into the app group.
- **NSE** (`NSECallMessageHandler`): on iOS < 14.5 posts that Darwin notification. Without the
  jailbreak daemon (`/usr/libexec/signalcallwaker` missing, e.g. a sideloaded ipa) it also posts
  an "Incoming call. Tap to answer." notification; opening Signal then rings.
- **Jailbreak daemon** `port/callwaker/callwaker.m` (built by CI into
  `Signal.app/PortHelpers/signalcallwaker`, installed by postinst to `/usr/libexec` with
  LaunchDaemon `com.justin.signalcallwaker`). On the notification: if Signal is in the
  foreground, nothing; if it's running and acks within 2 s (e.g. during a call), nothing;
  otherwise kills the suspended process and starts Signal in the background with
  `SBSLaunchApplicationWithIdentifier(..., suspended)`. Log:
  `/var/mobile/Library/Logs/signalcallwaker.log`.

**Device test of build 84 (Dec 5):** the waker started Signal in the background for each call
offer and Signal reported the call to CallKit, but no call screen appeared; still being
investigated. Corrections since:

- The placeholder notification has the fixed id `incoming-message` (Signal-Server's
  `apns-collapse-id`), and SpringBoard delivers it only after the NSE completes, when the NSE is
  already suspended, so removing it from the NSE never worked. The NSE now posts the Darwin
  notification `org.whispersystems.signal.port.nsedone` before completing, and the daemon removes
  the push's notification 0.7 s and 2.5 s later through
  `-[UNUserNotificationCenter initWithBundleIdentifier:]` (private; entitlement
  `com.apple.private.usernotifications.bundle-identifiers`). Verified on the device with
  `signalcallwaker --remove-placeholder`.
- The NSE sandbox hides `/usr/libexec`, so the "no daemon" check always fired and posted the
  "Incoming call. Tap to answer." notification on the jailbroken phone too. The daemon now
  writes `port-callwaker-installed` into the app group and the NSE checks for that.
- On iOS 13, 7.5 routes incoming *video* calls to the in-app call screen (not CallKit), which
  shows only an "Incoming video call" notification unless Signal is open. The port always uses
  CallKit (`SignalCall.incomingIndividualCall`), as 7.5 does on iOS 14+.
- postinst removes `/usr/libexec/signalcallwaker` before copying: overwriting a running
  binary in place keeps the kernel's cached code signature and the new one is killed (`Killed: 9`).
- `.github/workflows/callwaker.yml` builds only the daemon (about 2 minutes) for device testing.
