import SwiftUI

/// Full-screen call view styled after the iPhone's own call screen.
struct CallScreen: View {
    @EnvironmentObject var m: AppModel
    @State private var keypad = false
    @State private var tones = ""
    @State private var more = false
    @State private var replies = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.32, green: 0.27, blue: 0.22), Color(red: 0.12, green: 0.12, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(statusLine(ctx.date))
                                .font(.title3)
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        Text(keypad && !tones.isEmpty ? tones : m.displayName(m.callNumber))
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        if !keypad, m.displayName(m.callNumber) != (m.callNumber ?? ""), let n = m.callNumber {
                            Text(n).font(.subheadline).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    Spacer()
                    Button { m.callMinimized = true } label: {
                        Image(systemName: "chevron.down")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(.white.opacity(0.15)))
                    }
                    .accessibilityLabel("Minimise call")
                }
                .padding(.horizontal, 28)
                .padding(.top, 24)

                if m.liveCalls.count > 1 && !keypad {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(m.liveCalls) { c in
                            HStack {
                                Text(m.displayName(c.number))
                                Spacer()
                                Text(c.state == "holding" ? "On hold" : c.state.capitalized)
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 20).fill(.white.opacity(0.1)))
                    .padding(.horizontal, 24)
                    .padding(.top, 24)
                }

                Spacer()

                if m.callState == "ringing" {
                    ringingButtons
                } else if keypad {
                    toneKeypad
                } else {
                    callButtons
                }
            }
            .padding(.bottom, 40)
        }
        .preferredColorScheme(.dark)
        .confirmationDialog("Call options", isPresented: $more) {
            Button("Add call") { m.addingCall = true; m.callMinimized = true }
            if m.companion {
                if m.liveCalls.contains(where: { $0.state == "holding" }) {
                    Button("Resume") { m.hold(false) }
                    if m.liveCalls.count > 1 { Button("Swap calls") { m.swap() } }
                } else {
                    Button("Hold") { m.hold(true) }
                }
                if m.liveCalls.count > 1 { Button("Merge calls") { m.merge() } }
            }
        } message: {
            if !m.companion { Text("Hold, merge and swap need \"Enable call control\" on the SIM phone.") }
        }
    }

    private func statusLine(_ now: Date) -> String {
        let base = m.callStatusText(at: now)
        if let sim = m.liveCalls.first(where: { $0.state != "holding" })?.sim, sim >= 0, m.simLabels.count > 1 {
            return "\(base) · \(m.simName(sim))"
        }
        return base
    }

    // MARK: button sets

    private var ringingButtons: some View {
        VStack(spacing: 36) {
        Button { replies = true } label: {
            VStack(spacing: 6) {
                Image(systemName: "message.fill").font(.title3)
                Text("Message").font(.footnote)
            }
            .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
        .confirmationDialog("Reply with a text and decline", isPresented: $replies) {
            ForEach(["Can't talk now. Call you later.", "I'm on my way.", "In a meeting, will call back.", "What's up?"], id: \.self) { r in
                Button(r) { m.quickReply(r) }
            }
        }
        HStack {
            VStack(spacing: 8) {
                RoundButton(icon: "phone.down.fill", fill: .red, size: 78) { m.end() }
                Text("Decline").font(.footnote).foregroundStyle(.white)
            }
            Spacer()
            VStack(spacing: 8) {
                RoundButton(icon: "phone.fill", fill: .green, size: 78) { m.answer() }
                Text("Accept").font(.footnote).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 48)
        }
    }

    private var callButtons: some View {
        VStack(spacing: 22) {
            HStack(spacing: 0) {
                CallOption(icon: m.speaker ? "speaker.wave.3.fill" : "speaker.wave.2.fill", label: "Speaker", on: m.speaker) {
                    m.setSpeaker(!m.speaker)
                }
                CallOption(icon: "airpodspro", label: "Earbuds", on: m.bt, enabled: m.btAvailable || m.bt || !m.companion) {
                    m.setBluetooth(!m.bt)
                }
                CallOption(icon: m.muted ? "mic.slash.fill" : "mic.slash", label: "Mute", on: m.muted) {
                    m.setMute(!m.muted)
                }
            }
            HStack(spacing: 0) {
                CallOption(icon: "ellipsis", label: "More", on: false) { more = true }
                VStack(spacing: 8) {
                    RoundButton(icon: "phone.down.fill", fill: .red, size: 78) { m.end() }
                    Text("End").font(.footnote).foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                CallOption(icon: "circle.grid.3x3.fill", label: "Keypad", on: false) { keypad = true; tones = "" }
            }
        }
        .padding(.horizontal, 24)
    }

    private var toneKeypad: some View {
        VStack(spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 26), count: 3), spacing: 14) {
                ForEach(keypadKeys) { k in
                    KeyButton(digit: k.digit, letters: k.letters, dark: true, tap: { d in
                        tones.append(d)
                        m.dtmf(d)
                    })
                }
            }
            HStack(spacing: 26) {
                Color.clear.frame(width: 78, height: 78)
                RoundButton(icon: "phone.down.fill", fill: .red, size: 78) { m.end() }
                Button("Hide") { keypad = false }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 78, height: 78)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct RoundButton: View {
    let icon: String
    let fill: Color
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.38))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(fill))
        }
    }
}

/// Glass round button with a label, like Speaker / Mute on the iPhone call screen.
struct CallOption: View {
    let icon: String
    let label: String
    let on: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 26))
                    .foregroundStyle(on ? Color.black : Color.white)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill(on ? Color.white : Color.white.opacity(0.18)))
                Text(label).font(.footnote).foregroundStyle(.white)
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .frame(maxWidth: .infinity)
    }
}
