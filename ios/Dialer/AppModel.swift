import Foundation
import SwiftUI
import AudioToolbox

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

/// One call on the SIM phone, from audio_state (needs "Enable call control" on the SIM phone).
struct LiveCall: Identifiable {
    let number: String
    let state: String          // active, holding, dialing, ringing, other
    let conference: Bool
    let sim: Int
    let connectTime: Date?
    let canHold: Bool
    let canMerge: Bool
    var id: String { number + state }
}

/// A row of the SIM phone's call log.
struct CallEntry: Identifiable {
    let number: String
    let type: Int              // CallLog: 1 incoming, 2 outgoing, 3 missed, 5 rejected, 6 blocked
    let date: Date
    let duration: Int
    let name: String
    var id: String { "\(number)-\(date.timeIntervalSince1970)" }
    var missed: Bool { type == 3 || type == 5 }
}

/// App state shown by the screens. Only touched on the main thread.
final class AppModel: ObservableObject {
    // connection
    @Published var status = "Not paired"
    @Published var connected = false
    @Published var paired = KeyStore.load() != nil
    @Published var pairCode: String?
    @Published var logLines: [LogLine] = []

    // SIM phone
    @Published var battery: Int?
    @Published var charging = false
    @Published var signal: [SimSignal] = []
    @Published var simLabels: [String] = []
    /// Texts always go out on SIM 2 (Onic), whichever SIM is picked for calls.
    static let textSim = 1
    @Published var selectedSim: Int = UserDefaults.standard.object(forKey: "sim") as? Int ?? -1 {
        didSet { UserDefaults.standard.set(selectedSim, forKey: "sim") }
    }

    // calls
    @Published var callState = "idle"          // idle, ringing, offhook
    @Published var callNumber: String?
    @Published var callSince = Date()
    @Published var answeredAt: Date?
    @Published var liveCalls: [LiveCall] = []
    @Published var muted = false
    @Published var speaker = false
    @Published var bt = false
    @Published var btAvailable = false
    @Published var companion = false
    @Published var callMinimized = false
    @Published var addingCall = false
    @Published var recents: [CallEntry] = []
    @Published var lastDialed = UserDefaults.standard.string(forKey: "lastDialed") ?? ""

    @Published var toast: String?

    // messages
    @Published var messages: [Msg] = MessageStore.load()
    var openThread: String?
    var pendingNumber: String?
    /// Set to a number to jump to its conversation in the Messages tab.
    @Published var requestedThread: String?

    // contacts, favourites, auto-reply
    @Published var people: [Person] = []
    var nameIndex: [String: String] = [:]
    @Published var favorites: [Favorite] = AppModel.loadFavorites()
    @Published var autoReply: [String: Any] = [:]
    private var lowBatteryWarned = false

    /// true after the user taps Pair: the link may start a new pairing.
    var pairingWanted = false
    private(set) var link: HostLink!
    private(set) var calls: CallManager!
    private var toastTimer: Timer?

    static let version: String = {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "Dialer \(v) (\(b))"
    }()

    init() {
        calls = CallManager(model: self)
        link = HostLink(model: self)
        Notifier.setUp(model: self)
        loadContacts()
        if paired {
            status = "Connecting…"
            link.start()
        }
    }

    // MARK: connection actions

    func startPairing() {
        pairingWanted = true
        log("Pairing started")
        link.start()
    }

    func reconnect() { link.start() }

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

    // MARK: call actions

    private func command(_ msg: [String: Any]) -> Bool {
        guard connected else {
            show("Not connected to the SIM phone")
            return false
        }
        link.send(msg)
        return true
    }

    func dial(_ raw: String, sim: Int? = nil) {
        let number = raw.filter { "0123456789+*#".contains($0) }
        guard !number.isEmpty else { return }
        var msg: [String: Any] = ["t": "dial", "number": number, "sim": sim ?? selectedSim]
        if callState != "idle" { msg["add"] = true }
        guard command(msg) else { return }
        lastDialed = number
        UserDefaults.standard.set(number, forKey: "lastDialed")
        addingCall = false
        callMinimized = false
        if callState == "idle" { callNumber = number; callSince = Date() }
    }

    func answer() { _ = command(["t": "answer"]) }
    func end() { _ = command(["t": "end"]) }
    func setMute(_ on: Bool) { if command(["t": "mute", "on": on]) { muted = on } }
    func setSpeaker(_ on: Bool) { if command(["t": "speaker", "on": on]) { speaker = on } }
    func setBluetooth(_ on: Bool) { if command(["t": "bt", "on": on]) { bt = on } }
    func hold(_ on: Bool) { _ = command(["t": "hold", "on": on]) }
    func merge() { _ = command(["t": "merge"]) }
    func swap() { _ = command(["t": "swap"]) }

    func dtmf(_ d: Character) {
        playKeyTone(d)
        _ = command(["t": "dtmf", "digit": String(d)])
    }

    func playKeyTone(_ d: Character) {
        let ids: [Character: SystemSoundID] = ["0": 1200, "1": 1201, "2": 1202, "3": 1203, "4": 1204, "5": 1205,
                                               "6": 1206, "7": 1207, "8": 1208, "9": 1209, "*": 1210, "#": 1211]
        if let s = ids[d] { AudioServicesPlaySystemSound(s) }
    }

    var inCall: Bool { callState != "idle" }
    var showCallScreen: Bool { inCall && !callMinimized }

    func simName(_ i: Int) -> String {
        let carrier = signal.first(where: { $0.slot == i })?.carrier ?? ""
        let label = i < simLabels.count ? simLabels[i] : ""
        let name = !carrier.isEmpty ? carrier : (!label.isEmpty ? label : "SIM \(i + 1)")
        return "\(name) (SIM \(i + 1))"
    }

    /// Contact name for a number, if known (iPhone contacts come in a later version; the SIM phone's call log names for now).
    func displayName(_ number: String?) -> String {
        guard let number, !number.isEmpty else { return "Unknown" }
        if let n = contactName(number) { return n }
        if let n = recents.first(where: { Self.sameNumber($0.number, number) && !$0.name.isEmpty })?.name { return n }
        return number
    }

    static func sameNumber(_ a: String, _ b: String) -> Bool {
        let da = a.filter(\.isNumber), db = b.filter(\.isNumber)
        guard da.count >= 7, db.count >= 7 else { return da == db }
        return da.suffix(10) == db.suffix(10)
    }

    // MARK: from the link

    func setStatus(_ s: String) { status = s }

    func connectedChanged(_ on: Bool) {
        connected = on
        if on { flushQueuedTexts() }
    }

    func setAutoReply(on: Bool, text: String, calls: Bool, sms: Bool) {
        let msg: [String: Any] = ["t": "autoreply", "on": on, "text": text, "calls": calls, "sms": sms, "sim": Self.textSim]
        if command(msg) { show(on ? "Auto-reply on" : "Auto-reply off") }
    }

    /// "Message" on an incoming call: text the caller and decline.
    func quickReply(_ text: String) {
        if let n = callNumber { sendText(to: n, body: text) }
        end()
    }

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

    func show(_ msg: String) {
        toast = msg
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in self?.toast = nil }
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
            if let b = battery, !charging, b <= 15, !lowBatteryWarned {
                lowBatteryWarned = true
                Notifier.lowBattery(b)
            } else if let b = battery, b > 20 || charging {
                lowBatteryWarned = false
            }
            signal = (m["sims"] as? [[String: Any]] ?? []).map {
                SimSignal(slot: $0["slot"] as? Int ?? 0, carrier: $0["carrier"] as? String ?? "", bars: $0["bars"] as? Int ?? 0)
            }
        case "sims":
            simLabels = (m["list"] as? [[String: Any]] ?? []).map { $0["label"] as? String ?? "SIM" }
            if selectedSim >= simLabels.count { selectedSim = -1 }
        case "call_state":
            onCallState(m)
        case "audio_state":
            onAudioState(m)
        case "calls":
            recents = (m["list"] as? [[String: Any]] ?? []).map {
                CallEntry(number: $0["number"] as? String ?? "", type: $0["type"] as? Int ?? 0,
                          date: Date(timeIntervalSince1970: Double($0["date"] as? Int64 ?? 0) / 1000),
                          duration: $0["dur"] as? Int ?? 0, name: $0["name"] as? String ?? "")
            }
        case "missed":
            let number = m["number"] as? String
            log("Missed call from \(number ?? "unknown number")")
            Notifier.missedCall(name: displayName(number), number: number)
        case "autoreply_state":
            autoReply = m
        case "result":
            let msg = m["msg"] as? String ?? ""
            log("SIM phone: \(msg)")
            // The call screen already shows mute, speaker and hold.
            let routine = m["ok"] as? Bool == true && callState == "offhook" && !callMinimized
            if !msg.isEmpty, !routine { show(msg) }
        default:
            if !handleText(t, m) { log("Received \(t)") }
        }
    }

    private func onCallState(_ m: [String: Any]) {
        let state = m["state"] as? String ?? "idle"
        let number = m["number"] as? String
        let prev = callState
        if state != prev {
            callMinimized = false
            if state == "idle" {
                answeredAt = nil
                liveCalls = []
                muted = false; speaker = false
                addingCall = false
            }
        }
        callState = state
        if let number, !number.isEmpty { callNumber = number } else if state == "idle" { callNumber = nil }
        // The SIM phone's own start time, so a reconnect mid-call keeps the timer right.
        if let ms = m["since"] as? Int64, ms > 0 {
            let d = Date(timeIntervalSince1970: Double(ms) / 1000)
            if d <= Date().addingTimeInterval(5) { callSince = d }
        } else if state != prev {
            callSince = Date()
        }
        log("Call: \(state) \(number ?? "")")
        calls.hostState(state, number: callNumber, name: displayName(callNumber))
    }

    private func onAudioState(_ m: [String: Any]) {
        muted = m["muted"] as? Bool ?? false
        speaker = m["speaker"] as? Bool ?? false
        bt = m["bt"] as? Bool ?? false
        btAvailable = m["btAvailable"] as? Bool ?? false
        companion = m["companion"] as? Bool ?? false
        liveCalls = (m["calls"] as? [[String: Any]] ?? []).map {
            let ct = $0["connectTime"] as? Int64 ?? 0
            return LiveCall(number: $0["number"] as? String ?? "", state: $0["state"] as? String ?? "other",
                            conference: $0["conference"] as? Bool ?? false, sim: $0["sim"] as? Int ?? -1,
                            connectTime: ct > 0 ? Date(timeIntervalSince1970: Double(ct) / 1000) : nil,
                            canHold: $0["canHold"] as? Bool ?? false, canMerge: $0["canMerge"] as? Bool ?? false)
        }
        if let first = liveCalls.compactMap(\.connectTime).min(), first <= Date().addingTimeInterval(5) {
            answeredAt = first
        } else if answeredAt == nil && liveCalls.contains(where: { $0.state == "active" }) {
            answeredAt = Date()
        }
        calls.setMuted(muted)
    }

    /// Text under the caller's name on the call screen.
    func callStatusText(at now: Date) -> String {
        switch callState {
        case "ringing": return "Incoming call"
        case "offhook":
            if liveCalls.contains(where: { $0.state == "dialing" }) && answeredAt == nil { return "Calling…" }
            if !liveCalls.isEmpty && liveCalls.allSatisfy({ $0.state == "holding" }) { return "On hold" }
            let start = companion ? (answeredAt ?? callSince) : callSince
            return Self.duration(now.timeIntervalSince(start))
        default: return "Call ended"
        }
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }
}
