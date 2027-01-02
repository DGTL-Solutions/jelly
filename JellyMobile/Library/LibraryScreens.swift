import SwiftUI

// Home, libraries, search, detail pages and people for iPhone and iPad.
// Behaviour and wording follow the Apple TV app (Jelly/Views/HomeView, LibraryViews, ItemDetailView).
// Everything except the five screens is private to this file so it can't clash with other packages.

// MARK: - Layout

/// Sizes that follow the space a screen gets: compact on iPhone, more and larger cards on iPad and in landscape.
private struct LibraryLayout: Equatable {
    var size = CGSize(width: 390, height: 800)
    /// Pages with a large navigation title line their content up with it.
    var alignsWithTitle = false

    /// iPad, or an iPhone in landscape: side-by-side layouts, more columns.
    var isWide: Bool { size.width >= 700 }
    var isLarge: Bool { size.width >= 1000 }
    var edge: CGFloat { alignsWithTitle ? (isWide ? 20 : 16) : isLarge ? 32 : isWide ? 24 : 16 }
    var posterWidth: CGFloat { isLarge ? 168 : isWide ? 148 : 118 }
    var wideCardWidth: CGFloat { isLarge ? 340 : isWide ? 300 : min(280, (size.width - 2 * edge) * 0.76) }
    var cardSpacing: CGFloat { isWide ? 18 : 12 }
}

private extension View {
    /// Keeps a `LibraryLayout` in sync with the size this view is laid out at.
    func measuringLayout(_ layout: Binding<LibraryLayout>) -> some View {
        onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if size.width > 0 { layout.wrappedValue.size = size }
        }
    }
}

/// Clips at the bottom and sides but lets artwork stretch upwards when the page is pulled down.
private struct LibraryOpenTopClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - 4000, width: rect.width, height: rect.height + 4000))
    }
}

/// Shows a view sized for the TV (the shared RatingBadges) smaller, taking only the space it is drawn in.
private struct LibraryScaledLayout: Layout {
    var scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        view.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(view.sizeThatFits(.unspecified)))
    }
}

/// IMDb / critics badges at the size of the metadata text next to them.
private struct LibraryRatings: View {
    let item: BaseItem

    var body: some View {
        LibraryScaledLayout(scale: 0.78) {
            RatingBadges(item: item).scaleEffect(0.78)
        }
    }
}

private extension View {
    /// Simulator testing only: JELLY_SCROLL=<section id> scrolls the page to that section once it has loaded.
    @ViewBuilder func libraryDebugScroll(_ proxy: ScrollViewProxy, ready: Bool) -> some View {
        #if DEBUG
        task(id: ready) {
            guard ready, let target = ProcessInfo.processInfo.environment["JELLY_SCROLL"] else { return }
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { proxy.scrollTo(target, anchor: .top) }
        }
        #else
        self
        #endif
    }
}

private func libraryErrorText(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

private func libraryIsCancellation(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
}

// MARK: - Shared pieces

/// White capsule for the main action, frosted capsule for secondary ones.
private struct LibraryCapsuleButtonStyle: ButtonStyle {
    var prominent = true
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .modifier(LibraryButtonText())
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .foregroundStyle(prominent ? Color.black : Color.white)
            .background {
                if prominent {
                    Capsule().fill(.white)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(.white.opacity(0.1))
                }
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// One line, and with the very large text sizes as many as the title needs.
private struct LibraryButtonText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        content
            .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Round icon button next to the play button (watched, favourite, version).
struct LibraryCircleButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(LibraryCircleIcon(active: active))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct LibraryCircleIcon: ViewModifier {
    var active = false
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 48

    func body(content: Content) -> some View {
        content
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(active ? Theme.accent : .white)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(.ultraThinMaterial))
            .background(Circle().fill(.white.opacity(0.08)))
            .contentShape(Circle())
    }
}

/// A centred line of buttons that goes on in the next one where it is full.
private struct LibraryWrap: Layout {
    var spacing: CGFloat

    private func lines(_ subviews: Subviews, _ width: CGFloat) -> [(range: Range<Int>, size: CGSize)] {
        var lines: [(range: Range<Int>, size: CGSize)] = []
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if let last = lines.last, last.size.width + spacing + size.width <= width {
                lines[lines.count - 1] = (last.range.lowerBound..<index + 1, CGSize(width: last.size.width + spacing + size.width, height: max(last.size.height, size.height)))
            } else {
                lines.append((index..<index + 1, size))
            }
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, proposal.width ?? .infinity)
        return CGSize(width: lines.map(\.size.width).max() ?? 0, height: lines.map(\.size.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, bounds.width) {
            var x = bounds.midX - line.size.width / 2
            for index in line.range {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.size.height + spacing
        }
    }
}

/// A titled, horizontally scrolling row; the title opens the whole list when there is one.
private struct LibraryShelf<Items: RandomAccessCollection, Card: View>: View where Items.Element: Identifiable {
    let title: String
    let items: Items
    let layout: LibraryLayout
    var action: (() -> Void)?
    @ViewBuilder let card: (Items.Element) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let action {
                    Button(action: action) {
                        HStack(spacing: 5) {
                            Text(title)
                            Image(systemName: "chevron.right")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title)
                }
            }
            .font(.title3.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, layout.edge)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: layout.cardSpacing) {
                    ForEach(items) { card($0) }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, layout.edge, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }
}

/// Logo artwork when the server has one, otherwise the title in large type.
private struct LibraryTitleArtwork: View {
    let item: BaseItem
    var maxWidth: CGFloat = 280
    var maxHeight: CGFloat = 100
    var centered = false
    var font: Font = .largeTitle.weight(.bold)
    @EnvironmentObject private var model: AppModel
    @State private var logo: UIImage?
    @State private var resolved = false

    private var title: String { item.isEpisode ? item.seriesName ?? item.name : item.name }
    private var logoURL: URL? { model.client(for: item)?.logoURL(item, width: 800) }

    var body: some View {
        Group {
            if let logo {
                Image(uiImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: centered ? .bottom : .bottomLeading)
                    .shadow(color: .black.opacity(0.45), radius: 14)
                    .accessibilityLabel(title)
                    .transition(.opacity)
            } else {
                Text(title)
                    .font(font)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.5), radius: 10)
                    .frame(maxWidth: maxWidth * 1.4, alignment: centered ? .center : .leading)
                    .opacity(resolved ? 1 : 0)
            }
        }
        .accessibilityAddTraits(.isHeader)
        .task(id: logoURL) {
            guard let url = logoURL else { logo = nil; resolved = true; return }
            if let cached = ImagePipeline.shared.cached(url) { logo = cached; resolved = true; return }
            let image = await ImagePipeline.shared.image(url)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { logo = image; resolved = true }
        }
    }
}

/// "4K", "Dolby Vision", "5.1", "UT" as small outlined badges.
private struct LibraryTechBadges: View {
    let badges: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(badges, id: \.self) { badge in
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.55), lineWidth: 1))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }
}

/// Text that shows a few lines and opens fully with "Mehr".
private struct LibraryExpandableText: View {
    let text: String
    var lineLimit = 4
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    private var truncated: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(expanded ? nil : lineLimit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background(alignment: .top) {
                    Text(text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if truncated || expanded {
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
                } label: {
                    Text(expanded ? String(localized: "Weniger", comment: "Collapses a long description")
                                  : String(localized: "Mehr", comment: "Expands a long description"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if truncated || expanded { withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() } } }
    }
}

/// Round photo of a cast or crew member, initials while there is none.
private struct LibraryPersonPhoto: View {
    let person: Person
    var size: CGFloat
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            Theme.placeholder
            Text(initials)
                .font(.system(size: size * 0.3, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.4))
            if let tag = person.primaryImageTag {
                RemoteImage(url: model.account(person.origin)?.client.imageURL(item: person.id, kind: .primary, tag: tag, width: Int(size * 3)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var initials: String {
        person.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}

private struct LibraryCastCard: View {
    let person: Person
    var size: CGFloat

    var body: some View {
        NavigationLink(value: MobileRoute.person(person)) {
            VStack(spacing: 8) {
                LibraryPersonPhoto(person: person, size: size)
                VStack(spacing: 2) {
                    Text(person.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if let role = person.role?.nonEmpty ?? roleName {
                        Text(role).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(width: size + 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var roleName: String? {
        ["Director": String(localized: "Regie", comment: "Crew role: director"),
         "Writer": String(localized: "Drehbuch", comment: "Crew role: writer"),
         "Producer": String(localized: "Produktion", comment: "Crew role: producer")][person.type ?? ""]
    }
}

/// An episode with its still: the season list on detail pages and search results. Tapping plays it.
private struct LibraryEpisodeTile: View {
    enum Emphasis { case plain, nextUp, current }

    let episode: BaseItem
    var emphasis = Emphasis.plain
    /// Search results name the series; season lists the episode number.
    var showsSeries = false
    var stillWidth: CGFloat = 150
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        Button { model.play(episode) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    still
                    VStack(alignment: .leading, spacing: 3) {
                        if emphasis == .nextUp {
                            Text(String(localized: "Nächste Folge", comment: "Badge on the episode the play button starts"))
                                .font(.caption2.weight(.heavy))
                                .textCase(.uppercase)
                                .foregroundStyle(Theme.accent)
                        }
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if let record = downloads.record(itemID: episode.id, profileKey: episode.origin ?? model.session?.key) {
                                if record.state == .finished {
                                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
                                        .accessibilityLabel(Text("Heruntergeladen"))
                                } else if record.state != .failed {
                                    DownloadRing(progress: record.progress).scaleEffect(0.7).frame(width: 14, height: 14)
                                }
                            }
                            if let detail = detailLine {
                                Text(detail).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .font(.caption)
                    }
                    Spacer(minLength: 0)
                }
                if !showsSeries, let overview = episode.overview?.nonEmpty {
                    Text(overview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(10)
            .background {
                if emphasis != .plain {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Theme.accent.opacity(0.12))
                        .strokeBorder(Theme.accent.opacity(0.45), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu { MobileItemActions(item: episode, includesDetails: true) }
    }

    private var still: some View {
        ArtworkImage(item: episode, style: .landscape, pixelWidth: Int(stillWidth * 3))
            .frame(width: stillWidth, height: stillWidth * 9 / 16)
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .overlay(alignment: .bottom) {
                if episode.progress > 0.01, !episode.isWatched { WatchProgressBar(progress: episode.progress).padding(6) }
            }
            .overlay(alignment: .topTrailing) {
                if episode.isWatched {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Theme.accent)
                        .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var title: String {
        if showsSeries { return episode.seriesName ?? episode.name }
        return [episode.indexNumber.map { "\($0)." }, episode.name].compactMap { $0 }.joined(separator: " ")
    }

    private var detailLine: String? {
        if showsSeries { return [episode.episodeLabel, episode.name].compactMap { $0 }.joined(separator: " – ").nonEmpty }
        let date = episode.premiereDate.flatMap(Self.airDate)
        return [episode.remainingText ?? episode.runtimeText, date].compactMap { $0 }.joined(separator: " · ").nonEmpty
    }

    private static let dayFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func airDate(_ text: String) -> String? {
        guard let date = dayFormat.date(from: String(text.prefix(10))) else { return nil }
        return date.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")))
    }
}

// MARK: - Home

private struct HomeLatestRow: Identifiable {
    let library: BaseItem
    let items: [BaseItem]
    var id: String { library.id }
}

struct HomeScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var myList: MyList
    @Environment(\.openMobileItem) private var openItem
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var featured: [BaseItem] = []
    /// Whose large pictures these are: picked once per visit, but never kept past a change of profile or age limit.
    @State private var featuredFor: String?
    private var viewer: String { "\(model.session?.key ?? "")|\(model.kidsRating ?? "")" }
    @State private var resume: [BaseItem] = []
    @State private var nextUp: [BaseItem] = []
    @State private var libraries: [BaseItem] = []
    @State private var latest: [HomeLatestRow] = []
    @State private var favorites: [BaseItem] = []
    @State private var collections: [BaseItem] = []
    @State private var playlists: [BaseItem] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var layout = LibraryLayout()
    @State private var scrolledDown = false
    /// "Meine Liste" as it was when this page was entered (see `showsMyList`).
    @State private var listed: [ListCard] = []
    @State private var explained: ListCard?
    #if DEBUG
    @State private var debugPerson: Person?
    @State private var debugSearch = false
    #endif

    var body: some View {
        Group {
            if let error, !loaded {
                MobileErrorView(message: error) { Task { await load() } }
            } else if !loaded {
                MobileLoadingView(text: String(localized: "Deine Mediathek wird geladen …"))
            } else if featured.isEmpty && resume.isEmpty && latest.isEmpty && listed.isEmpty {
                ContentUnavailableView("Noch keine Inhalte", systemImage: "film.stack",
                                       description: Text("Sobald dein Server Filme oder Serien enthält, erscheinen sie hier."))
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .measuringLayout($layout)
        .navigationTitle("Start")
        .toolbar(.hidden, for: .navigationBar)
        // Another age limit or profile: nothing of before stays on the page while the new rows load.
        .onChange(of: viewer) { loaded = false }
        .task(id: model.refreshID) { await load() }
        .showsMyList($listed)
        .explains($explained)
        // A tile that was just hidden offers to come back for a few seconds, longer for someone who has to listen to it.
        .task(id: model.justHidden) {
            guard model.justHidden != nil else { return }
            try? await Task.sleep(for: .seconds(voiceOver ? 20 : 6))
            if !Task.isCancelled { model.finishHiding() }
        }
        #if DEBUG
        .task(id: model.session?.key) { await openDebugRoute() }
        .navigationDestination(item: $debugPerson) { PersonScreen(person: $0) }
        .navigationDestination(isPresented: $debugSearch) { SearchScreen() }
        #endif
    }

    #if DEBUG
    /// Simulator testing only: JELLY_ROUTE=item:<id> | person:<id> | search:<term> opens that screen on this stack.
    private func openDebugRoute() async {
        guard let route = ProcessInfo.processInfo.environment["JELLY_ROUTE"], let client = model.client, let session = model.session else { return }
        let parts = route.split(separator: ":", maxSplits: 1).map(String.init)
        if route == "search" { debugSearch = true }
        guard parts.count == 2 else { return }
        switch parts[0] {
        case "search": debugSearch = true
        case "person":
            guard let person = try? await client.item(user: session.userID, id: parts[1]) else { return }
            debugPerson = Person(id: person.id, name: person.name, primaryImageTag: person.imageTags?["Primary"])
        default:
            if let item = try? await client.item(user: session.userID, id: parts[1]) { openItem(item) }
        }
    }
    #endif

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: layout.isWide ? 36 : 28) {
                    if !featured.isEmpty, featuredFor == viewer {
                        HomeHeroCarousel(items: featured, layout: layout)
                    } else {
                        Color.clear.frame(height: 60)
                    }
                    rows
                }
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea(edges: .top)
            .refreshable {
                await load()
                await myList.refresh()
                withAnimation { listed = myList.cards }
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 140 } action: { _, value in
                withAnimation(.easeOut(duration: 0.2)) { scrolledDown = value }
            }
            .overlay(alignment: .top) {
                // Keeps the status bar legible over the rows once the hero has scrolled away.
                LinearGradient(colors: [Theme.background, Theme.background.opacity(0.85), Theme.background.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                    .ignoresSafeArea(edges: .top)
                    .opacity(scrolledDown ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .libraryDebugScroll(proxy, ready: loaded)
        }
    }

    /// Without what was hidden since they were loaded.
    private var shownResume: [BaseItem] { resume.filter(model.isShown) }
    private var shownNextUp: [BaseItem] { nextUp.filter(model.isShown) }

    @ViewBuilder private var rows: some View {
        if !shownResume.isEmpty {
            LibraryShelf(title: String(localized: "Weiterschauen"), items: shownResume, layout: layout) { item in
                WideCard(item: item, width: layout.wideCardWidth, row: .resume) { model.play(item) }
            }
            .id("resume")
        }
        if !shownNextUp.isEmpty {
            LibraryShelf(title: String(localized: "Nächste Folgen"), items: shownNextUp, layout: layout) { item in
                WideCard(item: item, width: layout.wideCardWidth, row: .nextUp) { model.play(item) }
            }
            .id("nextup")
        }
        if !listed.isEmpty {
            LibraryShelf(title: MyList.title, items: ListCard.row(listed), layout: layout, action: { openItem(.myList) }) { card in
                MobileListCard(card: card, width: layout.posterWidth, explained: $explained)
            }
            .id("mylist")
        }
        ForEach(latest) { row in
            LibraryShelf(title: String(localized: "Neu in \(row.library.name)", comment: "Shelf: recently added to <library name>"),
                        items: row.items, layout: layout, action: { openItem(row.library) }) { item in
                PosterCard(item: item, width: layout.posterWidth)
            }
            .id(row.id)
        }
        if !favorites.isEmpty {
            LibraryShelf(title: String(localized: "Favoriten"), items: favorites, layout: layout) { item in
                PosterCard(item: item, width: layout.posterWidth)
            }
        }
        if !collections.isEmpty {
            LibraryShelf(title: String(localized: "Sammlungen", comment: "Movie collections (box sets)"), items: collections, layout: layout) { item in
                PosterCard(item: item, width: layout.posterWidth)
            }
        }
        if !playlists.isEmpty {
            LibraryShelf(title: String(localized: "Playlists"), items: playlists, layout: layout) { item in
                WideCard(item: item, width: layout.wideCardWidth)
            }
        }
        if libraries.count > 1 {
            LibraryShelf(title: String(localized: "Bibliotheken"), items: libraries, layout: layout) { library in
                WideCard(item: library, width: layout.wideCardWidth)
            }
            .id("libraries")
        }
    }

    /// The last start screen appears at once from disk; the fresh one replaces it as soon as the server answers.
    private func load() async {
        guard let client = model.client, let session = model.session else { return }
        if !loaded {
            var cached = client
            cached.cache = .only
            try? await fetch(cached, user: session.userID)
        }
        var fresh = client
        fresh.cache = .store
        do {
            try await fetch(fresh, user: session.userID)
            await model.bringBackWatchedSeries()
        } catch {
            if !loaded, !libraryIsCancellation(error) { self.error = libraryErrorText(error) }
        }
    }

    private func fetch(_ client: JellyfinClient, user: String) async throws {
        // As they are while the question is asked.
        let hidden = model.leftOut, profile = model.session?.key
        async let viewsRequest = client.views(user: user)
        async let continueRequest = client.continueRows(user: user, hidden: hidden)
        async let favoritesRequest = try? client.items(user: user, .init(types: ["Movie", "Series", "Episode"], sortBy: "SortName", filters: ["IsFavorite"], limit: 30))
        async let collectionsRequest = try? client.items(user: user, .init(types: ["BoxSet"], sortBy: "SortName", limit: 30))
        async let playlistsRequest = try? client.items(user: user, .init(types: ["Playlist"], sortBy: "SortName", limit: 30))
        let views = try await viewsRequest.filter { ["movies", "tvshows", "homevideos", "musicvideos", "boxsets", nil].contains($0.collectionType) }
        var rows = await withTaskGroup(of: (Int, HomeLatestRow?).self) { group in
            for (index, library) in views.enumerated() where library.collectionType != "boxsets" {
                group.addTask {
                    let items = (try? await client.latest(user: user, parentID: library.id)) ?? []
                    return (index, items.isEmpty ? nil : HomeLatestRow(library: library, items: items))
                }
            }
            var rows: [(Int, HomeLatestRow)] = []
            for await (index, row) in group { if let row { rows.append((index, row)) } }
            return rows.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let continuing = await continueRequest, resume = continuing.resume
        // Everything watched and nothing begun: the titles added last instead of an empty page.
        if rows.isEmpty, resume.isEmpty {
            for library in views where library.collectionType != "boxsets" {
                let items = (try? await client.addedLast(user: user, parentID: library.id)) ?? []
                if !items.isEmpty { rows.append(HomeLatestRow(library: library, items: items)) }
            }
        }
        let favorites = await favoritesRequest?.items ?? []
        let collections = await collectionsRequest?.items ?? []
        let playlists = await playlistsRequest?.items ?? []
        try Task.checkCancellation()
        if let profile, client.cache == .store { model.bringBack(continuing.playedAgain, asked: hidden, in: profile) }
        withAnimation(.easeOut(duration: 0.35)) {
            self.libraries = views
            self.latest = rows
            self.resume = resume
            self.favorites = favorites
            self.collections = collections
            self.playlists = playlists
            // Episodes already in "Weiterschauen" don't need to show up twice.
            self.nextUp = continuing.nextUp.filter { episode in !resume.contains { $0.id == episode.id } }
            if featured.isEmpty || featuredFor != viewer { featured = Self.pickFeatured(rows); featuredFor = viewer }
            // Nothing saved yet says nothing about the library: then the server's answer decides.
            if client.cache != .only || !rows.isEmpty || !resume.isEmpty { loaded = true }
            error = nil
        }
    }

    private static func pickFeatured(_ rows: [HomeLatestRow]) -> [BaseItem] {
        let candidates = rows.flatMap(\.items).filter { ($0.backdropImageTags?.isEmpty == false) && ($0.isMovie || $0.isSeries) }
        let fresh = candidates.filter { !$0.isWatched }
        #if DEBUG
        // Screenshots: JELLY_HERO=<item id> puts that title first.
        if let id = ProcessInfo.processInfo.environment["JELLY_HERO"], let first = candidates.first(where: { $0.id == id }) {
            return [first] + candidates.filter { $0.id != id }.prefix(5)
        }
        #endif
        return Array((fresh.count >= 3 ? fresh : candidates).prefix(12).shuffled().prefix(6))
    }
}

/// Full-width featured titles at the top of the start screen: swipe between them, they also turn by themselves.
private struct HomeHeroCarousel: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let items: [BaseItem]
    let layout: LibraryLayout
    @EnvironmentObject private var model: AppModel
    @Environment(\.openMobileItem) private var openItem
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: String?
    @State private var idle = true
    @State private var visible = false

    private var wide: Bool { layout.isWide }
    private var currentID: String? { page ?? items.first?.id }

    private var height: CGFloat {
        let size = layout.size
        if wide { return max(280, min(size.width * (size.width > size.height ? 0.5 : 0.66), size.height * 0.78)) }
        return min(size.width * 1.3, size.height * 0.74)
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    slide(item)
                        .containerRelativeFrame(.horizontal)
                        .id(item.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .frame(height: height)
        .clipShape(LibraryOpenTopClip())
        .overlay(alignment: wide ? .bottomTrailing : .bottom) {
            if items.count > 1 {
                pageDots
                    .padding(.bottom, 14)
                    .padding(.trailing, wide ? layout.edge + 8 : 0)
            }
        }
        .onScrollPhaseChange { _, phase in idle = phase == .idle }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: idle && visible) {
            // Turns to the next title every few seconds while nobody is swiping.
            guard idle, visible, items.count > 1, !reduceMotion else { return }
            while !Task.isCancelled {
                #if DEBUG
                if ProcessInfo.processInfo.environment["JELLY_HERO"] != nil { return }
                #endif
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                let index = items.firstIndex { $0.id == currentID } ?? 0
                withAnimation(.easeInOut(duration: 0.7)) { page = items[(index + 1) % items.count].id }
            }
        }
    }

    private func slide(_ item: BaseItem) -> some View {
        ZStack(alignment: wide ? .bottomLeading : .bottom) {
            ZStack {
                Theme.placeholder
                RemoteImage(url: model.client(for: item)?.artworkURL(item, .backdrop, width: wide ? 1920 : 1280))
            }
            .visualEffect { content, proxy in
                // Pulling the page down enlarges the artwork instead of showing a gap.
                let pull = max(0, proxy.frame(in: .scrollView(axis: .vertical)).minY)
                return content.scaleEffect(1 + pull / max(proxy.size.height, 1), anchor: .bottom)
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .clear, location: 0.22)],
                           startPoint: .top, endPoint: .bottom)
            if wide {
                LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0), .init(color: .clear, location: 0.6)],
                               startPoint: .leading, endPoint: .trailing)
            }
            // Last, so the artwork always ends in exactly the page colour.
            LinearGradient(stops: [.init(color: .clear, location: wide ? 0.35 : 0.4),
                                   .init(color: Theme.background.opacity(0.75), location: 0.78),
                                   .init(color: Theme.background, location: 0.98)],
                           startPoint: .top, endPoint: .bottom)
            slideText(item)
                .padding(.horizontal, wide ? layout.edge + 8 : 24)
                .padding(.bottom, items.count > 1 ? 40 : 24)
        }
        .contentShape(Rectangle())
        .onTapGesture { openItem(item) }
    }

    private func slideText(_ item: BaseItem) -> some View {
        VStack(alignment: wide ? .leading : .center, spacing: 12) {
            LibraryTitleArtwork(item: item, maxWidth: wide ? 400 : 260, maxHeight: wide ? 130 : 90, centered: !wide,
                         font: wide ? .largeTitle.weight(.bold) : .title.weight(.bold))
            HStack(spacing: 12) {
                if !item.metadataLine.isEmpty { Text(item.metadataLine) }
                LibraryRatings(item: item)
            }
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.8))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            if wide, let overview = item.overview?.nonEmpty {
                Text(overview)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(layout.size.height > 700 ? 3 : 2)
                    .frame(maxWidth: 540, alignment: .leading)
            }
            // Very large text: one below the other, each with its whole name.
            let row = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
            row {
                Button {
                    if item.isSeries { Task { await model.playSeries(item) } } else { model.play(item) }
                } label: {
                    Label(item.isSeries ? "Ansehen" : item.progress > 0 ? "Fortsetzen" : "Abspielen", systemImage: "play.fill")
                }
                .buttonStyle(LibraryCapsuleButtonStyle(prominent: true))
                Button { openItem(item) } label: {
                    Label("Details", systemImage: "info.circle")
                }
                .buttonStyle(LibraryCapsuleButtonStyle(prominent: false))
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: wide ? 620 : .infinity, alignment: wide ? .leading : .center)
    }

    private var pageDots: some View {
        HStack(spacing: 7) {
            ForEach(items) { item in
                Capsule()
                    .fill(.white.opacity(item.id == currentID ? 0.95 : 0.35))
                    .frame(width: item.id == currentID ? 20 : 7, height: 7)
                    .contentShape(Rectangle().inset(by: -6))
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.5)) { page = item.id } }
            }
        }
        .animation(.easeOut(duration: 0.25), value: currentID)
        .accessibilityHidden(true)
    }
}

// MARK: - Libraries

struct LibraryScreen: View {
    let title: String
    let types: [String]
    var parentID: String?
    var personID: String?
    /// Only these items: the films of a series Jelly grouped itself.
    var ids: [String] = []
    /// The server `parentID` and `personID` belong to (see `BaseItem.origin`).
    var origin: String?
    /// The films of a series with parts on several servers.
    var members: [ItemCopy] = []

    init(title: String, types: [String], parentID: String? = nil, personID: String? = nil) {
        self.title = title
        self.types = types
        self.parentID = parentID
        self.personID = personID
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
            if series.members.contains(where: { $0.origin != nil }) { members = series.members }
        } else {
            self.init(title: library.name, types: types, parentID: library.id)
            origin = library.origin
        }
    }

    var body: some View {
        LibraryPosterGrid(title: title, types: types, parentID: parentID, personID: personID, ids: ids, origin: origin, members: members) { _ in EmptyView() }
    }
}

/// The paged poster grid behind libraries and people: sort, filter, empty and error states.
private struct LibraryPosterGrid<Header: View>: View {
    let title: String
    let types: [String]
    var parentID: String?
    var personID: String?
    /// Only these items: the films of a series Jelly grouped itself.
    var ids: [String] = []
    /// The server `parentID` and `personID` belong to (see `BaseItem.origin`).
    var origin: String?
    /// The films of a series with parts on several servers.
    var members: [ItemCopy] = []
    /// People pages: a section heading above the grid instead of a large navigation title.
    var sectionTitle: String?
    var initialSort = LibrarySort.name
    /// Shown under the grid once all of it is loaded.
    var footer: ((LibraryLayout) -> AnyView)?
    @ViewBuilder let header: (LibraryLayout) -> Header

    @EnvironmentObject private var model: AppModel
    @State private var entries = FilmSeriesGrid()
    @State private var serverTotal = 0
    @State private var loading = false
    @State private var loadedOnce = false
    @State private var generation = 0
    @State private var error: String?
    @State private var sort: LibrarySort?
    @State private var filter = LibraryFilters()
    @State private var genres: [String] = []
    @State private var layout = LibraryLayout(alignsWithTitle: true)
    @State private var showsFilters = false
    @State private var showsInlineTitle = false
    @State private var measuredWidth: CGFloat = 0
    @State private var missing: [String] = []
    @AppStorage(LibraryFilters.groupingKey) private var groupsCollections = true
    @AppStorage(AppModel.allServersKey) private var allServers = false

    /// "Filme" and "Serien", not a single library: these can show all servers.
    private var canCombine: Bool { parentID == nil && personID == nil && ids.isEmpty && model.canCombineServers }
    private var combined: Bool { members.isEmpty ? allServers && canCombine : true }
    private var activeSort: LibrarySort { sort ?? initialSort }
    private var items: [BaseItem] { entries.items }
    private var total: Int { serverTotal - entries.merged }
    /// A film list that may show series as one entry; never the films of a series itself.
    private var canGroup: Bool { ids.isEmpty && LibraryFilters.canGroup(types: types, personID: personID) }
    private var showsControls: Bool { personID == nil }
    private var countText: String? { total > 0 ? String(localized: "\(total) Titel") : nil }

    /// As many columns as fit at the minimum card width: 3 on a phone, 6 and more in landscape and on iPad.
    private var cardWidth: CGFloat {
        let available = gridWidth
        let minimum: CGFloat = layout.isLarge ? 136 : layout.isWide ? 124 : 104
        let count = max(3, Int((available + gridSpacing) / (minimum + gridSpacing)))
        return floor((available - gridSpacing * CGFloat(count - 1)) / CGFloat(count))
    }

    private var gridSpacing: CGFloat { layout.isWide ? 18 : 12 }

    /// The width the grid really has: measured from a full-width spacer in the page, so it follows a turn of the screen at once
    /// (the grid's own columns can't feed it, and the screen's size doesn't know about the safe areas beside a notch).
    private var gridWidth: CGFloat { max(200, measuredWidth > 0 ? measuredWidth : layout.size.width - 2 * layout.edge) }

    /// Flexible columns, so a stale count can never push the posters past the edge: the cards just share the room.
    private var columns: [GridItem] {
        let count = max(1, Int((gridWidth + gridSpacing) / (cardWidth + gridSpacing)))
        return Array(repeating: GridItem(.flexible(minimum: 40), spacing: gridSpacing, alignment: .top), count: count)
    }

    private var inlineTitle: some View {
        Text(title).font(.headline).lineLimit(1).opacity(showsInlineTitle ? 1 : 0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(maxWidth: .infinity).frame(height: 0)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { measuredWidth = $0 } }
                header(layout)
                titleRow
                if !missing.isEmpty { MissingServers(names: missing).font(.footnote) }
                // Titles from before are still there, but not for the filter that was just chosen.
                if let error, !items.isEmpty { Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
                grid
                if let footer, loadedOnce, !loading, entries.loaded >= serverTotal { footer(layout) }
            }
            .padding(.horizontal, layout.edge)
            .padding(.bottom, 32)
        }
        .background(Theme.background.ignoresSafeArea())
        .measuringLayout($layout)
        .overlay {
            if !loadedOnce && error == nil { MobileLoadingView() }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(sectionTitle == nil ? .large : .inline)
        .modifier(LibraryCountSubtitle(text: sectionTitle == nil ? countText : nil))
        .toolbar {
            if sectionTitle != nil {
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarItem(placement: .principal) { inlineTitle }.sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .principal) { inlineTitle }
                }
            }
            if showsControls {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    sortMenu
                    filterMenu
                }
            }
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 170 } action: { _, value in
            withAnimation(.easeOut(duration: 0.2)) { showsInlineTitle = value }
        }
        .refreshable { await load(reset: true) }
        .sensoryFeedback(.selection, trigger: filter)
        .sensoryFeedback(.selection, trigger: sort)
        .task(id: "\(activeSort.rawValue)-\(filter.key)-\(groupsCollections)-\(allServers)-\(model.refreshID)") { await load(reset: true) }
        .task(id: "\(model.session?.key ?? "")-\(allServers)") {
            guard showsControls, let (client, session) = model.account(origin) else { return }
            if combined {
                genres = await model.allGenres(types: types)
                return
            }
            genres = (try? await client.genres(user: session.userID, parentID: parentID, types: types)) ?? []
        }
    }

    @ViewBuilder private var titleRow: some View {
        if let sectionTitle {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(sectionTitle).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                if let countText { Text(countText).font(.subheadline).foregroundStyle(.secondary) }
            }
            .padding(.top, 6)
        } else if #available(iOS 26.0, macOS 26.0, *) {
            // The count sits under the large title.
        } else if let countText {
            Text(countText).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var grid: some View {
        if let error, items.isEmpty {
            MobileErrorView(message: error) { Task { await load(reset: true) } }
                .frame(maxWidth: .infinity, minHeight: layout.size.height * 0.6)
        } else if items.isEmpty && loadedOnce && !loading {
            ContentUnavailableView {
                Label(filter.isEmpty ? "Keine Titel" : "Keine Treffer", systemImage: "film.stack")
            } description: {
                Text(filter.isEmpty ? "Diese Bibliothek ist leer." : "Für diesen Filter gibt es keine Titel.")
            } actions: {
                if !filter.isEmpty {
                    Button("Zurücksetzen") { filter = LibraryFilters() }.buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, minHeight: layout.size.height * 0.6)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: layout.isWide ? 26 : 20) {
                ForEach(items) { item in
                    PosterCard(item: item, width: cardWidth)
                        .onAppear { loadMoreIfNeeded(after: item) }
                }
            }
            if loading && !items.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(24)
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sortieren", selection: Binding(get: { activeSort }, set: { sort = $0 })) {
                ForEach(LibrarySort.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sortieren", systemImage: "arrow.up.arrow.down")
        }
    }

    @ViewBuilder private var filterMenu: some View {
        let grouping = canGroup ? $groupsCollections : nil, servers = canCombine ? $allServers : nil
        #if os(iOS)
        Button { showsFilters = true } label: {
            Label("Filter", systemImage: filter.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel(filter.isEmpty ? Text("Filter") : Text("Filter (\(filter.count))"))
        .popover(isPresented: $showsFilters) {
            LibraryFilterPanel(filters: $filter, genres: genres, grouping: grouping, allServers: servers)
        }
        #else
        LibraryFilterMenu(filters: $filter, genres: genres, grouping: grouping, allServers: servers)
        #endif
    }

    private func loadMoreIfNeeded(after item: BaseItem) {
        guard !loading, entries.loaded < serverTotal else { return }
        guard let index = items.lastIndex(where: { $0.id == item.id }), index >= items.count - 12 else { return }
        Task { await load(reset: false) }
    }

    private func load(reset: Bool) async {
        guard let (client, session) = model.account(origin) else { return }
        if !reset && (loading || entries.loaded >= serverTotal) { return }
        if reset { generation += 1 }
        let run = generation
        loading = true
        if combined {
            await loadAllServers(run)
            return
        }
        missing = []
        var query = JellyfinClient.ItemQuery(types: types, parentID: parentID, sortBy: activeSort.fields.0, sortOrder: activeSort.fields.1,
                                            start: reset ? 0 : entries.loaded, limit: 60)
        filter.apply(to: &query)
        query.personID = personID
        query.ids = ids
        let grouping = canGroup && filter.groups(types: types, personID: personID, enabled: groupsCollections)
        query.groupsCollections = grouping
        var pageAddedNothing = false
        do {
            let page = try await client.items(user: session.userID, query)
            guard run == generation else { return }
            let shown = entries.items.count
            if reset { entries.replace(with: page.items, grouping: grouping) } else { entries.append(page.items, grouping: grouping) }
            serverTotal = page.totalRecordCount ?? entries.loaded
            pageAddedNothing = !reset && entries.items.count == shown && entries.loaded < serverTotal
            error = nil
        } catch {
            guard run == generation else { return }
            if !libraryIsCancellation(error) { self.error = libraryErrorText(error) }
        }
        loading = false
        loadedOnce = true
        // A page that went entirely into series adds no card whose appearance would ask for the next one.
        if pageAddedNothing { await load(reset: false) }
    }

    /// Every server's titles at once, each one shown once.
    private func loadAllServers(_ run: Int) async {
        let grouping = canGroup && filter.groups(types: types, personID: personID, enabled: groupsCollections)
        do {
            let all = try await model.allTitles(types: types, members: members, sort: activeSort, filter: filter, grouping: grouping)
            guard run == generation else { return }
            entries = all.grid
            serverTotal = all.grid.loaded
            missing = all.missing
            error = nil
        } catch {
            guard run == generation else { return }
            if !libraryIsCancellation(error) { self.error = libraryErrorText(error) }
        }
        loading = false
        loadedOnce = true
    }
}

/// The artwork reaches under the navigation bar until the page scrolls past it (iOS 26 draws an edge effect there).
private struct LibraryTopEdgeEffect: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.scrollEdgeEffectHidden(hidden, for: .top)
        } else {
            content
        }
    }
}

/// "123 Titel" under the large title (iOS 26 and later; earlier versions show it above the grid).
private struct LibraryCountSubtitle: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.navigationSubtitle(text ?? "")
        } else {
            content
        }
    }
}

// MARK: - Search

struct SearchScreen: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    /// With "Alle Server": those that didn't answer this search.
    @State private var unreachable: [String] = []
    @State private var results: [BaseItem] = []
    @State private var searchedTerm = ""
    @State private var searching = false
    @State private var failed = false
    @State private var layout = LibraryLayout(alignsWithTitle: true)
    @AppStorage("mobileRecentSearches") private var recentStorage = ""

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var recent: [String] { recentStorage.split(separator: "\n").map(String.init) }
    private var movies: [BaseItem] { results.filter(\.isMovie) }
    private var series: [BaseItem] { results.filter(\.isSeries) }
    private var episodes: [BaseItem] { results.filter(\.isEpisode) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if term.count >= 2, !unreachable.isEmpty { MissingServers(names: unreachable).font(.footnote).padding(.horizontal, layout.edge) }
                if term.count < 2 {
                    idleContent
                } else if results.isEmpty {
                    if failed {
                        ContentUnavailableView {
                            Label("Suche fehlgeschlagen", systemImage: "exclamationmark.magnifyingglass")
                        } actions: {
                            Button("Erneut versuchen") { Task { await search(term, debounce: false) } }.buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, minHeight: layout.size.height * 0.55)
                    } else if searching || searchedTerm != term {
                        ProgressView().frame(maxWidth: .infinity, minHeight: layout.size.height * 0.4)
                    } else {
                        ContentUnavailableView.search(text: term)
                            .frame(maxWidth: .infinity, minHeight: layout.size.height * 0.55)
                    }
                } else {
                    resultSections
                }
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Theme.background.ignoresSafeArea())
        .measuringLayout($layout)
        .navigationTitle("Suche")
        // Always in view: by itself iOS hides the field until the page is pulled down.
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filme, Serien, Folgen")
        .onSubmit(of: .search) { remember(term) }
        .onDisappear {
            // Leaving with results on screen (usually to open one) keeps the term for next time.
            if term.count >= 2, !results.isEmpty { remember(term) }
        }
        .task(id: term) { await search(term, debounce: true) }
        #if DEBUG
        .onAppear {
            // Simulator testing only: JELLY_ROUTE=search:<term> types the term.
            if query.isEmpty, let route = ProcessInfo.processInfo.environment["JELLY_ROUTE"], route.hasPrefix("search:") {
                query = String(route.dropFirst("search:".count))
            }
        }
        #endif
    }

    @ViewBuilder private var idleContent: some View {
        if recent.isEmpty {
            ContentUnavailableView("Suche", systemImage: "magnifyingglass",
                                   description: Text("Finde Filme, Serien und Folgen in deiner Mediathek."))
                .frame(maxWidth: .infinity, minHeight: layout.size.height * 0.6)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(String(localized: "Zuletzt gesucht", comment: "Heading above recent search terms"))
                        .font(.title3.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Löschen") { withAnimation { recentStorage = "" } }
                        .font(.subheadline)
                }
                .padding(.bottom, 6)
                ForEach(recent, id: \.self) { entry in
                    Button { query = entry } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                            Text(entry).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "arrow.up.left").font(.footnote).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .padding(.horizontal, layout.edge)
            // The page's background is as wide as what it holds.
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var resultSections: some View {
        if !movies.isEmpty {
            LibraryShelf(title: String(localized: "Filme"), items: movies, layout: layout) { PosterCard(item: $0, width: layout.posterWidth) }
        }
        if !series.isEmpty {
            LibraryShelf(title: String(localized: "Serien"), items: series, layout: layout) { PosterCard(item: $0, width: layout.posterWidth) }
        }
        if !episodes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Folgen", comment: "TV episodes"))
                    .font(.title3.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, layout.edge)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: layout.isWide ? 2 : 1),
                          alignment: .leading, spacing: 4) {
                    ForEach(episodes) { LibraryEpisodeTile(episode: $0, showsSeries: true, stillWidth: layout.isWide ? 170 : 132) }
                }
                .padding(.horizontal, layout.edge - 10)
            }
        }
    }

    private func search(_ term: String, debounce: Bool) async {
        guard term.count >= 2, model.session != nil else {
            results = []
            unreachable = []
            failed = false
            searchedTerm = ""
            return
        }
        searching = true
        defer { if self.term == term { searching = false } }
        if debounce {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
        }
        let query = JellyfinClient.ItemQuery(types: ["Movie", "Series", "Episode"], search: term, sortBy: "SortName", limit: 60)
        do {
            let found = try await model.search(query)
            guard !Task.isCancelled, self.term == term else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                results = found.items
                unreachable = found.missing
                failed = false
                searchedTerm = term
            }
        } catch {
            guard !Task.isCancelled, !libraryIsCancellation(error), self.term == term else { return }
            results = []
            unreachable = []
            failed = true
            searchedTerm = term
        }
    }

    private func remember(_ term: String) {
        guard term.count >= 2 else { return }
        let entries = [term] + recent.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        recentStorage = entries.prefix(8).joined(separator: "\n")
    }
}

// MARK: - Detail

struct ItemDetailScreen: View {
    let item: BaseItem
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var myList: MyList
    @Environment(\.openMobileItem) private var openItem
    @State private var details: BaseItem?
    @State private var seasons: [BaseItem] = []
    @State private var selectedSeason: String?
    @State private var episodes: [BaseItem] = []
    @State private var loadingEpisodes = false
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
    @State private var layout = LibraryLayout()
    @State private var showsTitle = false
    @State private var playsOnlyHere = true
    @State private var watchedTick = 0
    @State private var favoriteTick = 0
    @State private var seasonTick = 0

    /// A season opened from elsewhere shows its series with that season selected.
    private var seasonLink: Bool { item.type == "Season" && item.seriesId != nil }
    private var stub: BaseItem {
        guard seasonLink, let seriesID = item.seriesId else { return item }
        return item.related(id: seriesID, name: item.seriesName ?? item.name, type: "Series")
    }
    private var current: BaseItem { details ?? stub }
    /// For "Meine Liste": the loaded title, with the copies on other servers that only its card knew.
    private var kept: MyListSubject {
        var title = current
        title.copies = item.copies
        return .item(title)
    }
    private var source: MediaSource? {
        current.mediaSources?.first { $0.id == sourceID } ?? current.mediaSources?.first
    }
    private var wide: Bool { layout.isWide }
    /// iPad: the poster stands next to the text, reaching up into the backdrop.
    private var showsPoster: Bool { wide && headerHeight >= 380 }
    private var posterWidth: CGFloat { layout.isLarge ? 220 : 180 }
    private var textLeading: CGFloat { showsPoster ? layout.edge + posterWidth + 28 : layout.edge }

    private var headerHeight: CGFloat {
        let size = layout.size
        if wide { return min(max(size.width * 0.48, 340), size.height * 0.62) }
        return min(size.width * 1.12, size.height * 0.62)
    }

    private var barTitle: some View {
        Text(current.isEpisode ? current.seriesName ?? current.name : current.name)
            .font(.headline).lineLimit(1)
            .opacity(showsTitle ? 1 : 0)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    VStack(alignment: .leading, spacing: 34) {
                        summary
                        if current.isSeries && !seasons.isEmpty { seriesEpisodes.id("episodes") }
                        if current.isEpisode && episodes.count > 1 { seasonEpisodes.id("episodes") }
                        if !extras.isEmpty {
                            LibraryShelf(title: String(localized: "Extras"), items: extras, layout: layout) { extra in
                                ExtraTile(extra: extra, title: current, width: wide ? 240 : 200)
                            }
                            .id("extras")
                        }
                        cast.id("cast")
                        if !parts.isEmpty {
                            LibraryShelf(title: String(localized: "Fehlt noch: \(partsName)", comment: "Row title: films missing from a film series, e.g. Fehlt noch: Matrix Filmreihe"),
                                         items: MissingPart.row(parts), layout: layout) { part in
                                switch part {
                                case .title(let title): SeerrSuggestionCard(title: title, width: layout.posterWidth, onWish: { wish(title) }, onOptions: { openedWish = title })
                                case .all(let count): WishAllCard(count: count, width: layout.posterWidth) { wishAllParts() }
                                }
                            }
                            .id("parts")
                        }
                        if !similar.isEmpty || !wishes.isEmpty {
                            LibraryShelf(title: String(localized: "Das könnte dir auch gefallen"), items: Suggestion.row(similar, wishes), layout: layout) { suggestion in
                                switch suggestion {
                                case .library(let item): PosterCard(item: item, width: layout.posterWidth)
                                case .wish(let title): SeerrSuggestionCard(title: title, width: layout.posterWidth, onWish: { wish(title) }, onOptions: { openedWish = title })
                                }
                            }
                            .id("similar")
                        }
                        info.id("info")
                    }
                    .padding(.bottom, 40)
                }
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea(edges: .top)
            .modifier(LibraryTopEdgeEffect(hidden: !showsTitle))
            .libraryDebugScroll(proxy, ready: current.isSeries || current.isEpisode ? !episodes.isEmpty : details != nil)
        }
        .toolbarBackground(showsTitle ? .automatic : .hidden, for: .navigationBar)
        .background(Theme.background.ignoresSafeArea())
        .measuringLayout($layout)
        .navigationDestination(item: $openedWish) { SeerrDetailScreen(title: $0) }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > headerHeight - 110 } action: { _, value in
            withAnimation(.easeOut(duration: 0.2)) { showsTitle = value }
        }
        .navigationTitle(current.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The title comes in once the artwork has scrolled away; until then the Mac must not draw empty glass around it.
            if #available(iOS 26.0, macOS 26.0, *) {
                ToolbarItem(placement: .principal) { barTitle }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) { barTitle }
            }
            if item.origin == nil, current.isPlayable || current.isSeries {
                // Without another device to play on the menu is empty; its glass button must not stay behind.
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarItem(placement: .topBarTrailing) { PlayElsewhereMenu(item: current, isEmpty: $playsOnlyHere) }
                        .sharedBackgroundVisibility(playsOnlyHere ? .hidden : .automatic)
                } else {
                    ToolbarItem(placement: .topBarTrailing) { PlayElsewhereMenu(item: current, isEmpty: $playsOnlyHere) }
                }
            }
        }
        .refreshable { await load() }
        .sensoryFeedback(.success, trigger: watchedTick)
        .sensoryFeedback(.impact(weight: .light), trigger: favoriteTick)
        .sensoryFeedback(.selection, trigger: seasonTick)
        .task(id: model.refreshID) { await load() }
        .themeMusic(for: item)
        // Handoff: the same page opens on the iPad or Mac nearby; it also makes the title findable in Spotlight.
        .userActivity(ItemActivity.type, isActive: details != nil && item.origin == nil) { ItemActivity.fill($0, item: current, serverID: model.session?.serverID) }
        .task(id: selectedSeason) { await loadEpisodes() }
        // On its own, so that slow or missing extras hold nothing up.
        .task(id: Extras.key(extraOwners, model.refreshID)) { await loadExtras() }
        .onChange(of: sourceID) { old, _ in if old != nil { Task { await load() } } }
    }

    // MARK: Header

    private var header: some View {
        ZStack(alignment: wide ? .bottomLeading : .bottom) {
            GeometryReader { proxy in
                let minY = proxy.frame(in: .scrollView(axis: .vertical)).minY
                ZStack {
                    Theme.placeholder
                    RemoteImage(url: model.client(for: current)?.artworkURL(current, current.isEpisode ? .landscape : .backdrop, width: wide ? 1920 : 1280))
                }
                // Stretches when pulled down, drifts slower than the page when scrolled up.
                .frame(width: proxy.size.width, height: proxy.size.height + max(0, minY))
                .offset(y: minY > 0 ? -minY : -minY * 0.3)
            }
            .clipShape(LibraryOpenTopClip())
            LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0), .init(color: .clear, location: 0.25)],
                           startPoint: .top, endPoint: .bottom)
            if wide {
                LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .clear, location: 0.65)],
                               startPoint: .leading, endPoint: .trailing)
            }
            // Last, so the artwork always ends in exactly the page colour.
            LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                   .init(color: Theme.background.opacity(0.8), location: 0.8),
                                   .init(color: Theme.background, location: 0.98)],
                           startPoint: .top, endPoint: .bottom)
            headerText
                .padding(.leading, wide ? textLeading : 20)
                .padding(.trailing, wide ? layout.edge : 20)
                .padding(.bottom, wide ? 20 : 8)
        }
        .frame(height: headerHeight)
    }

    private var headerText: some View {
        VStack(alignment: wide ? .leading : .center, spacing: 10) {
            LibraryTitleArtwork(item: current, maxWidth: wide ? 420 : 270, maxHeight: wide ? 140 : 100, centered: !wide,
                         font: wide ? .largeTitle.weight(.bold) : .title.weight(.bold))
            if current.isEpisode {
                Text([current.episodeLabel, current.name].compactMap { $0 }.joined(separator: " – "))
                    .font(.headline)
                    .multilineTextAlignment(wide ? .leading : .center)
            }
            metadata
        }
        .frame(maxWidth: wide ? 720 : .infinity, alignment: wide ? .leading : .center)
    }

    private var metadata: some View {
        VStack(alignment: wide ? .leading : .center, spacing: 8) {
            HStack(spacing: 12) {
                if !current.metadataLine.isEmpty { Text(current.metadataLine) }
                LibraryRatings(item: current)
            }
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.8))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            if item.origin != nil {
                Label(model.serverName(item.origin), systemImage: "server.rack").font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
            let badges = TechInfo.badges(source)
            if !badges.isEmpty { LibraryTechBadges(badges: badges) }
        }
    }

    // MARK: Summary

    @ViewBuilder private var summary: some View {
        if showsPoster {
            HStack(alignment: .top, spacing: 28) {
                ArtworkImage(item: current, style: .poster, pixelWidth: Int(posterWidth * 3))
                    .frame(width: posterWidth, height: posterWidth * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                    .padding(.top, -(posterWidth * 1.5 - 120))
                    .accessibilityHidden(true)
                summaryText.padding(.top, 14)
            }
            .padding(.horizontal, layout.edge)
        } else {
            summaryText
                .padding(.horizontal, layout.edge)
                .padding(.top, wide ? 12 : 6)
        }
    }

    private var summaryText: some View {
        VStack(alignment: .leading, spacing: 16) {
            actions
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            if let tagline = current.taglines?.first?.nonEmpty {
                Text(tagline).font(.subheadline.italic()).foregroundStyle(.secondary)
            }
            if let overview = current.overview?.nonEmpty {
                LibraryExpandableText(text: overview, lineLimit: wide ? 5 : 4)
            }
            if let genres = current.genres, !genres.isEmpty {
                Text(genres.prefix(4).joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
            if details == nil && error == nil {
                ProgressView().frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: wide ? 760 : .infinity, alignment: .leading)
    }

    @ViewBuilder private var actions: some View {
        let resumeItem: BaseItem? = current.isSeries ? nextUp : current
        if wide, !textSize.isAccessibilitySize {
            HStack(spacing: 12) {
                playButtons
                iconButtons
            }
        } else {
            VStack(spacing: 12) {
                // "Fortsetzen S1 · F3" needs the whole width.
                let row = textSize.isAccessibilitySize || (current.isSeries && (nextUp?.progress ?? 0) > 0) ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                row { playButtons }
                // Up to six buttons, and they grow with the text size: with the time left on one line, on their own, or on two lines.
                ViewThatFits(in: .horizontal) {
                    if let resumeItem, let remaining = resumeItem.remainingText {
                        HStack(spacing: 12) {
                            remainingLabel(resumeItem, remaining).fixedSize()
                            Spacer(minLength: 0)
                            iconButtons
                        }
                        VStack(spacing: 12) {
                            HStack(spacing: 8) { iconButtons }
                            remainingLabel(resumeItem, remaining)
                        }
                        VStack(spacing: 12) {
                            LibraryWrap(spacing: 8) { iconButtons }
                            remainingLabel(resumeItem, remaining)
                        }
                    } else {
                        HStack(spacing: 12) { iconButtons }
                        HStack(spacing: 8) { iconButtons }
                        LibraryWrap(spacing: 8) { iconButtons }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        if wide, !textSize.isAccessibilitySize, let resumeItem, let remaining = resumeItem.remainingText {
            remainingLabel(resumeItem, remaining)
        }
        if let sources = current.mediaSources, sources.count > 1, let name = source?.name {
            Text(String(localized: "Version \(name)")).font(.caption).foregroundStyle(.secondary)
        }
        if let series = current.ruledSeries, let account = item.origin ?? model.session?.key, details != nil, !current.isSeries || !seasons.isEmpty {
            SeriesTracksMenu(series: series, account: account,
                             source: SeriesTracks.source(of: current, version: source, episodes: episodes, next: nextUp),
                             begun: (resumeItem?.progress ?? 0) > 0) { rule in
                HStack(spacing: 6) {
                    Image(systemName: "captions.bubble")
                    Text(rule.isAutomatic ? String(localized: "Ton und Untertitel: Automatisch") : rule.parts.joined(separator: " · "))
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        }
    }

    private func remainingLabel(_ item: BaseItem, _ remaining: String) -> some View {
        HStack(spacing: 8) {
            WatchProgressBar(progress: item.progress).frame(width: 64)
            Text(remaining).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var playButtons: some View {
        if current.isSeries {
            Button { playSeries() } label: { Label(seriesPlayTitle, systemImage: "play.fill") }
                .buttonStyle(LibraryCapsuleButtonStyle(prominent: true, fillsWidth: !wide))
            if let nextUp, nextUp.progress > 0 {
                Button { model.play(nextUp, fromBeginning: true) } label: { Label("Von vorn", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(LibraryCapsuleButtonStyle(prominent: false, fillsWidth: !wide))
            }
        } else if current.isPlayable {
            Button { model.play(current, mediaSourceID: sourceID) } label: {
                Label(current.progress > 0 ? "Fortsetzen" : "Abspielen", systemImage: "play.fill")
            }
            .buttonStyle(LibraryCapsuleButtonStyle(prominent: true, fillsWidth: !wide))
            if current.progress > 0 {
                Button { model.play(current, fromBeginning: true, mediaSourceID: sourceID) } label: {
                    Label("Von vorn", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(LibraryCapsuleButtonStyle(prominent: false, fillsWidth: !wide))
            }
        }
    }

    @ViewBuilder private var iconButtons: some View {
        Button { toggleWatched() } label: {
            Image(systemName: current.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(LibraryCircleButtonStyle(active: current.isWatched))
        .accessibilityLabel(current.isWatched ? "Als ungesehen markieren" : "Als gesehen markieren")
        Button { toggleFavorite() } label: {
            Image(systemName: current.isFavorite ? "heart.fill" : "heart")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(LibraryCircleButtonStyle(active: current.isFavorite))
        .accessibilityLabel(current.isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten")
        if MyList.canKeep(kept) { BookmarkButton(subject: kept).buttonStyle(LibraryCircleButtonStyle(active: myList.contains(kept))) }
        if current.isPlayable, details != nil {
            DownloadStatusButton(item: current, sourceID: sourceID, style: LibraryCircleButtonStyle())
        } else if current.isSeries, !seasonDownloads.isEmpty {
            Button {
                let season = seasons.first { $0.id == selectedSeason }?.name ?? String(localized: "Staffel")
                DownloadCenter.pick.open(seasonDownloads, title: "\(current.name) · \(season)")
            } label: { Image(systemName: "arrow.down.circle") }
            .buttonStyle(LibraryCircleButtonStyle())
            .accessibilityLabel("Staffel herunterladen")
        }
        if let sources = current.mediaSources, sources.count > 1 {
            Menu {
                Picker("Version", selection: $sourceID) {
                    ForEach(sources) { Text($0.name ?? $0.id).tag(Optional($0.id)) }
                }
            } label: {
                Image(systemName: "square.stack").modifier(LibraryCircleIcon())
            }
            .accessibilityLabel("Version")
        }
        // The same title on further servers, e.g. with more seasons or in a better quality.
        if let copies = item.copies, !copies.isEmpty {
            Menu {
                ForEach(copies, id: \.self) { copy in
                    Button("Auf \(model.serverName(copy.origin)) öffnen") { openItem(current.copy(copy)) }
                }
            } label: {
                Image(systemName: "server.rack").modifier(LibraryCircleIcon())
            }
            .accessibilityLabel("Server")
        }
        if current.isEpisode, let seriesID = current.seriesId {
            let seriesName = current.seriesName ?? String(localized: "Serie", comment: "Item type: TV series")
            Button { openItem(current.related(id: seriesID, name: seriesName, type: "Series")) } label: {
                Image(systemName: "tv")
            }
            .buttonStyle(LibraryCircleButtonStyle())
            .accessibilityLabel("Zur Serie")
        }
    }

    /// Episodes of the shown season not saved yet, for "Staffel herunterladen".
    private var seasonDownloads: [BaseItem] {
        episodes.filter { $0.seasonId == selectedSeason && DownloadCenter.shared.record(itemID: $0.id, profileKey: $0.origin ?? model.session?.key) == nil }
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

    private var seriesEpisodes: some View {
        VStack(alignment: .leading, spacing: 12) {
            if seasons.count > 1 {
                seasonPicker
            } else if let season = seasons.first {
                SeasonLabel(season: season).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                    .contentShape(Rectangle())
                    .contextMenu { SeasonActions(season: season) }
                    .padding(.horizontal, layout.edge)
            }
            episodeList(emphasis: { $0.id == nextUp?.id ? .nextUp : .plain })
        }
    }

    private var seasonEpisodes: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(current.seasonName ?? String(localized: "Folgen", comment: "TV episodes"))
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, layout.edge)
            episodeList(emphasis: { $0.id == current.id ? .current : .plain })
        }
    }

    private var seasonPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(seasons) { season in
                        let selected = season.id == selectedSeason
                        Button {
                            seasonTick += 1
                            withAnimation(.easeOut(duration: 0.2)) { selectedSeason = season.id }
                        } label: {
                            SeasonLabel(season: season)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16).padding(.vertical, 9)
                                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.8))
                                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.12)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        #if os(iOS)
                        .contentShape(.contextMenuPreview, Capsule())
                        #endif
                        .contextMenu { SeasonActions(season: season) }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(season.id)
                    }
                }
            }
            .contentMargins(.horizontal, layout.edge, for: .scrollContent)
            .scrollIndicators(.hidden)
            .onAppear { if let selectedSeason { proxy.scrollTo(selectedSeason, anchor: .center) } }
            .onChange(of: selectedSeason) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    @ViewBuilder private func episodeList(emphasis: @escaping (BaseItem) -> LibraryEpisodeTile.Emphasis) -> some View {
        if episodes.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(30)
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: wide ? 2 : 1),
                      alignment: .leading, spacing: 6) {
                ForEach(episodes) { episode in
                    LibraryEpisodeTile(episode: episode, emphasis: emphasis(episode), stillWidth: wide ? 180 : 150)
                }
            }
            .padding(.horizontal, layout.edge - 10)
            .opacity(loadingEpisodes ? 0.5 : 1)
            .animation(.easeOut(duration: 0.2), value: loadingEpisodes)
        }
    }

    // MARK: Cast and info

    @ViewBuilder private var cast: some View {
        let people = (current.people ?? []).filter { ["Actor", "Director", "GuestStar"].contains($0.type ?? "") }
        if !people.isEmpty {
            LibraryShelf(title: String(localized: "Besetzung & Crew"), items: Array(people.prefix(24)), layout: layout) { person in
                LibraryCastCard(person: person, size: wide ? 96 : 78)
            }
        }
    }

    @ViewBuilder private var info: some View {
        let rows = infoRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Info").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                    ForEach(rows, id: \.id) { row in
                        GridRow {
                            row.label.foregroundStyle(.secondary)
                            Text(row.value).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
                .font(.footnote)
            }
            .padding(.horizontal, layout.edge)
            .frame(maxWidth: 760 + 2 * layout.edge, alignment: .leading)
        }
    }

    /// Picture, sound, subtitles and file of the chosen version.
    private var infoRows: [(id: String, label: Text, value: String)] {
        guard current.isPlayable, let source else { return [] }
        var rows: [(id: String, label: Text, value: String)] = []
        if let video = TechInfo.videoDescription(source.video) { rows.append(("video", Text("Bild"), video)) }
        if let sound = TechInfo.audioDescription(TechInfo.defaultAudio(source))?.nonEmpty {
            let more = source.audioStreams.count > 1 ? "  +\(source.audioStreams.count - 1)" : ""
            rows.append(("audio", Text("Ton"), sound + more))
        }
        let subtitles = source.subtitleStreams.map { $0.languageName ?? $0.label }.uniqued()
        if !subtitles.isEmpty { rows.append(("subtitles", Text("Untertitel"), subtitles.prefix(8).joined(separator: ", "))) }
        let file = [JellyfinClient.fileExtension(container: source.container).uppercased(),
                    source.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
                    TechInfo.bitrate(source)].compactMap { $0 }.joined(separator: " · ")
        if !file.isEmpty { rows.append(("file", Text("Datei"), file)) }
        return rows
    }

    // MARK: Data

    private func load() async {
        guard let (client, session) = model.account(item.origin) else { return }
        do {
            let full = try await client.item(user: session.userID, id: stub.id)
            if sourceID == nil || full.mediaSources?.contains(where: { $0.id == sourceID }) != true {
                sourceID = full.mediaSources?.first?.id
            }
            // The second version of a film may have a position of its own.
            details = await client.standing(full, version: sourceID, user: session.userID)
            error = nil
            if full.isSeries {
                async let seasonsRequest = client.seasons(user: session.userID, seriesID: full.id)
                async let nextRequest = try? client.nextUp(user: session.userID, seriesID: full.id, limit: 1)
                let seasonList = try await seasonsRequest
                let next = await nextRequest?.first
                seasons = seasonList
                nextUp = next
                if selectedSeason == nil {
                    selectedSeason = (seasonLink ? item.id : nil) ?? next?.seasonId
                        ?? seasonList.first { !$0.isWatched }?.id ?? seasonList.first?.id
                } else {
                    await loadEpisodes()
                }
            } else if full.isEpisode, let seasonID = full.seasonId {
                if selectedSeason == nil { selectedSeason = seasonID } else { await loadEpisodes() }
            }
            if similar.isEmpty, !full.isEpisode {
                similar = (try? await client.similar(user: session.userID, id: full.id)) ?? []
            }
            let suggested = await SeerrSuggestions.load(for: full, model: model)
            if !Task.isCancelled { wishes = suggested }
            let series = await SeerrSuggestions.missingParts(for: full, model: model)
            if !Task.isCancelled { (partsName, parts) = (series?.name ?? "", series?.parts ?? []) }
            if let episode = full.isEpisode ? full : nextUp { await prepareIntro(episode) }
        } catch {
            if !libraryIsCancellation(error) { self.error = libraryErrorText(error) }
        }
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

    private func loadEpisodes() async {
        guard let seasonID = selectedSeason, let (client, session) = model.account(item.origin) else { return }
        guard let seriesID = current.isEpisode ? current.seriesId : current.id else { return }
        loadingEpisodes = true
        defer { if selectedSeason == seasonID { loadingEpisodes = false } }
        if let list = try? await client.episodes(user: session.userID, seriesID: seriesID, seasonID: seasonID), selectedSeason == seasonID {
            withAnimation(.easeOut(duration: 0.25)) { episodes = list }
        }
    }

    /// The titles whose extras this page shows: a series together with its open season. The server also keeps the trailer of a
    /// single episode with its season.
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

    private func playSeries() {
        if let nextUp { model.play(nextUp) } else { Task { await model.playSeries(current) } }
    }

    private func toggleWatched() {
        let watched = !current.isWatched
        if details == nil { details = stub }
        details?.userData = details?.userData ?? UserItemData()
        details?.userData?.played = watched
        watchedTick += 1
        let target = current
        Task { await model.setWatched(target, watched) }
    }

    private func toggleFavorite() {
        let favorite = !current.isFavorite
        if details == nil { details = stub }
        details?.userData = details?.userData ?? UserItemData()
        details?.userData?.isFavorite = favorite
        favoriteTick += 1
        let target = current
        Task { await model.setFavorite(target, favorite) }
    }
}

// MARK: - People

struct PersonScreen: View {
    let person: Person
    @EnvironmentObject private var model: AppModel
    @State private var details: BaseItem?
    /// With "Vorschläge von Jellyseerr": the person's other films and series, to wish for.
    @State private var missing: [SeerrClient.Title] = []
    @State private var openedWish: SeerrClient.Title?

    var body: some View {
        LibraryPosterGrid(title: person.name, types: ["Movie", "Series"], personID: person.id, origin: person.origin,
                   sectionTitle: String(localized: "Bekannt aus", comment: "Titles a person is known for"),
                   initialSort: .released, footer: missing.isEmpty ? nil : { AnyView(missingShelf($0)) }) { layout in
            header(layout)
        }
        .navigationDestination(item: $openedWish) { SeerrDetailScreen(title: $0) }
        .task(id: model.refreshID) {
            guard let (client, session) = model.account(person.origin) else { return }
            if details == nil { details = try? await client.item(user: session.userID, id: person.id) }
            guard let details else { return }
            let credits = await SeerrSuggestions.missingCredits(for: details, model: model)
            if !Task.isCancelled { missing = credits }
        }
    }

    private func missingShelf(_ layout: LibraryLayout) -> some View {
        LibraryShelf(title: String(localized: "Noch nicht in deiner Mediathek"), items: missing, layout: layout) { title in
            SeerrSuggestionCard(title: title, width: layout.posterWidth, onWish: { wish(title) }, onOptions: { openedWish = title })
        }
        .padding(.horizontal, -layout.edge)
        .padding(.top, 16)
    }

    private func wish(_ title: SeerrClient.Title) {
        Task {
            guard let wished = await SeerrSuggestions.wish(title, model: model) else { openedWish = title; return }
            if let index = missing.firstIndex(where: { $0.id == title.id }) { missing[index] = wished }
            model.contentChanged()
        }
    }

    private func header(_ layout: LibraryLayout) -> some View {
        let wide = layout.isWide
        let stack = wide ? AnyLayout(HStackLayout(alignment: .center, spacing: 28)) : AnyLayout(VStackLayout(spacing: 14))
        return VStack(alignment: .leading, spacing: 16) {
            stack {
                LibraryPersonPhoto(person: person, size: wide ? 180 : 140)
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                VStack(alignment: wide ? .leading : .center, spacing: 6) {
                    Text(person.name)
                        .font(wide ? .largeTitle.weight(.bold) : .title.weight(.bold))
                        .multilineTextAlignment(wide ? .leading : .center)
                        .accessibilityAddTraits(.isHeader)
                    if let role = person.role?.nonEmpty {
                        Text(role).font(.headline).foregroundStyle(.secondary).multilineTextAlignment(wide ? .leading : .center)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
            if let biography = details?.overview?.nonEmpty {
                LibraryExpandableText(text: biography, lineLimit: wide ? 4 : 5)
                    .frame(maxWidth: 760, alignment: .leading)
            }
        }
        .padding(.top, 12)
    }
}
