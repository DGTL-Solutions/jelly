import Foundation

/// A subtitle file a provider of the Jellyfin server offers, e.g. the "Open Subtitles" plugin.
struct RemoteSubtitle: Decodable, Hashable, Identifiable {
    let id: String
    var name: String?
    var format: String?
    var providerName: String?
    var downloadCount: Int?
    var isHashMatch: Bool?
    var machineTranslated: Bool?
    var aiTranslated: Bool?
    var hearingImpaired: Bool?
    var forced: Bool?

    /// File names have no spaces: let them wrap after a dot instead of being hyphenated in the middle of a word.
    var title: String { (name?.nonEmpty ?? "–").replacingOccurrences(of: ".", with: ".\u{200B}") }

    var isTranslatedByMachine: Bool { machineTranslated == true || aiTranslated == true }

    /// Made for exactly this file first, machine translations last, otherwise the most used ones.
    static func ranked(_ found: [RemoteSubtitle]) -> [RemoteSubtitle] {
        func rank(_ subtitle: RemoteSubtitle) -> Int { subtitle.isHashMatch == true ? 0 : subtitle.isTranslatedByMachine ? 2 : 1 }
        return found.sorted { (rank($0), -($0.downloadCount ?? 0)) < (rank($1), -($1.downloadCount ?? 0)) }
    }

    var detail: String? {
        [isHashMatch == true ? String(localized: "Passt genau zur Datei", comment: "Subtitle search result made for exactly this video file") : nil,
         forced == true ? String(localized: "Erzwungen", comment: "Forced subtitles") : nil,
         hearingImpaired == true ? String(localized: "Für Hörgeschädigte", comment: "Subtitle search result with sound descriptions") : nil,
         isTranslatedByMachine ? String(localized: "Maschinell übersetzt", comment: "Subtitle search result") : nil,
         downloadCount.flatMap { $0 > 0 ? String(localized: "\($0.formatted())× geladen", comment: "Subtitle search result: how often it was downloaded") : nil },
         format?.uppercased().nonEmpty, providerName?.nonEmpty]
            .compactMap { $0 }.joined(separator: " · ").nonEmpty
    }
}

/// The languages to look for, under the three-letter codes Jellyfin knows.
struct SubtitleLanguage: Hashable, Identifiable {
    let code: String
    let name: String
    var id: String { code }

    private static let codes = [
        ("ar", "ara"), ("bg", "bul"), ("cs", "ces"), ("da", "dan"), ("de", "deu"), ("el", "ell"), ("en", "eng"), ("es", "spa"),
        ("et", "est"), ("fa", "fas"), ("fi", "fin"), ("fr", "fra"), ("he", "heb"), ("hi", "hin"), ("hr", "hrv"), ("hu", "hun"),
        ("id", "ind"), ("it", "ita"), ("ja", "jpn"), ("ko", "kor"), ("lt", "lit"), ("lv", "lav"), ("nb", "nor"), ("nl", "nld"),
        ("pl", "pol"), ("pt", "por"), ("pt-BR", "pob"), ("ro", "ron"), ("ru", "rus"), ("sk", "slk"), ("sl", "slv"), ("sr", "srp"),
        ("sv", "swe"), ("th", "tha"), ("tr", "tur"), ("uk", "ukr"), ("vi", "vie"), ("zh", "zho")]

    /// The profile's subtitle language and the device's languages first, the others by name.
    static func all(preferred: String?, device: [String] = Locale.preferredLanguages) -> [SubtitleLanguage] {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let every = codes.map { (tag, code) in
            SubtitleLanguage(code: code, name: (locale.localizedString(forIdentifier: tag) ?? code).capitalized(with: locale))
        }
        let first = ([preferred.flatMap(code(for:))] + device.map(code(for:))).compactMap { $0 }.uniqued()
        return first.compactMap { code in every.first { $0.code == code } }
            + every.filter { !first.contains($0.code) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// "de-DE", "ger" or "deu" → "deu".
    static func code(for language: String) -> String? {
        let tag = language.lowercased()
        if tag == "pob" || tag.hasPrefix("pt-br") { return "pob" }
        var probe = MediaStream(type: "Subtitle", index: 0)
        probe.language = tag
        var short = probe.languageCode ?? String(tag.prefix { $0 != "-" })
        if short == "no" || short == "nn" { short = "nb" }
        return codes.first { $0.0 == short || $0.1 == short }?.1
    }
}

extension JellyfinClient {
    /// The server asks its subtitle providers, which can take a while.
    func remoteSubtitles(itemID: String, language: String) async throws -> [RemoteSubtitle] {
        let data = try await send("Items/\(itemID)/RemoteSearch/Subtitles/\(language)", query: ["isPerfectMatch": "false"], timeout: 60)
        return try JSONDecoder.jellyfin.decode([RemoteSubtitle].self, from: data)
    }

    /// The server downloads the file and stores it next to the video, for every device.
    func addRemoteSubtitle(_ id: String, itemID: String) async throws {
        _ = try await send("Items/\(itemID)/RemoteSearch/Subtitles/\(id)", method: "POST", timeout: 60)
    }
}
