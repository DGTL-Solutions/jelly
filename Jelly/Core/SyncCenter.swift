import Combine
import Foundation

/// Keeps the lists of every profile on this device and compares them with the server: at launch, back in the app and a moment after a change.
/// Nothing waits for it, and nothing is lost when it fails; the next comparison makes up for it.
@MainActor
final class SyncCenter: ObservableObject {
    static let shared = SyncCenter()

    struct Change: Sendable {
        let kind: SyncKind, profile: String
        /// From another device, or made on this one.
        let isFromServer: Bool
    }

    /// After every change; the document is already the new one.
    let changed = PassthroughSubject<Change, Never>()
    /// The way to a profile's server right now; `nil` once the profile is signed out. Set by `AppModel`.
    var account: (_ profile: String) -> (client: JellyfinClient, session: Session)? = { _ in nil }

    private struct Place: Hashable { let kind: SyncKind, profile: String }
    private let defaults: UserDefaults
    private var documents: [Place: SyncDocument] = [:]
    private var exchanges: [Place: Task<Void, Never>] = [:]
    private var compared: [Place: Date] = [:]
    /// Changed here since the last exchange that went through.
    private var unsent = Set<Place>()

    init(defaults: UserDefaults = SyncStorage.defaults) { self.defaults = defaults }

    func document(_ kind: SyncKind, of profile: String) -> SyncDocument {
        let place = Place(kind: kind, profile: profile)
        if let known = documents[place] { return known }
        let stored = SyncStorage.load(kind, of: profile, in: defaults)
        documents[place] = stored
        return stored
    }

    /// Changes a list on this device at once and on the server a moment later. `edit` gets the time to write down.
    func change(_ kind: SyncKind, of profile: String, _ edit: (inout SyncDocument, Date) -> Void) {
        // Signed out meanwhile: nothing may come back.
        guard let server = account(profile)?.client.server else { return }
        let place = Place(kind: kind, profile: profile), before = document(kind, of: profile), now = ServerClock.now(at: server)
        var after = before
        edit(&after, now)
        guard after != before else { return }
        unsent.insert(place)
        keep(after.trimmed(to: kind.limit, at: now), at: place, isFromServer: false)
        exchange(place, after: .seconds(1))
    }

    /// The entries of a list, without the deleted ones and without those that don't read as `Value`.
    func entries<Value: Decodable>(_ kind: SyncKind, of profile: String, as type: Value.Type) -> [String: Value] {
        document(kind, of: profile).values(as: type)
    }

    /// One of them, without reading the others.
    func entry<Value: Decodable>(_ key: String, in kind: SyncKind, of profile: String, as type: Value.Type) -> Value? {
        document(kind, of: profile)[key]?.read(as: type)
    }

    /// Several entries at once; `nil` deletes one.
    func set<Value: Encodable>(_ values: [String: Value?], in kind: SyncKind, of profile: String) {
        change(kind, of: profile) { document, now in
            for (key, value) in values {
                if let value { JSONValue(value).map { document.set($0, for: key, at: now) } } else { document.remove(key, at: now) }
            }
        }
    }

    /// At launch, with another profile and back in the app.
    func refresh(_ profile: String) {
        for kind in SyncKind.allCases {
            let place = Place(kind: kind, profile: profile)
            // Control Center or a glance at another window is no reason to ask again.
            if let last = compared[place], Date().timeIntervalSince(last) < 15 { continue }
            exchange(place, after: .zero)
        }
    }

    /// Signed out: the copy on this device goes, the one on the server stays. Gives back what the server hasn't got yet.
    func forget(_ profile: String) -> [SyncKind: SyncDocument] {
        objectWillChange.send()
        var left: [SyncKind: SyncDocument] = [:]
        for kind in SyncKind.allCases {
            let place = Place(kind: kind, profile: profile)
            exchanges.removeValue(forKey: place)?.cancel()
            if unsent.remove(place) != nil { left[kind] = documents[place] }
            documents[place] = nil
            compared[place] = nil
        }
        SyncStorage.remove(profile, in: defaults)
        return left
    }

    /// The server ended the sign-in, the viewer didn't: the copy stays for a while, with what the server hasn't got yet. Both meet again when the
    /// profile signs in here.
    func signInEnded(_ profile: String) {
        for kind in SyncKind.allCases {
            let place = Place(kind: kind, profile: profile)
            exchanges.removeValue(forKey: place)?.cancel()
            compared[place] = nil
        }
        SyncStorage.noteEnded(profile, in: defaults)
    }

    private func keep(_ document: SyncDocument, at place: Place, isFromServer: Bool) {
        objectWillChange.send()
        documents[place] = document
        SyncStorage.save(document, place.kind, of: place.profile, in: defaults)
        changed.send(Change(kind: place.kind, profile: place.profile, isFromServer: isFromServer))
    }

    /// A newer exchange replaces a waiting or running one. It may be stopped anywhere: each begins with the server's copy again.
    private func exchange(_ place: Place, after delay: Duration) {
        exchanges[place]?.cancel()
        exchanges[place] = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let (client, session) = account(place.profile) else { return }
            do {
                var page = try await client.syncPage(place.kind, user: session.userID)
                // Signed out or changed again meanwhile.
                guard !Task.isCancelled else { return }
                guard let theirs = page.document else { return Diagnostics.log("sync \(place.kind.rawValue): written by a later version") }
                let limit = place.kind.limit, now = ServerClock.now(at: client.server)
                let mine = document(place.kind, of: place.profile), both = mine.merged(with: theirs).trimmed(to: limit, at: now)
                if both != mine { keep(both, at: place, isFromServer: true) }
                if both != theirs.trimmed(to: limit, at: now) {
                    page.hold(both)
                    try await client.keep(page, place.kind, user: session.userID)
                    Diagnostics.log("sync \(place.kind.rawValue): \(both.count) entries sent")
                }
                guard !Task.isCancelled else { return }
                compared[place] = Date()
                unsent.remove(place)
            } catch JellyError.unsupported {
                Diagnostics.log("sync \(place.kind.rawValue): no page of preferences")
            } catch {
                // Nothing to do: this device has its copy, and `send` has noted what went wrong.
            }
        }
    }
}

extension JellyfinClient {
    /// Adds lists to the server's copies, outside of `SyncCenter`: the last thing a profile does before its sign-in ends. Like signing out itself
    /// it waits no longer than five seconds for an answer.
    func add(_ documents: [SyncKind: SyncDocument], user: String) async {
        await withTaskGroup(of: Void.self) { group in
            for (kind, document) in documents {
                group.addTask {
                    guard var page = try? await syncPage(kind, user: user, timeout: 5), let theirs = page.document else { return }
                    page.hold(document.merged(with: theirs).trimmed(to: kind.limit, at: ServerClock.now(at: server)))
                    try? await keep(page, kind, user: user, timeout: 5)
                }
            }
        }
    }

    func syncPage(_ kind: SyncKind, user: String, timeout: TimeInterval = 20) async throws -> SyncPage {
        try SyncPage(await send("DisplayPreferences/\(kind.rawValue)", query: ["userId": user, "client": SyncPage.client], timeout: timeout))
    }

    func keep(_ page: SyncPage, _ kind: SyncKind, user: String, timeout: TimeInterval = 20) async throws {
        _ = try await send("DisplayPreferences/\(kind.rawValue)", method: "POST", query: ["userId": user, "client": SyncPage.client], body: page.body, timeout: timeout)
    }
}
