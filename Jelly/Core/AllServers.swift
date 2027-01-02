import Foundation

/// "Alle Server anzeigen": "Filme", "Serien", "Meine Liste" and the search over every connected server.
extension AppModel {
    static let allServersKey = "allServers"
    static var allServersExplanation: String {
        String(localized: "Mit „Alle Server anzeigen“ zeigen Filme, Serien, „Meine Liste“ und die Suche die Titel aller verbundenen Server gemeinsam. Was es mehrfach gibt, erscheint nur einmal.")
    }

    /// More than one server, and not a kids profile: the way to other servers is behind the PIN there.
    var canCombineServers: Bool { servers.count > 1 && !isKids }
    var combinesServers: Bool { UserDefaults.standard.bool(forKey: Self.allServersKey) && canCombineServers }

    /// The accounts whose titles are on screen; `nil` is the active one.
    var shownOrigins: [String?] { [nil] + (combinesServers ? otherAccounts.map(\.key) : []) }

    /// Titles of every server in one list.
    struct AllTitles {
        var grid = FilmSeriesGrid()
        /// Servers that didn't answer, by name.
        var missing: [String] = []
    }

    /// The whole library of every server: only with all of it can duplicates disappear and the count be right.
    /// `members` limits it to these titles (a film series with parts on several servers).
    func allTitles(types: [String], members: [ItemCopy] = [], sort: LibrarySort, filter: LibraryFilters, grouping: Bool) async throws -> AllTitles {
        var query = JellyfinClient.ItemQuery(types: types, limit: 500)
        filter.apply(to: &query)
        // Seen or not and favourites are up to the copy that is shown, so they are looked at after merging.
        query.filters = []
        query.fields = "ProviderIds,SortName,DateCreated,PrimaryImageAspectRatio"
        let asked = query
        let (lists, missing) = try await askServers { client, session -> [BaseItem] in
            var query = asked
            if !members.isEmpty {
                query.ids = members.filter { $0.origin == client.origin }.map(\.id)
                if query.ids.isEmpty { return [] }
            }
            var items: [BaseItem] = [], total = 0
            repeat {
                let page = try await client.items(user: session.userID, query)
                items += page.items
                total = page.totalRecordCount ?? 0
                query.start += query.limit
            } while query.start < total && !Task.isCancelled
            return items
        }
        let grid = await Task.detached(priority: .userInitiated) {
            var items = ServerMerge.merge(lists)
            if filter.unwatched { items.removeAll(where: \.isWatched) }
            if filter.favorites { items = items.filter(\.isFavorite) }
            var grid = FilmSeriesGrid()
            grid.replace(with: ServerMerge.sort(items, by: sort), grouping: grouping)
            return grid
        }.value
        try Task.checkCancellation()
        return AllTitles(grid: grid, missing: missing)
    }

    /// The search over every server that is shown; just the active one without the switch. `missing`: who didn't answer.
    func search(_ query: JellyfinClient.ItemQuery) async throws -> (items: [BaseItem], missing: [String]) {
        guard combinesServers else {
            guard let (client, session) = account(nil) else { return ([], []) }
            return (try await client.items(user: session.userID, query).items, [])
        }
        let (lists, missing) = try await askServers { try await $0.items(user: $1.userID, query).items }
        return (ServerMerge.sort(ServerMerge.merge(lists), by: .name), missing)
    }

    func allGenres(types: [String]) async -> [String] {
        let lists = try? await askServers { try await $0.genres(user: $1.userID, parentID: nil, types: types) }.answers
        return (lists ?? []).flatMap { $0 }.uniqued().sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Asks every server at once; answers in the order of the servers, the active one first. Fails only when none answers.
    private func askServers<Answer: Sendable>(_ question: @escaping @Sendable (JellyfinClient, Session) async throws -> Answer) async throws
        -> (answers: [Answer], missing: [String]) {
        guard let active = account(nil) else { throw JellyError.unauthorized }
        let others = otherAccounts
        let results = await withTaskGroup(of: (Int, Result<Answer, Error>).self) { group in
            group.addTask {
                do { return (0, .success(try await question(active.client, active.session))) } catch { return (0, .failure(error)) }
            }
            for (index, account) in others.enumerated() {
                group.addTask {
                    guard let client = await self.reach(account) else { return (index + 1, .failure(JellyError.serverNotFound)) }
                    do { return (index + 1, .success(try await question(client, account))) } catch { return (index + 1, .failure(error)) }
                }
            }
            var results: [Int: Result<Answer, Error>] = [:]
            for await (index, result) in group { results[index] = result }
            return results
        }
        try Task.checkCancellation()
        var answers: [Answer] = [], missing: [String] = [], failure: Error?
        for (index, account) in ([active.session] + others).enumerated() {
            switch results[index] {
            case .success(let answer): answers.append(answer)
            case .failure(let error):
                failure = failure ?? error
                missing.append(serverName(account.key))
                Diagnostics.log("all servers: \(JellyfinClient.route(account.server)): \(error)")
            case nil: break
            }
        }
        if answers.isEmpty, let failure { throw failure }
        return (answers, missing)
    }
}
