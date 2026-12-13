import SwiftUI

enum LibrarySort: String, CaseIterable, Identifiable {
    case name, added, released, rating
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return String(localized: "Name", comment: "Library sort order: by name")
        case .added: return String(localized: "Zuletzt hinzugefügt", comment: "Library sort order: recently added")
        case .released: return String(localized: "Erscheinungsdatum", comment: "Library sort order: release date")
        case .rating: return String(localized: "Bewertung", comment: "Library sort order: by rating")
        }
    }
    var fields: (String, String) {
        switch self {
        case .name: return ("SortName", "Ascending")
        case .added: return ("DateCreated,SortName", "Descending")
        case .released: return ("PremiereDate,ProductionYear,SortName", "Descending")
        case .rating: return ("CommunityRating,SortName", "Descending")
        }
    }
}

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

    @EnvironmentObject private var model: AppModel
    @State private var grid = FilmSeriesGrid()
    @State private var serverTotal = 0
    @State private var loading = false
    @State private var error: String?
    @State private var sort = LibrarySort.name
    @State private var filter = LibraryFilters()
    @State private var genres: [String] = []
    @AppStorage(LibraryFilters.groupingKey) private var groupsCollections = true

    private let columns = Array(repeating: GridItem(.fixed(250), spacing: 50, alignment: .top), count: 6)
    private var items: [BaseItem] { grid.items }
    private var total: Int { serverTotal - grid.merged }
    /// A film list that may show series as one entry; never the films of a series itself.
    private var canGroup: Bool { ids.isEmpty && LibraryFilters.canGroup(types: types, personID: personID) }

    init(title: String, types: [String], parentID: String? = nil, personID: String? = nil, header: AnyView? = nil, footer: AnyView? = nil) {
        self.title = title
        self.types = types
        self.parentID = parentID
        self.personID = personID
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
        } else {
            self.init(title: library.name, types: types, parentID: library.id)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                if let header { header }
                HStack(alignment: .firstTextBaseline, spacing: 30) {
                    Text(title).font(.title2.weight(.bold))
                    if total > 0 { Text("\(total) Titel").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    if personID == nil {
                        Menu {
                            Picker("Sortieren", selection: $sort) { ForEach(LibrarySort.allCases) { Text($0.title).tag($0) } }
                        } label: { Label(sort.title, systemImage: "arrow.up.arrow.down") }
                        LibraryFilterMenu(filters: $filter, genres: genres, grouping: canGroup ? $groupsCollections : nil)
                    }
                }
                .focusSection()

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
                }
                if loading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                if let footer, !loading, grid.loaded >= serverTotal { footer.padding(.horizontal, -Theme.edge).padding(.top, 20) }
            }
            .padding(.horizontal, Theme.edge)
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .horizontal)
        .background(Theme.background.ignoresSafeArea())
        .task(id: "\(sort.rawValue)-\(filter.key)-\(groupsCollections)-\(model.refreshID)") { await load(reset: true) }
        .task(id: model.session?.key) {
            guard personID == nil, let client = model.client, let session = model.session else { return }
            genres = (try? await client.genres(user: session.userID, parentID: parentID, types: types)) ?? []
        }
    }

    private func load(reset: Bool) async {
        guard let client = model.client, let session = model.session else { return }
        if !reset && (loading || grid.loaded >= serverTotal) { return }
        loading = true
        defer { loading = false }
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
}

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var results: [BaseItem] = []
    @State private var searching = false

    private var movies: [BaseItem] { results.filter(\.isMovie) }
    private var series: [BaseItem] { results.filter(\.isSeries) }
    private var episodes: [BaseItem] { results.filter(\.isEpisode) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 50) {
                if query.isEmpty {
                    ContentUnavailableView("Suche", systemImage: "magnifyingglass",
                                           description: Text("Finde Filme, Serien und Folgen in deiner Mediathek."))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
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
            guard term.count >= 2, let client = model.client, let session = model.session else { results = []; return }
            searching = true
            defer { searching = false }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let query = JellyfinClient.ItemQuery(types: ["Movie", "Series", "Episode"], search: term, sortBy: "SortName", limit: 60)
            if let page = try? await client.items(user: session.userID, query), !Task.isCancelled {
                withAnimation { results = page.items }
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
                        personID: person.id, header: AnyView(header), footer: missing.isEmpty ? nil : AnyView(missingShelf))
            .navigationDestination(item: $openedWish) { SeerrDetailView(title: $0).toolbar(.hidden, for: .tabBar) }
            .task(id: model.refreshID) {
                guard let client = model.client, let session = model.session,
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
                    RemoteImage(url: model.client?.imageURL(item: person.id, kind: .primary, tag: tag, width: 500)).clipShape(Circle())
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
