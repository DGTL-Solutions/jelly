import Foundation

/// What the viewer took out of "Weiterschauen": films and episodes one by one, and series on pause. Only the start page, the Top Shelf, the widget and
/// Siri leave them out. Watched state, position and the title's own page stay as they are.
struct HiddenTitles: Equatable, Sendable {
    let document: SyncDocument
    /// The entries of films by their number at TMDB.
    private let films: [Int: [String]]

    init(_ document: SyncDocument = SyncDocument()) {
        self.document = document
        films = document.entries.reduce(into: [:]) { films, entry in
            if case .number(let number)? = entry.value.value?["tmdb"], let number = Int(exactly: number) { films[number, default: []].append(entry.key) }
        }
    }

    // The entries: by the id of the film or episode, or of the series.

    /// A film also leaves its number at TMDB. Of several versions Jellyfin 12 shows the one played last in "Weiterschauen", and that one has an id of
    /// its own; the film's page and older servers go by the main one. And the same film may lie in two libraries.
    static func single(_ item: BaseItem) -> JSONValue { .object(item.isMovie ? item.tmdbID.map { ["tmdb": .number(Double($0))] } ?? [:] : [:]) }
    static let series = JSONValue.object(["series": .flag(true)])

    /// What the server dates this soon after hiding wasn't watched again. The player that was just closed reports once more, and one that was left
    /// with the TV button is closed by the server itself, five to ten minutes later. (A device with Jelly brings back what it plays at once.)
    static let grace: TimeInterval = 15 * 60

    var pausesSeries: Bool { document.entries.values.contains { Self.isSeries($0.value) } }
    private static func isSeries(_ value: JSONValue?) -> Bool { value?["series"] == .flag(true) }

    func contains(_ id: String) -> Bool { document[id] != nil }
    func isSeries(_ id: String) -> Bool { Self.isSeries(document[id]) }

    /// The entries of this very title, whichever version or copy of a film they were written for.
    func entries(of item: BaseItem) -> Set<String> {
        let ids = [item.id] + (item.mediaSources ?? []).map(\.id)
        return Set(ids.filter(contains) + (item.isMovie ? item.tmdbID.flatMap { films[$0] } ?? [] : []))
    }

    /// Everything the rows leave it out for: its own entries, and its series on pause.
    private func reasons(for item: BaseItem) -> Set<String> { entries(of: item).union([item.seriesId].compactMap { $0 }.filter(contains)) }

    /// Whether the rows leave it out, for itself or because its series is on pause.
    func hides(_ item: BaseItem, except back: Set<String> = []) -> Bool { !reasons(for: item).isSubset(of: back) }

    /// The entries of what was watched again since it was hidden and comes back by itself. `played`: titles with the dates the server keeps.
    func playedAgain(_ played: [BaseItem]) -> Set<String> {
        var back = Set<String>()
        for item in played {
            guard let last = item.lastPlayed else { continue }
            back.formUnion(reasons(for: item).filter { document.changed($0).map { last > $0.addingTimeInterval(Self.grace) } ?? false })
        }
        return back
    }

    /// As if this entry had never been written.
    func without(_ id: String) -> HiddenTitles { HiddenTitles(document.without(id)) }
}

extension SyncDocument {
    /// It is played: it comes back, and its series with it.
    mutating func bringBack(_ item: BaseItem, at now: Date) {
        show(item, at: now)
        if let series = item.seriesId { remove(series, at: now) }
    }

    /// "Wieder anzeigen": only this title. A series on pause has a line of its own in the list.
    mutating func show(_ item: BaseItem, at now: Date) {
        for id in HiddenTitles(self).entries(of: item) { remove(id, at: now) }
    }

    /// Marked as watched: a film or an episode is done with. The server dates that like playing, so a series on pause, marked as a whole or in part,
    /// gets a new date as well and stays on pause.
    mutating func noteWatched(_ item: BaseItem, at now: Date) {
        let hidden = HiddenTitles(self)
        for id in hidden.entries(of: item) where !hidden.isSeries(id) { remove(id, at: now) }
        for id in [item.id, item.seriesId].compactMap({ $0 }) where hidden.isSeries(id) { set(self[id] ?? HiddenTitles.series, for: id, at: now) }
    }
}

/// "Weiterschauen" and "Nächste Folgen", for the start page, the Top Shelf, the widget and Siri alike.
struct ContinueRows: Sendable {
    var resume: [BaseItem] = []
    var nextUp: [BaseItem] = []
    /// Entries of hidden titles and series that were watched again on another device.
    var playedAgain = Set<String>()

    /// How many titles a row of the start page has, and how many are asked for at once where some of them could be hidden.
    static let usual = 16, more = 48

    /// With nothing hidden the request stays the one it always was.
    static func size(for limit: Int, hidden: HiddenTitles) -> Int { hidden.document.isEmpty ? limit : max(limit, more) }

    /// Leaves out what is hidden first and counts afterwards; asks for one more page where too few are left.
    static func filled(_ limit: Int, size: Int, from first: JellyfinClient.Page?, shows: (BaseItem) -> Bool,
                       next: (_ start: Int) async throws -> JellyfinClient.Page) async -> [BaseItem] {
        guard let first else { return [] }
        // Between two pages the list on the server may move: a title can come twice.
        var seen = Set<String>(), items: [BaseItem] = []
        func take(_ page: JellyfinClient.Page) { items += page.items.filter { shows($0) && seen.insert($0.id).inserted } }
        take(first)
        if items.count < limit, !first.isLast, let second = try? await next(size) { take(second) }
        return Array(items.prefix(limit))
    }
}

extension JellyfinClient {
    func continueRows(user: String, hidden: HiddenTitles, limit: Int = ContinueRows.usual, fields: String? = nil) async -> ContinueRows {
        let size = ContinueRows.size(for: limit, hidden: hidden)
        async let firstResume = try? resumePage(user: user, limit: size, fields: fields)
        async let firstNext = try? nextUpPage(user: user, limit: size, fields: fields)
        let (resume, next) = await (firstResume, firstNext)
        let back = hidden.playedAgain(resume?.items ?? [])
        let shows = { (item: BaseItem) in !hidden.hides(item, except: back) }
        return ContinueRows(
            resume: await ContinueRows.filled(limit, size: size, from: resume, shows: shows) { try await resumePage(user: user, start: $0, limit: size, fields: fields) },
            nextUp: await ContinueRows.filled(limit, size: size, from: next, shows: shows) { try await nextUpPage(user: user, start: $0, limit: size, fields: fields) },
            playedAgain: back)
    }

    /// The episodes played last, with little more than their dates: for a series itself the server keeps none, and none for its next episode.
    func playedLast(user: String) async throws -> [BaseItem] {
        let page: ItemsResponse = try await get("Items", query: [
            "userId": user, "Recursive": "true", "IncludeItemTypes": "Episode", "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": "50",
            "EnableUserData": "true", "EnableImages": "false", "EnableTotalRecordCount": "false"])
        return page.items
    }

    /// Titles one by one, for what a list of ids leaves out although it is there: Jellyfin 12 only names the version of a film it takes for the main
    /// one. Here the server doesn't apply the age limit of a kids profile, so that is done afterwards.
    func singles(_ ids: [String], user: String) async -> [BaseItem] {
        let found = await withTaskGroup(of: BaseItem?.self) { group in
            for id in ids { group.addTask { try? await get("Items/\(id)", query: ["userId": user]) } }
            return await group.reduce(into: [BaseItem]()) { if let item = $1 { $0.append(item) } }
        }
        guard let maxRating else { return found }
        // An episode is rated like its series, which the server only tells when asked for that.
        let series = Set(found.compactMap(\.seriesId))
        let query = ItemQuery(types: ["Series"], limit: max(1, series.count), ids: Array(series))
        let allowed = series.isEmpty ? [] : Set(((try? await items(user: user, query).items) ?? []).map(\.id))
        return found.filter { KidsPIN.allows($0.officialRating, max: maxRating) && ($0.seriesId.map(allowed.contains) ?? true) }
    }
}
