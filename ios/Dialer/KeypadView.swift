import SwiftUI
import UIKit

struct PadKey: Identifiable {
    let digit: Character
    let letters: String
    var id: Character { digit }
}

let keypadKeys: [PadKey] = [
    PadKey(digit: "1", letters: ""), PadKey(digit: "2", letters: "ABC"), PadKey(digit: "3", letters: "DEF"),
    PadKey(digit: "4", letters: "GHI"), PadKey(digit: "5", letters: "JKL"), PadKey(digit: "6", letters: "MNO"),
    PadKey(digit: "7", letters: "PQRS"), PadKey(digit: "8", letters: "TUV"), PadKey(digit: "9", letters: "WXYZ"),
    PadKey(digit: "*", letters: ""), PadKey(digit: "0", letters: "+"), PadKey(digit: "#", letters: ""),
]

/// One round keypad button in the iPhone style.
struct KeyButton: View {
    let digit: Character
    let letters: String
    var dark = false
    let tap: (Character) -> Void
    var longPress: ((Character) -> Void)? = nil

    var body: some View {
        VStack(spacing: -2) {
            Text(String(digit))
                .font(.system(size: digit == "*" ? 44 : 36, weight: .regular))
                .offset(y: digit == "*" ? 6 : 0)
            if !letters.isEmpty {
                Text(letters).font(.system(size: 10, weight: .bold)).kerning(2)
            }
        }
        .foregroundStyle(dark ? Color.white : Color.primary)
        .frame(width: 78, height: 78)
        .background(Circle().fill(dark ? Color.white.opacity(0.18) : Color(.systemGray5)))
        .contentShape(Circle())
        .onTapGesture { tap(digit) }
        .onLongPressGesture(minimumDuration: 0.5) { longPress?(digit) }
        .accessibilityLabel(String(digit))
        .accessibilityAddTraits(.isButton)
    }
}

struct KeypadView: View {
    @EnvironmentObject var m: AppModel
    @Binding var showSettings: Bool
    @State private var number = ""
    @State private var showMatches = false

    private func pick(_ c: ContactMatch) {
        number = c.number.filter { "0123456789+*#".contains($0) }
        showMatches = false
    }

    /// Name line under the number: the best match, and a way to see all of them.
    @ViewBuilder private var matchLine: some View {
        let name = number.isEmpty ? "" : m.displayName(number)
        if !name.isEmpty && name != number {
            Text(name).font(.subheadline).foregroundStyle(.blue)
        } else {
            let found = m.keypadMatches(number)
            HStack(spacing: 14) {
                if let best = found.first {
                    Button(best.name) { pick(best) }.lineLimit(1)
                        .contextMenu {
                            Button("Call", systemImage: "phone") { m.dial(best.number) }
                            Button("Message", systemImage: "message") { m.requestedThread = best.number }
                        }
                    if found.count > 1 { Button("\(found.count - 1) more") { showMatches = true }.fixedSize() }
                } else {
                    Text(" ")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 24)
            .sheet(isPresented: $showMatches) {
                NavigationStack {
                    List(Array(found.enumerated()), id: \.offset) { _, c in
                        Button { pick(c) } label: {
                            VStack(alignment: .leading) {
                                Text(c.name).foregroundStyle(Color.primary)
                                Text(c.number).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button { showMatches = false; m.dial(c.number) } label: { Label("Call", systemImage: "phone.fill") }.tint(.green)
                        }
                        .swipeActions(edge: .trailing) {
                            Button { showMatches = false; m.requestedThread = c.number } label: { Label("Message", systemImage: "message.fill") }.tint(.blue)
                        }
                    }
                    .navigationTitle("Contacts for \(number)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showMatches = false } } }
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer(minLength: 8)
                Text(number.isEmpty ? " " : number)
                    .font(.system(size: number.count > 12 ? 30 : 38, weight: .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 24)
                    .frame(height: 50)
                    .contextMenu {
                        Button("Paste", systemImage: "doc.on.clipboard") {
                            if let s = UIPasteboard.general.string { number = s.filter { "0123456789+*#".contains($0) } }
                        }
                        if !number.isEmpty {
                            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = number }
                        }
                    }
                matchLine
                Spacer(minLength: 8)

                LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 26), count: 3), spacing: 16) {
                    ForEach(keypadKeys) { k in
                        KeyButton(digit: k.digit, letters: k.letters, tap: press, longPress: { d in
                            if d == "0" && number.count < 40 { number.append("+") }   // long press doesn't also type 0
                        })
                    }
                }

                if m.simLabels.count > 1 {
                    Menu {
                        Picker("SIM", selection: $m.selectedSim) {
                            Text("SIM phone's default").tag(-1)
                            ForEach(m.simLabels.indices, id: \.self) { i in Text(m.simName(i)).tag(i) }
                        }
                    } label: {
                        Label(m.selectedSim >= 0 ? m.simName(m.selectedSim) : "Default SIM", systemImage: "simcard")
                            .font(.footnote.weight(.medium))
                    }
                    .padding(.top, 14)
                }

                HStack(spacing: 26) {
                    Color.clear.frame(width: 78, height: 78)
                    Button(action: call) {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.white)
                            .frame(width: 78, height: 78)
                            .background(Circle().fill(Color.green))
                    }
                    .accessibilityLabel(m.addingCall ? "Add call" : "Call")
                    Button {
                        number = String(number.dropLast())
                    } label: {
                        Image(systemName: "delete.left.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(Color(.systemGray2))
                            .frame(width: 78, height: 78)
                    }
                    .opacity(number.isEmpty ? 0 : 1)
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in number = "" })
                    .accessibilityLabel("Delete")
                }
                .padding(.top, 14)
                Spacer(minLength: 16)
            }
            .frame(maxWidth: .infinity)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SettingsButton(show: $showSettings) }
                if m.addingCall {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back to call") { m.addingCall = false; m.callMinimized = false }
                    }
                }
            }
        }
    }

    private func press(_ d: Character) {
        m.playKeyTone(d)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if number.count < 40 { number.append(d) }
    }

    private func call() {
        if number.isEmpty {
            number = m.lastDialed   // like the iPhone: first tap brings back the last number
            return
        }
        m.dial(number)
        number = ""
    }
}
