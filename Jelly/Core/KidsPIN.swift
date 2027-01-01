import CryptoKit
import Foundation

/// Kids profile: a profile on this device can be limited to an age rating and locked behind a PIN. Settings, other
/// profiles, "Erkunden" and signing out then need the PIN. The server's own age limit for the user applies on top.
struct ParentalRating: Decodable, Hashable, Identifiable {
    let name: String
    var value: Int?
    var id: String { name }
}

enum KidsPIN {
    private static let account = "kids-pin"

    static var isSet: Bool { SecureStore.data(for: account) != nil }

    static func set(_ pin: String) {
        SecureStore.setData(Data(hash(pin)), for: account)
    }

    static func clear() { SecureStore.setData(nil, for: account) }

    static func matches(_ pin: String) -> Bool {
        guard let stored = SecureStore.data(for: account) else { return false }
        return stored == Data(hash(pin))
    }

    /// The rating limit lives in the keychain, so the Top Shelf extension applies it too.
    static func rating(for session: Session?) -> String? {
        session.flatMap { SecureStore.data(for: "kids-rating:\($0.key)") }.flatMap { String(data: $0, encoding: .utf8) }
    }

    static func setRating(_ rating: String?, for session: Session) {
        SecureStore.setData(rating.map { Data($0.utf8) }, for: "kids-rating:\(session.key)")
        // Without any kids profile left the PIN is not needed any more.
        if rating == nil, !hasKidsProfile(except: session) { clear() }
    }

    private static let ended = "kids-ended"
    private static var endedProfiles: [Session] { SecureStore.data(for: ended).flatMap { try? JSONDecoder().decode([Session].self, from: $0) } ?? [] }

    /// The server ended the sign-in of this profile, nobody signed out: its limit stays, and with it the PIN, for when it signs in here again.
    static func signInEnded(_ session: Session) {
        guard rating(for: session) != nil else { return }
        let profile = Session(server: session.server, token: "", userID: session.userID, name: session.name,
                              serverID: session.serverID, serverName: session.serverName, imageTag: session.imageTag)
        SecureStore.setData(try? JSONEncoder().encode(endedProfiles.filter { $0.key != session.key } + [profile]), for: ended)
    }

    /// Who it was, without the sign-in. Nil once the limit is gone, and without a PIN nobody could get past.
    static func ended(_ key: String) -> Session? {
        guard isSet, let profile = endedProfiles.first(where: { $0.key == key }), rating(for: profile) != nil else { return nil }
        return profile
    }

    private static func hasKidsProfile(except session: Session) -> Bool {
        (SecureStore.load(fallbackDeviceID: "").accounts + endedProfiles).map(\.key)
            .contains { $0 != session.key && SecureStore.data(for: "kids-rating:\($0)") != nil }
    }

    /// The server's age ratings by name ("FSK-12" → 12), saved with the kids profile. Some lists (e.g. "Neu") ignore
    /// the limit on the server; with this table Jelly drops what is rated above it itself.
    nonisolated(unsafe) private static var table: [String: Int] = {
        SecureStore.data(for: "kids-table").flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
    }()

    static func saveTable(_ ratings: [ParentalRating]) {
        table = Dictionary(ratings.compactMap { rating in rating.value.map { (rating.name, $0) } }, uniquingKeysWith: { first, _ in first })
        SecureStore.setData(try? JSONEncoder().encode(table), for: "kids-table")
    }

    /// Whether a title with this rating may show under the limit `max`. Unrated titles are the server's call.
    static func allows(_ rating: String?, max: String) -> Bool {
        guard let rating, !rating.isEmpty, let limit = table[max], let value = table[rating] else { return true }
        return value <= limit
    }

    private static func hash(_ pin: String) -> SHA256.Digest {
        SHA256.hash(data: Data(("jelly-kids:" + pin).utf8))
    }
}
