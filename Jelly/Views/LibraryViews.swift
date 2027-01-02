import SwiftUI

struct LibraryGridView: View {
    let title: String
    let types: [String]
    var parentID: String?
    var personID: String?
    var header: AnyView?
    /// Shown under the grid once all of it is loaded.
    var footer: AnyView?
    /// Only these items: the films of a series Jelly grouped itself.
    var ids: [String] = []
    /// The server `parentID` and `personID` belong to (see `BaseItem.origin`).
    var origin: String?
    /// The films of a series with parts on several servers.
    var members: [ItemCopy] = []

    @EnvironmentObject private var model: AppModel
    @State private var grid = FilmSeriesGrid()
    @State private var serverTotal = 0
    @State private var loading = false
    @State private var error: String?
    @State private var sort = LibrarySort.name
    @State private var filter = LibraryFilters()
    @State private var genres: [String] = []
    @State private var missing: [String] = []
    @AppStorage(LibraryFilters.groupingKey) private var groupsCollections = true
    @AppStorage(AppModel.allServersKey) private var allServers = false

    private let columns = Array(repeating: GridItem(.fixed(250), spacing: 50, alignment: .top), count: 6)
    private var items: [BaseItem] { grid.items }
    private var total: Int { serverTotal - grid.merged }
    /// A film list that may show series as one entry; never the films of a series itself.
    private var canGroup: Bool { ids.isEmpty && LibraryFilters.canGroup(types: types, personID: personID) }

    /// "Filme" and "Serien", not a single library: these can show all servers.
    private var canCombine: Bool { parentID == nil && personID == nil && ids.isEmpty && model.canCombineServers }
    private var combined: Bool { members.isEmpty ? allServers && canCombine : true }

    init(title: String, types: [String], parentID: String? = nil, personID: String? = nil, origin: String? = nil, header: AnyView? = nil, footer: AnyView? = nil) {
        self.title = title
        self.types = types
        self.parentID = parentID
        self.personID = personID
        self.origin = origin
        self.header = header
        self.footer = footer
    }

    init(library: BaseItem) {
        let types: [String]
        switch library.collectionType {
        case "movies": types = ["Movie"]
        case "tvshows": types = ["Series"]
        case "boxsets": types = ["BoxSet"]
        case "homevideos", "musicvideos": types = ["Video", "MusicVideo", "Movie"]
        default:
            switch library.type {
            case "BoxSet": types = ["Movie", "Series"]
            case "Playlist": types = ["Movie", "Episode", "Video", "MusicVideo"]
            default: types = ["Movie", "Series", "Video"]
            }
        }
        if let series = library.filmSeries {
            self.init(title: library.name, types: ["Movie"])
            ids = series.memberIDs
            if series.members.contains(where: { $0.origin != nil }) { members = series.members }
        } else {
            self.init(title: library.name, types: types, parentID: library.id, origin: library.origin)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                if let header { header }
                HStack(alignment: .firstTextBaseline, spacing: 30) {
                    Text(title).font(.title2.weight(.bold))
                    if total > 0 { Text("\(total) Titel").font(.callout).foregroundStyle(.secondary) }
                    if !missing.isEmpty { MissingServers(names: missing).font(.callout) }
                    Spacer()
                    if personID == nil {
                        Menu {
                            Picker("Sortieren", selection: $sort) { ForEach(LibrarySort.allCases) { Text($0.title).tag($0) } }
                        } label: { Label(sort.title, systemImage: "arrow.up.arrow.down") }
                            // tvOS doesn't name a menu after its label.
                            .accessibilityLabel(cardLabel(String(localized: "Sortieren"), sort.title))
                        LibraryFilterMenu(filters: $filter, genres: genres, grouping: canGroup ? $groupsCollections : nil,
                                          allServers: canCombine ? $allServers : nil)
                    }
                }
                .focusSection()

                if let error, !items.isEmpty { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
                if let error, items.isEmpty {
                    ErrorView(message: error) { Task { await load(reset: true) } }
                } else if items.isEmpty && !loading {
                    ContentUnavailableView(filter.isEmpty ? "Keine Titel" : "Keine Treffer", systemImage: "film.stack",
                                           description: Text(filter.isEmpty ? "Diese Bibliothek ist leer." : "Für diesen Filter gibt es keine Titel."))
                        .frame(maxWidth: .infinity)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 56) {
                        ForEach(items) { item in
                            MediaCard(item: item, style: .poster, width: 250)
                                .onAppear { if item.id == items.last?.id { Task { await load(reset: false) } } }
                        }
                    }
                    // The whole width: with a title or two on the left, "down" from the buttons on the right still gets there.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
                if loading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                if let footer, !loading || !items.isEmpty, grid.loaded >= serverTotal { footer.padding(.horizontal, -Theme.edge).padding(.top, 20) }
            }
            .padding(.horizontal, Theme.edge)
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .horizontal)
        .background(Theme.background.ignoresSafeArea())
        .task(id: "\(sort.rawValue)-\(filter.key)-\(groupsCollections)-\(allServers)-\(model.refreshID)") { await load(reset: true) }
        .task(id: "\(model.session?.key ?? "")-\(allServers)") {
            guard personID == nil, let (client, session) = model.account(origin) else { return }
            if combined {
                genres = await model.allGenres(types: types)
                return
            }
            genres = (try? await client.genres(user: session.userID, parentID: parentID, types: types)) ?? []
        }
    }

    private func load(reset: Bool) async {
        guard let (client, session) = model.account(origin) else { return }
        if !reset && (loading || grid.loaded >= serverTotal) { return }
        loading = true
        defer { loading = false }
        if combined {
            await loadAllServers()
            return
        }
        missing = []
        var query = JellyfinClient.ItemQuery(types: types, parentID: parentID, sortBy: sort.fields.0, sortOrder: sort.fields.1,
                                            start: reset ? 0 : grid.loaded, limit: 60)
        filter.apply(to: &query)
        query.personID = personID
        query.ids = ids
        let grouping = canGroup && filter.groups(types: types, personID: personID, enabled: groupsCollections)
        query.groupsCollections = grouping
        do {
            let page = try await client.items(user: session.userID, query)
            let shown = grid.items.count
            if reset { grid.replace(with: page.items, grouping: grouping) } else { grid.append(page.items, grouping: grouping) }
            serverTotal = page.totalRecordCount ?? grid.loaded
            // A page that went entirely into series adds no card whose appearance would ask for the next one.
            if !reset, grid.items.count == shown, grid.loaded < serverTotal { Task { await load(reset: false) } }
            error = nil
        } catch is CancellationError {
        } catch let failure as URLError where failure.code == .cancelled {
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Every server's titles at once, each one shown once.
    private func loadAllServers() async {
        let grouping = canGroup && filter.groups(types: types, personID: personID, enabled: groupsCollections)
        do {
            let all = try await model.allTitles(types: types, members: members, sort: sort, filter: filter, grouping: grouping)
            grid = all.grid
            serverTotal = all.grid.loaded
            missing = all.missing
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var results: [BaseItem] = []
    @State private var searching = false
    @State private var failed = false
    /// With "Alle Server": those that didn't answer this search.
    @State private var unreachable: [String] = []

    private var movies: [BaseItem] { results.filter(\.isMovie) }
    private var series: [BaseItem] { results.filter(\.isSeries) }
    private var episodes: [BaseItem] { results.filter(\.isEpisode) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 50) {
                if !query.isEmpty, !unreachable.isEmpty { MissingServers(names: unreachable).font(.callout).padding(.horizontal, Theme.edge) }
                if query.isEmpty {
                    ContentUnavailableView("Suche", systemImage: "magnifyingglass",
                                           description: Text("Finde Filme, Serien und Folgen in deiner Mediathek."))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                } else if failed {
                    ContentUnavailableView("Suche fehlgeschlagen", systemImage: "exclamationmark.magnifyingglass").frame(maxWidth: .infinity).padding(.top, 120)
                } else if results.isEmpty && !searching {
                    ContentUnavailableView.search(text: query).frame(maxWidth: .infinity).padding(.top, 120)
                }
                if !movies.isEmpty { Shelf(title: String(localized: "Filme"), items: movies) { MediaCard(item: $0, style: .poster, width: 230) } }
                if !series.isEmpty { Shelf(title: String(localized: "Serien"), items: series) { MediaCard(item: $0, style: .poster, width: 230) } }
                if !episodes.isEmpty {
                    Shelf(title: String(localized: "Folgen", comment: "TV episodes"), items: episodes) { episode in
                        MediaCard(item: episode, style: .landscape, width: 420) { model.play(episode) }
                    }
                }
            }
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .horizontal)
        .searchable(text: $query, prompt: "Filme, Serien, Folgen")
        .task(id: query) {
            let term = query.trimmingCharacters(in: .whitespaces)
            guard term.count >= 2, model.session != nil else { results = []; unreachable = []; failed = false; return }
            searching = true
            defer { searching = false }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let query = JellyfinClient.ItemQuery(types: ["Movie", "Series", "Episode"], search: term, sortBy: "SortName", limit: 60)
            do {
                let found = try await model.search(query)
                guard !Task.isCancelled else { return }
                withAnimation { results = found.items; unreachable = found.missing; failed = false }
            } catch {
                guard !Task.isCancelled else { return }
                withAnimation { results = []; unreachable = []; failed = true }
            }
        }
    }
}

struct PersonView: View {
    let person: Person
    @EnvironmentObject private var model: AppModel
    @State private var missing: [SeerrClient.Title] = []
    @State private var openedWish: SeerrClient.Title?

    var body: some View {
        LibraryGridView(title: String(localized: "Bekannt aus", comment: "Titles a person is known for"), types: ["Movie", "Series"],
                        personID: person.id, origin: person.origin, header: AnyView(header), footer: missing.isEmpty ? nil : AnyView(missingShelf))
            .navigationDestination(item: $openedWish) { SeerrDetailView(title: $0).toolbar(.hidden, for: .tabBar) }
            .task(id: model.refreshID) {
                guard let (client, session) = model.account(person.origin),
                      let details = try? await client.item(user: session.userID, id: person.id) else { return }
                let credits = await SeerrSuggestions.missingCredits(for: details, model: model)
                if !Task.isCancelled { missing = credits }
            }
    }

    /// With "Vorschläge von Jellyseerr": the person's other films and series, to wish for.
    private var missingShelf: some View {
        Shelf(title: String(localized: "Noch nicht in deiner Mediathek"), items: missing) { title in
            SeerrCard(title: title, marksMissing: true, onWish: { wish(title) }) { openedWish = title }
        }
    }

    private func wish(_ title: SeerrClient.Title) {
        Task {
            guard let wished = await SeerrSuggestions.wish(title, model: model) else { openedWish = title; return }
            if let index = missing.firstIndex(where: { $0.id == title.id }) { missing[index] = wished }
            model.contentChanged()
        }
    }

    private var header: some View {
        HStack(spacing: 50) {
            ZStack {
                Circle().fill(Theme.placeholder)
                Image(systemName: "person.fill").font(.system(size: 80)).foregroundStyle(.white.opacity(0.3))
                if let tag = person.primaryImageTag {
                    RemoteImage(url: model.account(person.origin)?.client.imageURL(item: person.id, kind: .primary, tag: tag, width: 500)).clipShape(Circle())
                }
            }
            .frame(width: 240, height: 240)
            VStack(alignment: .leading, spacing: 12) {
                Text(person.name).font(.system(size: 60, weight: .bold))
                if let role = person.role, !role.isEmpty { Text(role).font(.title3).foregroundStyle(.secondary) }
            }
        }
        .padding(.top, 20)
    }
}
