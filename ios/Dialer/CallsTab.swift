import SwiftUI
import UIKit

/// Calls tab: the SIM phone's recent calls (favourites and iPhone contact names come in a later version).
struct CallsTab: View {
    @EnvironmentObject var m: AppModel
    @Binding var showSettings: Bool
    @State private var missedOnly = false

    private var rows: [CallEntry] {
        missedOnly ? m.recents.filter(\.missed) : m.recents
    }

    var body: some View {
        NavigationStack {
            List {
                if !m.favorites.isEmpty && !missedOnly {
                    Section {
                        FavoritesRow()
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                    }
                    Text("Recents").font(.title2.weight(.bold)).listRowSeparator(.hidden)
                }
                if rows.isEmpty {
                    Text(m.connected ? "No recent calls" : "Recent calls appear when the SIM phone is connected")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { e in
                    RecentRow(entry: e)
                        .swipeActions(edge: .leading) {
                            Button { m.requestedThread = e.number } label: { Label("Message", systemImage: "message.fill") }
                                .tint(.blue)
                        }
                        .contextMenu {
                            Button("Call", systemImage: "phone") { m.dial(e.number) }
                            Button("Message", systemImage: "message") { m.requestedThread = e.number }
                            Button("Copy number", systemImage: "doc.on.doc") { UIPasteboard.general.string = e.number }
                        }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Calls")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Filter", selection: $missedOnly) {
                        Text("All").tag(false)
                        Text("Missed").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
                ToolbarItem(placement: .topBarTrailing) { SettingsButton(show: $showSettings) }
            }
            .refreshable { if m.connected { m.link.send(["t": "calls_req"]) } }
        }
    }
}

struct RecentRow: View {
    @EnvironmentObject var m: AppModel
    let entry: CallEntry

    var body: some View {
        HStack(spacing: 12) {
            Avatar(name: title)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(entry.missed ? Color.red : Color.primary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: icon).font(.caption2)
                    Text(subtitle).font(.subheadline)
                }
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text(RecentRow.when(entry.date)).font(.subheadline).foregroundStyle(.secondary)
            Button { m.dial(entry.number) } label: {
                Image(systemName: "phone.fill")
                    .foregroundStyle(.blue)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color(.systemGray6)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Call \(title)")
        }
        .contentShape(Rectangle())
    }

    private var title: String {
        m.contactName(entry.number) ?? (entry.name.isEmpty ? m.displayName(entry.number) : entry.name)
    }

    private var icon: String {
        switch entry.type {
        case 2: return "phone.arrow.up.right"
        case 3, 5: return "phone.arrow.down.left"
        default: return "phone.arrow.down.left"
        }
    }

    private var subtitle: String {
        switch entry.type {
        case 2: return "Outgoing" + (entry.duration > 0 ? " · \(AppModel.duration(Double(entry.duration)))" : "")
        case 3: return "Missed"
        case 5: return "Declined"
        case 6: return "Blocked"
        default: return "Incoming" + (entry.duration > 0 ? " · \(AppModel.duration(Double(entry.duration)))" : "")
        }
    }

    static func when(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 {
            return d.formatted(.dateTime.weekday(.wide))
        }
        return d.formatted(date: .numeric, time: .omitted)
    }
}

/// Grey circle with initials, like the iPhone's contact avatars.
struct Avatar: View {
    let name: String
    var size: CGFloat = 40

    var body: some View {
        let initials = name.split(separator: " ").prefix(2).compactMap { $0.first }.filter(\.isLetter)
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(.systemGray3), Color(.systemGray)], startPoint: .top, endPoint: .bottom))
            if initials.isEmpty {
                Image(systemName: "person.fill").foregroundStyle(.white).font(.system(size: size * 0.45))
            } else {
                Text(String(initials)).foregroundStyle(.white).font(.system(size: size * 0.4, weight: .medium))
            }
        }
        .frame(width: size, height: size)
    }
}
