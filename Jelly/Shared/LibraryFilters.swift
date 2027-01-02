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
    var symbol: String {
        switch self {
        case .name: return "textformat"
        case .added: return "clock"
        case .released: return "calendar"
        case .rating: return "star"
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

/// Several library filters at once: "Komödien, ungesehen, ab 2010, mindestens 7 Sterne".
struct LibraryFilters: Equatable {
    var unwatched = false
    var favorites = false
    var genres: Set<String> = []
    /// First year of the decade, e.g. 1990.
    var decade: Int?
    var minRating: Int?

    var isEmpty: Bool { self == LibraryFilters() }
    var count: Int { (unwatched ? 1 : 0) + (favorites ? 1 : 0) + genres.count + (decade == nil ? 0 : 1) + (minRating == nil ? 0 : 1) }
    /// Changes whenever the filters do, for `task(id:)`.
    var key: String { "\(unwatched)-\(favorites)-\(genres.sorted().joined(separator: "|"))-\(decade ?? 0)-\(minRating ?? 0)" }

    func apply(to query: inout JellyfinClient.ItemQuery) {
        query.filters = (unwatched ? ["IsUnplayed"] : []) + (favorites ? ["IsFavorite"] : [])
        query.genres = genres.sorted()
        query.years = decade.map { Array($0..<$0 + 10) } ?? []
        query.minRating = minRating
    }

    /// "Filmreihen gruppieren" (on unless switched off in a film library's filter menu): the films of a series the
    /// server keeps as a collection – all Harry Potter films – appear as one entry that opens the series.
    static let groupingKey = "groupCollections"

    /// Whether a grid shows film series as one entry: film libraries only, and not while filtering – a filter is
    /// about the single films.
    func groups(types: [String], personID: String?, enabled: Bool) -> Bool {
        enabled && isEmpty && Self.canGroup(types: types, personID: personID)
    }

    /// Film lists – the "Filme" tab and film libraries –, not what a collection or a person's page shows.
    static func canGroup(types: [String], personID: String?) -> Bool { types == ["Movie"] && personID == nil }

    static let decades = Array(stride(from: 2020, through: 1950, by: -10))
    static let ratings = [8, 7, 6, 5]
}

/// The filter menu of a library on Apple TV, iPhone and iPad: toggles and submenus, nothing to open and close.
struct LibraryFilterMenu: View {
    @Binding var filters: LibraryFilters
    let genres: [String]
    /// Film libraries: the switch for grouping film series.
    var grouping: Binding<Bool>?
    /// "Filme" and "Serien" with several servers connected: the switch for showing all of them at once.
    var allServers: Binding<Bool>?

    var body: some View {
        Menu {
            if let allServers {
                Toggle(isOn: allServers) { Label("Alle Server anzeigen", systemImage: "server.rack") }
                if grouping == nil { Divider() }
            }
            if let grouping {
                Toggle(isOn: grouping) { Label("Filmreihen gruppieren", systemImage: "rectangle.stack") }
                Divider()
            }
            Toggle(isOn: $filters.unwatched) { Label("Ungesehen", systemImage: "eye.slash") }
            Toggle(isOn: $filters.favorites) { Label("Favoriten", systemImage: "heart") }
            if !genres.isEmpty {
                Menu {
                    ForEach(genres, id: \.self) { genre in
                        Toggle(genre, isOn: Binding(get: { filters.genres.contains(genre) },
                                                    set: { if $0 { filters.genres.insert(genre) } else { filters.genres.remove(genre) } }))
                    }
                    #if os(iOS)
                    // Several may be ticked: the menu stays open.
                    .menuActionDismissBehavior(.disabled)
                    #endif
                } label: {
                    Label(filters.genres.isEmpty ? String(localized: "Genre") : filters.genres.sorted().joined(separator: ", "), systemImage: "theatermasks")
                }
            }
            Menu {
                Picker("Jahrzehnt", selection: $filters.decade) {
                    Text("Alle", comment: "Library filter: all titles").tag(Int?.none)
                    ForEach(LibraryFilters.decades, id: \.self) { Text(verbatim: "\($0)–\($0 + 9)").tag(Int?.some($0)) }
                }
            } label: {
                Label(filters.decade.map { "\($0)–\($0 + 9)" } ?? String(localized: "Jahrzehnt"), systemImage: "calendar")
            }
            Menu {
                Picker("Bewertung", selection: $filters.minRating) {
                    Text("Alle", comment: "Library filter: all titles").tag(Int?.none)
                    ForEach(LibraryFilters.ratings, id: \.self) { Text("ab \($0)", comment: "Library filter: rating at least N").tag(Int?.some($0)) }
                }
            } label: {
                Label(filters.minRating.map { String(localized: "ab \($0)", comment: "Library filter: rating at least N") } ?? String(localized: "Bewertung", comment: "Library sort order: by rating"),
                      systemImage: "star")
            }
            if !filters.isEmpty {
                Button(role: .destructive) { filters = LibraryFilters() } label: { Label("Zurücksetzen", systemImage: "xmark.circle") }
            }
        } label: {
            Label(title, systemImage: filters.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        #if os(iOS)
        // Several filters in a row: every tick redraws the menu, so the whole one has to stay, not only its genres.
        .menuActionDismissBehavior(.disabled)
        #endif
        // tvOS doesn't name a menu after its label.
        .accessibilityLabel(title)
    }

    private var title: String {
        filters.isEmpty ? String(localized: "Filter") : String(localized: "Filter (\(filters.count))")
    }
}

/// "Alle Server anzeigen": which servers didn't answer, so nobody wonders where their titles are.
struct MissingServers: View {
    let names: [String]

    var body: some View {
        Label("Gerade nicht erreichbar: \(names.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange).lineLimit(1)
    }
}

/// A grid's entries as the server pages them in, with the films of one series shown as one entry.
/// Jellyfin only collapses series it keeps as collections (BoxSets), and it creates those only when a library has
/// "Automatically add to collection" switched on, which most servers don't. Every film still carries its TMDB
/// collection in its provider IDs, so Jelly groups by that and leaves the server's own collections as they are.
struct FilmSeriesGrid {
    private(set) var items: [BaseItem] = []
    /// Entries as the server counts them: where the next page starts.
    private(set) var loaded = 0
    /// How many films went into a series instead of getting an entry of their own.
    private(set) var merged = 0
    private var films: [String: [BaseItem]] = [:]
    private var seen: Set<String> = []

    mutating func replace(with page: [BaseItem], grouping: Bool) {
        self = FilmSeriesGrid()
        append(page, grouping: grouping)
    }

    mutating func append(_ page: [BaseItem], grouping: Bool) {
        loaded += page.count
        for item in page where seen.insert(item.id).inserted {
            guard grouping, item.isMovie, let collection = item.providerIds?["TmdbCollection"]?.nonEmpty else {
                items.append(item)
                continue
            }
            films[collection, default: []].append(item)
            let members = films[collection] ?? []
            guard members.count > 1 else {
                items.append(item)
                continue
            }
            merged += 1
            // The series takes the place of its first film in the server's order.
            if let index = items.firstIndex(where: { $0.id == members[0].id || $0.filmSeries?.collectionID == collection }) {
                items[index] = Self.series(collection, members)
            }
        }
    }

    static func series(_ collection: String, _ members: [BaseItem]) -> BaseItem {
        let ordered = members.sorted { ($0.productionYear ?? .max, $0.premiereDate ?? "") < ($1.productionYear ?? .max, $1.premiereDate ?? "") }
        let first = ordered[0]
        var series = BaseItem(id: "filmseries-\(collection)", name: name(of: ordered), type: "BoxSet")
        series.imageTags = first.imageTags
        series.backdropImageTags = first.backdropImageTags
        series.primaryImageAspectRatio = first.primaryImageAspectRatio
        series.productionYear = first.productionYear
        series.childCount = ordered.count
        series.origin = first.origin
        series.filmSeries = FilmSeries(collectionID: collection, memberIDs: ordered.map(\.id), artworkID: first.id,
                                       members: ordered.map { ItemCopy(origin: $0.origin, id: $0.id) })
        return series
    }

    /// The words all titles start with, without a joining word at the end: "Harry Potter und der Feuerkelch" and
    /// "Harry Potter und die Kammer des Schreckens" give "Harry Potter", "Avatar - Aufbruch nach Pandora" and
    /// "Avatar: Fire and Ash" give "Avatar". Without a start all of them share, the longest one that two share:
    /// "Batman Begins", "The Dark Knight" and "The Dark Knight Rises" give "The Dark Knight". Failing that, the first
    /// film's title.
    static func name(of films: [BaseItem]) -> String {
        let titles = films.map { $0.name.split(separator: " ").map(String.init) }
        if let shared = commonStart(titles) { return shared }
        var best = ""
        for (index, title) in titles.enumerated() {
            for other in titles[(index + 1)...] {
                if let shared = commonStart([title, other]), shared.count > best.count { best = shared }
            }
        }
        return best.isEmpty ? films.first?.name ?? "" : best
    }

    private static let joining: Set<String> = [
        "und", "der", "die", "das", "the", "and", "of", "a", "an", "le", "la", "les", "l'", "el", "los", "las", "de", "des", "du",
        "del", "et", "y", "il", "lo", "gli", "e", "och", "og", "i", "en", "het", "van", "o", "os", "as", "do", "da", "dos", "w", "z",
        "teil", "part", "partie", "parte", "chapter", "kapitel", "vol", "vol."
    ]

    /// The words the titles start with, compared without punctuation at a word's end ("Avatar:" is "Avatar").
    private static func commonStart(_ titles: [[String]]) -> String? {
        func plain(_ word: String) -> String {
            var word = word.lowercased()
            while let end = word.last, !end.isLetter && !end.isNumber { word.removeLast() }
            return word
        }
        var words: [String] = []
        for (index, word) in (titles.first ?? []).enumerated() {
            guard titles.allSatisfy({ $0.count > index && plain($0[index]) == plain(word) }) else { break }
            words.append(word)
        }
        while let last = words.last, joining.contains(plain(last)) || plain(last).isEmpty { words.removeLast() }
        if var last = words.popLast() {
            while let end = last.last, !end.isLetter && !end.isNumber { last.removeLast() }
            words.append(last)
        }
        let name = words.joined(separator: " ")
        return name.count >= 2 ? name : nil
    }
}
