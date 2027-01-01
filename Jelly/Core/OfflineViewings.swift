import Foundation

/// What a server keeps about a title for one profile: exactly the things watching changes.
struct WatchState: Codable, Equatable {
    /// Film seconds; 0 at the beginning and again after the end.
    var position = 0.0
    var played = false
    /// When it was last watched. Nil: never, or somebody marked it as unwatched.
    var date: Date?

    /// The state after a player reported this position, by the server's own rules: the first 5 percent count as not
    /// begun, the last 10 as watched.
    func reported(_ seconds: Double, of runtime: Double, at date: Date) -> WatchState {
        let share = runtime > 0 ? seconds / runtime : 0.5
        if share > 0.9 { return WatchState(position: 0, played: true, date: date) }
        return WatchState(position: share < 0.05 ? 0 : seconds, played: played, date: date)
    }

    /// Nothing happened in between. Dates may come back a little rounded.
    func isSame(as other: WatchState) -> Bool {
        played == other.played && abs(position - other.position) < 1
            && abs((date ?? .distantPast).timeIntervalSince(other.date ?? .distantPast)) < 2
    }

    /// Whether somebody went on with the title elsewhere, or ticked it off, since `self` was seen.
    func movedOn(to now: WatchState) -> Bool {
        now.played != played || abs(now.position - position) >= OfflineViewing.glance
    }

    /// One of several files of a film: Jellyfin 12 keeps a position for each, earlier servers only one for the film. The file
    /// watched last counts, unless it stands at the beginning and the film doesn't.
    static func usesVersion(_ version: WatchState, film: WatchState) -> Bool {
        guard let date = version.date, date >= film.date ?? .distantPast else { return false }
        return version.position > 0 || film.position == 0
    }
}

/// A viewing of a download that the server may not have heard of. Kept apart from the download, so it outlives it.
struct OfflineViewing: Codable, Equatable {
    let profileKey: String
    let itemID: String
    /// The file that was saved; another number than the title's for a second version of a film.
    var sourceID: String?
    let runtime: Double
    /// Where the film was left.
    var position = 0.0
    /// It ran to its end since this device and the server last agreed; stays true when it is started again afterwards.
    var finished = false
    /// When the picture last ran, by this device's clock. Nil for a viewing from before Jelly 2.6.
    var date: Date?
    /// The server's state when both last agreed. Nil for a download from before Jelly 2.6, where only this is certain:
    /// what the server dates before `added` is older than the viewing.
    var known: WatchState?
    let added: Date

    /// Opened and closed again within a minute isn't watching, here or there.
    static let glance = 60.0

    mutating func note(_ seconds: Double, ended: Bool, at date: Date, known: WatchState? = nil) {
        let done = ended || (runtime > 0 && seconds / runtime > 0.9)
        position = done ? 0 : seconds
        finished = finished || done
        self.date = date
        if let known { self.known = known }
    }

    /// The position the server would keep.
    private var kept: Double { runtime > 0 && position < runtime * 0.05 ? 0 : position }

    /// Whether this is the later viewing. The clocks only decide if both sides were watched since they last agreed.
    /// `clock`: how far the server's clock is ahead of this device's.
    func isLater(than server: WatchState, clock: TimeInterval = 0, now: Date = Date()) -> Bool {
        if let known {
            let seenAgain = server.played && server.position == 0
                && abs((server.date ?? .distantPast).timeIntervalSince(known.date ?? .distantPast)) > 1
            guard seenAgain || server.played != known.played || abs(server.position - known.position) >= Self.glance else { return true }
            guard finished || abs(kept - known.position) >= Self.glance else { return false }
            // Watched there, but with the old date: nobody watched, somebody ticked it off. That stays.
            if !finished, server.played, !known.played, let old = known.date, let theirs = server.date, abs(theirs.timeIntervalSince(old)) <= Self.glance { return false }
        } else if (server.date ?? .distantPast) <= added {
            return true
        }
        // At the beginning and not watched: started there by mistake and closed again, or marked as unwatched.
        if server.position == 0, !server.played { return true }
        // Marked as unwatched there, or dated by a clock that runs ahead: no viewing to compare with.
        guard let theirs = server.date, theirs < now + clock + 300 else { return true }
        guard let mine = moment(clock: clock, now: now) else { return false }
        return mine > theirs
    }

    /// The date by the server's clock. Nil if it is unknown or can't be right: before the download was there.
    private func moment(clock: TimeInterval, now: Date) -> Date? {
        guard let date, date >= added else { return nil }
        return min(date, now) + clock
    }

    /// What to tell the server, and where both stand afterwards.
    struct Outcome: Equatable {
        var position: Double?
        /// Sets the watched flag. It is never taken away: watching doesn't do that, only somebody's own hand.
        var watched = false
        var date: Date?
        var state: WatchState
        var tellsNothing: Bool { position == nil && !watched }
    }

    func outcome(server: WatchState, clock: TimeInterval = 0, now: Date = Date()) -> Outcome {
        guard isLater(than: server, clock: clock, now: now) else {
            // Watched further elsewhere. That it ran to its end here stays true all the same.
            guard finished, date != nil, !server.played else { return Outcome(state: server) }
            return Outcome(watched: true, state: WatchState(position: server.position, played: true, date: server.date))
        }
        let at = moment(clock: clock, now: now)
        // The player told the server itself up to the end. Before Jellyfin 12 the date there says when the viewing began.
        let toldLive = date.map { abs($0.timeIntervalSince(known?.date ?? .distantPast)) <= 60 } ?? false
        let alreadyThere = abs(server.position - kept) < 1
            && (!finished || (server.played && (toldLive || (server.date ?? .distantPast) >= (at ?? .distantPast) - 60)))
        if alreadyThere { return Outcome(state: server) }
        return Outcome(position: kept, watched: finished, date: at,
                       state: WatchState(position: kept, played: server.played || finished, date: at ?? server.date))
    }
}

extension OfflineViewing {
    /// Where this device goes on once both agree. The first minutes of a title count as not begun on the server; here they are kept.
    func position(after server: WatchState, clock: TimeInterval = 0, now: Date = Date()) -> Double {
        isLater(than: server, clock: clock, now: now) ? position : server.position
    }
}

/// The viewings still to be told, one per profile and title.
struct OfflineViewings: Codable, Equatable {
    private var all: [OfflineViewing] = []
    /// What both sides agreed about since the launch, by the viewing's date. A player that still stands open says the same
    /// once more when it closes, and that is no new viewing. Not saved: no player outlives the app.
    private var settled: [String: Date] = [:]

    private enum CodingKeys: CodingKey { case all }

    subscript(itemID: String, profileKey: String) -> OfflineViewing? {
        all.first { $0.itemID == itemID && $0.profileKey == profileKey }
    }

    func of(_ profileKey: String) -> [OfflineViewing] { all.filter { $0.profileKey == profileKey } }

    func isSettled(_ itemID: String, _ profileKey: String, at date: Date) -> Bool {
        settled["\(profileKey)|\(itemID)"].map { date <= $0 } ?? false
    }

    mutating func keep(_ viewing: OfflineViewing) {
        drop(viewing)
        all.append(viewing)
    }

    mutating func settle(_ viewing: OfflineViewing) {
        drop(viewing)
        settled["\(viewing.profileKey)|\(viewing.itemID)"] = viewing.date
    }

    private mutating func drop(_ viewing: OfflineViewing) {
        all.removeAll { $0.itemID == viewing.itemID && $0.profileKey == viewing.profileKey }
    }
}

extension WatchState {
    init(_ data: UserItemData?) {
        self.init(position: Ticks.seconds(data?.playbackPositionTicks), played: data?.played ?? false,
                  date: data?.lastPlayedDate.flatMap(JellyDate.parse))
    }
}

extension OfflineViewing {
    init(_ record: DownloadRecord) {
        self.init(profileKey: record.profileKey, itemID: record.itemID, sourceID: record.sourceID, runtime: record.runtime, known: record.server, added: record.added)
    }

    /// What Jelly before 2.6 left waiting: where it stands, but not since when.
    init(waiting record: DownloadRecord) {
        self.init(record)
        position = record.position
        finished = record.played && record.position == 0
    }
}

extension DownloadRecord {
    /// The list shows the latest viewing, whether or not the server knows it yet.
    mutating func take(_ viewing: OfflineViewing) {
        position = viewing.position
        played = played || viewing.finished
    }

    mutating func take(_ state: WatchState) {
        position = state.position
        played = state.played
        server = state
    }
}

extension JellyfinClient {
    /// Where a title stands for this account, in very few bytes. Servers before 10.9 send the whole title instead.
    func watchState(user: String, id: String, timeout: TimeInterval = 20) async throws -> WatchState {
        do {
            return WatchState(try JSONDecoder.jellyfin.decode(UserItemData.self, from: await send("UserItems/\(id)/UserData", query: ["userId": user], timeout: timeout)))
        } catch JellyError.server {
            struct Title: Decodable { var userData: UserItemData }
            return WatchState(try JSONDecoder.jellyfin.decode(Title.self, from: await itemData(user: user, id: id, timeout: timeout)).userData)
        }
    }

    /// The same for one file of a title, and under which number the server keeps it (see `WatchState.usesVersion`).
    func watchPlace(user: String, id: String, version: String?, timeout: TimeInterval = 20) async throws -> (id: String, state: WatchState) {
        guard let version, version != id else { return (id, try await watchState(user: user, id: id, timeout: timeout)) }
        async let own = try? watchState(user: user, id: version, timeout: timeout)
        let film = try await watchState(user: user, id: id, timeout: timeout)
        guard let own = await own, WatchState.usesVersion(own, film: film) else { return (id, film) }
        return (version, own)
    }

    /// A title as one of its files stands. What the server says about the film itself leaves that out.
    func standing(_ item: BaseItem, version: String?, user: String) async -> BaseItem {
        guard let version, version != item.id, let own = try? await watchState(user: user, id: version, timeout: 5),
              WatchState.usesVersion(own, film: WatchState(item.userData)) else { return item }
        var item = item
        item.take(own)
        return item
    }

    /// The states of many titles at once. What the server leaves out is missing.
    func watchStates(user: String, ids: [String]) async throws -> [String: WatchState] {
        guard !ids.isEmpty else { return [:] }
        let page: ItemsResponse = try await get("Items", query: ["userId": user, "Ids": ids.joined(separator: ","), "EnableUserData": "true",
                                                                 "EnableImages": "false", "EnableTotalRecordCount": "false", "Limit": "\(ids.count)"])
        return Dictionary(page.items.compactMap { title in title.userData.map { (title.id, WatchState($0)) } }, uniquingKeysWith: { first, _ in first })
    }

    /// Tells the server about a viewing that happened without it, with the moment it happened. `place`: where the server keeps
    /// the position.
    func tell(_ outcome: OfflineViewing.Outcome, user: String, itemID: String, place: String) async throws {
        if outcome.watched, outcome.position == 0 {
            // Also clears the other versions of a film out of "Weiterschauen" and brings up the next episode.
            return try await setPlayed(user: user, id: itemID, true, at: outcome.date)
        }
        var body: [String: Any] = [:]
        if let position = outcome.position { body["PlaybackPositionTicks"] = Ticks.from(seconds: position) }
        if outcome.watched { body["Played"] = true }
        if let date = outcome.date { body["LastPlayedDate"] = JellyDate.string(date) }
        do {
            _ = try await send("UserItems/\(place)/UserData", method: "POST", query: ["userId": user], body: body)
        } catch JellyError.server(404) {
            // Before Jellyfin 10.9 a position can't be saved, only reported as if a player had just closed.
            guard let position = outcome.position else { return }
            if outcome.watched { try await setPlayed(user: user, id: itemID, true, at: outcome.date) }
            try await report(.stopped, ProgressReport(itemID: itemID, sourceID: itemID, seconds: position, isPaused: true))
        }
    }
}

extension BaseItem {
    mutating func take(_ state: WatchState) {
        userData = userData ?? UserItemData()
        userData?.playbackPositionTicks = Ticks.from(seconds: state.position)
        userData?.played = state.played
    }
}
