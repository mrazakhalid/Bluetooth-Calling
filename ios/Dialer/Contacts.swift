import Foundation
import SwiftUI
import Contacts
import UIKit

struct PhoneEntry: Identifiable, Hashable {
    let label: String
    let number: String
    var id: String { number }
}

struct Person: Identifiable {
    let id: String
    let name: String
    let phones: [PhoneEntry]
    let image: Data?
}

/// A contact number shown in search results.
struct ContactMatch: Identifiable {
    let name: String
    let label: String
    let number: String
    var id: String { name + number }
}

struct ContactSection: Identifiable {
    let letter: String
    let people: [Person]
    var id: String { letter }
}

struct Favorite: Codable, Identifiable, Equatable {
    let contactId: String
    let name: String
    let number: String
    var id: String { contactId + number }
}

/// Keypad search: names typed with the number keys (6686 finds Moto), same order as on Android.
enum KeypadSearch {
    private static let groups: [(Character, String)] = [("2", "abc"), ("3", "def"), ("4", "ghi"), ("5", "jkl"),
                                                        ("6", "mno"), ("7", "pqrs"), ("8", "tuv"), ("9", "wxyz")]

    static func keys(_ name: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return String(plain.map { c -> Character in
            if ("0"..."9").contains(c) { return c }
            return groups.first { $0.1.contains(c) }?.0 ?? " "
        })
    }

    /// 0 whole name, 1 start of the name, 2 start of a later word, 3 number, 4 inside a word, nil no match.
    static func score(name: String, numbers: [String], digits q: String) -> Int? {
        guard !q.isEmpty else { return nil }
        let k = keys(name)
        if k.trimmingCharacters(in: .whitespaces) == q { return 0 }
        if k.hasPrefix(q) { return 1 }
        if k.contains(" " + q) { return 2 }
        if numbers.contains(where: { $0.filter(\.isNumber).contains(q) }) { return 3 }
        return q.count >= 3 && k.contains(q) ? 4 : nil
    }
}

/// The iPhone's own contacts (read only).
enum ContactsBook {
    static var authorized: Bool {
        let s = CNContactStore.authorizationStatus(for: .contacts)
        if #available(iOS 18.0, *) { return s == .authorized || s == .limited }
        return s == .authorized
    }

    static func load(_ done: @escaping ([Person]) -> Void) {
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { ok, _ in
            guard ok else { return DispatchQueue.main.async { done([]) } }
            DispatchQueue.global(qos: .userInitiated).async {
                let keys: [CNKeyDescriptor] = [
                    CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                    CNContactPhoneNumbersKey as CNKeyDescriptor,
                    CNContactThumbnailImageDataKey as CNKeyDescriptor,
                ]
                let req = CNContactFetchRequest(keysToFetch: keys)
                req.sortOrder = .userDefault
                var out: [Person] = []
                try? store.enumerateContacts(with: req) { c, _ in
                    guard !c.phoneNumbers.isEmpty else { return }
                    let name = CNContactFormatter.string(from: c, style: .fullName) ?? c.phoneNumbers[0].value.stringValue
                    let phones = c.phoneNumbers.map {
                        PhoneEntry(label: $0.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "phone",
                                   number: $0.value.stringValue)
                    }
                    out.append(Person(id: c.identifier, name: name, phones: phones, image: c.thumbnailImageData))
                }
                DispatchQueue.main.async { done(out) }
            }
        }
    }
}

extension AppModel {
    func loadContacts() {
        ContactsBook.load { [weak self] people in
            guard let self else { return }
            self.people = people
            var index: [String: String] = [:]
            for p in people { for ph in p.phones { index[threadKey(ph.number)] = p.name } }
            self.nameIndex = index
        }
    }

    func contactName(_ number: String) -> String? { nameIndex[threadKey(number)] }

    func person(for number: String) -> Person? {
        let k = threadKey(number)
        return people.first { $0.phones.contains { threadKey($0.number) == k } }
    }

    func contactMatches(_ query: String) -> [ContactMatch] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let digits = q.filter(\.isNumber)
        var out: [ContactMatch] = []
        for p in people {
            let nameHit = p.name.localizedCaseInsensitiveContains(q)
            for ph in p.phones where nameHit || (digits.count >= 3 && ph.number.filter(\.isNumber).contains(digits)) {
                out.append(ContactMatch(name: p.name, label: ph.label, number: ph.number))
            }
            if out.count >= 30 { break }
        }
        return out
    }

    /// Every contact matching the digits typed on the keypad, best first.
    func keypadMatches(_ typed: String) -> [ContactMatch] {
        guard !typed.isEmpty, typed.allSatisfy(\.isNumber) else { return [] }
        let starred = Set(favorites.map(\.contactId))
        let hits = people.compactMap { p -> (score: Int, fav: Int, match: ContactMatch)? in
            guard let s = KeypadSearch.score(name: p.name, numbers: p.phones.map(\.number), digits: typed),
                  let ph = p.phones.first(where: { $0.number.filter(\.isNumber).contains(typed) }) ?? p.phones.first
            else { return nil }
            return (s, starred.contains(p.id) ? 0 : 1, ContactMatch(name: p.name, label: ph.label, number: ph.number))
        }
        return hits.sorted { ($0.score, $0.fav, $0.match.name.lowercased()) < ($1.score, $1.fav, $1.match.name.lowercased()) }
            .map(\.match)
    }

    func isFavorite(_ p: Person, _ number: String) -> Bool {
        favorites.contains { $0.contactId == p.id && threadKey($0.number) == threadKey(number) }
    }

    func toggleFavorite(_ p: Person, _ number: String) {
        if isFavorite(p, number) {
            favorites.removeAll { $0.contactId == p.id && threadKey($0.number) == threadKey(number) }
        } else {
            favorites.append(Favorite(contactId: p.id, name: p.name, number: number))
        }
        if let d = try? JSONEncoder().encode(favorites) { UserDefaults.standard.set(d, forKey: "favorites") }
    }

    static func loadFavorites() -> [Favorite] {
        guard let d = UserDefaults.standard.data(forKey: "favorites") else { return [] }
        return (try? JSONDecoder().decode([Favorite].self, from: d)) ?? []
    }

    func image(for contactId: String) -> UIImage? {
        people.first { $0.id == contactId }?.image.flatMap(UIImage.init(data:))
    }
}

// MARK: - screens

struct ContactsTab: View {
    @EnvironmentObject var m: AppModel
    @Binding var showSettings: Bool
    let openThread: (String) -> Void
    @State private var search = ""

    private var rows: [Person] {
        guard !search.isEmpty else { return m.people }
        let digits = search.filter(\.isNumber)
        return m.people.filter { p in
            p.name.localizedCaseInsensitiveContains(search)
                || (digits.count >= 3 && p.phones.contains { $0.number.filter(\.isNumber).contains(digits) })
        }
    }

    private var sections: [ContactSection] {
        let grouped = Dictionary(grouping: rows) { p -> String in
            let f = p.name.first.map { String($0).uppercased() } ?? "#"
            return f.rangeOfCharacter(from: .letters) != nil ? f : "#"
        }
        return grouped.keys.sorted { a, b in a == "#" ? false : (b == "#" ? true : a < b) }
            .map { ContactSection(letter: $0, people: grouped[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections) { sec in
                    Section(sec.letter) {
                        ForEach(sec.people) { p in
                            NavigationLink { ContactDetail(person: p, openThread: openThread) } label: {
                                Text(p.name)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if m.people.isEmpty {
                    ContentUnavailableView {
                        Label("No contacts", systemImage: "person.crop.circle")
                    } description: {
                        Text(ContactsBook.authorized ? "Your iPhone contacts with phone numbers show here."
                             : "Allow Dialer to read your contacts to see names.")
                    } actions: {
                        if !ContactsBook.authorized {
                            Button("Open Settings") {
                                if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search)
            .navigationTitle("Contacts")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { SettingsButton(show: $showSettings) } }
            .refreshable { m.loadContacts() }
        }
    }
}

struct ContactDetail: View {
    @EnvironmentObject var m: AppModel
    let person: Person
    let openThread: (String) -> Void

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    if let d = person.image, let img = UIImage(data: d) {
                        Image(uiImage: img).resizable().scaledToFill().frame(width: 110, height: 110).clipShape(Circle())
                    } else {
                        Avatar(name: person.name, size: 110)
                    }
                    Text(person.name).font(.title.weight(.semibold)).multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        ActionTile(icon: "message.fill", label: "message") { openThread(person.phones[0].number) }
                        ActionTile(icon: "phone.fill", label: "call") { m.dial(person.phones[0].number) }
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(person.phones) { ph in
                    HStack {
                        Button { m.dial(ph.number) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ph.label).font(.subheadline)
                                Text(ph.number).foregroundStyle(.blue)
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button { openThread(ph.number) } label: { Image(systemName: "message") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Message \(ph.number)")
                        Button { m.toggleFavorite(person, ph.number) } label: {
                            Image(systemName: m.isFavorite(person, ph.number) ? "star.fill" : "star")
                                .foregroundStyle(.yellow)
                        }
                        .buttonStyle(.borderless)
                        .padding(.leading, 12)
                        .accessibilityLabel("Favourite")
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ActionTile: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(label).font(.caption)
            }
            .foregroundStyle(.blue)
            .frame(width: 80, height: 56)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
        }
        .buttonStyle(.plain)
    }
}

/// Big favourite tiles at the top of the Calls tab, like the iPhone's Phone app.
struct FavoritesRow: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(m.favorites) { f in
                    Button { m.dial(f.number) } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                if let img = m.image(for: f.contactId) {
                                    Image(uiImage: img).resizable().scaledToFill()
                                } else {
                                    LinearGradient(colors: [Color(.systemGray3), Color(.systemGray)], startPoint: .top, endPoint: .bottom)
                                    Text(initials(f.name)).font(.system(size: 34, weight: .medium)).foregroundStyle(.white)
                                }
                            }
                            .frame(width: 108, height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 26))
                            HStack(spacing: 4) {
                                Image(systemName: "phone.fill").font(.caption2)
                                Text(f.name.split(separator: " ").first.map(String.init) ?? f.name).font(.subheadline)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Message", systemImage: "message") { m.requestedThread = f.number }
                        if let p = m.people.first(where: { $0.id == f.contactId }) {
                            Button("Remove from Favourites", systemImage: "star.slash", role: .destructive) { m.toggleFavorite(p, f.number) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func initials(_ name: String) -> String {
        String(name.split(separator: " ").prefix(2).compactMap(\.first))
    }
}

/// Auto-reply settings, applied on the SIM phone.
struct AutoReplyView: View {
    @EnvironmentObject var m: AppModel
    @State private var on = false
    @State private var text = ""
    @State private var calls = true
    @State private var sms = false

    var body: some View {
        Form {
            Section {
                Toggle("Auto-reply", isOn: $on)
            } footer: {
                Text("The SIM phone texts this reply automatically, at most once every 30 minutes per number.")
            }
            Section("Message") {
                TextField("I'm busy, I'll call you back.", text: $text, axis: .vertical).lineLimit(2...5)
            }
            Section("Reply to") {
                Toggle("Missed calls", isOn: $calls)
                Toggle("Texts", isOn: $sms)
            }
            Section {
                Button("Save") {
                    m.setAutoReply(on: on, text: text, calls: calls, sms: sms)
                }
                .disabled(on && text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .navigationTitle("Auto-reply")
        .onAppear {
            on = m.autoReply["on"] as? Bool ?? false
            text = m.autoReply["text"] as? String ?? ""
            calls = m.autoReply["calls"] as? Bool ?? true
            sms = m.autoReply["sms"] as? Bool ?? false
        }
    }
}
