import Foundation

/// A Jellyseerr (or Overseerr) server: discover, search and request films and series that aren't in the library yet.
/// Signs in with a session cookie, the way Jellyseerr's own web app does.
struct SeerrClient: Sendable {
    let server: URL
    var cookie: String?

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }()

    // MARK: Models

    struct Status: Decodable {
        var version: String
        /// Whether Jellyseerr knows of a newer release; missing when its update check is switched off.
        var updateAvailable: Bool?
    }

    struct PublicSettings: Decodable {
        var applicationTitle: String?
        var localLogin: Bool?
        var mediaServerLogin: Bool?
        var partialRequestsEnabled: Bool?
        /// 1 Plex, 2 Jellyfin, 3 Emby, 4 not set up.
        var mediaServerType: Int?
        /// The Jellyfin address entered in Jellyseerr's settings for links and sign-in, if any.
        var jellyfinExternalHost: String?
    }

    struct User: Decodable {
        var id: Int
        var displayName: String?
        var jellyfinUsername: String?
        var username: String?
        var email: String?
        /// What the account may do, as Jellyseerr's bit field.
        var permissions: Int?
        var name: String { displayName ?? jellyfinUsername ?? username ?? email ?? "Jellyseerr" }
    }

    struct MediaInfo: Decodable, Hashable {
        struct Season: Decodable, Hashable {
            var seasonNumber: Int
            var status: Int?
            var status4k: Int?
        }
        var status: Int?
        var status4k: Int?
        var jellyfinMediaId: String?
        var seasons: [Season]?
        var downloadStatus: [Download]?
        var downloadStatus4k: [Download]?

        /// Everything Radarr or Sonarr is fetching for the title right now, in either quality.
        var downloads: [Download] { (downloadStatus ?? []) + (downloadStatus4k ?? []) }
        var download: DownloadProgress? { DownloadProgress(downloads) }
        /// How far a season is, in the normal quality or in 4K.
        func status(ofSeason number: Int, in4K: Bool = false) -> SeerrStatus {
            let season = seasons?.first { $0.seasonNumber == number }
            return SeerrStatus(in4K ? season?.status4k : season?.status)
        }
        /// Approved and not complete yet: being downloaded, or waiting for Radarr or Sonarr to find it.
        var isLoading: Bool { !downloads.isEmpty || status == 3 }
    }

    /// A file Radarr or Sonarr is fetching for a title, as Jellyseerr's download tracker reports it once a minute.
    struct Download: Decodable, Hashable {
        struct Episode: Decodable, Hashable {
            var seasonNumber: Int
            var episodeNumber: Int
        }
        var size: Double?
        var sizeLeft: Double?
        /// Radarr's or Sonarr's queue state: downloading, queued, paused, completed, delay, failed, warning …
        var status: String?
        /// "hh:mm:ss" or "d.hh:mm:ss".
        var timeLeft: String?
        var estimatedCompletionTime: String?
        /// Shared by the episodes of one season pack.
        var downloadId: String?
        var episode: Episode?
    }

    /// A film or series from TMDB as Jellyseerr knows it. TMDB numbers films and series separately.
    struct Title: Decodable, Identifiable, Hashable {
        let tmdbID: Int
        var mediaType: String?
        var title: String?
        var name: String?
        var releaseDate: String?
        var firstAirDate: String?
        var overview: String?
        var posterPath: String?
        var backdropPath: String?
        var voteAverage: Double?
        var mediaInfo: MediaInfo?
        var voteCount: Int?
        var genreIds: [Int]?

        enum CodingKeys: String, CodingKey {
            case tmdbID = "id", mediaType, title, name, releaseDate, firstAirDate, overview, posterPath, backdropPath, voteAverage, mediaInfo
            case voteCount, genreIds
        }

        var id: String { "\(mediaType ?? "-")-\(tmdbID)" }
        var isSeries: Bool { mediaType == "tv" }
        var displayTitle: String { title ?? name ?? "" }
        var year: String? { (releaseDate ?? firstAirDate).flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil } }
        var status: SeerrStatus { SeerrStatus(mediaInfo?.status) }
        var download: DownloadProgress? { mediaInfo?.download }
        var poster: URL? { posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w342\($0)") } }
        var backdrop: URL? { backdropPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w1280\($0)") } }
    }

    struct Details: Decodable {
        struct Genre: Decodable { var name: String }
        struct Season: Decodable, Identifiable {
            var seasonNumber: Int
            var name: String?
            var episodeCount: Int?
            var id: Int { seasonNumber }
        }
        var id: Int
        var title: String?
        var name: String?
        var tagline: String?
        var overview: String?
        var runtime: Int?
        var numberOfSeasons: Int?
        var releaseDate: String?
        var firstAirDate: String?
        var voteAverage: Double?
        var genres: [Genre]?
        var seasons: [Season]?
        var posterPath: String?
        var backdropPath: String?
        var mediaInfo: MediaInfo?
        /// The film series a film belongs to, if any.
        var collection: Collection?
    }

    /// A film series on TMDB ("Harry Potter Filmreihe"); the films come with the collection's own page only.
    struct Collection: Decodable {
        var id: Int
        var name: String?
        var parts: [Title]?
    }

    /// A film or series in a person's filmography: as part of the cast, or of the crew with a job.
    struct Credit: Decodable {
        var job: String?
        var title: Title

        enum CodingKeys: String, CodingKey { case job }

        init(job: String? = nil, title: Title) { self.job = job; self.title = title }

        init(from decoder: Decoder) throws {
            job = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .job)
            title = try Title(from: decoder)
        }
    }

    struct Request: Decodable {
        struct Media: Decodable {
            var tmdbId: Int
            var mediaType: String
            /// Status and downloads, as fresh as on the title's own page.
            var info: MediaInfo

            enum CodingKeys: String, CodingKey { case tmdbId, mediaType }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                tmdbId = try container.decode(Int.self, forKey: .tmdbId)
                mediaType = try container.decode(String.self, forKey: .mediaType)
                info = try MediaInfo(from: decoder)
            }

            /// Same as the `id` of the matching `Title`.
            var key: String { "\(mediaType)-\(tmdbId)" }
        }
        struct Season: Decodable { var seasonNumber: Int; var status: Int? }
        var id: Int
        var status: Int
        var media: Media?
        /// What exactly was asked for: the seasons of a series, and whether in 4K.
        var seasons: [Season]?
        var is4k: Bool?
    }

    // MARK: Transport

    func send(_ path: String, method: String = "GET", query: String? = nil, body: [String: Any]? = nil,
                      timeout: TimeInterval = 15) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents(url: server.appendingPathComponent("api/v1/" + path), resolvingAgainstBaseURL: false)!
        // Jellyseerr rejects queries with unencoded characters, so everything but letters and digits is escaped.
        components.percentEncodedQuery = query
        var request = URLRequest(url: components.url!, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cookie { request.setValue("connect.sid=\(cookie)", forHTTPHeaderField: "Cookie") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SeerrError.unreachable }
        switch http.statusCode {
        case 200..<300: return (data, http)
        case 401: throw SeerrError.signedOut
        case 403:
            // Jellyseerr refuses an expired session with the same words as a missing permission. Only its own account is
            // open to everyone signed in, so that tells the two apart.
            if cookie != nil, await !isSignedIn(refusing: path) { throw SeerrError.signedOut }
            throw SeerrError.forbidden(Self.message(data))
        default: throw SeerrError.server(http.statusCode, Self.message(data))
        }
    }

    /// Whether Jellyseerr still knows this session, after it refused `path`. Unknown (no connection) counts as signed in.
    private func isSignedIn(refusing path: String) async -> Bool {
        guard path != "auth/me" else { return false }
        do { _ = try await send("auth/me", timeout: 5) } catch SeerrError.signedOut { return false } catch {}
        return true
    }

    func get<T: Decodable>(_ path: String, query: String? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: await send(path, query: query).0)
    }

    private static func message(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
    }

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }

    /// TMDB titles and overviews in the app's UI language.
    private var language: String {
        let code = Bundle.main.preferredLocalizations.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        return "language=\(code ?? "de")"
    }

    // MARK: Server & sign-in

    /// The same server without a session.
    var signedOut: SeerrClient { SeerrClient(server: server) }

    func status(timeout: TimeInterval = 5) async throws -> Status {
        try JSONDecoder().decode(Status.self, from: await send("status", timeout: timeout).0)
    }

    func publicSettings() async throws -> PublicSettings { try await get("settings/public") }

    /// Signs in with the Jellyfin account (Jellyseerr checks it against its Jellyfin server) or a local Jellyseerr account.
    func signIn(username: String, password: String, local: Bool) async throws -> (User, String) {
        let body: [String: Any] = local ? ["email": username, "password": password] : ["username": username, "password": password]
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await send(local ? "auth/local" : "auth/jellyfin", method: "POST", body: body)
        } catch SeerrError.signedOut {
            throw SeerrError.wrongPassword
        } catch SeerrError.forbidden(let message) {
            throw message.map { SeerrError.rejected($0) } ?? SeerrError.wrongPassword
        } catch SeerrError.server(500, _) where !local {
            // Jellyseerr signs in to Jellyfin itself and only reports a bare 500 when Jellyfin refuses.
            throw SeerrError.jellyfinRefused
        }
        return try session(data, response)
    }

    /// Signs in through Quick Connect, without a password: Jellyseerr (recent versions) gets a code from its Jellyfin, and
    /// `approve` confirms it there with the profile that is signed in to that Jellyfin.
    func signIn(approving approve: (String) async throws -> Void) async throws -> (User, String) {
        struct Pending: Decodable { var code: String; var secret: String }
        let pending = try JSONDecoder().decode(Pending.self, from: await send("auth/jellyfin/quickconnect/initiate", method: "POST", body: [:]).0)
        try await approve(pending.code)
        let (data, response) = try await send("auth/jellyfin/quickconnect/authenticate", method: "POST", body: ["secret": pending.secret])
        return try session(data, response)
    }

    /// The account and its session cookie from the answer to a sign-in.
    private func session(_ data: Data, _ response: HTTPURLResponse) throws -> (User, String) {
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { $0["\($1.key)"] = "\($1.value)" }
        guard let cookie = HTTPCookie.cookies(withResponseHeaderFields: headers, for: response.url ?? server)
            .first(where: { $0.name == "connect.sid" })?.value else {
            throw SeerrError.server(response.statusCode, String(localized: "Keine Sitzung erhalten"))
        }
        return (try JSONDecoder().decode(User.self, from: data), cookie)
    }

    func me() async throws -> User { try await get("auth/me") }

    func signOut() async { _ = try? await send("auth/logout", method: "POST", body: [:], timeout: 5) }

    // MARK: Discover

    enum Shelf: String, CaseIterable, Identifiable {
        case trending, popularMovies, popularSeries, upcomingMovies, upcomingSeries
        var id: String { rawValue }

        var title: String {
            switch self {
            case .trending: String(localized: "Gerade angesagt")
            case .popularMovies: String(localized: "Beliebte Filme")
            case .popularSeries: String(localized: "Beliebte Serien")
            case .upcomingMovies: String(localized: "Bald im Kino")
            case .upcomingSeries: String(localized: "Neue Serien demnächst")
            }
        }

        fileprivate var path: String {
            switch self {
            case .trending: "discover/trending"
            case .popularMovies: "discover/movies"
            case .popularSeries: "discover/tv"
            case .upcomingMovies: "discover/movies/upcoming"
            case .upcomingSeries: "discover/tv/upcoming"
            }
        }
    }

    private struct Page: Decodable { var results: [Title] }

    func discover(_ shelf: Shelf) async throws -> [Title] {
        // For the popular rows Jellyseerr takes `language` as the original language and would only list films from there;
        // without it, it uses the account's own language and Discover settings.
        let filters = shelf == .popularMovies || shelf == .popularSeries
        let page: Page = try await get(shelf.path, query: filters ? "page=1" : "page=1&\(language)")
        return page.results.filter { $0.mediaType != "person" }.map { title in
            var title = title
            if title.mediaType == nil { title.mediaType = shelf == .popularSeries || shelf == .upcomingSeries ? "tv" : "movie" }
            return title
        }
    }

    func search(_ text: String) async throws -> [Title] {
        let page: Page = try await get("search", query: "query=\(Self.encode(text))&page=1&\(language)")
        return page.results.filter { $0.mediaType == "movie" || $0.mediaType == "tv" }
    }

    func details(_ title: Title) async throws -> Details {
        try await get("\(title.isSeries ? "tv" : "movie")/\(title.tmdbID)", query: language)
    }

    /// What TMDB suggests to people who liked this film or series, without the titles that are already in the library:
    /// the row "Das könnte dir auch gefallen" continues with them. Falls back to TMDB's "similar" for titles too new
    /// or too rare to have recommendations.
    func suggestions(tmdbID: Int, series: Bool, limit: Int = 12) async throws -> [Title] {
        let kind = series ? "tv" : "movie"
        var page: Page = try await get("\(kind)/\(tmdbID)/recommendations", query: "page=1&\(language)")
        if Self.missing(page.results, kind: kind, limit: 1).isEmpty {
            page = try await get("\(kind)/\(tmdbID)/similar", query: "page=1&\(language)")
        }
        return Self.missing(page.results, kind: kind, limit: limit)
    }

    /// The titles of a suggestion list that can still be wished for or are on their way – what the library has
    /// (also in part) is left to the library's own suggestions.
    static func missing(_ titles: [Title], kind: String, limit: Int) -> [Title] {
        let open = titles.compactMap { title -> Title? in
            var title = title
            if title.mediaType == nil { title.mediaType = kind }
            guard title.mediaType == "movie" || title.mediaType == "tv", title.posterPath != nil,
                  title.status != .available, title.status != .partial, title.mediaInfo?.jellyfinMediaId == nil else { return nil }
            return title
        }
        return Array(open.uniqued().prefix(limit))
    }

    /// The films of the series a film belongs to that aren't in the library yet, oldest first, with the series' name.
    /// `nil` for a film on its own or a series that is complete.
    func missingParts(ofMovie tmdbID: Int) async throws -> (name: String, parts: [Title])? {
        let details: Details = try await get("movie/\(tmdbID)", query: language)
        guard let reference = details.collection else { return nil }
        let collection: Collection = try await get("collection/\(reference.id)", query: language)
        let parts = Self.missing((collection.parts ?? []).filter { $0.tmdbID != tmdbID }, kind: "movie", limit: 40)
            .sorted { ($0.releaseDate?.nonEmpty ?? "9999") < ($1.releaseDate?.nonEmpty ?? "9999") }
        guard !parts.isEmpty, let name = (collection.name ?? reference.name)?.nonEmpty else { return nil }
        return (name, parts)
    }

    private struct Credits: Decodable {
        var cast: [Credit]?
        var crew: [Credit]?
    }

    /// What a person is known for and the library doesn't have: films and series they act in or directed, the best
    /// known first.
    func missingCredits(person tmdbID: Int, limit: Int = 18) async throws -> [Title] {
        let credits: Credits = try await get("person/\(tmdbID)/combined_credits", query: language)
        return Self.missing(Self.known(cast: credits.cast ?? [], crew: credits.crew ?? []), kind: "movie", limit: limit)
    }

    /// A filmography by how well known the titles are, without talk shows, news and award galas (guest appearances
    /// that would bury the actual work) and with only the director's chair from the crew.
    static func known(cast: [Credit], crew: [Credit]) -> [Title] {
        let sideshows: Set<Int> = [10763, 10767]
        return (cast + crew.filter { $0.job == "Director" }).map(\.title)
            .filter { sideshows.isDisjoint(with: $0.genreIds ?? []) }
            .sorted { ($0.voteCount ?? 0) > ($1.voteCount ?? 0) }
    }

    /// Wishes for a title in one step: a film as it is, a series with every season that isn't there or wished for yet.
    /// Returns Jellyseerr's request status (2 = approved).
    func requestAll(_ title: Title, options: WishOptions = WishOptions()) async throws -> Int {
        guard title.isSeries else { return try await request(title, seasons: nil, options: options) }
        let details = try await details(title)
        let seasons = (details.seasons ?? []).map(\.seasonNumber).filter { number in
            number > 0 && (details.mediaInfo?.status(ofSeason: number, in4K: options.is4K) ?? SeerrStatus.none) == SeerrStatus.none
        }
        return try await request(title, seasons: seasons, options: options)
    }

    /// Asks for a film, or for the given seasons of a series. Returns Jellyseerr's request status (2 = approved).
    func request(_ title: Title, seasons: [Int]?, options: WishOptions = WishOptions()) async throws -> Int {
        var body: [String: Any] = ["mediaType": title.isSeries ? "tv" : "movie", "mediaId": title.tmdbID]
        if title.isSeries { body["seasons"] = seasons ?? [] }
        body.merge(options.body) { _, new in new }
        let data = try await send("request", method: "POST", body: body).0
        return (try? JSONDecoder().decode(Request.self, from: data))?.status ?? 1
    }

    private struct Requests: Decodable { var results: [Request] }

    /// The signed-in user's latest requests, newest first.
    func myRequests(userID: Int, take: Int = 20) async throws -> [Request] {
        let response: Requests = try await get("request", query: "take=\(take)&skip=0&sort=added&filter=all&requestedBy=\(userID)")
        return response.results
    }

    /// Approved wishes that aren't complete yet, most recently changed first: the whole household's for accounts that
    /// may see all requests, otherwise the user's own (Jellyseerr decides).
    func approvedRequests() async throws -> [Request] {
        let response: Requests = try await get("request", query: "take=30&skip=0&sort=modified&filter=processing")
        return response.results
    }

    /// The title behind a request, with poster and current status.
    func title(for request: Request) async throws -> Title? {
        guard let media = request.media else { return nil }
        let stub = Title(tmdbID: media.tmdbId, mediaType: media.mediaType)
        let details = try await details(stub)
        return Title(tmdbID: details.id, mediaType: media.mediaType, title: details.title, name: details.name,
                     releaseDate: details.releaseDate, firstAirDate: details.firstAirDate, overview: details.overview,
                     posterPath: details.posterPath, backdropPath: details.backdropPath, voteAverage: details.voteAverage,
                     mediaInfo: details.mediaInfo)
    }

    // MARK: Finding the server

    /// Likely addresses next to the Jellyfin server – jellyfin.example.com → jellyseerr.example.com, seerr.…, requests.… –
    /// and Jellyseerr's default port 5055 on the same machine.
    static func candidates(near jellyfin: [URL]) -> [URL] {
        var urls: [URL] = []
        for server in jellyfin {
            guard let host = server.host(percentEncoded: false), let scheme = server.scheme else { continue }
            var labels = host.split(separator: ".").map(String.init)
            let isAddress = host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
            if !isAddress, labels.count > 2, let first = labels.first {
                for name in ["jellyseerr", "seerr", "requests", "request", "overseerr", "anfragen"] where name != first {
                    labels[0] = first.lowercased().contains("jellyfin") ? first.lowercased().replacingOccurrences(of: "jellyfin", with: name) : name
                    urls.append(URL(string: "https://\(labels.joined(separator: "."))")!)
                }
            }
            urls.append(URL(string: "\(scheme)://\(host):5055")!)
            if scheme == "https" { urls.append(URL(string: "http://\(host):5055")!) }
        }
        return urls.uniqued()
    }

    /// The first candidate that answers like a Jellyseerr server, in the order given.
    static func find(near jellyfin: [URL]) async -> (URL, String)? {
        let candidates = candidates(near: jellyfin)
        let answers = await withTaskGroup(of: (Int, String?).self) { group in
            for (index, url) in candidates.enumerated() {
                group.addTask { (index, try? await SeerrClient(server: url).status(timeout: 3).version) }
            }
            var answers: [Int: String] = [:]
            for await (index, version) in group { if let version { answers[index] = version } }
            return answers
        }
        guard let best = answers.keys.min() else { return nil }
        return (candidates[best], answers[best]!)
    }

    /// Whether a Jellyseerr found next to Jellyfin provably belongs to that Jellyfin server – the condition for signing
    /// in there on its own with the Jellyfin password: it runs on the same machine, or its settings name this Jellyfin's
    /// address. A guessed neighbour such as jellyseerr.synology.me next to name.synology.me may be a stranger's server.
    static func belongs(_ seerr: URL, settings: PublicSettings, to jellyfin: [URL]) -> Bool {
        guard settings.mediaServerType == 2, settings.mediaServerLogin != false else { return false }
        let hosts = Set(jellyfin.compactMap { $0.host(percentEncoded: false)?.lowercased() })
        if let host = seerr.host(percentEncoded: false)?.lowercased(), hosts.contains(host) { return true }
        guard let external = settings.jellyfinExternalHost?.trimmingCharacters(in: .whitespaces), !external.isEmpty,
              let url = URL(string: external.contains("://") ? external : "https://\(external)"),
              let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        return hosts.contains(host)
    }

    /// Accepts "jellyseerr.example.com", "192.168.1.5:5055" or a copied web link.
    static func address(from text: String) -> [URL] {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard !value.isEmpty else { return [] }
        if value.contains("://") { return URL(string: value).map { [$0] } ?? [] }
        return ["https://\(value)", "http://\(value)", "http://\(value):5055"].compactMap(URL.init(string:))
    }
}

/// Jellyseerr's media status, in the words of the app.
enum SeerrStatus: Equatable {
    case none, pending, processing, partial, available

    init(_ code: Int?) {
        switch code {
        case 2: self = .pending
        case 3: self = .processing
        case 4: self = .partial
        case 5: self = .available
        default: self = .none
        }
    }

    var label: String? {
        switch self {
        case .none: nil
        case .pending: String(localized: "Gewünscht", comment: "Jellyseerr status: the title was requested")
        case .processing: String(localized: "Wird geladen", comment: "Jellyseerr: requested title is being downloaded")
        case .partial: String(localized: "Teilweise da", comment: "Jellyseerr status: some seasons are in the library")
        case .available: String(localized: "In deiner Bibliothek")
        }
    }

    var symbol: String {
        switch self {
        case .none: "plus"
        case .pending: "clock"
        case .processing: "arrow.down"
        case .partial: "circle.lefthalf.filled"
        case .available: "checkmark"
        }
    }
}

/// How far the downloads of one title are, summed up for a card or the title's page.
struct DownloadProgress: Equatable {
    enum Phase: Equatable {
        case downloading, queued, paused, importing, stalled

        init(_ status: String?, done: Bool) {
            switch status?.lowercased() {
            case "downloading": self = .downloading
            case "paused": self = .paused
            case "queued", "delay": self = .queued
            case "completed": self = .importing
            case "failed", "warning", "downloadclientunavailable": self = .stalled
            default: self = done ? .importing : .downloading
            }
        }
    }

    /// One download; for series an episode ("S1 E3"), for films without a label.
    struct Part: Equatable {
        var label: String?
        var fraction: Double
        var phase: Phase
    }

    var phase: Phase
    /// Share of all bytes already there, 0…1.
    var fraction: Double
    /// Seconds until the last running download is done, when the download client can tell.
    var remaining: TimeInterval?
    var parts: [Part]

    init?(_ downloads: [SeerrClient.Download], now: Date = Date()) {
        guard !downloads.isEmpty else { return nil }
        func share(of download: SeerrClient.Download) -> Double {
            guard let size = download.size, size > 0 else { return 0 }
            return (size - min(max(download.sizeLeft ?? size, 0), size)) / size
        }
        func state(of download: SeerrClient.Download) -> Phase {
            Phase(download.status, done: download.sizeLeft == 0 && (download.size ?? 0) > 0)
        }
        // The episodes of a season pack each list the whole pack: count every download once.
        var counted = Set<String>(), total = 0.0, left = 0.0
        for (index, download) in downloads.enumerated() where counted.insert(download.downloadId ?? "#\(index)").inserted {
            let size = max(download.size ?? 0, 0)
            total += size
            left += min(max(download.sizeLeft ?? size, 0), size)
        }
        self.fraction = total > 0 ? (total - left) / total : 0

        let phases = downloads.map(state(of:))
        phase = [Phase.downloading, .stalled, .paused, .queued].first { phases.contains($0) } ?? .importing

        remaining = downloads.filter { state(of: $0) == .downloading }.compactMap { download -> TimeInterval? in
            if let text = download.estimatedCompletionTime, let date = Self.date(text) {
                let seconds = date.timeIntervalSince(now)
                if seconds > 0 { return seconds }
            }
            return download.timeLeft.flatMap(Self.seconds)
        }.max()

        parts = downloads.sorted {
            ($0.episode?.seasonNumber ?? 0, $0.episode?.episodeNumber ?? 0) < ($1.episode?.seasonNumber ?? 0, $1.episode?.episodeNumber ?? 0)
        }.map { download in
            Part(label: download.episode.map { String(localized: "S\($0.seasonNumber) · F\($0.episodeNumber)") }, fraction: share(of: download), phase: state(of: download))
        }
    }

    /// "42 %", rounded down so 100 % only shows once everything is there.
    static func percent(_ fraction: Double) -> String {
        String(localized: "\(Int((fraction * 100).rounded(.down))) %", comment: "Percentage; German puts a space before the sign")
    }
    var percent: String { Self.percent(fraction) }

    /// The state in a few words: "Lädt · 42 %", "In der Warteschlange" …
    var summary: String {
        switch phase {
        case .downloading: String(localized: "Lädt · \(percent)", comment: "Download state with percentage, e.g. Lädt · 42 %")
        case .queued: String(localized: "In der Warteschlange")
        case .paused: String(localized: "Pausiert · \(percent)", comment: "Download state with percentage")
        case .importing: String(localized: "Wird importiert", comment: "Download finished, being moved into the library")
        case .stalled: String(localized: "Download hängt · \(percent)", comment: "Download state with percentage")
        }
    }

    var remainingText: String? {
        guard phase == .downloading, let remaining else { return nil }
        return remaining < 60 ? String(localized: "gleich fertig", comment: "Download time left: less than a minute")
            : String(localized: "noch \(Format.duration(remaining))", comment: "Download time left, e.g. noch 12 Min.")
    }

    /// The line under a poster: "42 % · noch 12 Min.", or the state when nothing is running.
    var cardText: String {
        guard phase == .downloading else { return summary }
        return remainingText.map { "\(percent) · \($0)" } ?? summary
    }

    static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    /// Radarr's and Sonarr's "hh:mm:ss" or "d.hh:mm:ss", seconds possibly with a fraction.
    static func seconds(_ text: String) -> TimeInterval? {
        var clock = Substring(text), days: Double? = 0
        if let dot = text.firstIndex(of: "."), let colon = text.firstIndex(of: ":"), dot < colon {
            days = Double(text[..<dot])
            clock = text[text.index(after: dot)...]
        }
        let parts = clock.split(separator: ":").map { Double($0) }
        guard let days, parts.count == 3, let h = parts[0], let m = parts[1], let s = parts[2] else { return nil }
        let total = days * 86_400 + h * 3600 + m * 60 + s
        return total > 0 ? total : nil
    }
}

enum SeerrError: LocalizedError, Equatable {
    case unreachable, signedOut, wrongPassword, jellyfinRefused
    case rejected(String)
    case forbidden(String?)
    case server(Int, String?)

    var errorDescription: String? {
        switch self {
        case .unreachable: String(localized: "Jellyseerr ist unter dieser Adresse nicht erreichbar.")
        case .signedOut: String(localized: "Die Anmeldung bei Jellyseerr ist abgelaufen.")
        case .wrongPassword: String(localized: "Benutzername oder Passwort stimmen nicht.")
        case .jellyfinRefused: String(localized: "Jellyseerr konnte dich nicht bei Jellyfin anmelden. Meist ist das Passwort falsch oder dein Jellyfin-Konto hat die erlaubte Zahl gleichzeitiger Anmeldungen erreicht – dann ein anderes Gerät abmelden und erneut versuchen.")
        case .rejected(let message): String(localized: "Jellyseerr lehnt die Anmeldung ab: \(message)")
        case .forbidden(let message):
            message.map { String(localized: "Jellyseerr erlaubt das nicht: \($0)") } ?? String(localized: "Dein Jellyseerr-Konto darf das nicht.")
        case .server(let code, let message):
            message.map { String(localized: "Jellyseerr meldet einen Fehler (\(code)): \($0).") }
                ?? String(localized: "Jellyseerr meldet einen Fehler (\(code)).")
        }
    }
}

/// The Jellyseerr sign-in of one Jellyfin profile.
struct SeerrAccount: Codable, Equatable {
    var server: URL
    var cookie: String
    var userID: Int
    var name: String
    /// The Jellyfin account behind it; missing for Jellyseerr's own accounts and sign-ins from before version 2.5.
    var jellyfinName: String?

    init(server: URL, cookie: String, user: SeerrClient.User) {
        self.server = server
        self.cookie = cookie
        userID = user.id
        name = user.name
        jellyfinName = user.jellyfinUsername
    }

    var client: SeerrClient { SeerrClient(server: server, cookie: cookie) }

    /// Whether this is the account of that Jellyfin user, so their profile can sign in to it again.
    func belongs(toJellyfinUser user: String) -> Bool { (jellyfinName ?? name).caseInsensitiveCompare(user) == .orderedSame }
}
