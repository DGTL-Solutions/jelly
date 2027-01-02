import SwiftUI

struct ItemDetailView: View {
    let item: BaseItem
    /// The season to begin with, when the page was opened for one.
    var seasonID: String?
    @EnvironmentObject private var model: AppModel
    @Environment(\.openItem) private var openItem
    @State private var details: BaseItem?
    @State private var seasons: [BaseItem] = []
    @State private var selectedSeason: String?
    @State private var episodes: [BaseItem] = []
    @State private var nextUp: BaseItem?
    @State private var similar: [BaseItem] = []
    /// Trailers and bonus material from the server.
    @State private var extras: [BaseItem] = []
    /// Jellyseerr's suggestions that aren't in the library, when that setting is on.
    @State private var wishes: [SeerrClient.Title] = []
    /// The films of this film's series that aren't in the library, and the series' name.
    @State private var parts: [SeerrClient.Title] = []
    @State private var partsName = ""
    @State private var openedWish: SeerrClient.Title?
    @State private var sourceID: String?
    @State private var error: String?
    @State private var showsOverview = false
    @State private var showsGroups = false
    @State private var inGroup = false
    @AppStorage(SyncPlay.settingKey) private var syncPlayEnabled = false
    @State private var scrolled = false
    @State private var episodeRow = ScrollPosition()
    @State private var positioned = false
    @FocusState private var focusedEpisode: String?
    @FocusState private var focus: Focus?

    enum Focus: Hashable { case play }

    private var current: BaseItem { details ?? item }
    /// For "Meine Liste": the loaded title, with the copies on other servers that only its card knew.
    private var kept: MyListSubject {
        var title = current
        title.copies = item.copies
        return .item(title)
    }
    private var source: MediaSource? {
        current.mediaSources?.first { $0.id == sourceID } ?? current.mediaSources?.first
    }

    var body: some View {
        ZStack {
            BackdropView(item: current, receded: scrolled)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 64) {
                        header
                            .containerRelativeFrame(.vertical, alignment: .bottomLeading)
                            // "Up" from a tile on the right finds the buttons on the left.
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                        if current.isSeries && !seasons.isEmpty { episodesSection.id("episodes") }
                        if !extras.isEmpty {
                            Shelf(title: String(localized: "Extras"), items: extras) { ExtraCard(extra: $0, title: current) }
                        }
                        if let people = current.people?.filter({ ["Actor", "Director", "GuestStar"].contains($0.type ?? "") }), !people.isEmpty {
                            Shelf(title: String(localized: "Besetzung & Crew"), items: Array(people.prefix(24)), spacing: 44) { PersonCard(person: $0) }
                        }
                        if !parts.isEmpty {
                            Shelf(title: String(localized: "Fehlt noch: \(partsName)", comment: "Row title: films missing from a film series, e.g. Fehlt noch: Matrix Filmreihe"),
                                  items: MissingPart.row(parts)) { part in
                                switch part {
                                case .title(let title):
                                    SeerrCard(title: title, marksMissing: true, onWish: { wish(title) }) { openedWish = title }
                                case .all(let count): WishAllCard(count: count) { wishAllParts() }
                                }
                            }
                        }
                        if !similar.isEmpty || !wishes.isEmpty {
                            Shelf(title: String(localized: "Das könnte dir auch gefallen"), items: Suggestion.row(similar, wishes)) { suggestion in
                                switch suggestion {
                                case .library(let item): MediaCard(item: item, style: .poster, width: 230)
                                case .wish(let title):
                                    SeerrCard(title: title, marksMissing: true, onWish: { wish(title) }) { openedWish = title }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 80)
                }
                .scrollClipDisabled()
                .ignoresSafeArea(edges: .horizontal)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 240 } action: { _, value in scrolled = value }
                #if DEBUG
                .onChange(of: episodes.isEmpty) { _, empty in
                    if !empty, ProcessInfo.processInfo.environment["JELLY_SCROLL_EPISODES"] != nil { proxy.scrollTo("episodes", anchor: .top) }
                }
                #endif
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .defaultFocus($focus, .play)
        // Opened by a link, the focus may still be in the tab bar that just vanished.
        .task {
            guard model.openedByLink else { return }
            model.openedByLink = false
            for _ in 0..<8 where focus == nil && !Task.isCancelled {
                focus = .play
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .sheet(isPresented: $showsOverview) { OverviewSheet(item: current) }
        .fullScreenCover(isPresented: $showsGroups) { SyncPlayGroupsView(onClose: { showsGroups = false }, syncPlay: model.syncPlay) }
        .onReceive(model.syncPlay.$group) { inGroup = $0 != nil }
        .task(id: model.refreshID) { await load() }
        .navigationDestination(item: $openedWish) { SeerrDetailView(title: $0).toolbar(.hidden, for: .tabBar) }
        .themeMusic(for: item)
        .task(id: selectedSeason) { await loadEpisodes() }
        // On its own, so that slow or missing extras hold nothing up.
        .task(id: Extras.key(extraOwners, model.refreshID)) { await loadExtras() }
        .onChange(of: sourceID) { old, _ in if old != nil { Task { await load() } } }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 22) {
            TitleLogo(item: current)
            if current.isEpisode {
                Text([current.episodeLabel, current.name].compactMap { $0 }.joined(separator: " – "))
                    .font(.title3.weight(.semibold))
            }
            HStack(spacing: 22) {
                if !current.metadataLine.isEmpty { Text(current.metadataLine) }
                RatingBadges(item: current)
                TechBadges(badges: TechInfo.badges(source))
                if item.origin != nil { Label(model.serverName(item.origin), systemImage: "server.rack") }
            }
            .font(.callout)
            .foregroundStyle(.white.opacity(0.8))
            if let genres = current.genres, !genres.isEmpty {
                Text(genres.prefix(4).joined(separator: " · ")).font(.callout).foregroundStyle(.white.opacity(0.6))
            }
            if let overview = current.overview, !overview.isEmpty {
                Button { showsOverview = true } label: {
                    Text(overview).font(.callout).lineLimit(3).multilineTextAlignment(.leading)
                        .foregroundStyle(.white.opacity(0.85)).frame(maxWidth: 1000, alignment: .leading)
                }
                .buttonStyle(OverviewButtonStyle())
            }
            actions.padding(.top, 12)
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
        }
        .padding(.leading, Theme.edge)
        .padding(.trailing, 600)
        .padding(.bottom, 70)
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 26) {
            if current.isSeries {
                Button { playSeries() } label: {
                    Label(seriesPlayTitle, systemImage: "play.fill")
                }
                .focused($focus, equals: .play)
            } else {
                Button { model.play(current, mediaSourceID: sourceID) } label: {
                    Label(current.progress > 0 ? "Fortsetzen" : "Abspielen", systemImage: "play.fill")
                }
                .focused($focus, equals: .play)
                if current.progress > 0 {
                    Button { model.play(current, fromBeginning: true, mediaSourceID: sourceID) } label: {
                        Label("Von vorn", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            Button { toggleWatched() } label: {
                Image(systemName: current.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .buttonBorderShape(.circle)
            .accessibilityLabel(current.isWatched ? "Als ungesehen markieren" : "Als gesehen markieren")
            Button { toggleFavorite() } label: {
                Image(systemName: current.isFavorite ? "heart.fill" : "heart")
            }
            .buttonBorderShape(.circle)
            .accessibilityLabel(current.isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten")
            if MyList.canKeep(kept) { BookmarkButton(subject: kept).buttonBorderShape(.circle) }
            if let series = current.ruledSeries, let account = item.origin ?? model.session?.key, !current.isSeries || !seasons.isEmpty {
                SeriesTracksMenu(series: series, account: account,
                                 source: SeriesTracks.source(of: current, version: source, episodes: episodes, next: nextUp),
                                 begun: (current.isSeries ? nextUp : current).map { $0.progress > 0 } ?? false) { rule in
                    Image(systemName: rule.isAutomatic ? "captions.bubble" : "captions.bubble.fill")
                }
                .buttonBorderShape(.circle)
            }
            if let sources = current.mediaSources, sources.count > 1 {
                Menu {
                    Picker("Version", selection: $sourceID) {
                        ForEach(sources) { Text($0.name ?? $0.id).tag(Optional($0.id)) }
                    }
                } label: { Label("Version", systemImage: "square.stack") }
                    // tvOS doesn't name a menu after its label.
                    .accessibilityLabel("Version")
            }
            if current.isEpisode, let seriesID = current.seriesId {
                let seriesName = current.seriesName ?? String(localized: "Serie", comment: "Item type: TV series")
                Button { openItem(current.related(id: seriesID, name: seriesName, type: "Series")) } label: {
                    Label("Zur Serie", systemImage: "tv")
                }
            }
            // The same title on further servers, e.g. with more seasons or in a better quality.
            ForEach(item.copies ?? [], id: \.self) { copy in
                Button { openItem(current.copy(copy)) } label: {
                    Label("Auf \(model.serverName(copy.origin)) öffnen", systemImage: "server.rack")
                }
            }
            if item.origin == nil, syncPlayEnabled, SyncPlay.isAllowed(model.user) {
                Button { showsGroups = true } label: {
                    Image(systemName: inGroup ? "person.2.fill" : "person.2")
                }
                .buttonBorderShape(.circle)
                .accessibilityLabel("Gemeinsam schauen")
            }
        }
        // Text keeps clear of the picture on the right, a long row of buttons may run into it.
        .padding(.trailing, -480)
        SeriesTracksLine(lead: current.isSeries ? nil : current.remainingText, series: current.ruledSeries, account: item.origin ?? model.session?.key)
            .font(.caption).foregroundStyle(.secondary)
    }

    private var seriesPlayTitle: String {
        guard let nextUp else { return String(localized: "Abspielen") }
        guard let label = nextUp.episodeLabel else {
            return nextUp.progress > 0 ? String(localized: "Fortsetzen") : String(localized: "Ansehen")
        }
        return nextUp.progress > 0
            ? String(localized: "Fortsetzen \(label)", comment: "Resume <episode label, e.g. S1 · F3>")
            : String(localized: "Ansehen \(label)", comment: "Watch <episode label, e.g. S1 · F3>")
    }

    // MARK: Episodes

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal) {
                HStack(spacing: 18) {
                    ForEach(seasons) { season in
                        Button { selectedSeason = season.id } label: { SeasonLabel(season: season) }
                            .buttonStyle(PillButtonStyle(selected: season.id == selectedSeason))
                            .contextMenu { SeasonActions(season: season) }
                    }
                }
                .padding(.horizontal, Theme.edge)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .focusSection()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Self.episodeSpacing) {
                    ForEach(episodes) { EpisodeCard(episode: $0, focus: $focusedEpisode) }
                }
                .padding(.vertical, 26)
            }
            .contentMargins(.horizontal, Theme.edge, for: .scrollContent)
            .scrollPosition($episodeRow)
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .focusSection()
            // At the end of a season the next episode isn't the leftmost card: "down" goes to it all the same.
            .defaultFocus($focusedEpisode, nextIndex.map { episodes[$0].id }, priority: .userInitiated)
            // Only for a new season, not when an episode was marked: the row must not move away under the focus.
            .onChange(of: episodes.map(\.id)) { positioned = false; showNextEpisode() }
            // While the row is still below the screen it doesn't take the position; it does once it comes into view.
            .onScrollVisibilityChange(threshold: 0.01) { visible in if visible { showNextEpisode(); positioned = !episodes.isEmpty } }
            .frame(minHeight: 420)
        }
    }

    private static let episodeSpacing: CGFloat = 40

    private var nextIndex: Int? {
        episodes.firstIndex { $0.id == nextUp?.id } ?? episodes.firstIndex { !$0.isWatched }
    }

    /// Moves the row to the next episode, the first time it is on screen. By distance, not by ID: the lazy row doesn't
    /// know cards it hasn't built yet. A row that fits on the screen stays where it is.
    private func showNextEpisode() {
        guard !positioned, let index = nextIndex else { return }
        let step = EpisodeCard.width + Self.episodeSpacing
        let last = CGFloat(episodes.count) * step - Self.episodeSpacing + 2 * Theme.edge - 1920
        episodeRow.scrollTo(x: min(CGFloat(index) * step, max(0, last)))
    }

    // MARK: Data

    private func load() async {
        guard let (client, session) = model.account(item.origin) else { return }
        do {
            let full = try await client.item(user: session.userID, id: item.id)
            if sourceID == nil { sourceID = full.mediaSources?.first?.id }
            // The second version of a film may have a position of its own.
            details = await client.standing(full, version: sourceID, user: session.userID)
            error = nil
            if full.isSeries {
                async let seasonsRequest = client.seasons(user: session.userID, seriesID: full.id)
                async let nextRequest = try? client.nextUp(user: session.userID, seriesID: full.id, limit: 1)
                seasons = try await seasonsRequest
                nextUp = await nextRequest?.first
                if selectedSeason == nil {
                    selectedSeason = seasonID ?? nextUp?.seasonId ?? seasons.first { !$0.isWatched }?.id ?? seasons.first?.id
                } else {
                    await loadEpisodes()
                }
            }
            if similar.isEmpty, !full.isEpisode {
                similar = (try? await client.similar(user: session.userID, id: full.id)) ?? []
            }
            let suggested = await SeerrSuggestions.load(for: full, model: model)
            if !Task.isCancelled { wishes = suggested }
            let series = await SeerrSuggestions.missingParts(for: full, model: model)
            if !Task.isCancelled { (partsName, parts) = (series?.name ?? "", series?.parts ?? []) }
            if let episode = full.isEpisode ? full : nextUp { await prepareIntro(episode) }
        } catch is CancellationError {
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func loadEpisodes() async {
        guard let seasonID = selectedSeason, let (client, session) = model.account(item.origin) else { return }
        let seriesID = details?.id ?? item.id
        if let list = try? await client.episodes(user: session.userID, seriesID: seriesID, seasonID: seasonID), selectedSeason == seasonID {
            withAnimation(.easeOut(duration: 0.25)) { episodes = list }
        }
    }

    /// The titles whose extras this page shows: a series together with its open season. Seasons have no page of their own, and
    /// the server also keeps the trailer of a single episode with its season.
    private var extraOwners: [BaseItem] { [details, seasons.first { $0.id == selectedSeason }].compactMap { $0 } }

    private func loadExtras() async {
        guard details != nil, let (client, session) = model.account(item.origin),
              let found = await Extras.load(for: extraOwners, client: client, user: session.userID), !Task.isCancelled, found != extras else { return }
        withAnimation(.easeOut(duration: 0.25)) { extras = found }
    }

    /// Works out the intro of the episode the play button starts while the page is open, so "Intro überspringen"
    /// is there from the first second. Only when the page stays open for a moment, not while scrolling past.
    private func prepareIntro(_ episode: BaseItem) async {
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, let (client, session) = model.account(item.origin) else { return }
        Task.detached(priority: .utility) { _ = await IntroFinder.shared.intro(for: episode, client: client, user: session.userID) }
    }

    /// "Wünschen" from a card's menu: the badge on the card answers; if Jellyseerr refuses, its page says why.
    private func wish(_ title: SeerrClient.Title) {
        Task {
            guard let wished = await SeerrSuggestions.wish(title, model: model) else { openedWish = title; return }
            if let index = wishes.firstIndex(where: { $0.id == title.id }) { wishes[index] = wished }
            if let index = parts.firstIndex(where: { $0.id == title.id }) { parts[index] = wished }
            model.contentChanged()
        }
    }

    private func wishAllParts() {
        Task {
            parts = await SeerrSuggestions.wishAll(parts, model: model)
            model.contentChanged()
        }
    }

    private func playSeries() {
        if let nextUp { model.play(nextUp) } else { Task { await model.playSeries(current) } }
    }

    private func toggleWatched() {
        let watched = !current.isWatched
        details?.userData = details?.userData ?? UserItemData()
        details?.userData?.played = watched
        Task { await model.setWatched(current, watched) }
    }

    private func toggleFavorite() {
        let favorite = !current.isFavorite
        details?.userData = details?.userData ?? UserItemData()
        details?.userData?.isFavorite = favorite
        Task { await model.setFavorite(current, favorite) }
    }
}

struct EpisodeCard: View {
    static let width: CGFloat = 440
    let episode: BaseItem
    let focus: FocusState<String?>.Binding
    @EnvironmentObject private var model: AppModel
    private var focused: Bool { focus.wrappedValue == episode.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { model.play(episode) } label: {
                ItemArtwork(item: episode, style: .landscape, pixelWidth: 900)
                    .frame(width: Self.width, height: 248)
                    .cardDecorations(episode)
            }
            .buttonStyle(.card)
            .focused(focus, equals: episode.id)
            .accessibilityLabel(cardLabel(title, episode.remainingText ?? episode.runtimeText, watched: episode.isWatched))
            .contextMenu { ItemActions(item: episode) }
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold)).lineLimit(1)
                if let overview = episode.overview {
                    Text(overview).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                }
                Text(episode.remainingText ?? episode.runtimeText ?? "").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.top, focused ? 26 : 14)
            .animation(.easeOut(duration: 0.2), value: focused)
            .accessibilityHidden(true)
        }
        .frame(width: Self.width, alignment: .leading)
    }

    private var title: String {
        [episode.indexNumber.map { "\($0)." }, episode.name].compactMap { $0 }.joined(separator: " ")
    }
}

/// A trailer or other bonus material of a title. Pressing plays it; there is nothing to mark or to keep.
struct ExtraCard: View {
    static let width: CGFloat = 400
    let extra: BaseItem
    let title: BaseItem
    @EnvironmentObject private var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { model.playExtra(extra, of: title) } label: {
                ItemArtwork(item: extra, style: .landscape, pixelWidth: 800)
                    .frame(width: Self.width, height: 225)
                    .cardDecorations(extra, showsWatched: false)
            }
            .buttonStyle(.card)
            .focused($focused)
            .accessibilityLabel(Extras.spoken(extra, of: title))
            .contextMenu {
                Button { model.playExtra(extra, of: title) } label: { Label(extra.progress > 0 ? "Fortsetzen" : "Abspielen", systemImage: "play.fill") }
                if extra.progress > 0 {
                    Button { model.playExtra(extra, of: title, fromBeginning: true) } label: { Label("Von Anfang an", systemImage: "arrow.counterclockwise") }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(Extras.title(extra, of: title)).font(.caption.weight(.semibold)).lineLimit(1)
                Text(Extras.caption(extra, of: title)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.top, focused ? 26 : 14)
            .animation(.easeOut(duration: 0.2), value: focused)
            .accessibilityHidden(true)
        }
        .frame(width: Self.width, alignment: .leading)
    }
}

struct PersonCard: View {
    let person: Person
    @EnvironmentObject private var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 16) {
            NavigationLink(value: Route.person(person)) {
                ZStack {
                    Theme.placeholder
                    Text(initials).font(.system(size: 54, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.4))
                    if let tag = person.primaryImageTag {
                        RemoteImage(url: model.account(person.origin)?.client.imageURL(item: person.id, kind: .primary, tag: tag, width: 360))
                    }
                }
                .frame(width: 180, height: 180)
                .clipShape(Circle())
            }
            .buttonStyle(.borderless)
            .buttonBorderShape(.circle)
            .focused($focused)
            .accessibilityLabel(cardLabel(person.name, person.role?.nonEmpty ?? roleName))
            VStack(spacing: 4) {
                Text(person.name).font(.caption.weight(.semibold)).lineLimit(1)
                Text(person.role?.nonEmpty ?? roleName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 200)
            .offset(y: focused ? 10 : 0)
            .animation(.easeOut(duration: 0.2), value: focused)
            .accessibilityHidden(true)
        }
    }

    private var initials: String {
        person.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }

    private var roleName: String {
        ["Director": String(localized: "Regie", comment: "Crew role: director"),
         "Writer": String(localized: "Drehbuch", comment: "Crew role: writer"),
         "Producer": String(localized: "Produktion", comment: "Crew role: producer")][person.type ?? ""] ?? ""
    }
}

struct PillButtonStyle: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View { PillBody(configuration: configuration, selected: selected) }

    private struct PillBody: View {
        let configuration: Configuration
        let selected: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 30).padding(.vertical, 14)
                .foregroundStyle(focused ? .black : selected ? .white : .white.opacity(0.65))
                .background(Capsule().fill(focused ? .white : selected ? .white.opacity(0.22) : .clear))
                .scaleEffect(focused ? 1.08 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

struct OverviewButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Highlight(configuration: configuration) }
    private struct Highlight: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 18).fill(.white.opacity(focused ? 0.14 : 0)))
                .padding(-18)
                .scaleEffect(focused ? 1.02 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

struct OverviewSheet: View {
    let item: BaseItem
    /// The window takes its size from the page, and a scroll view alone asks for only a few lines.
    @State private var height: CGFloat = 400

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text(item.name).font(.title2.weight(.bold))
                if let tagline = item.taglines?.first { Text(tagline).font(.title3).italic().foregroundStyle(.secondary) }
                Text(item.overview ?? "").font(.body)
            }
            .frame(maxWidth: 1100, alignment: .leading)
            .padding(60)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(RemoteScroll(label: item.overview ?? item.name))
        }
        .frame(width: 1220, height: min(height, 900))
    }
}

/// Behind a long text in a scroll view: takes the focus, so that swiping on the remote scrolls the text and a click up or
/// down moves it by most of a page. Without anything to focus, tvOS doesn't scroll at all.
private struct RemoteScroll: UIViewRepresentable {
    /// What VoiceOver reads.
    let label: String

    func makeUIView(context: Context) -> Page {
        let page = Page()
        page.isAccessibilityElement = true
        return page
    }

    func updateUIView(_ page: Page, context: Context) { page.accessibilityLabel = label }

    final class Page: UIView {
        private var scrollView: UIScrollView? { sequence(first: self as UIView, next: \.superview).lazy.compactMap { $0 as? UIScrollView }.first }

        override var canBecomeFocused: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scrollView?.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let scrollView, let press = presses.first?.type, press == .upArrow || press == .downArrow else {
                return super.pressesBegan(presses, with: event)
            }
            let step = scrollView.bounds.height * (press == .downArrow ? 0.75 : -0.75)
            let end = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            scrollView.setContentOffset(CGPoint(x: 0, y: min(max(0, scrollView.contentOffset.y + step), end)), animated: true)
        }
    }
}

extension View {
    /// Progress bar and watched/unplayed badges on artwork; an extra has only the bar.
    func cardDecorations(_ item: BaseItem, showsWatched: Bool = true) -> some View {
        overlay(alignment: .bottom) {
            if item.progress > 0.01, !item.isWatched || !showsWatched {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.black.opacity(0.45))
                        Capsule().fill(.white).frame(width: proxy.size.width * item.progress)
                    }
                }
                .frame(height: 7)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !showsWatched {
                EmptyView()
            } else if item.isWatched {
                Image(systemName: "checkmark")
                    .font(.system(size: 20, weight: .bold))
                    .padding(10)
                    .background(Theme.accent, in: Circle())
                    .padding(12)
            } else if let unplayed = item.userData?.unplayedItemCount, unplayed > 0, item.isSeries {
                Text("\(unplayed)")
                    .font(.system(size: 20, weight: .bold)).monospacedDigit()
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.accent, in: Capsule())
                    .padding(12)
            }
        }
    }
}
