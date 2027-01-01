import Foundation

/// The small lists Jelly keeps for a profile in its own account on the Jellyfin server, so that they are the same on Apple TV, iPhone, iPad and Mac.
/// The raw value is the page of display preferences the list lies on.
enum SyncKind: String, CaseIterable, Sendable {
    case list = "jelly-list", hidden = "jelly-hidden", tracks = "jelly-tracks"

    /// What was changed longest ago makes room once a list holds more. (All settings of an Apple TV app together may take 1 MB.)
    var limit: Int { self == .list ? 1000 : 500 }
}

/// One of these lists: entries by key, each with the moment of its last change. Of two copies the newer entry wins. So two devices never erase
/// each other's changes, and a write that got lost is made up for the next time they compare.
struct SyncDocument: Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// Milliseconds since 1970, in the server's time (`ServerClock`).
        var changed: Int64
        /// `nil` once deleted. That is remembered for a while, otherwise another device would bring the entry back.
        var value: JSONValue?

        enum CodingKeys: String, CodingKey { case changed = "d", value = "v" }

        /// The same answer on every device, also for two changes in the same millisecond.
        fileprivate func wins(over other: Entry) -> Bool {
            changed != other.changed ? changed > other.changed : (value?.text ?? "") > (other.value?.text ?? "")
        }
    }

    private(set) var entries: [String: Entry] = [:]

    var count: Int { entries.values.reduce(0) { $0 + ($1.value == nil ? 0 : 1) } }
    var isEmpty: Bool { count == 0 }

    /// The keys of everything that isn't deleted, changed last first.
    var keys: [String] {
        entries.filter { $0.value.value != nil }.sorted { ($0.value.changed, $0.key) > ($1.value.changed, $1.key) }.map(\.key)
    }

    subscript(key: String) -> JSONValue? { entries[key]?.value }

    /// When a live entry was written.
    func changed(_ key: String) -> Date? { entries[key].flatMap { $0.value == nil ? nil : Date(timeIntervalSince1970: Double($0.changed) / 1000) } }

    /// The entries as what they were written from. One that doesn't read as that is left out here and stays in the document.
    func values<Value: Decodable>(as type: Value.Type) -> [String: Value] {
        guard let data = try? JSONEncoder().encode(entries.compactMapValues(\.value)) else { return [:] }
        return ((try? JSONDecoder().decode([String: Readable<Value>].self, from: data)) ?? [:]).compactMapValues(\.value)
    }

    mutating func set(_ value: JSONValue, for key: String, at now: Date) {
        entries[key] = Entry(changed: stamp(key, now), value: value)
    }

    mutating func remove(_ key: String, at now: Date) {
        guard self[key] != nil else { return }
        entries[key] = Entry(changed: stamp(key, now), value: nil)
    }

    /// The same list as if this entry had never been written.
    func without(_ key: String) -> SyncDocument { SyncDocument(entries: entries.filter { $0.key != key }) }

    /// Always later than what it replaces, even where a clock is wrong: who changes an entry has seen it.
    private func stamp(_ key: String, _ now: Date) -> Int64 { max(Self.milliseconds(now), (entries[key]?.changed ?? 0) + 1) }
    private static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    // MARK: Comparing

    func merged(with other: SyncDocument) -> SyncDocument {
        SyncDocument(entries: entries.merging(other.entries) { $1.wins(over: $0) ? $1 : $0 })
    }

    /// Without deletions older than three months and without more entries than the list may have, longest unchanged first. Every device comes to
    /// the same result, so this needs no deletions of its own.
    func trimmed(to limit: Int, at now: Date) -> SyncDocument {
        let oldest = Self.milliseconds(now.addingTimeInterval(-90 * 86_400))
        var kept = entries.filter { $0.value.value != nil || $0.value.changed > oldest }
        for group in [kept.filter { $0.value.value != nil }, kept.filter { $0.value.value == nil }] where group.count > limit {
            for (key, _) in group.sorted(by: { ($0.value.changed, $0.key) < ($1.value.changed, $1.key) }).prefix(group.count - limit) { kept[key] = nil }
        }
        return SyncDocument(entries: kept)
    }

    // MARK: Text

    /// The form on the server and on this device: {"v":1,"e":{"<key>":{"d":1767290000000,"v":…}}}. Anything that isn't entries with a date and a
    /// value needs another version.
    private struct Form: Encodable {
        var v: Int
        var e: [String: Entry]
    }

    private static let version = 1

    var text: String { Form(v: Self.version, e: entries).json }

    /// Nothing, or something nobody can read, is a list without entries; merging with it changes nothing. Read entry by entry: one that is broken is
    /// left out and doesn't take the others with it. `nil` is a list written by a later Jelly: it stays as it is.
    static func read(_ text: String?) -> SyncDocument? {
        struct Version: Decodable { var v: Int }
        struct Found: Decodable { var e: [String: Readable<Entry>] }
        guard let data = text.map({ Data($0.utf8) }), let found = try? JSONDecoder().decode(Version.self, from: data) else { return SyncDocument() }
        guard found.v <= version else { return nil }
        return SyncDocument(entries: ((try? JSONDecoder().decode(Found.self, from: data).e) ?? [:]).compactMapValues(\.value))
    }
}

private struct Readable<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

private extension Encodable {
    /// The same text for the same content, on every device.
    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }
}

/// A value as it lies in a list. Kept whole, so a field only a later Jelly knows survives in an entry this one just passes on.
enum JSONValue: Codable, Equatable, Sendable {
    case text(String), number(Double), flag(Bool), object([String: JSONValue]), list([JSONValue]), null

    /// What a type writes as; `nil` only for what has no JSON, such as an infinite number.
    init?(_ value: some Encodable) {
        guard let data = try? JSONEncoder().encode(value), let read = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        self = read
    }

    func read<Value: Decodable>(as type: Value.Type) -> Value? { (try? JSONEncoder().encode(self)).flatMap { try? JSONDecoder().decode(type, from: $0) } }

    /// A field of an object.
    subscript(field: String) -> JSONValue? { if case .object(let fields) = self { fields[field] } else { nil } }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        // The common ones first: every wrong guess costs.
        if let found = try? value.decode(String.self) { self = .text(found) }
        else if let found = try? value.decode([String: JSONValue].self) { self = .object(found) }
        else if let found = try? value.decode(Double.self) { self = .number(found) }
        else if let found = try? value.decode(Bool.self) { self = .flag(found) }
        else if let found = try? value.decode([JSONValue].self) { self = .list(found) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let found): try value.encode(found)
        // Infinity has no JSON and would take the whole list with it.
        case .number(let found): if found.isFinite { try value.encode(found) } else { try value.encodeNil() }
        case .flag(let found): try value.encode(found)
        case .object(let found): try value.encode(found)
        case .list(let found): try value.encode(found)
        case .null: try value.encodeNil()
        }
    }

    fileprivate var text: String { json }
}

/// The copies on this device. What Jelly shows comes from here, also without a connection and where the server keeps no lists. They lie in the
/// settings of the app group, where the Top Shelf and the widgets read them; only the app writes.
enum SyncStorage {
    #if os(macOS)
    /// Nothing else reads them on a Mac, and a build from source isn't asked whether it may open a shared folder.
    static let defaults = UserDefaults.standard
    #else
    static let defaults: UserDefaults = {
        // A build from source without the group in its signature would write into nowhere.
        guard let group = SecureStore.appGroup, FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else { return .standard }
        return UserDefaults(suiteName: group) ?? .standard
    }()
    #endif

    private static func key(_ kind: SyncKind, _ profile: String) -> String { "\(kind.rawValue):\(profile)" }

    static func load(_ kind: SyncKind, of profile: String, in defaults: UserDefaults = defaults) -> SyncDocument {
        guard let packed = defaults.data(forKey: key(kind, profile)),
              let data = try? (packed as NSData).decompressed(using: .lzfse) as Data else { return SyncDocument() }
        return SyncDocument.read(String(decoding: data, as: UTF8.self)) ?? SyncDocument()
    }

    static func save(_ document: SyncDocument, _ kind: SyncKind, of profile: String, in defaults: UserDefaults = defaults) {
        guard let packed = try? (Data(document.text.utf8) as NSData).compressed(using: .lzfse) as Data else { return }
        defaults.set(packed, forKey: key(kind, profile))
    }

    static func remove(_ profile: String, in defaults: UserDefaults = defaults) {
        for kind in SyncKind.allCases { defaults.removeObject(forKey: key(kind, profile)) }
    }

    /// When the server ended a profile's sign-in, by profile.
    private static let endedKey = "jelly-ended"

    /// The server ended the sign-in, the viewer didn't sign out: the copies stay for a month, in case the profile signs in again here.
    static func noteEnded(_ profile: String, at now: Date = Date(), in defaults: UserDefaults = defaults) {
        defaults.set((defaults.dictionary(forKey: endedKey) ?? [:]).merging([profile: now]) { $1 }, forKey: endedKey)
    }

    /// At launch: what profiles left behind that are no longer signed in on this device.
    static func keep(only profiles: [String], at now: Date = Date(), in defaults: UserDefaults = defaults) {
        let ended = defaults.dictionary(forKey: endedKey) as? [String: Date] ?? [:]
        func stays(_ profile: String) -> Bool {
            if profiles.contains(profile) { return true }
            if let date = ended[profile] { return now.timeIntervalSince(date) < 30 * 86_400 }
            // No profile at all may also mean that the keychain didn't answer.
            return profiles.isEmpty
        }
        for key in defaults.dictionaryRepresentation().keys {
            guard let kind = SyncKind.allCases.first(where: { key.hasPrefix($0.rawValue + ":") }) else { continue }
            if !stays(String(key.dropFirst(kind.rawValue.count + 1))) { defaults.removeObject(forKey: key) }
        }
        if !profiles.isEmpty, !ended.isEmpty { defaults.set(ended.filter { !profiles.contains($0.key) && stays($0.key) }, forKey: endedKey) }
    }
}

/// The page of display preferences a list is kept on, next to values of the server's own. A write replaces the whole page, so all of it goes back.
struct SyncPage {
    static let client = "Jelly"
    private static let field = "document"
    private(set) var body: [String: Any]

    init(_ answer: Data) throws {
        guard let body = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any], body["CustomPrefs"] is [String: Any] else { throw JellyError.unsupported }
        self.body = body
    }

    /// `nil` if a later Jelly wrote it.
    var document: SyncDocument? { SyncDocument.read((body["CustomPrefs"] as? [String: Any])?[Self.field] as? String) }

    mutating func hold(_ document: SyncDocument) {
        var values = body["CustomPrefs"] as? [String: Any] ?? [:]
        values[Self.field] = document.text
        body["CustomPrefs"] = values
    }
}
