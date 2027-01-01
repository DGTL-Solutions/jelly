import Foundation

/// What the viewer took out of "Weiterschauen": films and episodes one by one, and series on pause. Only the start page, the Top Shelf, the widget and
/// Siri leave them out. Watched state, position and the title's own page stay as they are.
struct HiddenTitles: Equatable, Sendable {
    let document: SyncDocument

    init(_ document: SyncDocument = SyncDocument()) { self.document = document }

    /// The entries: by the server's number of the film or episode, or of the series.
    static let single = JSONValue.object([:])
    static let series = JSONValue.object(["series": .flag(true)])
    /// What the server dates this soon after hiding wasn't watched again. The player that was just closed reports once more, and one that was left
    /// with the TV button is closed by the server itself, five to ten minutes later. (A device with Jelly brings back what it plays at once.)
    static let grace: TimeInterval = 15 * 60

    var pausesSeries: Bool { document.entries.values.contains { $0.value == Self.series } }

    func contains(_ id: String) -> Bool { document[id] != nil }

    /// Whether the rows leave it out, for itself or because its series is on pause.
    func hides(_ item: BaseItem, except back: Set<String> = []) -> Bool {
        [item.id, item.seriesId].contains { id in id.map { contains($0) && !back.contains($0) } ?? false }
    }

    /// What was watched again since it was hidden and comes back by itself. `played`: titles with the dates the server keeps.
    func playedAgain(_ played: [BaseItem]) -> Set<String> {
        var back = Set<String>()
        for item in played {
            guard let last = item.lastPlayed else { continue }
            for id in [item.id, item.seriesId].compactMap({ $0 }) {
                if let hidden = document.changed(id), last > hidden.addingTimeInterval(Self.grace) { back.insert(id) }
            }
        }
        return back
    }
}

/// "Weiterschauen" and "Nächste Folgen", for the start page, the Top Shelf, the widget and Siri alike.
struct ContinueRows: Sendable {
    var resume: [BaseItem] = []
    var nextUp: [BaseItem] = []
    /// Hidden titles and series that were watched again on another device.
    var playedAgain = Set<String>()

    /// How many to ask for at once: as many more as could be hidden among them. With nothing hidden the request stays the one it always was, and
    /// with it the answer that lies on disk for the next start.
    static func size(for limit: Int, hidden: HiddenTitles) -> Int { limit + min(hidden.document.count, 32) }

    /// Leaves out what is hidden first and counts afterwards; asks on while too few are left, up to four pages.
    static func filled(_ limit: Int, size: Int, from first: JellyfinClient.Page?, shows: (BaseItem) -> Bool,
                       next: (_ start: Int) async throws -> JellyfinClient.Page) async -> [BaseItem] {
        guard var page = first else { return [] }
        // Between two pages the list on the server may move: a title can come twice.
        var seen = Set<String>(), items: [BaseItem] = [], start = size
        func take(_ page: JellyfinClient.Page) { items += page.items.filter { shows($0) && seen.insert($0.id).inserted } }
        take(page)
        while items.count < limit, !page.isLast, start < 4 * size, let more = try? await next(start) {
            page = more
            take(more)
            start += size
        }
        return Array(items.prefix(limit))
    }
}

extension JellyfinClient {
    func continueRows(user: String, hidden: HiddenTitles, limit: Int = 16, fields: String? = nil) async -> ContinueRows {
        let size = ContinueRows.size(for: limit, hidden: hidden)
        async let firstResume = try? resumePage(user: user, limit: size, fields: fields)
        async let firstNext = try? nextUpPage(user: user, limit: size, fields: fields)
        async let played = hidden.pausesSeries ? try? playedLast(user: user) : nil
        let (resume, next) = await (firstResume, firstNext)
        let back = hidden.playedAgain((resume?.items ?? []) + (await played ?? []))
        let shows = { (item: BaseItem) in !hidden.hides(item, except: back) }
        return ContinueRows(
            resume: await ContinueRows.filled(limit, size: size, from: resume, shows: shows) { try await resumePage(user: user, start: $0, limit: size, fields: fields) },
            nextUp: await ContinueRows.filled(limit, size: size, from: next, shows: shows) { try await nextUpPage(user: user, start: $0, limit: size, fields: fields) },
            playedAgain: back)
    }

    /// The episodes played last, with little more than their dates: for a series itself the server keeps none.
    private func playedLast(user: String) async throws -> [BaseItem] {
        let page: ItemsResponse = try await get("Items", query: [
            "userId": user, "Recursive": "true", "IncludeItemTypes": "Episode", "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": "50",
            "EnableUserData": "true", "EnableImages": "false", "EnableTotalRecordCount": "false"])
        return page.items
    }
}
