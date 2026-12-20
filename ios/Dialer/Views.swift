import SwiftUI
import UIKit

@main
struct DialerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(model)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("Connection") {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(m.connected ? Color.green : (m.paired ? Color.orange : Color.gray))
                            .frame(width: 10, height: 10)
                        Text(m.status)
                    }
                }

                if m.connected {
                    Section("SIM phone") {
                        if let b = m.battery {
                            LabeledContent("Battery", value: "\(b)%" + (m.charging ? " · charging" : ""))
                        }
                        ForEach(m.signal) { s in
                            LabeledContent(simName(s), value: bars(s.bars))
                        }
                        LabeledContent("Call", value: m.callText)
                    }
                }

                Section {
                    if !m.paired {
                        Button("Pair with SIM phone") { m.startPairing() }
                    } else {
                        if !m.connected {
                            Button("Connect now") { m.reconnect() }
                        }
                        Button("Forget SIM phone", role: .destructive) { m.forget() }
                    }
                    NavigationLink("Log") { LogView() }
                } footer: {
                    Text(m.paired
                         ? "Keep Dialer running on the SIM phone and Bluetooth on here. Calls and texts come in later versions."
                         : "On the SIM phone open Dialer and tap Pair. Then tap Pair with SIM phone here. iOS asks to pair over Bluetooth first, then both phones show the same 6-digit code.")
                }

                Section {
                } footer: {
                    Text(AppModel.version).frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Dialer")
            .alert("Pairing code", isPresented: Binding(get: { m.pairCode != nil }, set: { _ in })) {
                Button("Codes match") { m.confirmPair(true) }
                Button("Cancel", role: .cancel) { m.confirmPair(false) }
            } message: {
                Text("Does the SIM phone show \(m.pairCode ?? "")?\nConfirm on both phones.")
            }
        }
    }

    private func simName(_ s: SimSignal) -> String {
        "SIM \(s.slot + 1)" + (s.carrier.isEmpty ? "" : " · \(s.carrier)")
    }

    private func bars(_ n: Int) -> String {
        let n = max(0, min(4, n))
        return String(repeating: "▮", count: n) + String(repeating: "▯", count: 4 - n)
    }
}

struct LogView: View {
    @EnvironmentObject var m: AppModel

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        List(m.logLines.reversed()) { line in
            VStack(alignment: .leading, spacing: 2) {
                Text(LogView.fmt.string(from: line.time)).font(.caption2).foregroundStyle(.secondary)
                Text(line.text).font(.footnote.monospaced())
            }
        }
        .navigationTitle("Log")
        .toolbar {
            Button("Copy") {
                UIPasteboard.general.string = m.logLines
                    .map { "\(LogView.fmt.string(from: $0.time)) \($0.text)" }
                    .joined(separator: "\n") + "\n" + AppModel.version
            }
        }
    }
}
