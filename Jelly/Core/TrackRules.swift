import Foundation

// Which tracks an episode starts with: what the profile picked in the series, otherwise Jellyfin's default or the
// device's language. Player and downloads ask the same function.

/// What a track is for. The marks in the file count; a title only helps where they are silent.
enum TrackRole: String, Codable {
    /// The normal track: the film's sound, or subtitles with everything that is said.
    case full
    /// Subtitles only where the film speaks another language.
    case forced
    /// Subtitles for signs and songs, as anime has them.
    case signs
    /// Subtitles that also describe sounds, for the hard of hearing.
    case sdh
    case commentary
    /// Sound that describes the picture, for blind viewers.
    case described
    /// Not a track: subtitles switched off.
    case off

    /// A role a later version added counts as the normal one.
    init(from decoder: Decoder) throws {
        self = TrackRole(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .full
    }

    /// Subtitles with everything that is said.
    var isDialogue: Bool { self == .full || self == .sdh }

    /// What may stand in where the same kind is missing, the closest first. Everything else would be something the viewer
    /// didn't ask for, such as a film full of text instead of two forced lines.
    var substitutes: [TrackRole] {
        switch self {
        case .full: [.full, .sdh]
        case .sdh: [.sdh, .full]
        case .forced: [.forced, .signs]
        case .signs: [.signs, .forced]
        case .described: [.described, .full]
        case .commentary: [.commentary]
        case .off: []
        }
    }

    /// What a title says about its track, in the words found in typical files. Nil when it says nothing.
    static func hint(_ title: String?, sound: Bool) -> TrackRole? {
        guard let title = title?.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: #"\b(non?|not)[ -]+(sdh|cc|forced|hearing)"#, with: "", options: .regularExpression), !title.isEmpty
        else { return nil }
        let words = Set(title.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        func says(_ parts: String...) -> Bool { parts.contains { title.contains($0) } }
        func names(_ list: Set<String>) -> Bool { !words.isDisjoint(with: list) }
        if says("comment", "komment", "koment", "coment", "yorum", "коммент", "комент") { return .commentary }
        if sound {
            return names(["ad"]) || says("audiodes", "audio des", "descript", "deskrip", "horfilm", "visually") ? .described : nil
        }
        if names(["sdh", "cc", "hoh"]) || says("hearing", "horgesch", "gehorlos", "malentend", "sourds", "sordos", "non udenti", "surdos", "slechthor") { return .sdh }
        // Before the full ones: "Forced Dialogue".
        if says("forced", "erzwungen", "forces", "forcado", "forzad", "forzat", "geforceerd", "foreign", "wymuszon", "vynucen") { return .forced }
        if names(["full", "dialog", "dialogue", "dialogues", "dialoge", "complete", "komplett", "vollstandig", "complet", "completo", "completi"]) { return .full }
        if names(["sign", "signs", "song", "songs", "schilder", "lieder", "lyrics", "karaoke", "panneaux", "carteles", "cartelli"]) { return .signs }
        return nil
    }
}

extension MediaStream {
    var role: TrackRole {
        let hint = TrackRole.hint(title, sound: type == "Audio")
        if type == "Audio" { return hint ?? .full }
        // Signs and songs are often marked as forced as well; there the title is the more exact one.
        if isForced == true { return hint == .signs ? .signs : .forced }
        if isHearingImpaired == true { return .sdh }
        return hint ?? .full
    }

    /// The title as far as it helps to recognise a track.
    fileprivate var shortTitle: String { String((title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
    /// Files call the same subtitles "srt" or "subrip".
    fileprivate var format: String { type == "Subtitle" ? subtitleFormat ?? "" : codecName }
}

/// A track as the viewer picked it, in words that fit other episodes too: there its number, its place and its
/// neighbours are different.
struct TrackChoice: Codable, Equatable {
    /// As `MediaStream.languageTag` writes it; nil when the file doesn't name one.
    var language: String?
    var role = TrackRole.full
    /// What told the track apart from others of the same language and kind; nil: it doesn't matter.
    var title: String?
    var codec: String?
    var channels: Int?

    static let off = TrackChoice(role: .off)

    init(language: String? = nil, role: TrackRole = .full, title: String? = nil, codec: String? = nil, channels: Int? = nil) {
        (self.language, self.role, self.title, self.codec, self.channels) = (language, role, title, codec, channels)
    }

    /// `streams`: every track of the same type in the file.
    init(_ stream: MediaStream, among streams: [MediaStream]) {
        let alone = !streams.contains { $0.index != stream.index && $0.languageTag == stream.languageTag && $0.role == stream.role }
        let title = stream.shortTitle
        self.init(language: stream.languageTag, role: stream.role, title: title.isEmpty && alone ? nil : title,
                  codec: alone ? nil : stream.format, channels: alone ? nil : stream.channels)
    }

    /// The track of another episode that comes closest; nil when the language isn't there in a form that fits.
    /// `preferred` is the server's own default, which decides between equals.
    func match(in streams: [MediaStream], preferred: Int? = nil) -> MediaStream? {
        let fitting = streams.filter { speaks($0) && role.substitutes.contains($0.role) }
        // Some files mark a track wrongly or don't name its language: then the same title is the same track.
        let named = streams.filter { hasName && isCalled($0) && ($0.languageTag == nil || speaks($0)) }
        let candidates = fitting.isEmpty || (language == nil && hasName) ? named : fitting
        return candidates.min { rank($0, preferred).lexicographicallyPrecedes(rank($1, preferred)) }
    }

    private var hasName: Bool { title?.isEmpty == false }
    private func isCalled(_ stream: MediaStream) -> Bool { stream.shortTitle.lowercased() == title?.lowercased() }

    /// Under its name of today, in case another version wrote it down differently.
    private var languageTag: String? { MediaStream.languageTag(of: language) }

    func speaks(_ stream: MediaStream) -> Bool {
        stream.languageTag == languageTag || (languageTag != nil && stream.languageCode == MediaStream.languageCode(of: language))
    }

    /// Lower is closer. The kind comes before the title: two tracks may both be called "English" and only one of them be
    /// marked as forced.
    private func rank(_ stream: MediaStream, _ preferred: Int?) -> [Int] {
        [stream.languageTag == languageTag ? 0 : 1, role.substitutes.firstIndex(of: stream.role) ?? 9,
         title == nil || isCalled(stream) ? 0 : 1,
         channels == nil || stream.channels == channels ? 0 : 1, codec == nil || stream.format == codec ? 0 : 1,
         stream.index == preferred ? 0 : 1, stream.isDefault == true ? 0 : 1, -(stream.channels ?? 0)]
    }
}

/// How one profile watches one series. What is nil was never picked; there the normal logic decides.
struct SeriesRule: Codable, Equatable {
    var audio: TrackChoice?
    /// `.off` when the viewer switched subtitles off.
    var subtitle: TrackChoice?
    /// A second language at the top of the picture.
    var secondSubtitle: TrackChoice?
    /// Only where the viewer asked to keep the speed for the series.
    var speed: Double?

    /// "Automatisch": nothing is picked, and the old shared rule no longer counts either.
    var isAutomatic: Bool { self == SeriesRule() }

    /// The track for the top of the picture, never the one that is already at the bottom.
    func secondIndex(in source: MediaSource, besides first: Int?) -> Int? {
        secondSubtitle?.match(in: source.subtitleStreams.filter { !$0.isImageSubtitle && $0.index != first })?.index
    }
}

extension SeriesRule {
    /// Part by part: what a later version writes differently is skipped, the rest still counts.
    init(from decoder: Decoder) throws {
        let parts = try decoder.container(keyedBy: CodingKeys.self)
        audio = try? parts.decodeIfPresent(TrackChoice.self, forKey: .audio)
        subtitle = try? parts.decodeIfPresent(TrackChoice.self, forKey: .subtitle)
        secondSubtitle = try? parts.decodeIfPresent(TrackChoice.self, forKey: .secondSubtitle)
        speed = try? parts.decodeIfPresent(Double.self, forKey: .speed)
    }
}

extension SeriesRule {
    /// The profiles that were on this device when 2.6 came. One added later starts without other people's old rules.
    static let heirsKey = "trackMemoryProfiles"

    /// The rule from before 2.6. It is only read: a profile keeps what it had until it picks something itself, and an
    /// older version of Jelly would still find it.
    static func shared(series: String, account: String, defaults: UserDefaults = .standard) -> SeriesRule? {
        struct Old: Decodable { var audioLanguage: String?, subtitleLanguage: String?, subtitleForced: Bool? }
        if let heirs = defaults.stringArray(forKey: heirsKey), !heirs.contains(account) { return nil }
        guard let data = defaults.data(forKey: "trackMemory.\(series)"), let old = try? JSONDecoder().decode(Old.self, from: data) else { return nil }
        return SeriesRule(audio: old.audioLanguage.map { TrackChoice(language: $0) },
                          subtitle: old.subtitleLanguage.map { TrackChoice(language: $0, role: old.subtitleForced == true ? .forced : .full) } ?? .off)
    }
}

extension MediaSource {
    /// A track of this file as the choice for its series; nil for a number the file doesn't have.
    func choice(audio index: Int) -> TrackChoice? { choice(index, among: audioStreams) }
    /// -1 is "off".
    func choice(subtitle index: Int) -> TrackChoice? { index == -1 ? .off : choice(index, among: subtitleStreams) }

    private func choice(_ index: Int, among streams: [MediaStream]) -> TrackChoice? {
        streams.first { $0.index == index }.map { TrackChoice($0, among: streams) }
    }
}

/// The tracks an episode starts with.
struct TrackSelection: Equatable {
    var audio: Int?
    /// -1 for none.
    var subtitle = -1
    /// The second subtitles at the top of the picture.
    var second: Int?
    /// Languages picked for the series that this file doesn't have. The rule stays as it is.
    var missingAudio: String?
    var missingSubtitle: String?
}

extension TrackSelection {
    init(_ rule: SeriesRule?, in source: MediaSource, userLanguage: String?,
         deviceLanguage: String? = MediaStream.languageCode(of: Locale.preferredLanguages.first)) {
        let sounds = source.audioStreams, texts = source.subtitleStreams
        let sound = rule?.audio?.match(in: sounds, preferred: source.defaultAudioStreamIndex)
        audio = sound?.index ?? TrackPreference.audioIndex(for: source, userLanguage: userLanguage, deviceLanguage: deviceLanguage)
        if sound == nil, let wanted = rule?.audio, !sounds.contains(where: wanted.speaks) { missingAudio = wanted.language }

        let usual = source.defaultSubtitleStreamIndex ?? -1
        subtitle = usual
        guard let wanted = rule?.subtitle else {
            second = subtitle < 0 ? nil : rule?.secondIndex(in: source, besides: subtitle)
            return
        }
        guard wanted.role != .off else {
            subtitle = -1
            return
        }
        var first = wanted.match(in: texts, preferred: usual)
        if first == nil, [.forced, .signs].contains(wanted.role) {
            // They only add to a sound the viewer understands: without any there is nothing to translate. Under a foreign one
            // everything is.
            if sound != nil || sounds.first(where: { $0.index == audio }).map(wanted.speaks) != false {
                subtitle = -1
            } else {
                first = TrackChoice(language: wanted.language).match(in: texts, preferred: usual)
            }
        }
        if let first { subtitle = first.index } else if wanted.role.isDialogue { missingSubtitle = wanted.language }
        second = rule?.secondIndex(in: source, besides: first?.index)
        // The second track only shows along with a first one, so in an episode without that it takes its place.
        if first == nil, let moved = second {
            subtitle = moved
            second = nil
        }
    }
}

// MARK: - In words

extension TrackRole {
    /// Nil for the normal track.
    var title: String? {
        switch self {
        case .full, .off: nil
        case .forced: String(localized: "Erzwungen", comment: "Forced subtitles")
        case .signs: String(localized: "Schilder und Lieder", comment: "Subtitles that only cover signs on screen and songs")
        case .sdh: String(localized: "Für Hörgeschädigte", comment: "Subtitle search result with sound descriptions")
        case .commentary: String(localized: "Kommentar", comment: "Audio or subtitle track with the makers' commentary")
        case .described: String(localized: "Audiodeskription", comment: "Audio track that describes the picture for blind viewers")
        }
    }
}

extension TrackChoice {
    /// "Deutsch", "Deutsch (Erzwungen)", "Aus".
    var name: String {
        if role == .off { return String(localized: "Aus", comment: "Subtitles off") }
        let name = MediaStream.languageName(of: language) ?? title?.nonEmpty ?? String(localized: "Ohne Sprachangabe", comment: "Audio or subtitle track whose language the file doesn't name")
        return role.title.map { "\(name) (\($0))" } ?? name
    }
}

extension SeriesRule {
    /// "Ton: Japanisch", "Untertitel: Deutsch": only what was picked, so nothing for "Automatisch".
    var parts: [String] {
        [audio.map { String(localized: "Ton: \($0.name)", comment: "Sound picked for a series, e.g. Ton: Japanisch") },
         subtitle.map { String(localized: "Untertitel: \($0.name)", comment: "Subtitles picked for a series, e.g. Untertitel: Deutsch") },
         secondSubtitle.map { String(localized: "Zweite Untertitel: \($0.name)", comment: "Second subtitles shown at the same time, e.g. Zweite Untertitel: Englisch") },
         speed.map { "\($0.formatted())×" }].compactMap { $0 }
    }
}

extension TrackSelection {
    /// For the viewer, once the picture runs: what was picked for the series and isn't here. The language stands by itself, in
    /// the middle of a sentence many languages would have to inflect it.
    var hint: String? {
        if let name = MediaStream.languageName(of: missingAudio) {
            return String(localized: "Hier fehlt der Ton, den du gewählt hast (\(name)).", comment: "An episode lacks the sound picked for the series; in brackets the name of its language, e.g. Japanisch")
        }
        return MediaStream.languageName(of: missingSubtitle).map {
            String(localized: "Hier fehlen die Untertitel, die du gewählt hast (\($0)).", comment: "An episode lacks the subtitles picked for the series; in brackets the name of their language, e.g. Deutsch")
        }
    }
}

extension SeriesRule {
    /// For the diagnostics log: languages and kinds, never a title.
    var log: String {
        func short(_ choice: TrackChoice?) -> String { choice.map { $0.role == .off ? "off" : "\($0.language ?? "?")/\($0.role.rawValue)" } ?? "-" }
        return "audio=\(short(audio)) sub=\(short(subtitle)) second=\(short(secondSubtitle)) speed=\(speed.map { "\($0)" } ?? "-")"
    }
}

extension BaseItem {
    /// The series whose rule counts for this title; films have none.
    var ruledSeries: String? { isExtra ? nil : isSeries ? id : isEpisode ? seriesId : nil }
}

enum TrackPreference {
    /// Jellyfin's default already honours a language set in the user's profile. Without one,
    /// the Apple TV's own language beats the file's default track (German viewers get German audio).
    static func audioIndex(for source: MediaSource, userLanguage: String?,
                           deviceLanguage: String? = MediaStream.languageCode(of: Locale.preferredLanguages.first)) -> Int? {
        let fallback = source.defaultAudioStreamIndex ?? source.audioStreams.first?.index
        guard userLanguage?.isEmpty ?? true, let device = deviceLanguage?.lowercased() else { return fallback }
        if source.audioStreams.first(where: { $0.index == fallback })?.languageCode == device { return fallback }
        let matches = source.audioStreams.filter { $0.languageCode == device }
        let best = matches.first { $0.isDefault == true } ?? matches.max { ($0.channels ?? 0) < ($1.channels ?? 0) }
        return best?.index ?? fallback
    }
}
