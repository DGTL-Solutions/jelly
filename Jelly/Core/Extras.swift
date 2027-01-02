import Foundation

/// Trailers and bonus material that lie next to a film, series or season on the user's own server: which of them are
/// shown, in which order and under which name. Nothing comes from the internet.
enum Extras {
    /// In the order of the row.
    enum Kind: String, CaseIterable {
        case trailer = "Trailer", behindTheScenes = "BehindTheScenes", featurette = "Featurette", interview = "Interview"
        case deletedScene = "DeletedScene", scene = "Scene", clip = "Clip", short = "Short", other = "Unknown"

        init(_ type: String?) { self = type.flatMap(Kind.init(rawValue:)) ?? .other }

        var title: String {
            switch self {
            case .trailer: String(localized: "Trailer", comment: "Kind of bonus material")
            case .behindTheScenes: String(localized: "Hinter den Kulissen", comment: "Kind of bonus material: behind the scenes, making-of")
            case .featurette: String(localized: "Kurzdoku", comment: "Kind of bonus material: featurette, a short documentary about the film")
            case .interview: String(localized: "Interview", comment: "Kind of bonus material")
            case .deletedScene: String(localized: "Entfernte Szene", comment: "Kind of bonus material: a scene that was cut from the film")
            case .scene: String(localized: "Szene", comment: "Kind of bonus material: a scene of the film")
            case .clip: String(localized: "Ausschnitt", comment: "Kind of bonus material: clip from the film")
            case .short: String(localized: "Kurzfilm", comment: "Kind of bonus material: short film")
            case .other: String(localized: "Extra", comment: "Kind of bonus material that isn't known more exactly")
            }
        }
    }

    /// Shown in the player when others watch along.
    static let groupHint = String(localized: "Extras laufen nur auf diesem Gerät, nicht in der Gruppe.",
                                  comment: "Notice while a trailer plays and this device belongs to a group watching together")

    /// Test snippets of a release, and the theme music Jelly plays on the page itself.
    private static let hidden: Set = ["Sample", "ThemeSong", "ThemeVideo"]

    /// Each one once, by kind, within a kind as the server sorts them.
    static func sorted(_ items: [BaseItem]) -> [BaseItem] {
        var seen = Set<String>()
        let shown = items.filter { !hidden.contains($0.extraType ?? "") && seen.insert($0.id).inserted }
        return Kind.allCases.flatMap { kind in shown.filter { Kind($0.extraType) == kind } }
    }

    /// Servers name many extras after the film or after their kind, in the server's language. Then the kind in Jelly's
    /// own words says more.
    static func title(_ extra: BaseItem, of title: BaseItem?) -> String {
        let kind = Kind(extra.extraType), name = ServerMerge.plain(extra.name)
        let film = title.map { [$0.name, $0.name.replacingOccurrences(of: #"\s*\(\d{4}\)$"#, with: "", options: .regularExpression)] } ?? []
        if name.isEmpty || film.map(ServerMerge.plain).contains(name) { return kind.title }
        // "Behind The Scenes", "Trailer 2": newer servers number what has no name of its own.
        let type = ServerMerge.plain(extra.extraType ?? "-"), number = name.dropFirst(type.count)
        if name.hasPrefix(type), number.allSatisfy(\.isNumber) { return number.isEmpty ? kind.title : "\(kind.title) \(number)" }
        return extra.name
    }

    /// "Trailer · 2:14"; the kind only where the title doesn't say it already.
    static func caption(_ extra: BaseItem, of title: BaseItem?) -> String {
        [kindLabel(extra, of: title), extra.runtimeSeconds > 0 ? Format.clock(extra.runtimeSeconds) : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// What VoiceOver reads: the length in words instead of a time of day.
    static func spoken(_ extra: BaseItem, of title: BaseItem?) -> String {
        let length = extra.runtimeSeconds > 0
            ? Duration.seconds(extra.runtimeSeconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)) : nil
        return [self.title(extra, of: title), kindLabel(extra, of: title), length].compactMap { $0 }.joined(separator: ", ")
    }

    private static func kindLabel(_ extra: BaseItem, of title: BaseItem?) -> String? {
        let kind = Kind(extra.extraType)
        return kind == .other || self.title(extra, of: title).localizedCaseInsensitiveContains(kind.title) ? nil : kind.title
    }

    /// Changes when the row has to be asked for again: another season is open, the server has more or fewer of them, or
    /// something was played.
    static func key(_ titles: [BaseItem], _ refresh: UUID) -> String {
        titles.map { "\($0.id) \($0.localTrailerCount ?? -1) \($0.specialFeatureCount ?? -1)" }.joined(separator: "|") + refresh.uuidString
    }

    /// The extras of a film or episode, or of a series together with its open season. The first one is the page's own title: above a
    /// kids profile's limit nothing of it is shown, a season has no rating of its own. Nil if the server couldn't be
    /// asked: then what is on screen stays.
    static func load(for titles: [BaseItem], client: JellyfinClient, user: String) async -> [BaseItem]? {
        var found: [BaseItem] = []
        if let limit = client.maxRating, let page = titles.first, !KidsPIN.allows(page.officialRating, max: limit) { return [] }
        for title in titles where title.mayHaveExtras {
            do {
                async let trailers = title.localTrailerCount == 0 ? [] : client.extras(user: user, of: title.id, "LocalTrailers")
                async let others = title.specialFeatureCount == 0 ? [] : client.extras(user: user, of: title.id, "SpecialFeatures")
                found += try await trailers + others
            } catch JellyError.server(404) {
                // Not for this profile, or gone meanwhile.
            } catch {
                return nil
            }
        }
        return sorted(found)
    }
}

extension BaseItem {
    /// Detail pages and seasons say how many there are; older servers may not.
    var mayHaveExtras: Bool { localTrailerCount != 0 || specialFeatureCount != 0 }
}
