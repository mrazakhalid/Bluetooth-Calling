import SwiftUI
import UIKit

@main
struct DialerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            MainView().environmentObject(model)
        }
    }
}

enum Tab: Hashable { case calls, contacts, keypad, messages }

struct MainView: View {
    @EnvironmentObject var m: AppModel
    @State private var tab: Tab = .keypad
    @State private var showSettings = false
    @State private var messagePath: [String] = []

    var body: some View {
        TabView(selection: $tab) {
            CallsTab(showSettings: $showSettings)
                .tabItem { Label("Calls", systemImage: "clock.fill") }
                .tag(Tab.calls)
            ContactsTab(showSettings: $showSettings, openThread: { m.requestedThread = $0 })
                .tabItem { Label("Contacts", systemImage: "person.crop.circle.fill") }
                .tag(Tab.contacts)
            KeypadView(showSettings: $showSettings)
                .tabItem { Label("Keypad", systemImage: "circle.grid.3x3.fill") }
                .tag(Tab.keypad)
            MessagesTab(showSettings: $showSettings, path: $messagePath)
                .tabItem { Label("Messages", systemImage: "message.fill") }
                .badge(m.unreadTotal)
                .tag(Tab.messages)
        }
        .onChange(of: m.requestedThread) { _, number in
            guard let number else { return }
            m.requestedThread = nil
            m.pendingNumber = number
            m.callMinimized = m.inCall
            showSettings = false
            tab = .messages
            messagePath = [threadKey(number)]
        }
        .onChange(of: m.addingCall) { _, adding in if adding { tab = .keypad } }
        .safeAreaInset(edge: .top, spacing: 0) {
            if m.inCall && m.callMinimized {
                Button { m.callMinimized = false } label: {
                    HStack {
                        Image(systemName: "phone.fill")
                        Text("Touch to return to call")
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(m.callStatusText(at: ctx.date)).monospacedDigit()
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color.green)
                }
            } else if m.paired && !m.connected {
                Text(m.status)
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .padding(6)
                    .background(Color.orange.opacity(0.9))
                    .foregroundStyle(.white)
            }
        }
        .overlay(alignment: .top) {
            if let t = m.toast {
                Text(t)
                    .font(.subheadline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: m.toast)
        .fullScreenCover(isPresented: Binding(get: { m.showCallScreen }, set: { if !$0 { m.callMinimized = true } })) {
            CallScreen().environmentObject(m)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(m)
        }
        .alert("Pairing code", isPresented: Binding(get: { m.pairCode != nil }, set: { _ in })) {
            Button("Codes match") { m.confirmPair(true) }
            Button("Cancel", role: .cancel) { m.confirmPair(false) }
        } message: {
            Text("Does the SIM phone show \(m.pairCode ?? "")?\nConfirm on both phones.")
        }
        .onAppear {
            if !m.paired { showSettings = true }
            // Opened by tapping a text notification while the app wasn't running.
            if let n = m.requestedThread {
                m.requestedThread = nil
                m.pendingNumber = n
                tab = .messages
                messagePath = [threadKey(n)]
            }
        }
    }
}

/// Gear button that opens Settings, for each tab's toolbar.
struct SettingsButton: View {
    @Binding var show: Bool
    @EnvironmentObject var m: AppModel

    var body: some View {
        Button { show = true } label: {
            Image(systemName: m.connected ? "gearshape" : "exclamationmark.triangle")
                .foregroundStyle(m.connected ? Color.accentColor : Color.orange)
        }
        .accessibilityLabel("Settings")
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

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
                            LabeledContent(simName(s)) { SignalBars(bars: s.bars) }
                        }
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
                } footer: {
                    Text(m.paired
                         ? "Keep Dialer running on the SIM phone and Bluetooth on here. You talk through earbuds connected to the SIM phone. For keypad tones, mute and hold, turn on \"Enable call control\" on the SIM phone."
                         : "On the SIM phone open Dialer and tap Pair. Then tap Pair with SIM phone here. iOS asks to pair over Bluetooth first, then both phones show the same 6-digit code.")
                }

                Section {
                    NavigationLink("Additional settings") { AdditionalSettingsView() }
                } footer: {
                    Text(AppModel.version).frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func simName(_ s: SimSignal) -> String {
        "SIM \(s.slot + 1)" + (s.carrier.isEmpty ? "" : " · \(s.carrier)")
    }
}

/// Four slim rounded bars, like the ones in the status bar.
struct SignalBars: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<4, id: \.self) { i in
                Capsule()
                    .fill(i < bars ? Color.primary : Color.secondary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(5 + 3 * i))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Signal \(bars) of 4")
    }
}

struct AdditionalSettingsView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        List {
            if m.simLabels.count > 1 {
                Section("Call with") {
                    Picker("SIM", selection: $m.selectedSim) {
                        Text("SIM phone's default").tag(-1)
                        ForEach(m.simLabels.indices, id: \.self) { i in Text(m.simName(i)).tag(i) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }

            Section {
                if m.paired {
                    NavigationLink("Auto-reply") { AutoReplyView() }
                }
                if m.connected {
                    LabeledContent("Call control", value: m.companion ? "On" : "Off")
                }
                NavigationLink("Log") { LogView() }
            }
        }
        .navigationTitle("Additional settings")
        .navigationBarTitleDisplayMode(.inline)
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
