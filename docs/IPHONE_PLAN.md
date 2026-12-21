# Dialer for iPhone: plan

Goal: use an **iPhone as the main phone (controller)**, with the **Android SIM phone (host)** unchanged in its role.
An iPhone cannot be the SIM phone: iOS doesn't let apps place or answer calls or read and send SMS.

The Android 2.4.4 app is saved on the `android-2.4.4` branch (and tag `v2.4.4`). Fixes to the
Android-only version can go there; iPhone work happens on `main`.

## Key decisions

| Topic | Decision | Why |
|---|---|---|
| Link | **BLE L2CAP channel** (a byte stream), with the PSM published in a small GATT service | iOS apps can't use classic Bluetooth RFCOMM. L2CAP gives a stream like RFCOMM, so the existing length-prefixed JSON frames, pairing and HMAC carry over unchanged. Needs Android 10+ (host is minSdk 31) and iOS 11+. |
| Fallback | GATT write + notify characteristics, frames split into chunks | Only if L2CAP proves unreliable on the Redmi or in the iPhone's background mode. |
| Crypto | Same as Android: P-256 ECDH, SHA-256, HMAC-SHA256 | Apple's CryptoKit has all of them, so an iPhone can pair with the same 6-digit code flow. |
| iOS code | Swift + SwiftUI, in `ios/` in this repo | Android stays at the repo root so its build doesn't change. |
| Incoming calls | CallKit (native call screen) with a plain notification as fallback | Only way to ring like a real call on iOS. Risk: App Store review may reject it because the call audio isn't on the iPhone. |
| Android controller | Keeps using classic RFCOMM | Already works; the host listens on both RFCOMM and BLE. |

## Phases

### Phase 0: Prep ✅ partly done
- [x] Save Android 2.4.4 (`android-2.4.4` branch, `v2.4.4` tag and release).
- [x] Write this plan.
- [ ] An iPhone to test on, and a free **Apple ID**.
- No Mac: Swift is written here on Windows, **GitHub Actions** builds it on Apple's cloud Macs, and **Sideloadly** (Windows)
      installs it on the iPhone with the free Apple ID (reinstall every 7 days). The **Apple Developer Program ($99/year)**
      is only needed later for TestFlight and the App Store; GitHub Actions can upload there too. A rented cloud Mac is the backup
      if a bug needs Xcode's debugger.

### Phase 1: BLE on the Android SIM phone (Windows only, no Mac needed) ✅ built, not yet tested on the phone
Version **Dialer 10.1** (Android build 18, installed on the Redmi). Nothing changes for the Samsung.
Version naming: one app name, **Dialer**. 2.x is Android-only (2.4.4 saved on branch `android-2.4.4`); **10.x** (branch `iphone`) adds the iPhone link and installs as a normal update over 2.4.4.
- [x] `BleHost.kt`: secure BLE L2CAP server (`listenUsingL2capChannel`) next to the RFCOMM server; L2CAP sockets are
      `BluetoothSocket`s, so `SecureChannel` needed no rewrite.
- [x] Advertises the Dialer BLE service; Apple's standard PSM characteristic returns the L2CAP PSM (encrypted read → iOS pairing prompt).
- [x] BLE links skip the address check (iOS addresses rotate); the paired key still has to match.
- [x] New permission: `BLUETOOTH_ADVERTISE` (same "Nearby devices" group as before).
- [x] `docs/PROTOCOL.md`: transports, frames, handshake, every command and event.
- [ ] Test on the Redmi: Samsung still connects; "BLE: visible to iPhone" in the log; nRF Connect on any phone sees the service.

### Phase 2: iPhone app skeleton and pairing (built by GitHub Actions) ✅ built (Dialer 10.1), not yet tested on phones
Code in `ios/` on branch `iphone`. `.github/workflows/ios.yml` builds an unsigned `Dialer-10.1.ipa` (download from the Actions run, install with Sideloadly).
- Xcode project in `ios/` (iOS 17+), generated with XcodeGen in CI; GitHub Actions workflow that outputs an unsigned `.ipa`.
- In-app log screen (no Xcode debugger in this setup).
- CoreBluetooth: scan for the Dialer service, read the PSM, open the L2CAP channel.
- Port `SecureChannel`/`Crypto`: framing, ECDH pairing with the 6-digit code, HMAC session, ping.
- Screen: connection status, SIM phone battery and signal.
- Done when the iPhone pairs with the Redmi and stays connected.

### Phase 3: Calls ✅ built (Dialer 10.2), not yet tested on phones
- Keypad and dial (choose SIM 1/SIM 2), end call.
- In-call screen: timer, mute, speaker, earbuds, keypad tones, hold/merge/swap.
- Incoming call through CallKit (system ring screen, works locked): Answer, Decline; silence with the side button. In-app ring screen adds Message (quick replies, then decline).
- Missed-call notification.

### Phase 4: Messages ✅ built (Dialer 10.3), not yet tested on phones
- Conversation list, chat, send and receive SMS.
- Notifications with reply and OTP Copy.
- Auto-reply settings.

### Phase 5: Recents, Contacts and the rest ✅ built (Dialer 10.3), not yet tested on phones
- Recents (call back, message), Contacts with favourites (iOS Contacts permission).
- Settings (connection, SIM phone battery/signal, default SIM, auto-reply, log), low battery warning for the SIM phone, forget.
- Favourites are stored on the iPhone (star a number in a contact).

### Phase 6: Background reliability and release (background part built in 10.4, not tested on phones)
- [x] `bluetooth-central` background mode, state restoration, quiet links kept alive on both sides.
- [x] GitHub tests: iPhone crypto, OTP and framing checked against the Android code's output (`ios/tools/GenVectors.java`).
- Don't swipe Dialer away in the iPhone's app switcher: iOS then stops it completely until it is opened again. After an iPhone restart, open Dialer once.
- Test a full day on battery; fix drops.
- TestFlight build, then App Store submission (or keep it on TestFlight if review refuses CallKit).
- README: iPhone setup.

## Design reference
Apple's iPhone User Guide pictures are saved locally in `ios-reference/` (git-ignored, Apple's copyright):
Calls tab (favourites as big photo tiles, Recents list with a call button, bottom bar Calls / Contacts / Keypad + Search)
and the in-call screen (name and timer at top left, round glass buttons Speaker / FaceTime / Mute, More / End (red) / Keypad).
Incoming calls use CallKit, which draws the system's own incoming call screen.

## Risks
- **iOS background limits**: the link may drop when iOS suspends the app. CoreBluetooth background mode and state restoration help, but it won't be as solid as Android's foreground service.
- **App Store review** of CallKit for calls that aren't on the iPhone.
- **No debugger**: without a Mac, bugs are found through the in-app log and screenshots.
- **Call control (Phase 3)**: "Enable call control" links the controller's Bluetooth address as a companion watch; an iPhone's BLE address rotates, so this may need a different approach.
- **Cost**: $99/year developer account, only for public release.
- **Sideloading** isn't an option in Pakistan; public users can only get it through the App Store or TestFlight.
