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
- [ ] Get access to a **Mac with Xcode** (needed from Phase 2; Windows can't build iPhone apps).
- [ ] An iPhone to test on, and an **Apple ID**. The free account runs the app on your own iPhone for 7 days at a time; the **Apple Developer Program ($99/year)** is needed for TestFlight and the App Store.

### Phase 1: BLE on the Android SIM phone (Windows only, no Mac needed)
Android version 2.5.0. Nothing changes for the Samsung.
- Refactor `SecureChannel` to work on any input/output stream, not only a `BluetoothSocket`.
- Host: open a BLE L2CAP server (`listenUsingL2capChannel`) next to the existing RFCOMM server.
- Host: advertise a Dialer BLE service; a GATT characteristic returns the L2CAP PSM.
- New permission: `BLUETOOTH_ADVERTISE`.
- Write `docs/PROTOCOL.md`: frames, handshake, every command and event, so the iPhone app has a spec.
- Test: the Samsung keeps working as before; BLE checked with nRF Connect.

### Phase 2: iPhone app skeleton and pairing (Mac)
- Xcode project in `ios/` (iOS 17+).
- CoreBluetooth: scan for the Dialer service, read the PSM, open the L2CAP channel.
- Port `SecureChannel`/`Crypto`: framing, ECDH pairing with the 6-digit code, HMAC session, ping.
- Screen: connection status, SIM phone battery and signal.
- Done when the iPhone pairs with the Redmi and stays connected.

### Phase 3: Calls
- Keypad and dial (choose SIM 1/SIM 2), end call.
- In-call screen: timer, mute, speaker, earbuds, keypad tones, hold/merge/swap.
- Incoming call through CallKit: Answer, Decline, Silence, Message.
- Missed-call notification.

### Phase 4: Messages
- Conversation list, chat, send and receive SMS.
- Notifications with reply and OTP Copy.
- Auto-reply settings.

### Phase 5: Recents, Contacts and the rest
- Recents (call back, message), Contacts with favourites (iOS Contacts permission).
- Settings, low battery warning for the SIM phone, unpair.

### Phase 6: Background reliability and release
- `bluetooth-central` background mode, state restoration, reconnect after the iPhone restarts.
- Test a full day on battery; fix drops.
- TestFlight build, then App Store submission (or keep it on TestFlight if review refuses CallKit).
- README: iPhone setup.

## Risks
- **iOS background limits**: the link may drop when iOS suspends the app. CoreBluetooth background mode and state restoration help, but it won't be as solid as Android's foreground service.
- **App Store review** of CallKit for calls that aren't on the iPhone.
- **Cost and hardware**: Mac and $99/year developer account.
- **Sideloading** isn't an option in Pakistan; public users can only get it through the App Store or TestFlight.
