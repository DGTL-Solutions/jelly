import SwiftUI

/// "Ton und Untertitel" on the page of a series or episode: what this profile picked for the series, and the way to
/// change it before anything plays. Offered are the tracks of the episode the play button starts.
struct SeriesTracksMenu<Title: View>: View {
    let series: String
    /// The profile the title belongs to (`Session.key`).
    let account: String
    /// Nil while the episodes are still loading.
    let source: MediaSource?
    /// The episode the play button starts is already begun: "Automatisch" leaves it what the server remembers.
    let begun: Bool
    @ViewBuilder let title: (SeriesRule) -> Title
    @ObservedObject private var lists = SyncCenter.shared

    var body: some View {
        let rule = SeriesRules(account: account).rule(for: series) ?? SeriesRule()
        if SeriesTracks.offers(source) || !rule.isAutomatic { menu(rule) }
    }

    private var heading: String {
        let scope = String(localized: "Gilt für alle Folgen dieser Serie, nur in deinem Profil.", comment: "Heading of the menu for sound and subtitles of a series")
        guard begun else { return scope }
        return scope + " " + String(localized: "Die angefangene Folge behält bei „Automatisch“ ihre letzte Einstellung.",
                                    comment: "Second sentence of that heading: for the episode already begun, picking Automatic changes nothing")
    }

    private func menu(_ rule: SeriesRule) -> some View {
        Menu {
            Section(heading) {
                tracks(rule.audio, \.audio, source?.audioStreams ?? [], source?.defaultAudioStreamIndex, source?.audioOptions ?? [],
                       name: String(localized: "Ton", comment: "Sound (sync setting, diagnostics label)"), symbol: "speaker.wave.2",
                       label: { String(localized: "Ton: \($0)", comment: "Sound picked for a series, e.g. Ton: Japanisch") },
                       pick: { source?.choice(audio: $0) })
                tracks(rule.subtitle, \.subtitle, source?.subtitleStreams ?? [], source?.defaultSubtitleStreamIndex,
                       [TrackOption(id: SeriesTracks.off, title: TrackChoice.off.name)] + (source?.subtitleOptions() ?? []),
                       name: String(localized: "Untertitel"), symbol: "captions.bubble",
                       label: { String(localized: "Untertitel: \($0)", comment: "Subtitles picked for a series, e.g. Untertitel: Deutsch") },
                       pick: { $0 == SeriesTracks.off ? .off : source?.choice(subtitle: $0) })
            }
            if !rule.isAutomatic {
                Button { SeriesRules(account: account).reset(series) } label: {
                    Label("Auf Automatisch zurücksetzen", systemImage: "arrow.uturn.backward")
                }
            }
        } label: { title(rule) }
        // tvOS doesn't name a menu after its label.
        .accessibilityLabel("Ton und Untertitel")
        .accessibilityValue(rule.isAutomatic ? SeriesTracks.automaticName : rule.parts.joined(separator: ", "))
    }

    private func tracks(_ choice: TrackChoice?, _ part: WritableKeyPath<SeriesRule, TrackChoice?>, _ streams: [MediaStream], _ preferred: Int?, _ options: [TrackOption],
                        name: String, symbol: String, label: (String) -> String, pick: @escaping (Int) -> TrackChoice?) -> some View {
        let selected = SeriesTracks.selected(choice, in: streams, preferred: preferred)
        return Menu {
            Picker(name, selection: Binding(get: { selected }, set: { choose($0, part, pick) })) {
                Text(SeriesTracks.automaticName).tag(SeriesTracks.automatic)
                // Picked in another episode and not in this one.
                if selected == SeriesTracks.elsewhere, let choice { Text(verbatim: choice.name).tag(SeriesTracks.elsewhere) }
                ForEach(options) { option in
                    Text(verbatim: [option.title, option.detail].compactMap { $0 }.joined(separator: " · ")).tag(option.id)
                }
            }
        } label: {
            Label(label(choice?.name ?? SeriesTracks.automaticName), systemImage: symbol)
        }
    }

    private func choose(_ id: Int, _ part: WritableKeyPath<SeriesRule, TrackChoice?>, _ pick: (Int) -> TrackChoice?) {
        // The row of a track this episode doesn't have is only there to be seen.
        guard id != SeriesTracks.elsewhere else { return }
        let choice = id == SeriesTracks.automatic ? nil : pick(id)
        // A track that went away while the menu was open.
        guard choice != nil || id == SeriesTracks.automatic else { return }
        SeriesRules(account: account).change(series) { $0[keyPath: part] = choice }
    }
}

/// What counts for the series in one line, after `lead` ("Noch 12 Min."). Nothing when nothing was picked.
struct SeriesTracksLine: View {
    var lead: String?
    let series: String?
    let account: String?
    @ObservedObject private var lists = SyncCenter.shared

    var body: some View {
        var parts: [String] = []
        if let series, let account { parts = SeriesRules(account: account).rule(for: series)?.parts ?? [] }
        let line = ([lead].compactMap { $0 } + parts).joined(separator: " · ")
        return Group { if !line.isEmpty { Text(verbatim: line) } }
    }
}

/// The numbers the menu uses next to the tracks' own.
enum SeriesTracks {
    static let off = -1, automatic = -2, elsewhere = -3
    static var automaticName: String { String(localized: "Automatisch", comment: "Sound and subtitles of a series: nothing picked, Jelly decides") }

    static func selected(_ choice: TrackChoice?, in streams: [MediaStream], preferred: Int?) -> Int {
        guard let choice else { return automatic }
        return choice.role == .off ? off : choice.match(in: streams, preferred: preferred)?.index ?? elsewhere
    }

    /// The tracks to choose from: those of the episode the play button starts, otherwise of any episode on the page.
    static func source(of item: BaseItem, version: MediaSource?, episodes: [BaseItem], next: BaseItem?) -> MediaSource? {
        guard item.isSeries else { return version }
        return (episodes.first { $0.id == next?.id && $0.mediaSources?.isEmpty == false } ?? episodes.first { $0.mediaSources?.isEmpty == false })?.mediaSources?.first
    }

    /// Nothing to choose where an episode has one sound track and no subtitles.
    static func offers(_ source: MediaSource?) -> Bool {
        source.map { $0.audioStreams.count > 1 || !$0.subtitleStreams.isEmpty } ?? true
    }
}
