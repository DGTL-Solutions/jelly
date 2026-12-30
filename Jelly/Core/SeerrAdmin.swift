import Foundation

// Jellyseerr beyond wishing: which quality and folder a wish gets, and – for its admins – the settings behind that.

/// What a Jellyseerr account may do. Admins may do everything.
struct SeerrPermissions: OptionSet, Hashable {
    let rawValue: Int

    static let admin = SeerrPermissions(rawValue: 2)
    static let manageRequests = SeerrPermissions(rawValue: 16)
    static let request4K = SeerrPermissions(rawValue: 1024)
    static let request4KMovies = SeerrPermissions(rawValue: 2048)
    static let request4KSeries = SeerrPermissions(rawValue: 4096)
    static let advancedRequests = SeerrPermissions(rawValue: 8192)

    var isAdmin: Bool { contains(.admin) }
    /// Whether Jellyseerr accepts a quality profile and folder with a wish; it ignores them from other accounts.
    var canChooseOptions: Bool { !isDisjoint(with: [.admin, .manageRequests, .advancedRequests]) }

    func canRequest4K(series: Bool) -> Bool {
        !isDisjoint(with: [.admin, .request4K, series ? .request4KSeries : .request4KMovies])
    }
}

/// How a wish is to be fetched. Whatever is left out follows Jellyseerr's own settings.
struct WishOptions: Equatable, Hashable {
    var is4K = false
    /// Jellyseerr's number for a Radarr or Sonarr server.
    var serverID: Int?
    var profileID: Int?
    var rootFolder: String?

    var body: [String: Any] {
        guard self != WishOptions() else { return [:] }
        // Jellyseerr compares the server's kind with this value: it has to be there also for a wish that isn't 4K.
        var body: [String: Any] = ["is4k": is4K]
        if let serverID { body["serverId"] = serverID }
        if let profileID { body["profileId"] = profileID }
        if let rootFolder { body["rootFolder"] = rootFolder }
        return body
    }
}

extension SeerrClient {
    // MARK: Choices for a wish

    struct Profile: Decodable, Hashable, Identifiable {
        var id: Int
        var name: String
    }

    struct RootFolder: Decodable, Hashable, Identifiable {
        var id: Int
        var path: String
        var freeSpace: Double?
    }

    /// A Radarr or Sonarr server as every Jellyseerr account may see it.
    struct Service: Decodable, Hashable, Identifiable {
        var id: Int
        var name: String
        var is4k: Bool?
        var isDefault: Bool?
        var activeProfileId: Int?
        var activeDirectory: String?
    }

    struct ServiceDetails: Decodable, Hashable {
        var server: Service
        var profiles: [Profile]
        var rootFolders: [RootFolder]
    }

    static func serviceKind(series: Bool) -> String { series ? "sonarr" : "radarr" }

    func services(series: Bool) async throws -> [Service] {
        try await get("service/\(Self.serviceKind(series: series))")
    }

    /// Asks Radarr or Sonarr through Jellyseerr; fails when that server is off.
    func serviceDetails(_ id: Int, series: Bool) async throws -> ServiceDetails {
        try await get("service/\(Self.serviceKind(series: series))/\(id)")
    }

    // MARK: Admin settings

    /// A Radarr or Sonarr server in Jellyseerr's settings. Saving replaces the whole entry, so everything Jellyseerr
    /// sent is kept and sent back, also what Jelly doesn't know.
    struct ServiceSettings: Identifiable, @unchecked Sendable {
        let id: Int
        let isSeries: Bool
        private(set) var raw: [String: Any]

        init?(_ raw: [String: Any], series: Bool) {
            guard let id = raw["id"] as? Int else { return nil }
            self.id = id
            self.raw = raw
            isSeries = series
        }

        var name: String { raw["name"] as? String ?? (isSeries ? "Sonarr" : "Radarr") }
        var is4K: Bool { raw["is4k"] as? Bool ?? false }
        var apiKey: String { raw["apiKey"] as? String ?? "" }
        var profileID: Int? { raw["activeProfileId"] as? Int }
        var animeProfileID: Int? { raw["activeAnimeProfileId"] as? Int }

        mutating func setProfile(_ profile: Profile) {
            raw["activeProfileId"] = profile.id
            raw["activeProfileName"] = profile.name
        }

        /// `nil`: anime is fetched like every other series.
        mutating func setAnimeProfile(_ profile: Profile?) {
            raw["activeAnimeProfileId"] = profile?.id
            raw["activeAnimeProfileName"] = profile?.name
        }

        var directory: String {
            get { raw["activeDirectory"] as? String ?? "" }
            set { raw["activeDirectory"] = newValue }
        }
        var animeDirectory: String? {
            get { (raw["activeAnimeDirectory"] as? String)?.nonEmpty }
            set { raw["activeAnimeDirectory"] = newValue }
        }
        /// Radarr: from when on a film is searched for.
        var minimumAvailability: String {
            get { raw["minimumAvailability"] as? String ?? "released" }
            set { raw["minimumAvailability"] = newValue }
        }
        /// Whether Radarr or Sonarr starts searching as soon as a wish is approved.
        var searchesRightAway: Bool {
            get { !(raw["preventSearch"] as? Bool ?? false) }
            set { raw["preventSearch"] = !newValue }
        }
        var usesSeasonFolders: Bool {
            get { raw["enableSeasonFolders"] as? Bool ?? false }
            set { raw["enableSeasonFolders"] = newValue }
        }

        /// The entry the way Jellyseerr takes it back: without its number, which only the address may name, and without
        /// empty values, which its check refuses for some fields.
        var body: [String: Any] { raw.filter { $0.key != "id" && !($0.value is NSNull) } }

        /// Where Radarr or Sonarr may answer to this device. Jellyseerr's address for it often only works on the server
        /// itself ("localhost", a container's name); then the same port is tried on the hosts given. Unencrypted
        /// addresses only inside the home network: the API key goes there.
        func addresses(near hosts: [String]) -> [URL] {
            let host = raw["hostname"] as? String ?? ""
            let secure = raw["useSsl"] as? Bool ?? false
            let port = raw["port"] as? Int
            let path = (raw["baseUrl"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            func url(_ host: String) -> URL? {
                var parts = URLComponents()
                parts.scheme = secure ? "https" : "http"
                parts.host = host
                parts.port = port
                parts.path = path.isEmpty ? "" : "/\(path)"
                return parts.url
            }
            let onlyThere = !host.contains(".") || host.hasPrefix("127.") || host.hasSuffix(".internal")
            var urls = onlyThere ? hosts.compactMap(url) : [url(host)].compactMap { $0 }
            if let external = (raw["externalUrl"] as? String)?.nonEmpty.flatMap(URL.init(string:)) { urls.append(external) }
            return urls.filter { $0.scheme == "https" || ($0.scheme == "http" && JellyfinClient.isHome($0.host() ?? "")) }.uniqued()
        }
    }

    func serviceSettings(series: Bool) async throws -> [ServiceSettings] {
        let data = try await send("settings/\(Self.serviceKind(series: series))").0
        let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return list.compactMap { ServiceSettings($0, series: series) }
    }

    func save(_ settings: ServiceSettings) async throws {
        _ = try await send("settings/\(Self.serviceKind(series: settings.isSeries))/\(settings.id)", method: "PUT", body: settings.body)
    }

    struct MainSettings: Decodable, Equatable {
        var hideAvailable: Bool?
        var partialRequestsEnabled: Bool?
        var enableSpecialEpisodes: Bool?
    }

    func mainSettings() async throws -> MainSettings { try await get("settings/main") }

    /// Changes only what is given; Jellyseerr keeps the rest.
    func saveMain(_ changes: [String: Bool]) async throws {
        _ = try await send("settings/main", method: "POST", body: changes)
    }

    // MARK: Jobs

    /// One of Jellyseerr's regular jobs that is worth starting by hand.
    enum Job: String, CaseIterable, Identifiable {
        case recentlyAdded = "jellyfin-recently-added-scan"
        case library = "jellyfin-full-scan"
        case radarr = "radarr-scan"
        case sonarr = "sonarr-scan"
        case availability = "availability-sync"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .recentlyAdded: String(localized: "Neu Hinzugefügtes abgleichen", comment: "Jellyseerr job: scan what was recently added to Jellyfin")
            case .library: String(localized: "Ganze Bibliothek abgleichen", comment: "Jellyseerr job: scan the whole Jellyfin library")
            case .radarr: String(localized: "Radarr abgleichen", comment: "Jellyseerr job")
            case .sonarr: String(localized: "Sonarr abgleichen", comment: "Jellyseerr job")
            case .availability: String(localized: "Gelöschte Titel erkennen", comment: "Jellyseerr job: notice titles that are no longer on the server")
            }
        }
    }

    private struct JobState: Decodable { var id: String; var running: Bool? }

    /// Which of the known jobs this server has, and whether they are running.
    func jobs() async throws -> [Job: Bool] {
        let states: [JobState] = try await get("settings/jobs")
        return states.reduce(into: [:]) { jobs, state in if let job = Job(rawValue: state.id) { jobs[job] = state.running ?? false } }
    }

    func run(_ job: Job) async throws { _ = try await send("settings/jobs/\(job.rawValue)/run", method: "POST") }
}
