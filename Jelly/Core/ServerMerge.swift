import Foundation

/// "Alle Server anzeigen": the libraries of several servers as one list, every title once.
enum ServerMerge {
    /// The active server's list comes first: its copy is the one shown, the others are noted in `copies`.
    /// Two entries on the same server (a 4K and an HD library) both stay.
    static func merge(_ lists: [[BaseItem]]) -> [BaseItem] {
        var result: [BaseItem] = []
        var known: [String: Int] = [:]
        for list in lists {
            var added: [String: Int] = [:]
            for item in list {
                let keys = keys(item)
                if let index = keys.lazy.compactMap({ known[$0] }).first(where: { !contradicts(result[$0], item) }) {
                    var copies = result[index].copies ?? []
                    if !copies.contains(where: { $0.origin == item.origin }) { copies.append(ItemCopy(origin: item.origin, id: item.id)) }
                    result[index].copies = copies
                    // What only the other server knows helps to recognise the title on a third one.
                    for key in keys where known[key] == nil && added[key] == nil { added[key] = index }
                } else {
                    for key in keys where added[key] == nil { added[key] = result.count }
                    result.append(item)
                }
            }
            known.merge(added) { first, _ in first }
        }
        return result
    }

    private static let providers = ["Tmdb", "Imdb", "Tvdb"]

    /// Everything a title can be recognised by, the surest first. Jellyfin derives its IDs from the file's path, so
    /// the same ID on two servers means the same file name in the same folder.
    private static func keys(_ item: BaseItem) -> [String] {
        let type = item.type ?? ""
        var keys = providers.compactMap { provider in
            number(item, provider).map { "\(type)|\(provider)|\($0)" }
        }
        keys.append("\(type)|id|\(item.id)")
        if item.isEpisode {
            if let series = item.seriesName, let season = item.parentIndexNumber, let episode = item.indexNumber {
                keys.append("\(type)|\(plain(series))|\(season)|\(episode)")
            }
        } else if let year = item.productionYear {
            keys.append("\(type)|\(plain(item.name))|\(year)")
        }
        return keys
    }

    /// Same name and year but different numbers at the same provider: two films.
    private static func contradicts(_ one: BaseItem, _ other: BaseItem) -> Bool {
        guard one.id != other.id else { return false }
        let shared = providers.compactMap { provider -> Bool? in
            guard let first = number(one, provider), let second = number(other, provider) else { return nil }
            return first == second
        }
        return !shared.isEmpty && !shared.contains(true)
    }

    private static func number(_ item: BaseItem, _ provider: String) -> String? {
        item.providerIds?[provider]?.nonEmpty.flatMap { $0 == "0" ? nil : $0.lowercased() }
    }

    private static func plain(_ name: String) -> String {
        String(name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }

    /// The order a server would give, over all of them. Titles without a date or rating come last.
    static func sort(_ items: [BaseItem], by order: LibrarySort) -> [BaseItem] {
        func byName(_ a: BaseItem, _ b: BaseItem) -> Bool {
            (a.sortName ?? a.name).localizedStandardCompare(b.sortName ?? b.name) == .orderedAscending
        }
        func newestFirst<Value: Comparable>(_ value: (BaseItem) -> Value?) -> [BaseItem] {
            items.sorted { a, b in
                switch (value(a), value(b)) {
                case let (first?, second?): first == second ? byName(a, b) : first > second
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): byName(a, b)
                }
            }
        }
        switch order {
        case .name: return items.sorted(by: byName)
        case .added: return newestFirst(\.dateCreated)
        case .released: return newestFirst { $0.premiereDate ?? $0.productionYear.map { "\($0)" } }
        case .rating: return newestFirst(\.communityRating)
        }
    }
}
