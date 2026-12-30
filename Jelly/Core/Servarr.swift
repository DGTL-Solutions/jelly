import Foundation

/// Radarr or Sonarr themselves, for what Jellyseerr has no settings for: indexers and updates. Address and key come from
/// the settings of a Jellyseerr the viewer is an admin of; Jelly keeps neither.
struct ServarrClient: Sendable {
    let server: URL
    let apiKey: String

    /// The first address that answers like Radarr or Sonarr. The key is only sent once one did.
    static func connect(_ settings: SeerrClient.ServiceSettings, near hosts: [String]) async -> ServarrClient? {
        for url in settings.addresses(near: hosts) where await answers(url) {
            let client = ServarrClient(server: url, apiKey: settings.apiKey)
            if (try? await client.status()) != nil { return client }
        }
        return nil
    }

    private struct Ping: Decodable { var status: String }

    private static func answers(_ url: URL) async -> Bool {
        let request = URLRequest(url: url.appendingPathComponent("ping"), timeoutInterval: 4)
        guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let ping = try? JSONDecoder().decode(Ping.self, from: data) else { return false }
        return ping.status == "OK"
    }

    private func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: [String: Any]? = nil,
                      timeout: TimeInterval = 20) async throws -> Data {
        var url = server.appendingPathComponent("api/v3/" + path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw ServarrError(code: code, message: Self.message(data)) }
        return data
    }

    /// Refused input comes as a list of reasons, everything else as one message.
    static func message(_ data: Data) -> String? {
        let json = try? JSONSerialization.jsonObject(with: data)
        if let reasons = json as? [[String: Any]] { return reasons.compactMap { $0["errorMessage"] as? String }.joined(separator: " ").nonEmpty }
        return (json as? [String: Any])?["message"] as? String
    }

    // MARK: Indexers

    struct Indexer: Identifiable, @unchecked Sendable {
        let id: Int
        private(set) var raw: [String: Any]

        init?(_ raw: [String: Any]) {
            guard let id = raw["id"] as? Int else { return nil }
            self.id = id
            self.raw = raw
        }

        var name: String { raw["name"] as? String ?? "" }
        var supportsRSS: Bool { raw["supportsRss"] as? Bool ?? true }
        var supportsSearch: Bool { raw["supportsSearch"] as? Bool ?? true }
        var isOn: Bool { rss || automaticSearch || interactiveSearch }

        /// Regularly looks for new releases.
        var rss: Bool {
            get { raw["enableRss"] as? Bool ?? false }
            set { raw["enableRss"] = newValue }
        }
        /// Used when Radarr or Sonarr search on their own, also for a new wish.
        var automaticSearch: Bool {
            get { raw["enableAutomaticSearch"] as? Bool ?? false }
            set { raw["enableAutomaticSearch"] = newValue }
        }
        /// Used when someone searches by hand in Radarr or Sonarr.
        var interactiveSearch: Bool {
            get { raw["enableInteractiveSearch"] as? Bool ?? false }
            set { raw["enableInteractiveSearch"] = newValue }
        }
        /// 1 (first) to 50 (last).
        var priority: Int {
            get { raw["priority"] as? Int ?? 25 }
            set { raw["priority"] = newValue }
        }
    }

    func indexers() async throws -> [Indexer] {
        let list = try JSONSerialization.jsonObject(with: await send("indexer")) as? [[String: Any]] ?? []
        return list.compactMap(Indexer.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Saves without the connection test Radarr and Sonarr otherwise run first: an indexer that is down can still be
    /// switched off.
    func save(_ indexer: Indexer) async throws {
        _ = try await send("indexer/\(indexer.id)", method: "PUT", query: [URLQueryItem(name: "forceSave", value: "true")], body: indexer.raw)
    }

    /// Returns when the indexer answers, throws with Radarr's or Sonarr's reason otherwise.
    func test(_ indexer: Indexer) async throws {
        _ = try await send("indexer/test", method: "POST", body: indexer.raw, timeout: 60)
    }

    // MARK: Updates

    struct Status: Decodable {
        var version: String
        var isDocker: Bool?
        var packageUpdateMechanism: String?
        /// Containers and system packages are updated from outside.
        var updatesItself: Bool { isDocker != true && ["builtIn", "script"].contains(packageUpdateMechanism ?? "builtIn") }
    }

    private struct Update: Decodable { var version: String; var installed: Bool? }

    func status() async throws -> Status { try JSONDecoder().decode(Status.self, from: await send("system/status", timeout: 8)) }

    /// The newest release for the server's branch.
    func newestVersion() async throws -> String? {
        try JSONDecoder().decode([Update].self, from: await send("update")).map(\.version).max { Version.isOlder($0, than: $1) }
    }

    /// Starts the installation; the server then restarts on its own.
    func installUpdate() async throws { _ = try await send("command", method: "POST", body: ["name": "ApplicationUpdate"]) }
}

struct ServarrError: LocalizedError {
    var code: Int
    var message: String?
    var errorDescription: String? { message ?? String(localized: "Der Server meldet einen Fehler (\(code)).") }
}

/// Compares version numbers such as "12.4", "v3.5.2" and "5.28.0.10274".
enum Version {
    static func parts(_ text: String) -> [Int]? {
        let clean = text.trimmingCharacters(in: .whitespaces).drop { $0 == "v" || $0 == "V" }
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.isEmpty || parts.contains(nil) ? nil : parts.compactMap { $0 }
    }

    /// False when one of them isn't a plain version number ("develop-…").
    static func isOlder(_ text: String, than other: String) -> Bool {
        guard var a = parts(text), var b = parts(other) else { return false }
        let count = max(a.count, b.count)
        a += Array(repeating: 0, count: count - a.count)
        b += Array(repeating: 0, count: count - b.count)
        return a.lexicographicallyPrecedes(b)
    }
}
