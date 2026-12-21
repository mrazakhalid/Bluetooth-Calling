import Foundation
import CoreBluetooth
import CryptoKit
import UIKit

enum BleIds {
    static let service = CBUUID(string: "7f3c9a53-4e1b-4d8a-9c6e-2b5f8d1a0e47")
    static let psm = CBUUID(string: CBUUIDL2CAPPSMCharacteristicString)
}

/// iPhone side of the link to the SIM phone: BLE discovery, L2CAP channel, pairing, authentication and
/// HMAC-signed session frames (docs/PROTOCOL.md). Everything runs on the main thread.
final class HostLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private enum Phase {
        case idle
        case hello
        case pairResp(P256.KeyAgreement.PrivateKey, Data)
        case confirm
        case authOk(Data, Data)
        case session
    }

    private unowned let model: AppModel
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var channel: CBL2CAPChannel?
    private var pipe: FramePipe?
    private var phase: Phase = .idle
    private var wanted = false
    /// Finding the service and opening the channel is in progress; don't start it twice.
    private var opening = false
    private var retry: DispatchWorkItem?
    private var pingTimer: Timer?

    private var hn = Data()
    private var sessionKey: Data?
    private var sendSeq: Int64 = 0
    private var recvSeq: Int64 = 0
    private var lastRx = Date()
    private var pingSentAt: Date?

    private var pendingKey: Data?
    private var hostOk = false
    private var userOk = false

    private static let pingEvery: TimeInterval = 15
    /// No answer to a ping within this time (counted only while the app is awake) = dead link.
    private static let pongTimeout: TimeInterval = 20

    init(model: AppModel) {
        self.model = model
        super.init()
        // Restoration ID: if iOS ends the app in the background, it relaunches it for Bluetooth events
        // (an incoming call or text) and hands back the connection.
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "dialer-central"])
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    /// Back on screen: check the link at once instead of waiting for the next ping.
    @objc private func appBecameActive() {
        if case .session = phase {
            pingSentAt = nil // a ping from before iOS paused the app proves nothing
            sendPing()
        } else {
            connectIfPossible()
        }
    }

    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first else { return }
        model.log("Bluetooth restored by iOS (\(p.state == .connected ? "connected" : "not connected"))")
        peripheral = p
        p.delegate = self
        if KeyStore.load() != nil { wanted = true }
    }

    private var savedId: UUID? {
        get { UserDefaults.standard.string(forKey: "peripheral").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "peripheral") }
    }

    // MARK: control

    func start() {
        wanted = true
        connectIfPossible()
    }

    func stop() {
        wanted = false
        retry?.cancel()
        central.stopScan()
        drop(nil)
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    func forget() {
        stop()
        savedId = nil
        peripheral = nil
    }

    func send(_ msg: [String: Any]) {
        guard case .session = phase, let key = sessionKey else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let body = String(data: data, encoding: .utf8) else { return }
        sendSeq += 1
        let mac = DCrypto.hmac(key, Data("C".utf8), Data(String(sendSeq).utf8), Data(body.utf8))
        sendRaw(["seq": sendSeq, "body": body, "mac": mac.b64])
    }

    /// The user's answer to "do the codes match?".
    func userConfirmed(_ ok: Bool) {
        guard case .confirm = phase else { return }
        if !ok { return abort(LinkError("Pairing cancelled")) }
        userOk = true
        model.setStatus("Waiting for you to confirm on the SIM phone…")
        finishPairingIfReady()
    }

    // MARK: Bluetooth

    private func connectIfPossible() {
        guard wanted, central.state == .poweredOn else { return }
        if let p = peripheral, p.state == .connected {
            // Bluetooth is up (e.g. restored by iOS) but the link isn't: open it again.
            if case .idle = phase, channel == nil, !opening {
                opening = true
                p.delegate = self
                p.discoverServices([BleIds.service])
            }
            return
        }
        if let p = peripheral, p.state == .connecting { return }
        if let id = savedId, let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            model.setStatus("Looking for the SIM phone…")
            connect(p)
        } else {
            model.setStatus("Searching for the SIM phone…")
            central.scanForPeripherals(withServices: [BleIds.service])
        }
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        central.connect(p)
    }

    private func scheduleRetry() {
        retry?.cancel()
        guard wanted else { return }
        let w = DispatchWorkItem { [weak self] in self?.connectIfPossible() }
        retry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: connectIfPossible()
        case .poweredOff: drop("Bluetooth is off")
        case .unauthorized: model.setStatus("Allow Bluetooth for Dialer in Settings")
        case .unsupported: model.setStatus("This device has no Bluetooth LE")
        default: break
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        c.stopScan()
        model.log("Found SIM phone (\(p.name ?? "no name"), signal \(RSSI) dBm)")
        connect(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        opening = true
        model.setStatus("Bluetooth connected, opening the link…")
        p.discoverServices([BleIds.service])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        model.log("Connect failed: \(error?.localizedDescription ?? "unknown")")
        scheduleRetry()
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        opening = false
        if case .idle = phase {
            model.log("Bluetooth disconnected")
        } else {
            drop("Disconnected" + (error.map { ": \($0.localizedDescription)" } ?? ""))
        }
        scheduleRetry()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == BleIds.service }) else {
            return linkFailed(p, "Dialer isn't running on the SIM phone")
        }
        p.discoverCharacteristics([BleIds.psm], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let ch = s.characteristics?.first(where: { $0.uuid == BleIds.psm }) else {
            return linkFailed(p, "The SIM phone needs iPhone Dialer 0.1 or newer")
        }
        // Encrypted read: the first time, iOS shows its Bluetooth pairing prompt here.
        p.readValue(for: ch)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        if let error { return linkFailed(p, "Bluetooth pairing needed: \(error.localizedDescription)") }
        guard let v = ch.value, v.count >= 2 else { return linkFailed(p, "Bad reply from the SIM phone") }
        let b = [UInt8](v)
        let psm = CBL2CAPPSM(UInt16(b[0]) | (UInt16(b[1]) << 8))
        model.log("Opening channel \(psm)")
        p.openL2CAPChannel(psm)
    }

    func peripheral(_ p: CBPeripheral, didOpen ch: CBL2CAPChannel?, error: Error?) {
        opening = false
        guard let ch, error == nil else {
            return linkFailed(p, "Channel failed: \(error?.localizedDescription ?? "unknown")")
        }
        savedId = p.identifier
        channel = ch
        resetSession()
        phase = .hello
        model.setStatus("Checking pairing…")
        let pipe = FramePipe(input: ch.inputStream, output: ch.outputStream,
                             onFrame: { [weak self] f in DispatchQueue.main.async { self?.onFrame(f) } },
                             onClose: { [weak self] r in DispatchQueue.main.async { self?.pipeClosed(r) } })
        self.pipe = pipe
        pipe.start()
    }

    private func linkFailed(_ p: CBPeripheral, _ msg: String) {
        model.setStatus(msg)
        model.log(msg)
        central.cancelPeripheralConnection(p)
    }

    // MARK: protocol

    private func resetSession() {
        hn = Data(); sessionKey = nil; sendSeq = 0; recvSeq = 0; pingSentAt = nil
        pendingKey = nil; hostOk = false; userOk = false
        lastRx = Date()
    }

    private func sendRaw(_ obj: [String: Any]) {
        do { try pipe?.send(obj) } catch { model.log("Send failed: \(error.localizedDescription)") }
    }

    private func onFrame(_ m: [String: Any]) {
        lastRx = Date()
        pingSentAt = nil
        let t = m["t"] as? String ?? ""
        do {
            switch phase {
            case .idle:
                return
            case .hello:
                guard t == "hello", let n = try? unb64(m["nonce"]), n.count == 16 else {
                    throw LinkError("This device isn't a Dialer SIM phone")
                }
                hn = n
                if let key = KeyStore.load() {
                    sendAuth(key)
                } else if model.pairingWanted {
                    let priv = P256.KeyAgreement.PrivateKey()
                    let pub = priv.publicKey.derRepresentation
                    sendRaw(["t": "pair_req", "pub": pub.b64, "name": UIDevice.current.name])
                    phase = .pairResp(priv, pub)
                    model.setStatus("Pairing… make sure Pair is on in Dialer on the SIM phone")
                } else {
                    throw LinkError("Not paired yet. Tap Pair with SIM phone.")
                }
            case .pairResp(let priv, let ctrlPub):
                if t == "error" { throw LinkError(reasonText(m)) }
                guard t == "pair_resp" else { throw LinkError("Unexpected reply from the SIM phone") }
                let hostPub = try unb64(m["pub"])
                let peer = try P256.KeyAgreement.PublicKey(derRepresentation: hostPub)
                let secret = try priv.sharedSecretFromKeyAgreement(with: peer).withUnsafeBytes { Data($0) }
                pendingKey = DCrypto.pairingKey(secret: secret, hostPub: hostPub, ctrlPub: ctrlPub)
                phase = .confirm
                model.askPairing(code: DCrypto.pairingCode(secret: secret, hostPub: hostPub, ctrlPub: ctrlPub))
            case .confirm:
                if t == "error" { throw LinkError(reasonText(m)) }
                guard t == "pair_ok" else { throw LinkError("Unexpected reply from the SIM phone") }
                hostOk = true
                finishPairingIfReady()
            case .authOk(let key, let cn):
                if t == "error" { throw LinkError(reasonText(m)) }
                guard t == "auth_ok", let mac = try? unb64(m["mac"]),
                      DCrypto.same(mac, DCrypto.hmac(key, Data("H".utf8), hn, cn)) else {
                    throw LinkError("The SIM phone failed the security check")
                }
                sessionKey = DCrypto.hmac(key, Data("S".utf8), hn, cn)
                phase = .session
                onConnected()
            case .session:
                try receive(m)
            }
        } catch let e as LinkError {
            abort(e)
        } catch {
            abort(LinkError("Link error: \(error.localizedDescription)", retry: true))
        }
    }

    private func sendAuth(_ key: Data) {
        let cn = DCrypto.random(16)
        sendRaw(["t": "auth", "nonce": cn.b64, "mac": DCrypto.hmac(key, Data("C".utf8), hn, cn).b64])
        phase = .authOk(key, cn)
    }

    private func finishPairingIfReady() {
        guard hostOk, userOk, let key = pendingKey else { return }
        KeyStore.save(key)
        model.pairingDone()
        model.log("Paired with the SIM phone")
        sendAuth(key)
    }

    private func receive(_ m: [String: Any]) throws {
        guard let key = sessionKey, let seqN = m["seq"] as? NSNumber, let body = m["body"] as? String,
              let mac = try? unb64(m["mac"]) else { throw LinkError("Bad frame", retry: true) }
        let seq = seqN.int64Value
        guard seq > recvSeq else { throw LinkError("Replayed frame", retry: true) }
        guard DCrypto.same(mac, DCrypto.hmac(key, Data("H".utf8), Data(String(seq).utf8), Data(body.utf8))) else {
            throw LinkError("Bad signature", retry: true)
        }
        recvSeq = seq
        guard let msg = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            throw LinkError("Bad message", retry: true)
        }
        model.handle(msg)
    }

    private func onConnected() {
        model.connectedChanged(true)
        model.setStatus("Connected to the SIM phone")
        model.log("Secure link ready")
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: HostLink.pingEvery, repeats: true) { [weak self] _ in
            self?.sendPing()
        }
    }

    /// iOS pauses the app in the background, so timers stop and silence there means nothing.
    /// Only a ping sent while awake and left unanswered counts as a dead link.
    private func sendPing() {
        guard case .session = phase else { return }
        if let sent = pingSentAt, Date().timeIntervalSince(sent) > HostLink.pongTimeout,
           UIApplication.shared.applicationState == .active {
            return abort(LinkError("The SIM phone stopped answering", retry: true))
        }
        if pingSentAt == nil { pingSentAt = Date() }
        send(["t": "ping"])
    }

    private func reasonText(_ m: [String: Any]) -> String {
        switch m["reason"] as? String ?? "" {
        case "pairing_off": return "Pairing is off on the SIM phone. Tap Pair in Dialer there, then try again."
        case "pair_rejected": return "The SIM phone declined the pairing."
        case "not_paired", "auth_failed":
            return "The SIM phone doesn't know this iPhone (maybe it was paired with another phone). Forget and pair again."
        case let r: return "The SIM phone refused: \(r)"
        }
    }

    // MARK: teardown

    private func pipeClosed(_ reason: String) {
        if case .idle = phase { return }
        abort(LinkError(reason, retry: true))
    }

    /// Ends this connection. Pairing problems wait for the user; connection problems retry.
    private func abort(_ e: LinkError) {
        model.log(e.message)
        if !e.retry { wanted = false }
        drop(e.message)
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    private func drop(_ status: String?) {
        pingTimer?.invalidate()
        pingTimer = nil
        opening = false
        pipe?.close()
        pipe = nil
        channel = nil
        phase = .idle
        resetSession()
        model.connectedChanged(false)
        model.cancelPairingPrompt()
        if let status { model.setStatus(status) }
    }
}
