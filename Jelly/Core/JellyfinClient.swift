import CryptoKit
import Foundation
import os

struct JellyfinClient: Sendable {
    let server: URL
    var token: String?
    let deviceID: String
    /// Whether GET answers are read from or written to the disk cache (only the start screen uses it).
    var cache = ResponseCache.Mode.off
    /// Kids profile: only items up to this age rating (Jellyfin's rating name, e.g. "FSK-12").
    var maxRating: String?
    /// Another server than the active one: the account its answers are marked with (`BaseItem.origin`).
    var origin: String?

    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    /// How the server lists this device in its dashboard and sessions; the iPhone and iPad app sets "iPhone" or "iPad"
    /// at launch.
    nonisolated(unsafe) static var deviceName = "Apple TV"
    static let listFields = "Overview,PrimaryImageAspectRatio,Genres,ProviderIds"

    var authorization: String {
        var header = #"MediaBrowser Client="Jelly", Device="\#(Self.deviceName)", DeviceId="\#(deviceID)", Version="\#(Self.version)""#
        if let token, !token.isEmpty { header += #", Token="\#(token)""# }
        return header
    }

    // MARK: Transport

    func url(_ path: String, query: [String: String] = [:]) -> URL {
        var components = URLComponents(url: server.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components.url!
    }

    func send(_ path: String, method: String = "GET", query: [String: String] = [:], body: Any? = nil, timeout: TimeInterval = 20) async throws -> Data {
        let address = url(path, query: query)
        if method == "GET", cache == .only {
            guard let data = ResponseCache.read(address) else { throw JellyError.server(0) }
            return data
        }
        var request = URLRequest(url: address, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let started = Date()
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            // Which request failed, after how long and over which address – for "Zeitüberschreitung" and the like.
            // Short timeouts are probes (finding the server, the home address) whose failures are expected.
            if (error as? URLError)?.code != .cancelled, timeout >= 15 {
                Diagnostics.log(String(format: "http %@ %@ failed after %.1fs via %@: %@", method, path, Date().timeIntervalSince(started),
                                       Self.route(server), (error as? URLError).map { "URLError \($0.code.rawValue)" } ?? "\(error)"))
            }
            // Cancellation stays a URLError (screens ignore it); everything else becomes a message that names the server.
            if let urlError = error as? URLError, urlError.code != .cancelled {
                let host = [server.host(), server.port.map(String.init)].compactMap { $0 }.joined(separator: ":")
                throw JellyError.connection(code: urlError.code.rawValue, host: host, seconds: Int(Date().timeIntervalSince(started).rounded()))
            }
            throw error
        }
        let elapsed = Date().timeIntervalSince(started)
        if elapsed > 5 {
            Diagnostics.log(String(format: "http %@ %@ slow %.1fs via %@", method, path, elapsed, Self.route(server)))
        }
        guard let http = response as? HTTPURLResponse else { throw JellyError.server(0) }
        ServerClock.note(http.value(forHTTPHeaderField: "Date"), from: server)
        if !(200..<300).contains(http.statusCode) {
            Diagnostics.log("http \(method) \(path) status \(http.statusCode) via \(Self.route(server))")
        }
        switch http.statusCode {
        case 200..<300:
            if method == "GET", cache == .store { ResponseCache.write(data, for: address) }
            return data
        case 401: throw JellyError.unauthorized
        case 403: throw JellyError.forbidden
        default: throw JellyError.server(http.statusCode)
        }
    }

    /// "home 192.168.…" or "internet <host>" without the token or path, for the log.
    static func route(_ server: URL) -> String {
        let host = server.host() ?? "?"
        return "\(isHome(host) ? "home" : "internet") \(host)"
    }

    /// Whether a host is an address inside a home network or VPN, where plain http is fine.
    static func isHome(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return host.hasSuffix(".local") || (parts.count == 4 && (parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 100 && (64...127).contains(parts[1]))))
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        marked(try JSONDecoder.jellyfin.decode(T.self, from: await send(path, query: query)))
    }

    private func marked<T>(_ answer: T) -> T {
        guard let origin, let titles = answer as? HasOrigin else { return answer }
        return titles.from(origin) as? T ?? answer
    }

    /// Jellyfin 10.9 moved user-scoped routes. Older servers answer 404 on the new paths.
    private func send(_ path: String, legacy: String, method: String = "GET", query: [String: String] = [:]) async throws -> Data {
        do { return try await send(path, method: method, query: query) }
        catch JellyError.server(404) {
            var legacyQuery = query
            legacyQuery["userId"] = nil
            return try await send(legacy, method: method, query: legacyQuery)
        }
    }

    private func get<T: Decodable>(_ path: String, legacy: String, query: [String: String] = [:]) async throws -> T {
        marked(try JSONDecoder.jellyfin.decode(T.self, from: await send(path, legacy: legacy, query: query)))
    }

    // MARK: Authentication

    func publicInfo(timeout: TimeInterval = 8) async throws -> PublicSystemInfo {
        let data = try await send("System/Info/Public", timeout: timeout)
        let info = try JSONDecoder.jellyfin.decode(PublicSystemInfo.self, from: data)
        guard info.id != nil else { throw JellyError.serverNotFound }
        return info
    }

    func publicUsers() async throws -> [UserDto] {
        try await get("Users/Public")
    }

    func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        try await signIn("Users/AuthenticateByName", body: ["Username": username, "Pw": password])
    }

    /// Jellyfin answers 403 after a correct password when the account is disabled or at its session limit.
    private func signIn(_ path: String, body: [String: String]) async throws -> AuthenticationResult {
        do {
            return try JSONDecoder.jellyfin.decode(AuthenticationResult.self, from: await send(path, method: "POST", body: body))
        } catch JellyError.forbidden {
            throw JellyError.loginRejected
        }
    }

    func quickConnectEnabled() async -> Bool {
        (try? JSONDecoder().decode(Bool.self, from: await send("QuickConnect/Enabled", timeout: 6))) ?? false
    }

    func quickConnectInitiate() async throws -> QuickConnectState {
        do {
            return try JSONDecoder.jellyfin.decode(QuickConnectState.self, from: await send("QuickConnect/Initiate", method: "POST"))
        } catch JellyError.server(let code) where code == 404 || code == 405 {
            return try await get("QuickConnect/Initiate")
        } catch JellyError.unauthorized, JellyError.forbidden {
            throw JellyError.quickConnectDisabled
        }
    }

    func quickConnectState(secret: String) async throws -> QuickConnectState {
        try await get("QuickConnect/Connect", query: ["secret": secret])
    }

    /// Approves another device's Quick Connect code with this signed-in account.
    func quickConnectAuthorize(code: String) async throws {
        _ = try await send("QuickConnect/Authorize", method: "POST", query: ["code": code])
    }

    func authenticate(quickConnectSecret secret: String) async throws -> AuthenticationResult {
        try await signIn("Users/AuthenticateWithQuickConnect", body: ["Secret": secret])
    }

    /// The age ratings the server knows, for choosing a kids profile's limit.
    func parentalRatings() async throws -> [ParentalRating] {
        try await get("Localization/ParentalRatings")
    }

    func currentUser() async throws -> UserDto {
        try await get("Users/Me")
    }

    func logout() async {
        _ = try? await send("Sessions/Logout", method: "POST", timeout: 5)
    }

    // MARK: Library

    /// Kids profile: drops titles rated above the limit from a list the server didn't filter.
    private func kidsSafe(_ items: [BaseItem]) -> [BaseItem] {
        guard let maxRating else { return items }
        return items.filter { KidsPIN.allows($0.officialRating, max: maxRating) }
    }

    /// The same for a list that may hold episodes: those mostly carry no rating of their own, their series' counts.
    func kidsSafeEpisodes(_ items: [BaseItem], user: String) async -> [BaseItem] {
        let safe = kidsSafe(items)
        let series = Set(safe.compactMap(\.seriesId))
        guard maxRating != nil, !series.isEmpty else { return safe }
        // Series have no series above them, so this asks once. No answer: rather a gap than a title above the limit.
        let query = ItemQuery(types: ["Series"], limit: series.count, ids: series.sorted())
        let allowed = Set(((try? await self.items(user: user, query).items) ?? []).map(\.id))
        return safe.filter { $0.seriesId.map(allowed.contains) ?? true }
    }

    /// What an age limit compares: the title's rating, for an episode its series' one. Empty: there is none; nil: no answer.
    func ageRating(of item: BaseItem, user: String) async -> String? {
        if let own = item.officialRating, !own.isEmpty { return own }
        guard let seriesID = item.seriesId else { return "" }
        guard let series = try? await self.item(user: user, id: seriesID) else { return nil }
        return series.officialRating ?? ""
    }

    func listQueryForTesting(_ user: String) -> [String: String] { listQuery(user) }

    private func listQuery(_ user: String, _ extra: [String: String] = [:]) -> [String: String] {
        var query = ["userId": user, "Fields": Self.listFields, "EnableUserData": "true", "ImageTypeLimit": "1",
                     "EnableImageTypes": "Primary,Backdrop,Thumb,Logo"].merging(extra) { $1 }
        if let maxRating { query["MaxOfficialRating"] = maxRating }
        return query
    }

    func views(user: String) async throws -> [BaseItem] {
        let page: ItemsResponse = try await get("UserViews", legacy: "Users/\(user)/Views", query: ["userId": user])
        return page.items
    }

    /// `fields` replaces the usual list fields, e.g. to add MediaSources for quality badges.
    func resume(user: String, limit: Int = 16, fields: String? = nil) async throws -> [BaseItem] {
        try await resumePage(user: user, limit: limit, fields: fields).items
    }

    func nextUp(user: String, seriesID: String? = nil, limit: Int = 16, fields: String? = nil) async throws -> [BaseItem] {
        try await nextUpPage(user: user, seriesID: seriesID, limit: limit, fields: fields).items
    }

    /// Part of a list, and whether the server has nothing behind it.
    struct Page: Sendable {
        var items: [BaseItem]
        var isLast: Bool
    }

    func resumePage(user: String, start: Int = 0, limit: Int, fields: String? = nil) async throws -> Page {
        try await page("UserItems/Resume", legacy: "Users/\(user)/Items/Resume", user: user, ["MediaTypes": "Video"], start: start, limit: limit, fields: fields)
    }

    func nextUpPage(user: String, seriesID: String? = nil, start: Int = 0, limit: Int, fields: String? = nil) async throws -> Page {
        // In the row, begun episodes stand in "Weiterschauen" already. Asked for one series, the begun episode is the answer.
        var extra = ["EnableResumable": seriesID == nil ? "false" : "true"]
        if let seriesID { extra["SeriesId"] = seriesID }
        return try await page("Shows/NextUp", user: user, extra, start: start, limit: limit, fields: fields)
    }

    private func page(_ path: String, legacy: String? = nil, user: String, _ extra: [String: String], start: Int, limit: Int, fields: String?) async throws -> Page {
        var query = listQuery(user, extra.merging(["Limit": "\(limit)"]) { $1 })
        // Only then: the address of the first page is also the name its answer has on disk.
        if start > 0 { query["StartIndex"] = "\(start)" }
        if let fields { query["Fields"] = fields }
        let answer: ItemsResponse
        if let legacy { answer = try await get(path, legacy: legacy, query: query) } else { answer = try await get(path, query: query) }
        // No server lists extras here today; should one ever do, a trailer is still nothing to go on with.
        return Page(items: await kidsSafeEpisodes(answer.items.filter { !$0.isExtra }, user: user), isLast: answer.items.count < limit)
    }

    func latest(user: String, parentID: String, limit: Int = 20) async throws -> [BaseItem] {
        await kidsSafeEpisodes(try await get("Items/Latest", legacy: "Users/\(user)/Items/Latest",
                                             query: listQuery(user, ["ParentId": parentID, "Limit": "\(limit)", "GroupItems": "true"])), user: user)
    }

    /// Added last, watched ones too: the server leaves those out of `latest`.
    func addedLast(user: String, parentID: String) async throws -> [BaseItem] {
        try await items(user: user, .init(parentID: parentID, sortBy: "DateCreated", sortOrder: "Descending", limit: 20)).items
    }

    struct ItemQuery: Equatable {
        var types = ["Movie", "Series"]
        var parentID: String?
        var search: String?
        var sortBy = "SortName"
        var sortOrder = "Ascending"
        var filters: [String] = []
        var genres: [String] = []
        var years: [Int] = []
        var minRating: Int?
        var start = 0
        var limit = 60
        var personID: String?
        /// Film series as one entry each (the server's collections) instead of their films one by one.
        var groupsCollections = false
        /// Only these items, e.g. the films of a series Jelly grouped itself.
        var ids: [String] = []
        /// Overrides the default list fields, e.g. "MediaSources" for bitrates.
        var fields: String?
    }

    func items(user: String, _ q: ItemQuery) async throws -> ItemsResponse {
        var query = listQuery(user, [
            "Recursive": "true", "IncludeItemTypes": q.types.joined(separator: ","), "SortBy": q.sortBy,
            "SortOrder": q.sortOrder, "StartIndex": "\(q.start)", "Limit": "\(q.limit)", "EnableTotalRecordCount": "true"
        ])
        if let parent = q.parentID { query["ParentId"] = parent }
        if let search = q.search, !search.isEmpty { query["SearchTerm"] = search }
        if !q.filters.isEmpty { query["Filters"] = q.filters.joined(separator: ",") }
        if !q.genres.isEmpty { query["Genres"] = q.genres.joined(separator: "|") }
        if !q.years.isEmpty { query["Years"] = q.years.map(String.init).joined(separator: ",") }
        if let rating = q.minRating { query["MinCommunityRating"] = "\(rating)" }
        if let person = q.personID { query["PersonIds"] = person }
        if q.groupsCollections { query["CollapseBoxSetItems"] = "true" }
        if !q.ids.isEmpty { query["Ids"] = q.ids.joined(separator: ",") }
        if let fields = q.fields { query["Fields"] = fields }
        var page: ItemsResponse = try await get("Items", query: query)
        page.items = await kidsSafeEpisodes(page.items, user: user)
        return page
    }

    /// The genres that occur in a library, for its filter menu.
    func genres(user: String, parentID: String?, types: [String]) async throws -> [String] {
        var query = ["userId": user, "IncludeItemTypes": types.joined(separator: ","), "SortBy": "SortName", "EnableImages": "false",
                     "EnableTotalRecordCount": "false"]
        if let parentID { query["ParentId"] = parentID }
        if let maxRating { query["MaxOfficialRating"] = maxRating }
        let page: ItemsResponse = try await get("Genres", query: query)
        return page.items.map(\.name)
    }

    func item(user: String, id: String) async throws -> BaseItem {
        try await get("Items/\(id)", legacy: "Users/\(user)/Items/\(id)", query: ["userId": user])
    }

    // "Meine Liste"

    /// Jellyfin's numbers are 32 hex digits. Anything else has to stay out of `Ids`: the server skips what it can't read, and
    /// when nothing readable is left it answers with the whole library.
    static func usableIDs(_ ids: [String]) -> [String] {
        ids.map { $0.replacingOccurrences(of: "-", with: "").lowercased() }.filter { $0.count == 32 && $0.allSatisfy(\.isHexDigit) }
    }

    /// These titles as the server sends them, to keep on disk; read with `titles(_:asked:)`. At most 100 at a time: a little more than
    /// twice as many don't fit in an address. Unlike `item(user:id:)` this keeps to the age limit of a kids profile.
    func titlesData(user: String, ids: [String]) async throws -> Data? {
        let ids = Self.usableIDs(ids)
        guard !ids.isEmpty else { return nil }
        return try await send("Items", query: listQuery(user, ["Recursive": "true", "Ids": ids.joined(separator: ","), "Limit": "\(ids.count)",
                                                               "Fields": "PrimaryImageAspectRatio,ProviderIds,DateCreated"]))
    }

    /// One title in the same form; `nil` if the server doesn't have it. The age limit is up to `titles(_:asked:)`.
    func singleData(user: String, id: String) async throws -> Data? {
        do {
            return Data(#"{"Items":["#.utf8) + (try await send("Items/\(id)", query: ["userId": user])) + Data("]}".utf8)
        } catch JellyError.server {
            return nil
        }
    }

    /// The titles of such an answer, without anything that wasn't asked for and without what is above the age limit.
    func titles(_ data: Data, asked ids: Set<String>) -> [BaseItem] {
        guard let page = try? JSONDecoder.jellyfin.decode(ItemsResponse.self, from: data) else { return [] }
        let items = kidsSafe(page.items.filter { ids.contains($0.id) })
        return origin.map(items.from) ?? items
    }

    /// The films and series of these years that have a TMDB number, with little more than their numbers. Jellyfin has no way to
    /// ask for one number: `AnyProviderIdEquals` is Emby's, Jellyfin ignores it and answers with everything.
    func numberedTitles(user: String, years: [Int]) async throws -> [BaseItem] {
        guard !years.isEmpty else { return [] }
        let page: ItemsResponse = try await get("Items", query: listQuery(user, [
            "Recursive": "true", "IncludeItemTypes": "Movie,Series", "HasTmdbId": "true", "Years": years.map(String.init).joined(separator: ","),
            "Fields": "ProviderIds", "EnableUserData": "false", "EnableImages": "false", "EnableTotalRecordCount": "false"]))
        return kidsSafe(page.items)
    }

    func seasons(user: String, seriesID: String) async throws -> [BaseItem] {
        let page: ItemsResponse = try await get("Shows/\(seriesID)/Seasons", query: listQuery(user, ["Fields": Self.listFields + ",LocalTrailerCount,SpecialFeatureCount"]))
        return page.items
    }

    func episodes(user: String, seriesID: String, seasonID: String? = nil) async throws -> [BaseItem] {
        var query = listQuery(user, ["Fields": "Overview,PrimaryImageAspectRatio,MediaSources"])
        if let seasonID { query["SeasonId"] = seasonID }
        let page: ItemsResponse = try await get("Shows/\(seriesID)/Episodes", query: query)
        return page.items
    }

    func similar(user: String, id: String) async throws -> [BaseItem] {
        let page: ItemsResponse = try await get("Items/\(id)/Similar", query: listQuery(user, ["Limit": "16"]))
        return kidsSafe(page.items)
    }

    /// "LocalTrailers" or "SpecialFeatures" of a film, series, season or episode (see `Extras`).
    func extras(user: String, of id: String, _ kind: String) async throws -> [BaseItem] {
        kidsSafe(try await get("Items/\(id)/\(kind)", legacy: "Users/\(user)/Items/\(id)/\(kind)", query: ["userId": user]))
    }

    func setFavorite(user: String, id: String, _ favorite: Bool) async throws {
        _ = try await send("UserFavoriteItems/\(id)", legacy: "Users/\(user)/FavoriteItems/\(id)",
                           method: favorite ? "POST" : "DELETE", query: ["userId": user])
    }

    /// `date`: when it was watched, if not just now.
    func setPlayed(user: String, id: String, _ played: Bool, at date: Date? = nil) async throws {
        var query = ["userId": user]
        if let date { query["datePlayed"] = JellyDate.string(date) }
        _ = try await send("UserPlayedItems/\(id)", legacy: "Users/\(user)/PlayedItems/\(id)",
                           method: played ? "POST" : "DELETE", query: query)
    }

    // MARK: Images

    enum ImageKind: String { case primary = "Primary", backdrop = "Backdrop", thumb = "Thumb", logo = "Logo" }

    func imageURL(item id: String, kind: ImageKind, tag: String?, width: Int, index: Int = 0) -> URL {
        var query = ["maxWidth": "\(width)", "quality": "90"]
        if let tag { query["tag"] = tag }
        let path = kind == .backdrop ? "Items/\(id)/Images/Backdrop/\(index)" : "Items/\(id)/Images/\(kind.rawValue)"
        return url(path, query: query)
    }

    func userImageURL(user id: String, tag: String?, width: Int = 400) -> URL {
        var query = ["maxWidth": "\(width)", "quality": "90"]
        if let tag { query["tag"] = tag }
        return url("Users/\(id)/Images/Primary", query: query)
    }

    // MARK: Playback

    /// Declares that the Apple TV can play every container and codec directly. The app never asks for transcoding.
    static var deviceProfile: [String: Any] {
        let embedded = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "pgs", "pgssub", "dvdsub", "dvbsub", "sub", "idx", "mov_text", "ttml", "smi"]
        let external = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt"]
        return [
            "Name": "Jelly tvOS",
            "MaxStreamingBitrate": 1_000_000_000,
            "MaxStaticBitrate": 1_000_000_000,
            "DirectPlayProfiles": [["Type": "Video"], ["Type": "Audio"]],
            "TranscodingProfiles": [],
            "ContainerProfiles": [],
            "CodecProfiles": [],
            "SubtitleProfiles": embedded.map { ["Format": $0, "Method": "Embed"] } + external.map { ["Format": $0, "Method": "External"] }
        ]
    }

    struct PlaybackInfoResponse: Decodable {
        var mediaSources: [MediaSource]
        var playSessionId: String?
        var errorCode: String?
    }

    func playbackInfo(user: String, itemID: String, mediaSourceID: String? = nil) async throws -> PlaybackInfoResponse {
        var body: [String: Any] = [
            "UserId": user, "DeviceProfile": Self.deviceProfile, "EnableDirectPlay": true,
            "EnableDirectStream": false, "EnableTranscoding": false, "AllowVideoStreamCopy": false,
            "AllowAudioStreamCopy": false, "AutoOpenLiveStream": true, "MaxStreamingBitrate": 1_000_000_000
        ]
        if let mediaSourceID { body["MediaSourceId"] = mediaSourceID }
        let data = try await send("Items/\(itemID)/PlaybackInfo", method: "POST", query: ["userId": user], body: body)
        return try JSONDecoder.jellyfin.decode(PlaybackInfoResponse.self, from: data)
    }

    /// HLS/fMP4 with stream copy. The video is copied bit for bit (Dolby Vision survives as `dvh1`/`dvcC`,
    /// HDR10+ as SEI); audio is copied or, if the plan asks for it, converted losslessly to FLAC.
    static func remuxProfile(audio: String, dolbyVisionProfile7: Bool) -> [String: Any] {
        var ranges = "SDR|HDR10|HDR10Plus|HLG|DOVI|DOVIWithHDR10|DOVIWithHLG|DOVIWithSDR|DOVIWithHDR10Plus"
        if dolbyVisionProfile7 { ranges += "|DOVIWithEL|DOVIWithELHDR10Plus" }
        return [
            "Name": "Jelly tvOS",
            "MaxStreamingBitrate": 1_000_000_000,
            "MaxStaticBitrate": 1_000_000_000,
            "DirectPlayProfiles": [["Container": "mp4,m4v,mov", "Type": "Video", "VideoCodec": "hevc,h264", "AudioCodec": "aac,ac3,eac3"]],
            "TranscodingProfiles": [[
                "Container": "mp4", "Type": "Video", "VideoCodec": "hevc,h264", "AudioCodec": audio, "Protocol": "hls",
                "Context": "Streaming", "MaxAudioChannels": "8", "MinSegments": 2, "BreakOnNonKeyFrames": true
            ]],
            "CodecProfiles": [[
                "Type": "Video", "Codec": "hevc",
                "Conditions": [["Condition": "EqualsAny", "Property": "VideoRangeType", "IsRequired": false, "Value": ranges]]
            ]],
            "SubtitleProfiles": ["srt", "subrip", "ass", "ssa", "vtt", "webvtt"].map { ["Format": $0, "Method": "External"] }
        ]
    }

    /// Reasons that only concern the container or audio. Anything else would mean re-encoding the video.
    static let copyOnlyReasons: Set = ["ContainerNotSupported", "ContainerBitrateExceedsLimit", "AudioCodecNotSupported",
                                       "AudioChannelsNotSupported", "AudioProfileNotSupported", "AudioSampleRateNotSupported",
                                       "AudioBitDepthNotSupported", "AudioBitrateNotSupported", "SubtitleCodecNotSupported"]

    struct RemuxStream { let url: URL; let playSessionID: String?; let reasons: [String] }

    func remuxStream(user: String, itemID: String, sourceID: String, audioIndex: Int?, plan: PlaybackPlan) async throws -> RemuxStream {
        var profile = Self.remuxProfile(audio: plan.remuxAudio, dolbyVisionProfile7: DeviceCapabilities.current.dolbyVisionProfile7)
        if let limit = plan.maxBitrate { profile["MaxStreamingBitrate"] = limit }
        var body: [String: Any] = [
            "UserId": user, "DeviceProfile": profile,
            "MediaSourceId": sourceID, "SubtitleStreamIndex": -1,
            "EnableDirectPlay": false, "EnableDirectStream": true, "EnableTranscoding": true,
            "AllowVideoStreamCopy": true, "AllowAudioStreamCopy": true, "AutoOpenLiveStream": true,
            "MaxStreamingBitrate": plan.maxBitrate ?? 1_000_000_000
        ]
        if let audioIndex { body["AudioStreamIndex"] = audioIndex }
        let data = try await send("Items/\(itemID)/PlaybackInfo", method: "POST", query: ["userId": user], body: body)
        let info = try JSONDecoder.jellyfin.decode(PlaybackInfoResponse.self, from: data)
        guard let path = info.mediaSources.first(where: { $0.id == sourceID })?.transcodingUrl ?? info.mediaSources.first?.transcodingUrl,
              let url = URL(string: server.absoluteString.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) + path)
        else { throw JellyError.unsupported }
        let reasons = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "TranscodeReasons" }?.value?.split(separator: ",").map(String.init) ?? []
        // Away from home with a limit, the server may convert; let AVFoundation pick from the master playlist.
        if plan.maxBitrate != nil { return RemuxStream(url: url, playSessionID: info.playSessionId, reasons: reasons) }
        guard reasons.allSatisfy(Self.copyOnlyReasons.contains) else { throw JellyError.unsupported }
        return RemuxStream(url: try await copyVariant(of: url), playSessionID: info.playSessionId, reasons: reasons)
    }

    /// The master playlist also offers SDR fallbacks that re-encode the video. Only the stream-copy variant is used.
    private func copyVariant(of master: URL) async throws -> URL {
        var request = URLRequest(url: master, timeoutInterval: 20)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
        let variants = zip(lines, lines.dropFirst()).filter { $0.0.hasPrefix("#EXT-X-STREAM-INF") }.map(\.1)
        guard let variant = variants.first(where: { !$0.contains("AllowVideoStreamCopy=false") }),
              let url = URL(string: variant, relativeTo: master)?.absoluteURL else { throw JellyError.unsupported }
        return url
    }

    /// Ends the server's packaging job right away instead of waiting for its idle timeout.
    func stopEncoding(playSessionID: String?) async {
        guard let playSessionID else { return }
        _ = try? await send("Videos/ActiveEncodings", method: "DELETE", query: ["deviceId": deviceID, "playSessionId": playSessionID], timeout: 5)
    }

    /// Original file bytes (`Static=true`). Jellyfin never transcodes this endpoint.
    func streamURL(itemID: String, source: MediaSource, playSessionID: String?) -> URL {
        var query = ["Static": "true", "MediaSourceId": source.id, "DeviceId": deviceID]
        if let playSessionID { query["PlaySessionId"] = playSessionID }
        return url("Videos/\(itemID)/stream.\(Self.fileExtension(container: source.container))", query: query)
    }

    static func fileExtension(container: String?) -> String {
        let parts = (container ?? "").lowercased().split(separator: ",").map(String.init)
        if parts.contains("mp4") { return "mp4" }
        if parts.contains("matroska") || parts.contains("mkv") { return "mkv" }
        return parts.first ?? "mkv"
    }

    func subtitleURL(itemID: String, sourceID: String, stream: MediaStream) -> URL {
        let format: String
        switch stream.codecName {
        case "ass": format = "ass"
        case "ssa": format = "ssa"
        case "webvtt", "vtt": format = "vtt"
        default: format = "srt"
        }
        return url("Videos/\(itemID)/\(sourceID)/Subtitles/\(stream.index)/Stream.\(format)")
    }

    struct ProgressReport {
        var itemID: String
        var sourceID: String
        var playSessionID: String?
        var seconds: Double
        var isPaused: Bool
        var audioIndex: Int?
        var subtitleIndex: Int?
        var playMethod = "DirectPlay"
        /// Only ends the session; the server keeps the position it has.
        var failed = false
    }

    enum ReportKind: String { case start = "", progress = "/Progress", stopped = "/Stopped" }

    func report(_ kind: ReportKind, _ report: ProgressReport) async throws {
        var body: [String: Any] = [
            "ItemId": report.itemID, "MediaSourceId": report.sourceID, "PositionTicks": Ticks.from(seconds: report.seconds),
            "IsPaused": report.isPaused, "CanSeek": true, "PlayMethod": report.playMethod
        ]
        if let id = report.playSessionID { body["PlaySessionId"] = id }
        if let index = report.audioIndex { body["AudioStreamIndex"] = index }
        body["SubtitleStreamIndex"] = report.subtitleIndex ?? -1
        if report.failed { body["Failed"] = true }
        _ = try await send("Sessions/Playing\(kind.rawValue)", method: "POST", body: body)
    }
}

/// The server's clock, from the Date line of its answers. What several devices write down together is dated in the server's time: the one clock
/// they share, and the one its own dates (`BaseItem.lastPlayed`) are in.
enum ServerClock {
    private static let offsets = OSAllocatedUnfairLock(initialState: [String: TimeInterval]())
    private static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format
    }()

    static func note(_ line: String?, from server: URL, at received: Date = Date()) {
        guard let line, let date = format.date(from: line) else { return }
        // The line has whole seconds.
        offsets.withLock { $0[server.absoluteString] = date.timeIntervalSince(received) + 0.5 }
    }

    /// How far the server's clock is ahead of this device's.
    static func offset(at server: URL) -> TimeInterval { offsets.withLock { $0[server.absoluteString] } ?? 0 }

    /// This device's own time as long as the server hasn't answered.
    static func now(at server: URL, _ here: Date = Date()) -> Date {
        here.addingTimeInterval(offset(at: server))
    }
}

/// Last answers for the start screen on disk, so it appears instantly at launch and refreshes moments later.
/// Keyed by the full address, which contains the user, so profiles never see each other's rows. Only the number of titles doesn't count in
/// "Weiterschauen" and "Nächste Folgen": hiding the first title or bringing back the last one changes it, and the next start still finds its rows.
enum ResponseCache {
    enum Mode: Sendable { case off, only, store }

    private static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Responses", isDirectory: true)

    private static func file(_ url: URL) -> URL {
        let hash = SHA256.hash(data: Data(name(url).utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash)
    }

    static func name(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "&Limit=\(ContinueRows.more)&", with: "&Limit=\(ContinueRows.usual)&")
    }

    static func read(_ url: URL) -> Data? { try? Data(contentsOf: file(url)) }

    static func write(_ data: Data, for url: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(url), options: .atomic)
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: file(url)) }
}
