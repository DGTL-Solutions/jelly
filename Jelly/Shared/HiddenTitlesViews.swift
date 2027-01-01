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
    func hide(_ item: BaseItem) { leaveOut(item.id, HiddenTitles.single(item), tile: item) }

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

    /// What the rows are loaded without. A tile that can still be taken back is among them, also when they load again under it.
    var leftOut: HiddenTitles { justHidden.map { hidden.without($0.id) } ?? hidden }

    func undoHiding() {
        guard let last = justHidden else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            changeHidden(in: session?.key) { $0.remove(last.id, at: $1) }
            justHidden = nil
        }
    }

    /// From the tile's menu. Its time may have run out while the menu was open: then the rows load again and bring it back.
    func undoHiding(of tile: BaseItem) {
        if justHidden?.tile == tile.id { return undoHiding() }
        bringBack(tile)
        contentChanged()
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
            if hide { $0.set(item.isSeries ? HiddenTitles.series : HiddenTitles.single(item), for: item.id, at: $1) } else { $0.show(item, at: $1) }
        }
        contentChanged()
    }

    /// Playing a title on this device brings it back, and its series with it. Called for everything that is started, and meant for the player too
    /// when it goes on with another title by itself.
    func bringBack(_ item: BaseItem) {
        changeHidden(in: item.origin ?? session?.key) { $0.bringBack(item, at: $1) }
    }

    /// What was watched on another device comes back too, unless it was hidden again since `asked`.
    func bringBack(_ ids: Set<String>, asked: HiddenTitles, in profile: String) {
        changeHidden(in: profile) { document, now in
            for id in ids where document.entries[id] == asked.document.entries[id] { document.remove(id, at: now) }
        }
    }

    /// Series on pause that were watched elsewhere since. The rows alone don't tell, so the start page asks for it once they are on screen and loads
    /// them again where something came back.
    func bringBackWatchedSeries() async {
        let asked = hidden
        guard asked.pausesSeries, let client, let session, let played = try? await client.playedLast(user: session.userID) else { return }
        let back = asked.playedAgain(played)
        bringBack(back, asked: asked, in: session.key)
        if self.session == session, !back.allSatisfy(hidden.contains) { contentChanged() }
    }

    /// Marked as watched on this device.
    func noteWatched(_ item: BaseItem, in profile: String) {
        changeHidden(in: profile) { $0.noteWatched(item, at: $1) }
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
        // What is left is mostly gone from the server, and sometimes a version of a film. A hundred are enough to find the ones hidden last.
        let left = ids.filter { found[$0] == nil && !asked.isSeries($0) }.prefix(100)
        for item in await client.singles(Array(left), user: session.userID) { found[item.id] = item }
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

/// The whole menu of a tile that was just taken out.
struct UndoHiding: View {
    let item: BaseItem
    @EnvironmentObject private var model: AppModel

    var body: some View { Button { model.undoHiding(of: item) } label: { Self.label } }

    static var label: some View {
        Label(String(localized: "Rückgängig", comment: "Undo: on a tile that was just hidden"), systemImage: "arrow.uturn.backward")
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
                UndoHiding.label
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
