import SwiftUI

/// The rows of the start page whose titles can be taken out.
enum ContinueRow { case resume, nextUp }

/// The tile that was just taken out: it stays in its place for a moment and offers to come back.
struct JustHidden: Equatable {
    let tile: String
    /// What is hidden: the tile's own title, or its series.
    let id: String

    var isSeries: Bool { tile != id }
}

extension AppModel {
    /// "Aus Weiterschauen entfernen": this film or episode.
    func hide(_ item: BaseItem) { leaveOut(item.id, HiddenTitles.single, tile: item) }

    /// "Serie pausieren": every episode of the series.
    func pauseSeries(of episode: BaseItem) {
        if let series = episode.seriesId { leaveOut(series, HiddenTitles.series, tile: episode) }
    }

    private func leaveOut(_ id: String, _ value: JSONValue, tile: BaseItem) {
        withAnimation(.easeOut(duration: 0.25)) {
            justHidden = JustHidden(tile: tile.id, id: id)
            changeHidden(in: session?.key) { $0.set(value, for: id, at: max($1, tile.lastPlayed ?? $1)) }
        }
    }

    /// Whether the rows show this tile.
    func isShown(_ item: BaseItem) -> Bool { !hidden.hides(item) || justHidden?.tile == item.id }

    func undoHiding() {
        guard let last = justHidden else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            changeHidden(in: session?.key) { $0.remove(last.id, at: $1) }
            justHidden = nil
        }
    }

    /// The moment for taking it back is over: the tile goes, and the next ones fill the row.
    func finishHiding() {
        guard justHidden != nil else { return }
        withAnimation(.easeOut(duration: 0.3)) { justHidden = nil }
        contentChanged()
    }

    /// In the list of hidden titles.
    func setHidden(_ item: BaseItem, _ hide: Bool) {
        changeHidden(in: session?.key) {
            if hide { $0.set(item.isSeries ? HiddenTitles.series : HiddenTitles.single, for: item.id, at: $1) } else { $0.remove(item.id, at: $1) }
        }
        contentChanged()
    }

    /// Playing a title on this device brings it back, and its series with it.
    func bringBack(_ item: BaseItem) {
        changeHidden(in: item.origin ?? session?.key) { document, now in
            for id in [item.id, item.seriesId].compactMap({ $0 }) { document.remove(id, at: now) }
        }
    }

    /// What was watched on another device comes back too, unless it was hidden again since `asked`.
    func bringBack(_ ids: Set<String>, asked: HiddenTitles, in profile: String) {
        changeHidden(in: profile) { document, now in
            for id in ids where document.entries[id] == asked.document.entries[id] { document.remove(id, at: now) }
        }
    }

    /// Marked as watched on this device: the title is done with. The server dates it like one that was played, so its series on pause gets a new
    /// date as well and stays on pause.
    func noteWatched(_ item: BaseItem, in profile: String) {
        changeHidden(in: profile) { document, now in
            document.remove(item.id, at: now)
            if let series = item.seriesId, let value = document[series] { document.set(value, for: series, at: now) }
        }
    }

    private func changeHidden(in profile: String?, _ edit: (inout SyncDocument, Date) -> Void) {
        if let profile { SyncCenter.shared.change(.hidden, of: profile, edit) }
    }

    /// The hidden titles as the server knows them, hidden last first. What it no longer has, and what a kids profile may not see, isn't among them.
    func hiddenTitles() async throws -> [BaseItem] {
        guard let client, let session else { return [] }
        let asked = hidden, ids = asked.document.keys
        var found: [String: BaseItem] = [:]
        // A little more than twice as many make an address the server refuses as too long.
        for start in stride(from: 0, to: ids.count, by: 100) {
            let part = Array(ids[start..<min(start + 100, ids.count)])
            let query = JellyfinClient.ItemQuery(types: ["Movie", "Series", "Episode", "Video", "MusicVideo"], limit: part.count, ids: part)
            for item in try await client.items(user: session.userID, query).items { found[item.id] = item }
        }
        // A film that was watched to the end on another device is no longer in the rows, so only this list notices.
        let back = asked.playedAgain(Array(found.values))
        bringBack(back, asked: asked, in: session.key)
        return ids.compactMap { back.contains($0) ? nil : found[$0] }
    }
}

/// In the menus of "Weiterschauen" and "Nächste Folgen". Nothing about the title itself changes: not its position, not whether it was watched.
struct HideActions: View {
    let item: BaseItem
    let row: ContinueRow
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if row == .resume {
            Button { model.hide(item) } label: {
                Label(String(localized: "Aus Weiterschauen entfernen", comment: "Menu: takes this film or episode out of the row Continue Watching. Nothing is deleted."),
                      systemImage: "minus.circle")
            }
        }
        if item.isEpisode, item.seriesId != nil {
            Button { model.pauseSeries(of: item) } label: {
                Label(String(localized: "Serie pausieren", comment: "Menu: leaves the series out of Continue Watching and Next Up until someone watches it again. Not about pausing playback."),
                      systemImage: "pause.circle")
            }
        }
    }
}

/// Over a tile that was just taken out: the press that usually plays it brings it back.
struct HiddenCover: View {
    let isSeries: Bool

    static func text(isSeries: Bool) -> String {
        isSeries ? String(localized: "Serie pausiert", comment: "State: the series is left out of Continue Watching. Not about paused playback.")
            : String(localized: "Ausgeblendet", comment: "On the tile of a film or episode that was just taken out of Continue Watching")
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.8))
            VStack(spacing: 10) {
                Text(Self.text(isSeries: isSeries)).font(.subheadline.weight(.semibold))
                Label(String(localized: "Rückgängig", comment: "Undo: on a tile that was just hidden"), systemImage: "arrow.uturn.backward")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.white.opacity(0.18), in: Capsule())
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(8)
        }
    }
}

extension BaseItem {
    /// How the list of hidden titles names it.
    var hiddenTitle: String { isEpisode ? seriesName ?? name : name }
    var hiddenDetail: String? {
        if isSeries { return HiddenCover.text(isSeries: true) }
        if isEpisode { return [episodeLabel, name].compactMap { $0 }.joined(separator: " · ") }
        return subtitleLine.nonEmpty
    }
}

extension HiddenTitles {
    /// Under the list of hidden titles and in the settings.
    static var explanation: String {
        #if os(macOS)
        let how = String(localized: "Klicke in „Weiterschauen“ oder „Nächste Folgen“ mit der rechten Maustaste auf einen Titel, um ihn zu entfernen oder seine Serie zu pausieren.")
        #else
        let how = String(localized: "Halte in „Weiterschauen“ oder „Nächste Folgen“ einen Titel gedrückt, um ihn zu entfernen oder seine Serie zu pausieren.")
        #endif
        return how + " " + String(localized: "Wie weit du bist, bleibt gespeichert. Schaust du den Titel wieder, kommt er von selbst zurück. Das gilt für dieses Profil auf Apple TV, iPhone, iPad und Mac.")
    }
}
