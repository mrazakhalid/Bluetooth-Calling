# Dialer link protocol

How a controller (Samsung over classic Bluetooth, or iPhone over BLE) talks to the SIM phone (host).
Source of truth: `SecureChannel.kt`, `Crypto.kt`, `HostService.kt`, `HostExtras.kt`, `BleHost.kt`.

## 1. Transports

| Controller | Transport | How to connect |
|---|---|---|
| Android | Classic RFCOMM, secure (bonded, encrypted) | SDP service UUID `7f3c9a52-4e1b-4d8a-9c6e-2b5f8d1a0e47`, name `BTCallRelay` |
| iPhone | BLE L2CAP connection-oriented channel, secure (LE pairing, encrypted, MITM-protected) | see below |

BLE (host Dialer 10.1+, Android build 18+):
1. Scan for service UUID `7f3c9a53-4e1b-4d8a-9c6e-2b5f8d1a0e47` (connectable advertising, no name in the packet).
2. Connect and read characteristic `ABDD3056-28FA-441D-A470-55A75A52553A` (Apple's standard L2CAP PSM UUID) in that service.
   It needs an encrypted, MITM-protected link, so the **first read makes iOS show its Bluetooth pairing prompt** (accept on both phones).
   Value: PSM as **uint16 little-endian**.
3. `openL2CAPChannel(psm)`. The channel's input/output streams carry the same bytes as RFCOMM.

On BLE the host does not check the controller's address (iOS addresses rotate); the paired key is what proves identity.
The host keeps **one** paired controller: pairing an iPhone replaces the Samsung, and the other way round.

## 2. Framing

Every frame: **4-byte big-endian length** `n` (1..65536), then `n` bytes of **UTF-8 JSON**.
All binary values inside JSON are **standard Base64 without line breaks**.

## 3. Handshake

Host speaks first:

```
H → C  {"t":"hello","v":1,"nonce":b64(hn)}            hn = 16 random bytes
```

### 3a. Pairing (controller has no stored key)
Host must be in pairing mode (user tapped "Pair" on the SIM phone), else it replies `{"t":"error","reason":"pairing_off"}`.

```
C → H  {"t":"pair_req","pub":b64(ctrlPub),"name":"<device name>"}
H → C  {"t":"pair_resp","pub":b64(hostPub)}
        both screens show the 6-digit code; user confirms on BOTH phones
H → C  {"t":"pair_ok"}                                  (or error "pair_rejected")
```
- Keys: **EC P-256** (secp256r1). Public keys are **X.509 SubjectPublicKeyInfo DER** (Java `PublicKey.encoded`;
  iOS: `P256.KeyAgreement.PublicKey(derRepresentation:)` / `.derRepresentation`).
- `secret` = ECDH shared secret, raw 32-byte X coordinate (CryptoKit: `sharedSecret.withUnsafeBytes`).
- `key  = SHA256("BTCR-key-v1"  ‖ secret ‖ hostPub ‖ ctrlPub)`  → stored by both phones.
- `h    = SHA256("BTCR-code-v1" ‖ secret ‖ hostPub ‖ ctrlPub)`;
  `v = (bigEndianInt32(h[0..4]) & 0x7fffffff) % 1_000_000`; shown as `"%03d %03d"` (e.g. `"042 917"`).

### 3b. Authentication (every connection, right after pairing too)
```
C → H  {"t":"auth","nonce":b64(cn),"mac":b64(HMAC(key, "C" ‖ hn ‖ cn))}     cn = 16 random bytes
H → C  {"t":"auth_ok","mac":b64(HMAC(key, "H" ‖ hn ‖ cn))}
        session = HMAC(key, "S" ‖ hn ‖ cn)
```
HMAC = HMAC-SHA256. `‖` = byte concatenation. Errors: `{"t":"error","reason":...}` with
`not_paired`, `auth_failed`, `pairing_off`, `pair_rejected`, `unexpected`. A handshake not finished in 120 s is dropped.

## 4. Session frames

```
{"seq":N,"body":"<JSON text>","mac":b64(HMAC(session, dir ‖ ascii(N) ‖ utf8(body)))}
```
- `dir` = `"C"` for frames the controller sends, `"H"` for frames the host sends.
- `N` starts at 1 per direction per connection and must strictly increase; `ascii(N)` is the decimal string.
- Wrong MAC or non-increasing seq → the receiver drops the connection.
- `body` is a JSON object with a type field `t` (below).
- An incoming call arrives as two `call_state` ringing messages: first with a null `number`, then with the number a few ms later. Controllers must update the ringing call, not ring again or ignore the second one.
- Keepalive: controller sends `ping` every 15 s. On RFCOMM either side treats 45 s of silence as dead.
  On BLE the host never drops a quiet link (iOS pauses the app in the background; Bluetooth reports a real loss),
  and the iPhone only counts an unanswered ping (20 s) while the app is on screen.

## 5. Controller → host

| t | Fields | Effect |
|---|---|---|
| `ping` | | host replies `pong` |
| `status` | | host re-sends `sims` and `call_state` |
| `status_req` | | host re-sends `phone_status` |
| `dial` | `number`, `sim` (index in `sims`, -1 = default), `add` (bool, add a 2nd call) | place a call; `result` |
| `answer` | | answer ringing call; `result` |
| `end` | | end/decline current call; `result` |
| `mute` / `speaker` / `bt` | `on` | audio route; `result` + `audio_state` |
| `dtmf` | `digit` (one char) | keypad tone (needs call control) |
| `hold` | `on` | hold/resume (needs call control) |
| `merge` / `swap` | | conference / swap (needs call control) |
| `sms_send` | `id` (controller's id), `to`, `body`, `sim` | send SMS, always on SIM 2 (`sim` is ignored since 10.9; fails if SIM 2 is off); `sms_status` |
| `sms_ack` | `id` | controller stored an incoming SMS; host drops it from its outbox |
| `sms_history_req` | `limit` (1..3000, default 1500) | `sms_history` chunks |
| `calls_req` | | `calls` |
| `autoreply` | `on`, `text`, `calls`, `sms`, `sim` | set auto-reply; `autoreply_state` |
| `hotspot` | `on` | hotspot (usually refused on Android 16) |

## 6. Host → controller

Sent right after a connection: `sims`, `call_state`, queued `sms_in`, `hotspot_state`, `calls`, `audio_state`, `phone_status`, `autoreply_state`.

| t | Fields |
|---|---|
| `pong` | |
| `result` | `ok`, `msg` (text to show the user) |
| `sims` | `list`: `[{id, label}]` (index = `sim` value for dial/SMS) |
| `call_state` | `state`: `idle` / `ringing` / `offhook`; `number` (or null); `since` (ms) |
| `audio_state` | `companion` (call control on), `muted`, `speaker`, `bt`, `btAvailable`, `calls`: `[{number, sim, connectTime, state (active/holding/dialing/ringing/other), conference}]` |
| `missed` | `number` (or null), `time` |
| `sms_in` | `id`, `from`, `body`, `time` (controller must reply `sms_ack`) |
| `sms_status` | `id`, `status`: `sent` / `failed` |
| `sms_auto` | `number`, `body`, `time` (an auto-reply the host sent) |
| `sms_history` | `list`: `[{id, number, body, time, in}]`, `done`, `total` (last chunk) |
| `calls` | `list`: `[{number, type (CallLog type: 1 in, 2 out, 3 missed, 5 rejected…), date, dur, name}]` |
| `phone_status` | `battery` (0–100 or -1), `charging`, `sims`: `[{slot, carrier, bars 0–4}]` |
| `autoreply_state` | `on`, `text`, `calls`, `sms`, `sim` |
| `hotspot_state` | `on`, `allowed` |

Times are Unix milliseconds.
