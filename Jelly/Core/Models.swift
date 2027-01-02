import Foundation

// Jellyfin sends PascalCase keys. The decoder lowercases the first letter so models can use Swift naming.
extension JSONDecoder {
    static let jellyfin: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            let key = path.last!.stringValue
            return AnyKey(key.prefix(1).lowercased() + key.dropFirst())
        }
        return decoder
    }()
}

struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

enum Ticks {
    static let perSecond: Double = 10_000_000
    static func seconds(_ ticks: Int64?) -> Double { Double(ticks ?? 0) / perSecond }
    static func from(seconds: Double) -> Int64 { Int64(max(0, seconds) * perSecond) }
}

struct Session: Codable, Equatable {
    let server: URL
    let token: String
    let userID: String
    let name: String
    var serverID: String?
    var serverName: String?
    var imageTag: String?
}

struct KnownServer: Codable, Hashable, Identifiable {
    let id: String
    var name: String
    var url: URL
    var version: String?
}

// MARK: - Server & users

struct PublicSystemInfo: Decodable {
    var id: String?
    var serverName: String?
    var version: String?
    var productName: String?
    var localAddress: String?
    var startupWizardCompleted: Bool?
}

struct UserDto: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    var primaryImageTag: String?
    var hasPassword: Bool?
    var hasConfiguredPassword: Bool?
    var configuration: Configuration?
    var policy: Policy?

    struct Policy: Decodable, Hashable {
        var isAdministrator: Bool?
        var enableVideoPlaybackTranscoding: Bool?
        var enablePlaybackRemuxing: Bool?
        var remoteClientBitrateLimit: Int?
        var maxActiveSessions: Int?
        var enableContentDownloading: Bool?
        var syncPlayAccess: String?
        /// Searching and adding subtitles, since Jellyfin 10.9; before that only admins could.
        var enableSubtitleManagement: Bool?
    }

    struct Configuration: Decodable, Hashable {
        var audioLanguagePreference: String?
        var subtitleLanguagePreference: String?
        var subtitleMode: String?
        var enableNextEpisodeAutoPlay: Bool?
    }

    var needsPassword: Bool { hasPassword ?? hasConfiguredPassword ?? true }
}

struct AuthenticationResult: Decodable {
    let user: UserDto
    let accessToken: String
    var serverId: String?
}

struct QuickConnectState: Decodable {
    let secret: String
    var code: String?
    var authenticated: Bool?
}

// MARK: - Library items

struct ItemsResponse: Decodable {
    var items: [BaseItem]
    var totalRecordCount: Int?
}

struct UserItemData: Decodable, Hashable {
    var playbackPositionTicks: Int64?
    var playCount: Int?
    var isFavorite: Bool?
    var played: Bool?
    var unplayedItemCount: Int?
    var playedPercentage: Double?
    /// The server's time of the last report while it was playing. Jellyfin 12 notes every one, also during a pause and at the end.
    var lastPlayedDate: String?
}

struct Person: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    var role: String?
    var type: String?
    var primaryImageTag: String?
    /// The account of the other server this person was loaded from (see `BaseItem.origin`).
    var origin: String?
}

/// A film series Jelly put together itself: the films that TMDB puts in one collection.
struct FilmSeries: Decodable, Hashable {
    let collectionID: String
    /// Oldest film first.
    var memberIDs: [String]
    /// The film whose poster and backdrop the series shows: the first one.
    var artworkID: String
    /// Where each film lies, with "Alle Server anzeigen".
    var members: [ItemCopy] = []
}

struct BaseItem: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    var type: String?
    var collectionType: String?
    var overview: String?
    var taglines: [String]?
    var genres: [String]?
    var productionYear: Int?
    var premiereDate: String?
    var officialRating: String?
    var communityRating: Double?
    var criticRating: Double?
    var runTimeTicks: Int64?
    var status: String?
    var seriesId: String?
    var seriesName: String?
    var seasonId: String?
    var seasonName: String?
    var indexNumber: Int?
    var parentIndexNumber: Int?
    var childCount: Int?
    var imageTags: [String: String]?
    var backdropImageTags: [String]?
    var parentBackdropItemId: String?
    var parentBackdropImageTags: [String]?
    var parentLogoItemId: String?
    var parentLogoImageTag: String?
    var parentThumbItemId: String?
    var parentThumbImageTag: String?
    var seriesPrimaryImageTag: String?
    var primaryImageAspectRatio: Double?
    var userData: UserItemData?
    var mediaSources: [MediaSource]?
    var mediaStreams: [MediaStream]?
    var people: [Person]?
    var chapters: [Chapter]?
    var providerIds: [String: String]?
    /// Jellyfin 10.9+ scrubbing thumbnails: media source ID → tile width → layout.
    var trickplay: [String: [String: TrickplayInfo]]?
    /// What kind of bonus material this is ("Trailer", "DeletedScene" …); nil for films, episodes and everything else.
    var extraType: String?
    /// How many extras the server has next to this title; only on detail pages and seasons.
    var localTrailerCount: Int?
    var specialFeatureCount: Int?
    /// Set only on a film series Jelly put together itself (see `FilmSeriesGrid`); the server never sends it.
    var filmSeries: FilmSeries?
    var sortName: String?
    var dateCreated: String?
    /// "Alle Server anzeigen": the account (`Session.key`) of the other server this title was loaded from; `nil` on the
    /// active server. Jelly sets it itself, and `AppModel.account` finds the way back to that server.
    var origin: String?
    /// The same title on further servers.
    var copies: [ItemCopy]?

    static func == (lhs: BaseItem, rhs: BaseItem) -> Bool {
        lhs.id == rhs.id && lhs.origin == rhs.origin && lhs.copies == rhs.copies && lhs.userData == rhs.userData && lhs.name == rhs.name
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var isSeries: Bool { type == "Series" }
    var imdbID: String? { providerIds?["Imdb"]?.nonEmpty }
    /// The title's number at TMDB, as Jellyseerr knows it.
    var tmdbID: Int? { providerIds?["Tmdb"].flatMap { Int($0) } }
    var isEpisode: Bool { type == "Episode" }
    var isExtra: Bool { extraType != nil }
    var isMovie: Bool { type == "Movie" }
    var isPlayable: Bool { ["Movie", "Episode", "Video", "MusicVideo", "Trailer"].contains(type ?? "") }
    var isFolder: Bool { ["CollectionFolder", "BoxSet", "Folder", "Season", "Playlist"].contains(type ?? "") }

    var resumeSeconds: Double { Ticks.seconds(userData?.playbackPositionTicks) }
    var runtimeSeconds: Double { Ticks.seconds(runTimeTicks) }
    var isWatched: Bool { userData?.played ?? false }
    var isFavorite: Bool { userData?.isFavorite ?? false }
    /// When it was played last, on any device, in the server's time. Missing for a series: the server dates only its episodes.
    var lastPlayed: Date? { userData?.lastPlayedDate.flatMap(JellyDate.parse) }

    var progress: Double {
        guard let total = runTimeTicks, total > 0 else { return 0 }
        return min(1, max(0, Double(userData?.playbackPositionTicks ?? 0) / Double(total)))
    }

    var episodeLabel: String? {
        guard isEpisode else { return nil }
        switch (parentIndexNumber, indexNumber) {
        case let (season?, episode?):
            return String(localized: "S\(season) · F\(episode)", comment: "Season and episode number, e.g. S1 · F3 (S = Staffel, F = Folge)")
        case let (season?, nil): return String(localized: "S\(season)", comment: "Season number (S = Staffel)")
        case let (nil, episode?): return String(localized: "F\(episode)", comment: "Episode number (F = Folge)")
        case (nil, nil): return nil
        }
    }

    var runtimeText: String? {
        guard let ticks = runTimeTicks, ticks > 0 else { return nil }
        return Format.duration(Ticks.seconds(ticks))
    }

    var remainingText: String? {
        guard progress > 0, runtimeSeconds > 0 else { return nil }
        return String(localized: "Noch \(Format.duration(runtimeSeconds - resumeSeconds))", comment: "Time left to watch, e.g. Noch 45 Min.")
    }

    /// Year, age rating, runtime and rating joined for metadata rows.
    var metadataLine: String {
        var parts: [String] = []
        if let year = productionYear { parts.append(String(year)) }
        if isSeries, let status, status == "Continuing" {
            parts.append(String(localized: "Laufend", comment: "Series status: still airing"))
        }
        if let rating = officialRating, !rating.isEmpty { parts.append(rating) }
        if !isSeries, let runtime = runtimeText { parts.append(runtime) }
        return parts.joined(separator: "  ·  ")
    }

    var subtitleLine: String {
        if isEpisode {
            return [seriesName, episodeLabel].compactMap { $0 }.joined(separator: " · ")
        }
        let kind = isSeries ? String(localized: "Serie", comment: "Item type: TV series") : runtimeText
        return [productionYear.map(String.init), kind].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Titles of other servers

/// Where a title lies: the account whose server has it (`nil` is the active one) and its ID there.
struct ItemCopy: Decodable, Hashable {
    var origin: String?
    let id: String
}

/// Answers that remember which server they came from, so a title from another server keeps finding its pictures,
/// episodes and files there.
protocol HasOrigin {
    func from(_ origin: String) -> Self
}

extension BaseItem: HasOrigin {
    func from(_ origin: String) -> BaseItem {
        var item = self
        item.origin = origin
        item.people = people?.map { $0.from(origin) }
        return item
    }

    /// The page of the same title on another server.
    func copy(_ copy: ItemCopy) -> BaseItem {
        var item = BaseItem(id: copy.id, name: name, type: type)
        item.origin = copy.origin
        return item
    }

    /// A page of its own for a title this one names, on the same server.
    func related(id: String, name: String, type: String) -> BaseItem {
        var item = BaseItem(id: id, name: name, type: type)
        item.origin = origin
        return item
    }
}

extension Person: HasOrigin {
    func from(_ origin: String) -> Person {
        var person = self
        person.origin = origin
        return person
    }
}

extension ItemsResponse: HasOrigin {
    func from(_ origin: String) -> ItemsResponse { ItemsResponse(items: items.from(origin), totalRecordCount: totalRecordCount) }
}

extension Array: HasOrigin where Element: HasOrigin {
    func from(_ origin: String) -> [Element] { map { $0.from(origin) } }
}

// MARK: - Playback metadata

struct Chapter: Decodable, Hashable {
    var startPositionTicks: Int64
    var name: String?
    var imageTag: String?

    var start: Double { Ticks.seconds(startPositionTicks) }

    /// Chapter titles commonly used for openings and end credits, in the languages found in typical rips.
    var isIntro: Bool { Self.matches(name, ["intro", "opening", "vorspann", "op"]) }
    var isCredits: Bool { Self.matches(name, ["credits", "end credits", "abspann", "outro", "ending", "ed"]) }

    private static func matches(_ name: String?, _ words: [String]) -> Bool {
        guard let name = name?.lowercased().trimmingCharacters(in: .whitespaces) else { return false }
        return words.contains(name) || words.contains { $0.count > 2 && name.hasPrefix($0) }
    }
}

struct TrickplayInfo: Decodable, Hashable {
    var width: Int
    var height: Int
    var tileWidth: Int
    var tileHeight: Int
    var thumbnailCount: Int
    /// Milliseconds between thumbnails.
    var interval: Int
}

struct MediaSource: Decodable, Hashable, Identifiable {
    let id: String
    var name: String?
    var path: String?
    var container: String?
    var size: Int64?
    var bitrate: Int?
    var `protocol`: String?
    var isRemote: Bool?
    var requiresOpening: Bool?
    var supportsDirectPlay: Bool?
    var runTimeTicks: Int64?
    var mediaStreams: [MediaStream]?
    var defaultAudioStreamIndex: Int?
    var defaultSubtitleStreamIndex: Int?
    var transcodingUrl: String?
    var mediaAttachments: [MediaAttachment]?

    var streams: [MediaStream] { mediaStreams ?? [] }
    var video: MediaStream? { streams.first { $0.type == "Video" } }
    var audioStreams: [MediaStream] { streams.filter { $0.type == "Audio" } }
    var subtitleStreams: [MediaStream] { streams.filter { $0.type == "Subtitle" } }

    /// Where a track sits in the file itself. Jellyfin lists separate files first and numbers everything after them, so
    /// with two subtitle files next to a film its first track has the number 2. Nil for a separate file.
    func fileIndex(of stream: MediaStream) -> Int? {
        guard stream.isExternal != true else { return nil }
        return stream.index - streams.filter { $0.isExternal == true && $0.index < stream.index }.count
    }

    /// The number a track of `earlier` has now that files were added.
    func index(of index: Int?, in earlier: MediaSource) -> Int? {
        guard let stream = earlier.streams.first(where: { $0.index == index }) else { return nil }
        return streams.first {
            $0.type == stream.type && $0.path == stream.path && fileIndex(of: $0) == earlier.fileIndex(of: stream)
        }?.index
    }

    /// The separate subtitle file that `earlier` didn't have yet.
    func addedSubtitle(since earlier: MediaSource) -> MediaStream? {
        let known = Set(earlier.subtitleStreams.compactMap { $0.isExternal == true ? $0.path : nil })
        let files = subtitleStreams.filter { $0.isExternal == true }
        if let new = files.first(where: { $0.path != nil && !known.contains($0.path!) }) { return new }
        // A server that keeps its paths to itself: one more file than before, and the last one is taken for it.
        return known.isEmpty && files.allSatisfy { $0.path == nil }
            && files.count > earlier.subtitleStreams.filter { $0.isExternal == true }.count ? files.last : nil
    }
}

/// Files embedded in the container, e.g. the fonts an ASS subtitle track was authored with.
struct MediaAttachment: Decodable, Hashable {
    var index: Int
    var codec: String?
    var fileName: String?
    var mimeType: String?

    var isFont: Bool {
        let type = "\(mimeType ?? "") \(codec ?? "") \(fileName ?? "")".lowercased()
        return ["font", "ttf", "otf", "ttc"].contains { type.contains($0) }
    }
}

struct MediaStream: Decodable, Hashable, Identifiable {
    var type: String
    var index: Int
    var codec: String?
    var codecTag: String?
    var profile: String?
    var language: String?
    var title: String?
    var displayTitle: String?
    var isDefault: Bool?
    var isForced: Bool?
    /// With sound descriptions (SDH), since Jellyfin 10.9.
    var isHearingImpaired: Bool?
    var isExternal: Bool?
    /// Of a separate file, on the server.
    var path: String?
    var isInterlaced: Bool?
    var isTextSubtitleStream: Bool?
    var width: Int?
    var height: Int?
    /// Phones store upright videos lying on their side and note the turn here: 90, -90 or 180.
    var rotation: Int?
    var bitDepth: Int?
    var bitRate: Int?
    var channels: Int?
    var channelLayout: String?
    var videoRange: String?
    var videoRangeType: String?
    var dvProfile: Int?
    var realFrameRate: Double?
    var averageFrameRate: Double?

    var id: Int { index }
    var codecName: String { (codec ?? "").lowercased() }

    /// The picture as it is meant to be seen, after the turn a phone noted.
    var shownSize: CGSize? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return abs(rotation ?? 0) % 180 == 90 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// How far the stored picture has to be turned clockwise to stand upright: 0, 90, 180 or 270.
    var turn: Int { ((-(rotation ?? 0)) % 360 + 360) % 360 }

    var isUpright: Bool { shownSize.map { $0.height > $0.width } ?? false }

    var languageName: String? { Self.languageName(of: language) }

    var label: String {
        if let displayTitle, !displayTitle.isEmpty { return displayTitle }
        return [languageName, title].compactMap { $0 }.joined(separator: " – ").nonEmpty
            ?? String(localized: "Spur \(index)", comment: "Fallback name of an audio or subtitle track")
    }

    /// Bitmap subtitles (PGS, VobSub, DVB) that only the FFmpeg pipeline can render.
    var isImageSubtitle: Bool {
        if let text = isTextSubtitleStream { return !text }
        return ["pgssub", "hdmv_pgs_subtitle", "dvd_subtitle", "dvdsub", "dvb_subtitle", "dvbsub", "xsub", "vobsub"].contains(codecName)
    }

    var isASS: Bool { ["ass", "ssa"].contains(codecName) }

    var subtitleFormat: String? {
        let names = ["pgssub": "PGS", "hdmv_pgs_subtitle": "PGS", "subrip": "SRT", "srt": "SRT", "ass": "ASS", "ssa": "SSA",
                     "dvd_subtitle": "VobSub", "dvdsub": "VobSub", "dvb_subtitle": "DVB", "webvtt": "WebVTT", "mov_text": "Text"]
        return names[codecName] ?? codec?.uppercased()
    }

    /// The language under one name, however the file writes it: "de" for "ger" and "deu", "pt-BR" for Brazilian Portuguese, three
    /// letters where there is no shorter code. Nil when the file doesn't say.
    var languageTag: String? { Self.languageTag(of: language) }
    /// Without the region: "pt".
    var languageCode: String? { Self.languageCode(of: language) }

    /// Jelly's own names come first and stay as they are: the tags are stored on the server, and the system's answer depends on its version.
    private static let tags = [
        "ger": "de", "deu": "de", "eng": "en", "fre": "fr", "fra": "fr", "spa": "es", "ita": "it", "dut": "nl", "nld": "nl", "por": "pt",
        "pob": "pt-BR", "pol": "pl", "tur": "tr", "rus": "ru", "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh", "cmn": "zh", "dan": "da",
        "swe": "sv", "nor": "nb", "nob": "nb", "no": "nb", "cze": "cs", "ces": "cs", "hun": "hu", "ukr": "uk", "fin": "fi", "heb": "he",
        "iw": "he", "ind": "id", "in": "id", "tgl": "fil", "tl": "fil", "hrv": "hr", "scr": "hr", "srp": "sr", "scc": "sr"
    ]

    static func languageTag(of language: String?) -> String? {
        guard let language = language?.lowercased(), !language.isEmpty, language != "und" else { return nil }
        let base = String(language.prefix { $0 != "-" && $0 != "_" }), region = language.dropFirst(base.count)
        guard let known = tags[base] else { return Locale.canonicalLanguageIdentifier(from: language) }
        return region.isEmpty ? known : Locale.canonicalLanguageIdentifier(from: known + region)
    }

    static func languageCode(of language: String?) -> String? { languageTag(of: language).map { String($0.prefix { $0 != "-" }) } }

    static func languageName(of language: String?) -> String? {
        guard let language, !language.isEmpty, language != "und" else { return nil }
        return Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en").localizedString(forIdentifier: language == "pob" ? "pt-BR" : language) ?? language
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Jellyfin writes times with up to seven decimals, which the system's parser doesn't take.
enum JellyDate {
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ text: String) -> Date? {
        guard let dot = text.firstIndex(of: ".") else { return formatter.date(from: text) }
        let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
        let rest = text[text.index(dot, offsetBy: digits.count + 1)...]
        guard let base = formatter.date(from: String(text[..<dot]) + (rest.isEmpty ? "Z" : String(rest))),
              let fraction = Double("0." + digits) else { return nil }
        return base.addingTimeInterval(fraction)
    }

    static func string(_ date: Date) -> String {
        let whole = floor(date.timeIntervalSince1970)
        let millis = Int((date.timeIntervalSince1970 - whole) * 1000)
        return formatter.string(from: Date(timeIntervalSince1970: whole)).replacingOccurrences(of: "Z", with: String(format: ".%03dZ", millis))
    }
}

enum Format {
    static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds) / 60)
        let hours = total / 60, minutes = total % 60
        if hours > 0 {
            return minutes > 0
                ? String(localized: "\(hours) Std. \(minutes) Min.", comment: "Duration: hours and minutes, abbreviated")
                : String(localized: "\(hours) Std.", comment: "Duration: hours, abbreviated")
        }
        return String(localized: "\(max(minutes, 1)) Min.", comment: "Duration: minutes, abbreviated")
    }

    static func clock(_ seconds: Double) -> String {
        let value = Int(max(0, seconds.isFinite ? seconds : 0))
        let h = value / 3600, m = (value % 3600) / 60, s = value % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

enum JellyError: LocalizedError, Equatable {
    case invalidURL, serverNotFound, unauthorized, forbidden, loginRejected, server(Int), unsupported, keychain, quickConnectDisabled, wrongServer
    /// The request never got an answer: `URLError.Code` raw value, the server's "host:port" and how long Jelly waited.
    case connection(code: Int, host: String, seconds: Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "Diese Adresse sieht nicht richtig aus. Beispiel: 192.168.1.20 oder jellyfin.meinedomain.de")
        case .serverNotFound: return String(localized: "Unter dieser Adresse wurde kein Jellyfin-Server gefunden.")
        case .unauthorized: return String(localized: "Benutzername oder Passwort stimmen nicht.")
        case .forbidden: return String(localized: "Dafür fehlt deinem Konto die Berechtigung.")
        case .loginRejected:
            return String(localized: "Der Server hat die Anmeldung abgelehnt. Meist ist das Geräte-Limit deines Kontos erreicht – melde ein anderes Gerät ab oder bitte den Admin, das Limit zu erhöhen.")
        case .server(let code): return String(localized: "Der Server hat mit Fehler \(code) geantwortet.", comment: "HTTP status code")
        case .unsupported: return String(localized: "Für diesen Titel ist keine abspielbare Datei verfügbar.")
        case .keychain: return String(localized: "Die Anmeldung konnte nicht sicher gespeichert werden.")
        case .wrongServer: return String(localized: "Dieser Code gehört zu einem anderen Server als dein aktuelles Profil.")
        case .quickConnectDisabled: return String(localized: "Quick Connect ist auf diesem Server deaktiviert.")
        case let .connection(code, host, seconds):
            // What happened, with the address and the time waited – the facts, not a guess at the cause.
            switch URLError.Code(rawValue: code) {
            case .timedOut:
                return String(localized: "Der Server \(host) hat \(seconds) Sekunden lang nicht geantwortet.")
            case .cannotConnectToHost:
                return String(localized: "Der Server \(host) nimmt keine Verbindung an.")
            case .cannotFindHost, .dnsLookupFailed:
                return String(localized: "Die Adresse \(host) wurde nicht gefunden.")
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return String(localized: "Dieses Gerät hat gerade keine Netzwerkverbindung.")
            case .networkConnectionLost:
                return String(localized: "Die Verbindung zum Server \(host) ist abgebrochen.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                return String(localized: "Die sichere Verbindung (HTTPS) zu \(host) ist fehlgeschlagen – das Zertifikat wurde nicht akzeptiert.")
            default:
                return String(localized: "Keine Verbindung zum Server \(host) (Fehler \(String(code))).")
            }
        }
    }
}
