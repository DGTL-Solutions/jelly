import Foundation

// "Meine Liste": what was kept, and where each title stands. Everything here works without a server and without a screen,
// so Scripts/CoreChecks.swift can test it. Loading is MyList's job.

/// One title on the list, as it is kept on the server: the value of an entry in the document "jelly-list". Only a person
/// writes one, by keeping a title or taking it off. What Jelly finds out by itself (a wish has arrived, Jellyseerr's state)
/// stays on the device: written here it would be newer than a removal on another device and bring the title back.
struct Bookmark: Codable, Equatable {
    /// When the title was kept, in seconds since 1970.
    var added: Double
    /// As it was called then, for as long as no library has it.
    var name: String
    var year: Int?
    /// The library's number of the title it was kept from; missing for titles from Jellyseerr.
    var item: String?
    /// TMDB's path of the poster ("/abc.jpg"), for titles from Jellyseerr.
    var poster: String?

    init(added: Double, name: String, year: Int? = nil, item: String? = nil, poster: String? = nil) {
        (self.added, self.name, self.year, self.item, self.poster) = (added, name, year, item, poster)
    }

    init(_ item: BaseItem, now: Date = Date()) {
        self.init(added: now.timeIntervalSince1970.rounded(), name: item.name, year: item.productionYear, item: item.id)
    }

    init(_ title: SeerrClient.Title, now: Date = Date()) {
        self.init(added: now.timeIntervalSince1970.rounded(), name: title.displayTitle, year: title.year.flatMap { Int($0) }, poster: title.posterPath)
    }

    /// The years to look through for a title the library doesn't have yet: Jellyfin can't be asked for a TMDB number, only for
    /// years. One year of leeway, because festivals and cinemas differ. What was new or still to come when it was kept may have
    /// been postponed, and a title without a date came later than that: both up to next year.
    func years(now: Date = Date()) -> ClosedRange<Int> {
        let kept = Self.year(Date(timeIntervalSince1970: added)), next = Self.year(now) + 1
        guard let year else { return (kept - 1)...max(kept - 1, next) }
        return (year - 1)...max(year + 1, year >= kept - 1 ? next : 0)
    }

    private static func year(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.component(.year, from: date)
    }
}

/// What a bookmark is about. With a TMDB number that is "movie-603" or "tv-1399", the same from the library and from
/// Jellyseerr (`SeerrClient.Title.id`): a wish and the film that arrives are one entry. TMDB numbers films and series
/// separately, so the kind belongs to it. Titles without such a number (home videos) go by the library's own: "item-5fc4…".
enum BookmarkKey {
    static func make(_ item: BaseItem) -> String? {
        guard item.isSeries || (item.isPlayable && !item.isEpisode && item.type != "Trailer") else { return nil }
        if item.isMovie || item.isSeries, let number = item.tmdbID, number > 0 { return "\(item.isSeries ? "tv" : "movie")-\(number)" }
        return "item-\(item.id)"
    }

    static func make(_ title: SeerrClient.Title) -> String? {
        ["movie", "tv"].contains(title.mediaType ?? "") && title.tmdbID > 0 ? title.id : nil
    }

    /// "tv-1399" → ("tv", 1399); `nil` for the library's own numbers and for anything unreadable.
    static func number(_ key: String) -> (kind: String, tmdb: Int)? {
        let parts = key.split(separator: "-", maxSplits: 1).map(String.init)
        guard parts.count == 2, ["movie", "tv"].contains(parts[0]), let number = Int(parts[1]), number > 0 else { return nil }
        return (parts[0], number)
    }

    /// Whether a title of the library is what a bookmark means. A library that only knows TheTVDB's numbers is taken at its word.
    static func fits(_ key: String, _ item: BaseItem) -> Bool {
        guard let (kind, tmdb) = number(key), item.isMovie || item.isSeries else { return false }
        return item.isSeries == (kind == "tv") && (item.tmdbID ?? tmdb) == tmdb
    }
}

/// The bookmarks of one profile, with quick answers to "is this title on the list?".
struct Bookmarks: Equatable {
    let entries: [String: Bookmark]
    /// Where this device found kept titles in the library: bookmark key → the library's number.
    let found: [String: String]
    private var keysByID: [String: [String]] = [:]

    init(_ entries: [String: Bookmark] = [:], found: [String: String] = [:]) {
        self.entries = entries
        self.found = found.filter { entries[$0.key] != nil }
        for key in entries.keys.sorted() { for id in ids(key) { keysByID[id, default: []].append(key) } }
    }

    /// The library's numbers a title may have, the surest first. Only readable ones: see `JellyfinClient.usableIDs`.
    func ids(_ key: String) -> [String] {
        JellyfinClient.usableIDs([found[key], entries[key]?.item, key.hasPrefix("item-") ? String(key.dropFirst(5)) : nil].compactMap { $0 }).uniqued()
    }

    var allIDs: [String] { entries.keys.sorted().flatMap(ids).uniqued() }

    /// Every entry about one title: usually one, two when it was kept once without and once with its TMDB number.
    func keys(id: String?, key: String?) -> [String] {
        ((id.flatMap { keysByID[$0] } ?? []) + [key].compactMap { $0 }.filter { entries[$0] != nil }).uniqued()
    }
}

// MARK: - Jellyseerr

/// What Jellyseerr says about one title, boiled down to what the list needs.
struct WishState: Codable, Equatable {
    enum Ending: String, Codable { case declined, failed, done }

    /// It was asked for and isn't complete yet.
    var isOpen = false
    /// … and it may be fetched.
    var isApproved = false
    /// What is open is more than another quality of what is there already. For a series in the library: part of it is missing.
    var needsMore = false
    /// How this account's last request ended, once nothing is open any more.
    var ending: Ending?
    /// Jellyseerr believes the library has it, at least in part.
    var isThere = false
    /// Seasons that were asked for and of which nothing is there yet, in no quality.
    var missingSeasons: [Int] = []
    /// The title's number in the Jellyfin that Jellyseerr knows. That may be another one: see `BookmarkKey.fits`.
    var libraryID: String?
    /// Not kept: a percentage from yesterday says nothing.
    var downloads: [SeerrClient.Download] = []

    private enum CodingKeys: String, CodingKey { case isOpen, isApproved, needsMore, ending, isThere, missingSeasons, libraryID }

    /// Jellyseerr: 2 = asked for, 3 = approved or being fetched, 4 = partly there, 5 = there. 1, 6 (blocked) and 7 (deleted)
    /// mean nothing for the list.
    mutating func note(_ info: SeerrClient.MediaInfo) {
        let states = [info.status, info.status4k]
        isOpen = isOpen || states.contains(2) || states.contains(3)
        isApproved = isApproved || states.contains(3)
        needsMore = needsMore || info.status == 2 || info.status == 3
        isThere = states.contains(4) || states.contains(5)
        libraryID = info.jellyfinMediaId ?? libraryID
        downloads = info.downloads
    }

    /// "42 % · noch 12 Min." while something is being loaded.
    var progress: String? { DownloadProgress(downloads)?.cardText }

    /// For the card: the badge and the bar Jellyseerr's own cards have.
    var mediaInfo: SeerrClient.MediaInfo {
        SeerrClient.MediaInfo(status: isOpen ? (isApproved ? 3 : 2) : nil, downloadStatus: downloads)
    }

    /// Sums up the account's own requests, newest first.
    static func all(_ requests: [SeerrClient.Request]) -> [String: WishState] {
        var states: [String: WishState] = [:]
        for request in requests {
            guard let media = request.media else { continue }
            var state = states[media.key] ?? WishState()
            state.note(media.info)
            if request.isOpen {
                state.isOpen = true
                state.isApproved = state.isApproved || request.status == 2
                state.needsMore = state.needsMore || !request.seasons(without: [.available]).isEmpty
                state.missingSeasons = (state.missingSeasons + request.seasons(without: [.available, .partial])).uniqued().sorted()
            } else if state.ending == nil {
                state.ending = request.status == 3 ? .declined : request.status == 4 ? .failed : .done
            }
            states[media.key] = state
        }
        return states
    }
}

extension SeerrClient.Request {
    /// 1 = waits for approval, 2 = approved, 3 = declined, 4 = failed, 5 = complete. Older versions (2.1 for example) don't know 5:
    /// there a request stays approved for good, so what became of the title decides. A film is asked for (2) or being fetched (3),
    /// otherwise it is there or was deleted again; of a series every season counts.
    var isOpen: Bool {
        guard status == 1 || status == 2, let info = media?.info else { return false }
        let state = is4k == true ? info.status4k : info.status
        guard media?.mediaType == "tv", let seasons, !seasons.isEmpty else { return state == 2 || state == 3 }
        return state != 7 && !seasons.allSatisfy { $0.status == 5 || info.status(ofSeason: $0.seasonNumber, in4K: is4k == true) == .available }
    }

    /// The seasons asked for that are in none of these states, neither in the normal quality nor in 4K.
    func seasons(without states: [SeerrStatus]) -> [Int] {
        guard media?.mediaType == "tv", let info = media?.info else { return [] }
        return (seasons ?? []).filter { season in
            season.status != 5 && ![false, true].contains { states.contains(info.status(ofSeason: season.seasonNumber, in4K: $0)) }
        }.map(\.seasonNumber)
    }
}

// MARK: - Where a title stands

/// The four groups of "Meine Liste", in the order of the page.
enum BookmarkState: Int, CaseIterable, Identifiable {
    case playable, partial, requested, noted
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .playable: String(localized: "Jetzt abspielbar", comment: "Heading on “Meine Liste”: titles that can be watched right now")
        case .partial: String(localized: "Teilweise verfügbar", comment: "Heading on “Meine Liste”: series of which more was requested than is there")
        // The word Jelly has for it everywhere.
        case .requested: SeerrStatus.pending.label ?? ""
        case .noted: String(localized: "Vorgemerkt", comment: "Heading on “Meine Liste”: titles kept for later that nobody has requested yet")
        }
    }

    /// The group of a title and, where there is something to say, the line under its poster. The library decides what can be
    /// played; Jellyseerr only adds what is on its way.
    static func of(_ item: BaseItem?, wish: WishState?, wasThere: Bool) -> (state: BookmarkState, note: String?) {
        let wish = wish ?? WishState()
        if let item {
            // What is there can be watched, also while a 4K version of it is on its way.
            guard item.isSeries, wish.isOpen, wish.needsMore else { return (.playable, nil) }
            let missing = wish.missingSeasons.map { String(localized: "S\($0)", comment: "Season number (S = Staffel)") }
            return (.partial, wish.progress ?? (missing.isEmpty ? String(localized: "Weitere Folgen kommen noch")
                                                : String(localized: "Fehlt noch: \(missing.joined(separator: ", "))", comment: "What is still missing: the rest of a film series, or seasons (S2, S3)")))
        }
        if wish.isOpen {
            return (.requested, wish.progress ?? (wish.isApproved ? String(localized: "Wartet auf Download") : String(localized: "Wartet auf Freigabe", comment: "A requested title that an admin still has to approve")))
        }
        if wasThere { return (.noted, String(localized: "Nicht mehr in deiner Mediathek")) }
        switch wish.ending {
        case .declined: return (.noted, String(localized: "Wunsch abgelehnt", comment: "An admin declined the request"))
        case .failed: return (.noted, String(localized: "Wunsch fehlgeschlagen", comment: "Radarr or Sonarr refused the request"))
        case .done where wish.isThere: return (.requested, String(localized: "Noch nicht in deiner Mediathek"))
        default: return (.noted, wish.isThere ? String(localized: "Noch nicht in deiner Mediathek") : nil)
        }
    }
}

// MARK: - Cards

/// Where a bookmark is kept: the profile (`Session.key`) and its key in that profile's list.
struct BookmarkSource: Hashable {
    let profile: String
    let key: String
}

/// A title that can be kept: from the library, or one Jellyseerr knows.
enum MyListSubject { case item(BaseItem), title(SeerrClient.Title) }

/// One poster of "Meine Liste".
struct ListCard: Identifiable, Equatable {
    enum Content: Equatable { case library(BaseItem), wish(SeerrClient.Title) }

    let content: Content
    let state: BookmarkState
    /// The heading it stands under. A card that is on screen keeps it, whatever becomes of the title meanwhile (see `updated`).
    var group: BookmarkState
    let note: String?
    /// It was in the library once and isn't any more.
    let isGone: Bool
    /// Approved and on its way: worth looking again every minute while the page is open.
    let isFetched: Bool
    /// Every bookmark behind it: more than one when the title is kept on several servers. Taking it off takes off all.
    let sources: [BookmarkSource]
    /// When it was kept or, if that is later, came into the library. "2027-01-01T18:12:32", so text compares like time.
    let date: String

    var id: String { "\(sources[0].profile)|\(sources[0].key)" }
    var isWatched: Bool { if case .library(let item) = content { item.isWatched } else { false } }
    var title: String {
        switch content {
        case .library(let item): item.name
        case .wish(let title): title.displayTitle
        }
    }

    /// What its bookmark is about.
    var subject: MyListSubject {
        switch content {
        case .library(let item): .item(item)
        case .wish(let title): .title(title)
        }
    }

    /// Cards on screen with what is new about their titles. None comes, goes or moves: on Apple TV the focus may stand on any of them.
    static func updated(_ shown: [ListCard], with fresh: [ListCard]) -> [ListCard] {
        let known = Dictionary(fresh.map { ($0.id, $0) }) { first, _ in first }
        return shown.map { card in
            guard var new = known[card.id] else { return card }
            new.group = card.group
            return new
        }
    }

    /// One profile's list and what is known about its titles.
    struct Account {
        var profile: String
        /// `nil` on the active server.
        var origin: String?
        var bookmarks: Bookmarks
        /// The library's titles by their number there.
        var items: [String: BaseItem]
        /// The numbers the server has answered for. A title it was never asked about isn't gone, only unknown.
        var asked: Set<String>
        var wishes: [String: WishState] = [:]

        func item(_ key: String) -> BaseItem? { bookmarks.ids(key).lazy.compactMap { items[$0] }.first }

        /// Kept from the library and not asked about yet (just arrived from another device, or no connection since): its name has
        /// to do until the server answers.
        func stub(_ key: String) -> BaseItem? {
            guard let bookmark = bookmarks.entries[key], let id = bookmark.item, !asked.contains(id) else { return nil }
            var item = BaseItem(id: id, name: bookmark.name, type: ["tv": "Series", "movie": "Movie"][BookmarkKey.number(key)?.kind ?? ""] ?? "Video")
            (item.productionYear, item.origin) = (bookmark.year, origin)
            return item
        }

        /// Kept titles the library doesn't have and that can be looked for by their TMDB number.
        var open: [String: Bookmark] { bookmarks.entries.filter { BookmarkKey.number($0.key) != nil && item($0.key) == nil } }
    }

    /// The whole page. The first account is the active one. Of the others only titles their libraries have are shown: a wish
    /// belongs to the profile that made it. In a kids profile the same holds for its own list, because only what came through
    /// the library has passed the age limit.
    static func all(_ accounts: [Account], onlyLibrary: Bool) -> [ListCard] {
        guard let active = accounts.first else { return [] }
        var sources: [ItemCopy: [BookmarkSource]] = [:], lists: [[BaseItem]] = []
        for account in accounts {
            var list: [BaseItem] = []
            for key in account.bookmarks.entries.keys.sorted() {
                guard let item = account.item(key) ?? (onlyLibrary ? nil : account.stub(key)) else { continue }
                let place = ItemCopy(origin: item.origin, id: item.id)
                if sources[place] == nil { list.append(item) }
                sources[place, default: []].append(BookmarkSource(profile: account.profile, key: key))
            }
            lists.append(list)
        }
        func added(_ source: BookmarkSource) -> Double {
            accounts.first { $0.profile == source.profile }?.bookmarks.entries[source.key]?.added ?? 0
        }
        func date(_ sources: [BookmarkSource], _ created: String? = nil) -> String {
            let kept = Date(timeIntervalSince1970: sources.map(added).max() ?? 0).ISO8601Format()
            return max(String(kept.prefix(19)), String((created ?? "").prefix(19)))
        }

        /// Of the active profile, what its own library doesn't have.
        let open = active.open.filter { active.stub($0.key) == nil }
        var cards: [ListCard] = [], shown: Set<String> = []
        for item in ServerMerge.merge(lists) {
            let key = BookmarkKey.make(item)
            var behind = ([ItemCopy(origin: item.origin, id: item.id)] + (item.copies ?? [])).flatMap { sources[$0] ?? [] }
            // A wish of this profile for a title that lies on another server is about the same title.
            if let key, item.origin != nil, open[key] != nil { behind.append(BookmarkSource(profile: active.profile, key: key)) }
            behind = behind.uniqued().sorted { ($0.profile == active.profile ? 0 : 1, $0.key) < ($1.profile == active.profile ? 0 : 1, $1.key) }
            let wish = item.origin == nil ? behind.lazy.compactMap { active.wishes[$0.key] }.first ?? key.flatMap { active.wishes[$0] } : nil
            let (state, note) = BookmarkState.of(item, wish: wish, wasThere: true)
            if let key { shown.insert(key) }
            cards.append(ListCard(content: .library(item), state: state, group: state, note: note, isGone: false, isFetched: state == .partial && wish?.isApproved == true,
                                  sources: behind, date: date(behind, item.dateCreated)))
        }
        if !onlyLibrary {
            for (key, bookmark) in open where !shown.contains(key) {
                guard let (kind, tmdb) = BookmarkKey.number(key) else { continue }
                let wish = active.wishes[key], gone = !active.bookmarks.ids(key).isEmpty
                let (state, note) = BookmarkState.of(nil, wish: wish, wasThere: gone)
                var title = SeerrClient.Title(tmdbID: tmdb, mediaType: kind)
                if kind == "tv" { title.name = bookmark.name } else { title.title = bookmark.name }
                // `Title.year` reads the first four digits.
                (title.releaseDate, title.posterPath, title.mediaInfo) = (bookmark.year.map(String.init), bookmark.poster, wish?.mediaInfo)
                let source = BookmarkSource(profile: active.profile, key: key)
                cards.append(ListCard(content: .wish(title), state: state, group: state, note: note, isGone: gone, isFetched: state == .requested && wish?.isApproved == true,
                                      sources: [source], date: date([source])))
            }
        }
        // By group; what is still unwatched first, then the newest.
        return cards.sorted {
            if $0.state != $1.state { return $0.state.rawValue < $1.state.rawValue }
            if $0.isWatched != $1.isWatched { return !$0.isWatched }
            return $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id
        }
    }

    /// The row on the start page: what was already watched comes last, behind the wishes.
    static func row(_ cards: [ListCard], limit: Int = 20) -> [ListCard] {
        Array((cards.filter { !$0.isWatched } + cards.filter(\.isWatched)).prefix(limit))
    }
}
