import Foundation
import SwiftUI

struct SimSignal: Identifiable {
    let slot: Int
    let carrier: String
    let bars: Int
    var id: Int { slot }
}

struct LogLine: Identifiable {
    let id = UUID()
    let time: Date
    let text: String
}

/// App state shown by the screens. Only touched on the main thread.
final class AppModel: ObservableObject {
    @Published var status = "Not paired"
    @Published var connected = false
    @Published var paired = KeyStore.load() != nil
    @Published var pairCode: String?
    @Published var battery: Int?
    @Published var charging = false
    @Published var signal: [SimSignal] = []
    @Published var simLabels: [String] = []
    @Published var callState = "idle"
    @Published var callNumber: String?
    @Published var lastResult: String?
    @Published var logLines: [LogLine] = []

    /// true after the user taps Pair: the link may start a new pairing.
    var pairingWanted = false
    private(set) var link: HostLink!

    static let version: String = {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "iPhone Dialer \(v) (\(b))"
    }()

    init() {
        link = HostLink(model: self)
        if paired {
            status = "Connecting…"
            link.start()
        }
    }

    // MARK: user actions

    func startPairing() {
        pairingWanted = true
        log("Pairing started")
        link.start()
    }

    func reconnect() {
        link.start()
    }

    func forget() {
        link.forget()
        KeyStore.delete()
        pairingWanted = false
        paired = false
        battery = nil
        signal = []
        simLabels = []
        status = "Not paired"
        log("Forgot the SIM phone")
    }

    func confirmPair(_ ok: Bool) {
        pairCode = nil
        link.userConfirmed(ok)
    }

    // MARK: from the link

    func setStatus(_ s: String) { status = s }

    func connectedChanged(_ on: Bool) { connected = on }

    func askPairing(code: String) {
        status = "Check the code on both phones"
        pairCode = code
    }

    func cancelPairingPrompt() { pairCode = nil }

    func pairingDone() {
        pairingWanted = false
        paired = true
    }

    func log(_ s: String) {
        logLines.append(LogLine(time: Date(), text: s))
        if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
    }

    func handle(_ m: [String: Any]) {
        let t = m["t"] as? String ?? ""
        switch t {
        case "pong":
            break
        case "phone_status":
            let b = m["battery"] as? Int ?? -1
            battery = b >= 0 ? b : nil
            charging = m["charging"] as? Bool ?? false
            signal = (m["sims"] as? [[String: Any]] ?? []).map {
                SimSignal(slot: $0["slot"] as? Int ?? 0, carrier: $0["carrier"] as? String ?? "", bars: $0["bars"] as? Int ?? 0)
            }
        case "sims":
            simLabels = (m["list"] as? [[String: Any]] ?? []).map { $0["label"] as? String ?? "SIM" }
        case "call_state":
            callState = m["state"] as? String ?? "idle"
            callNumber = m["number"] as? String
            log("Call: \(callState) \(callNumber ?? "")")
        case "result":
            lastResult = m["msg"] as? String
            log("SIM phone: \(lastResult ?? "")")
        case "missed":
            log("Missed call from \(m["number"] as? String ?? "unknown number")")
        default:
            // Messages, call log etc. arrive here too; they get their screens in later phases.
            // sms_in is deliberately not acknowledged yet, so the SIM phone keeps those texts.
            log("Received \(t)")
        }
    }

    var callText: String {
        switch callState {
        case "ringing": return "Ringing: \(callNumber ?? "unknown")"
        case "offhook": return "In a call" + (callNumber.map { ": \($0)" } ?? "")
        default: return "No call"
        }
    }
}
