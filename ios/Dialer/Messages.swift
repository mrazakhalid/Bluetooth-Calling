import Foundation
import SwiftUI
import UIKit

/// One text message, stored on this iPhone.
struct Msg: Codable, Identifiable, Equatable {
    let id: String
    let number: String
    let body: String
    let time: Date
    let incoming: Bool
    var read: Bool
    /// Outgoing only: queued (not yet given to the SIM phone), sending, sent, failed.
    var status: String

    var thread: String { threadKey(number) }
}

/// Same rule as the Android app: last 10 digits, so +92300… and 0300… are one conversation.
func threadKey(_ number: String) -> String {
    let digits = number.filter(\.isNumber)
    return digits.count >= 10 ? String(digits.suffix(10)) : number.lowercased()
}

struct ThreadSummary: Identifiable {
    let key: String
    let number: String
    let last: Msg
    let unread: Int
    var id: String { key }
}

/// Messages file in Application Support (not backed up to iCloud, stays on this iPhone).
enum MessageStore {
    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var u = dir.appendingPathComponent("messages.json")
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return u
    }

    static func load() -> [Msg] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Msg].self, from: d)) ?? []
    }

    static func save(_ list: [Msg]) {
        guard let d = try? JSONEncoder().encode(list) else { return }
        try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Finds one-time codes ("Your OTP is 482913", "code: 1234", "G-583920 is your…"). Same rules as Otp.kt.
enum Otp {
    private static let keyword = try! NSRegularExpression(pattern: "(?i)(otp|code|verif|pin\\b|password|passcode|one[- ]time|کوڈ|token)")
    private static let number = try! NSRegularExpression(pattern: "(?<![\\d+])(\\d{4,8})(?![\\d])")
    private static let dashed = try! NSRegularExpression(pattern: "(?<![\\d])(\\d{3})[- ](\\d{3})(?![\\d])")

    static func find(_ body: String) -> String? {
        let ns = body as NSString
        let all = NSRange(location: 0, length: ns.length)
        guard let k = keyword.firstMatch(in: body, range: all)?.range.location else { return nil }
        var best: (String, Int)?
        for m in number.matches(in: body, range: all) {
            let v = ns.substring(with: m.range(at: 1))
            let at = m.range.location
            let before = ns.substring(with: NSRange(location: max(0, at - 4), length: at - max(0, at - 4))).lowercased()
            if before.contains("rs") || before.contains("pkr") || before.contains("$") { continue }
            if v.count == 4, v.hasPrefix("20"), let y = Int(v), (2000...2099).contains(y) { continue }
            let dist = abs(at - k)
            if best == nil || dist < best!.1 { best = (v, dist) }
        }
        if let best { return best.0 }
        if let d = dashed.firstMatch(in: body, range: all) {
            return ns.substring(with: d.range(at: 1)) + ns.substring(with: d.range(at: 2))
        }
        return nil
    }
}

// MARK: - model

extension AppModel {
    var threads: [ThreadSummary] {
        Dictionary(grouping: messages, by: \.thread).compactMap { key, list in
            guard let last = list.max(by: { $0.time < $1.time }) else { return nil }
            return ThreadSummary(key: key, number: last.number, last: last, unread: list.filter { $0.incoming && !$0.read }.count)
        }
        .sorted { $0.last.time > $1.last.time }
    }

    var unreadTotal: Int { messages.filter { $0.incoming && !$0.read }.count }

    func conversation(_ key: String) -> [Msg] {
        messages.filter { $0.thread == key }.sorted { $0.time < $1.time }
    }

    func saveMessages() { MessageStore.save(messages) }

    func markRead(_ key: String) {
        var changed = false
        for i in messages.indices where messages[i].thread == key && messages[i].incoming && !messages[i].read {
            messages[i].read = true
            changed = true
        }
        if changed { saveMessages(); Notifier.clearTexts(thread: key) }
    }

    func deleteThread(_ key: String) {
        messages.removeAll { $0.thread == key }
        saveMessages()
    }

    func sendText(to number: String, body: String) {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !number.isEmpty else { return }
        let msg = Msg(id: UUID().uuidString, number: number, body: text, time: Date(), incoming: false, read: true, status: "queued")
        messages.append(msg)
        saveMessages()
        transmit(msg)
    }

    func retry(_ id: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].status = "queued"
        saveMessages()
        transmit(messages[i])
    }

    private func transmit(_ msg: Msg) {
        guard connected else { return }   // stays "queued" and goes out when the SIM phone reconnects
        link.send(["t": "sms_send", "id": msg.id, "to": msg.number, "body": msg.body, "sim": Self.textSim])
        setStatus(of: msg.id, "sending")
    }

    func flushQueuedTexts() {
        for m in messages where !m.incoming && m.status == "queued" { transmit(m) }
        if !UserDefaults.standard.bool(forKey: "smsHistoryAsked") {
            UserDefaults.standard.set(true, forKey: "smsHistoryAsked")
            link.send(["t": "sms_history_req", "limit": 1500])
        }
    }

    private func setStatus(of id: String, _ status: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].status = status
        saveMessages()
    }

    /// Handles text-message events from the SIM phone. Returns false for other types.
    func handleText(_ t: String, _ m: [String: Any]) -> Bool {
        switch t {
        case "sms_in":
            guard let id = m["id"] as? String else { return true }
            let from = m["from"] as? String ?? "Unknown"
            let body = m["body"] as? String ?? ""
            let time = Date(timeIntervalSince1970: Double(m["time"] as? Int64 ?? Int64(Date().timeIntervalSince1970 * 1000)) / 1000)
            let isNew = !messages.contains { $0.id == id }
            if isNew {
                let viewing = openThread == threadKey(from)
                messages.append(Msg(id: id, number: from, body: body, time: time, incoming: true, read: viewing, status: ""))
                saveMessages()
                if !viewing { Notifier.text(name: displayName(from), number: from, body: body, thread: threadKey(from)) }
            }
            link.send(["t": "sms_ack", "id": id])
        case "sms_status":
            if let id = m["id"] as? String { setStatus(of: id, m["status"] as? String ?? "sent") }
            if (m["status"] as? String) == "failed" { show("Text not sent") }
        case "sms_auto":
            messages.append(Msg(id: UUID().uuidString, number: m["number"] as? String ?? "", body: m["body"] as? String ?? "",
                                time: Date(), incoming: false, read: true, status: "sent"))
            saveMessages()
        case "sms_history":
            let known = Set(messages.map(\.id))
            let add = (m["list"] as? [[String: Any]] ?? []).compactMap { o -> Msg? in
                guard let id = o["id"] as? String, !known.contains(id) else { return nil }
                return Msg(id: id, number: o["number"] as? String ?? "", body: o["body"] as? String ?? "",
                           time: Date(timeIntervalSince1970: Double(o["time"] as? Int64 ?? 0) / 1000),
                           incoming: o["in"] as? Bool ?? true, read: true, status: "sent")
            }
            if !add.isEmpty { messages.append(contentsOf: add); saveMessages() }
            if (m["done"] as? Bool) == true { log("Imported \(add.count) old texts") }
        default:
            return false
        }
        return true
    }
}

// MARK: - screens

struct MessagesTab: View {
    @EnvironmentObject var m: AppModel
    @Binding var showSettings: Bool
    @Binding var path: [String]
    @State private var search = ""
    @State private var composing = false

    private var rows: [ThreadSummary] {
        let all = m.threads
        guard !search.isEmpty else { return all }
        return all.filter {
            m.displayName($0.number).localizedCaseInsensitiveContains(search) || $0.number.contains(search)
                || $0.last.body.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(rows) { t in
                    NavigationLink(value: t.key) { ThreadRow(thread: t) }
                        .swipeActions {
                            Button(role: .destructive) { m.deleteThread(t.key) } label: { Label("Delete", systemImage: "trash") }
                            Button { m.markRead(t.key) } label: { Label("Read", systemImage: "envelope.open") }.tint(.blue)
                        }
                }
            }
            .listStyle(.plain)
            .overlay {
                if m.messages.isEmpty {
                    ContentUnavailableView("No messages", systemImage: "message",
                                           description: Text("Texts to the SIM phone show up here."))
                }
            }
            .searchable(text: $search)
            .navigationTitle("Messages")
            .navigationDestination(for: String.self) { key in ChatView(threadKey: key) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SettingsButton(show: $showSettings) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { composing = true } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New message")
                }
            }
            .sheet(isPresented: $composing) {
                NewMessageView { number in
                    composing = false
                    path = [threadKey(number)]
                    m.pendingNumber = number
                }
                .environmentObject(m)
            }
        }
    }
}

struct ThreadRow: View {
    @EnvironmentObject var m: AppModel
    let thread: ThreadSummary

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(thread.unread > 0 ? Color.blue : Color.clear).frame(width: 10, height: 10)
            Avatar(name: m.displayName(thread.number), size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(m.displayName(thread.number)).font(.body.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(RecentRow.when(thread.last.time)).font(.subheadline).foregroundStyle(.secondary)
                }
                Text((thread.last.incoming ? "" : "You: ") + thread.last.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ChatView: View {
    @EnvironmentObject var m: AppModel
    let threadKey: String
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var list: [Msg] { m.conversation(threadKey) }
    private var number: String { list.last?.number ?? m.pendingNumber ?? threadKey }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, msg in
                        if i == 0 || msg.time.timeIntervalSince(list[i - 1].time) > 3600 {
                            Text(msg.time.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2).foregroundStyle(.secondary)
                                .padding(.top, 12)
                        }
                        Bubble(msg: msg)
                            .id(msg.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: list.count) { _, _ in
                if let last = list.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                m.markRead(threadKey)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Text Message", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 20).stroke(Color(.systemGray4)))
                Button {
                    m.sendText(to: number, body: draft)
                    draft = ""
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.bar)
        }
        .navigationTitle(m.displayName(number))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { m.dial(number) } label: { Image(systemName: "phone") }.accessibilityLabel("Call")
        }
        .onAppear {
            m.openThread = threadKey
            m.markRead(threadKey)
        }
        .onDisappear {
            if m.openThread == threadKey { m.openThread = nil }
            m.pendingNumber = nil
        }
    }
}

struct Bubble: View {
    @EnvironmentObject var m: AppModel
    let msg: Msg

    var body: some View {
        let out = !msg.incoming
        VStack(alignment: out ? .trailing : .leading, spacing: 2) {
            Text(msg.body)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .foregroundStyle(out ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 18).fill(out ? (msg.status == "failed" ? Color.red.opacity(0.8) : Color.blue) : Color(.systemGray5)))
                .textSelection(.enabled)
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = msg.body }
                    if let code = Otp.find(msg.body) {
                        Button("Copy code \(code)", systemImage: "number") { UIPasteboard.general.string = code }
                    }
                    if msg.status == "failed" || msg.status == "queued" {
                        Button("Send again", systemImage: "arrow.clockwise") { m.retry(msg.id) }
                    }
                }
            if out, let s = statusText {
                Text(s).font(.caption2).foregroundStyle(msg.status == "failed" ? Color.red : Color.secondary)
                    .onTapGesture { if msg.status == "failed" { m.retry(msg.id) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: out ? .trailing : .leading)
        .padding(out ? .leading : .trailing, 50)
    }

    private var statusText: String? {
        switch msg.status {
        case "queued": return "Waiting for the SIM phone"
        case "sending": return "Sending…"
        case "failed": return "Not sent. Tap to try again"
        default: return nil
        }
    }
}

struct NewMessageView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let start: (String) -> Void
    @State private var to = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Phone number", text: $to)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                }
                let matches = m.contactMatches(to)
                if !matches.isEmpty {
                    Section("Contacts") {
                        ForEach(matches) { c in
                            Button { start(c.number) } label: {
                                VStack(alignment: .leading) {
                                    Text(c.name).foregroundStyle(.primary)
                                    Text("\(c.label) \(c.number)").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("New Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Next") { start(to) }.disabled(to.filter(\.isNumber).count < 3)
                }
            }
        }
    }
}
