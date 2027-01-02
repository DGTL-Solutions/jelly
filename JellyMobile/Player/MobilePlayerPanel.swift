import SwiftUI
import AetherEngine

/// Subtitles, audio, quality, chapters, sync and playback details – the Apple TV panel as a side panel in landscape
/// and on iPad, a bottom sheet on an iPhone held upright, with the picture still visible.
struct PlayerOptionsPanel: View {
    @ObservedObject var ui: PlaybackUI
    @ObservedObject var player: PlayerController
    @EnvironmentObject private var model: AppModel
    @AppStorage("subtitleSize") private var subtitleSize = SubtitleSize.standard
    @AppStorage("subtitleBackground") private var subtitleBackground = SubtitleBackground.shadow
    @AppStorage("subtitleColor") private var subtitleColor = SubtitleColor.white
    @ObservedObject private var sleep = SleepTimer.shared
    @StateObject private var subtitleSearch = SubtitleSearch()
    @State private var findsSubtitles = false

    private var tabs: [MobilePanelTab] {
        MobilePanelTab.allCases.filter { ($0 != .chapters || !player.chapters.isEmpty) && ($0 != .quality || player.offline == nil) }
    }

    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.width > proxy.size.height || proxy.size.width >= 700
            ZStack(alignment: side ? .trailing : .bottom) {
                if ui.panelOpen {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture { ui.closePanel() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    panel
                        .frame(width: side ? min(460, max(360, proxy.size.width * 0.44)) : min(proxy.size.width - 16, 640))
                        .frame(maxHeight: side ? .infinity : max(320, proxy.size.height * 0.62))
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .shadow(color: .black.opacity(0.35), radius: 30)
                        .padding(side ? 10 : 8)
                        .transition(.move(edge: side ? .trailing : .bottom).combined(with: .opacity))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: side ? .trailing : .bottom)
        }
        .allowsHitTesting(ui.panelOpen)
        .sensoryFeedback(.selection, trigger: ui.panelTab)
        .onChange(of: ui.panelOpen) { closeSubtitleSearch() }
        .onChange(of: ui.panelTab) { closeSubtitleSearch() }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                tabBar
                Button { ui.closePanel() } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Schließen"))
                .padding(.trailing, 14)
            }
            .padding(.vertical, 12)
            Divider().overlay(.white.opacity(0.08))
            ScrollView {
                Group {
                    switch ui.panelTab {
                    case .subtitles: if findsSubtitles { subtitleSearchTab } else { subtitlesTab }
                    case .audio: audioTab
                    case .speed: speedTab
                    case .quality: qualityTab
                    case .chapters: chaptersTab
                    case .sync: syncTab
                    case .sleep: sleepTab
                    case .info: PlayerInfoList(player: player)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// The tabs as capsules; the chosen one scrolls into view, the rest fade out at the edges.
    private var tabBar: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(tabs) { tab in
                        Button { withAnimation(.easeOut(duration: 0.2)) { ui.selectTab(tab) } } label: {
                            Text(tab.title)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .foregroundStyle(ui.panelTab == tab ? .black : .white)
                                .background(ui.panelTab == tab ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.white.opacity(0.1)), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(ui.panelTab == tab ? .isSelected : [])
                        .id(tab)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                         .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            .onAppear { reader.scrollTo(ui.panelTab, anchor: .center) }
            .onChange(of: ui.panelTab) { _, tab in withAnimation { reader.scrollTo(tab, anchor: .center) } }
        }
    }

    // MARK: Tabs

    private var trackHeader: String { String(localized: "Spur", comment: "Column header: subtitle/audio tracks") }

    private var subtitlesTab: some View {
        VStack(alignment: .leading, spacing: 22) {
            PlayerPanelSection(title: trackHeader) {
                PlayerTrackList(options: player.subtitleOptions, selected: player.subtitleIndex ?? -1) { player.selectSubtitle($0) }
                if SubtitleSearch.isOffered(for: player, model: model) {
                    Button {
                        subtitleSearch.open(player, preferred: model.user?.configuration?.subtitleLanguagePreference)
                        withAnimation(.easeOut(duration: 0.2)) { findsSubtitles = true }
                    } label: {
                        Label("Untertitel suchen", systemImage: "magnifyingglass")
                            .font(.body)
                            .padding(.horizontal, 12).padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlayerRowStyle())
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            if player.offersSecond { secondSubtitles }
            PlayerPanelSection(title: String(localized: "Größe", comment: "Subtitle size")) {
                SubtitleSizeBar(selection: $subtitleSize)
            }
            PlayerPanelSection(title: String(localized: "Hintergrund", comment: "Subtitle background")) {
                Picker(String(localized: "Hintergrund", comment: "Subtitle background"), selection: $subtitleBackground) {
                    ForEach(SubtitleBackground.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            PlayerPanelSection(title: String(localized: "Farbe", comment: "Subtitle colour")) {
                Picker(String(localized: "Farbe", comment: "Subtitle colour"), selection: $subtitleColor) {
                    ForEach(SubtitleColor.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }

    private var secondTitle: String { String(localized: "Zweite Untertitel", comment: "A second subtitle track, shown at the top at the same time as the first") }

    private var secondSubtitles: some View {
        PlayerPanelSection(title: secondTitle) {
            HStack(spacing: 10) {
                let chosen = player.secondOptions.first { $0.id == (player.showsSecond ? player.secondIndex : nil) ?? -1 }
                Menu {
                    Picker(secondTitle, selection: Binding(get: { chosen?.id ?? -1 }, set: { player.selectSecond($0) })) {
                        ForEach(player.secondOptions) { Text($0.fullName).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        Text(chosen?.fullName ?? "").lineLimit(1)
                        #if os(iOS)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        #endif
                    }
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.white)
                .accessibilityLabel(Text(secondTitle))
                .accessibilityValue(Text(chosen?.fullName ?? ""))
                Spacer(minLength: 0)
                if player.canSwap {
                    Button { player.swapSubtitles() } label: {
                        Label(String(localized: "Tauschen", comment: "Swaps the lower and the upper subtitles"), systemImage: "arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text("Erste und zweite Untertitel tauschen"))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Die ersten Untertitel stehen unten, die zweiten oben.")
                if player.hasPictureSubtitles { Text("Untertitel, die als Bild gespeichert sind, gibt es nur unten.") }
                #if os(iOS)
                if player.secondStaysHere { Text("Über AirPlay und als Bild-in-Bild erscheinen nur die ersten Untertitel.") }
                #endif
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// What the server's providers have in the chosen language.
    private var subtitleSearchTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button { closeSubtitleSearch() } label: { Label("Zurück", systemImage: "chevron.left").contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Picker(String(localized: "Sprache", comment: "Column header: language to search subtitles in"),
                       selection: Binding(get: { subtitleSearch.language }, set: { subtitleSearch.choose($0, player: player) })) {
                    ForEach(subtitleSearch.languages) { Text($0.name).tag($0.code) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(subtitleSearch.isLoading)
            }
            if let hint = subtitleSearch.hint {
                HStack(spacing: 10) {
                    if subtitleSearch.state == .searching || subtitleSearch.isLoading { ProgressView() }
                    Text(hint).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !subtitleSearch.results.isEmpty {
                PlayerTrackList(options: subtitleSearch.results.indices.map { index in
                    TrackOption(id: index, title: subtitleSearch.results[index].title, detail: subtitleSearch.results[index].detail)
                }, selected: -1) { index in
                    subtitleSearch.add(subtitleSearch.results[index], player: player) { ui.closePanel() }
                }
                .disabled(subtitleSearch.isLoading)
            }
        }
    }

    private func closeSubtitleSearch() {
        subtitleSearch.close()
        findsSubtitles = false
    }

    private var audioTab: some View {
        VStack(alignment: .leading, spacing: 22) {
            PlayerPanelSection(title: trackHeader) {
                PlayerTrackList(options: player.audioOptions, selected: player.audioIndex ?? Int.min) { player.selectAudio($0) }
            }
            if let output = player.audioOutput {
                PlayerPanelSection(title: String(localized: "Ausgabe", comment: "Info panel label: audio output")) {
                    Text(PlayerInfoList.forThisDevice(output)).font(.subheadline)
                }
            }
        }
    }

    private var qualityTab: some View {
        VStack(alignment: .leading, spacing: 22) {
            PlayerPanelSection(title: String(localized: "Stream", comment: "Column header: stream quality options")) {
                PlayerTrackList(options: player.qualityOptions, selected: player.quality) { player.selectQuality($0) }
            }
            PlayerPanelSection(title: String(localized: "Verbindung")) {
                VStack(alignment: .leading, spacing: 6) {
                    if let capacity = player.stats.capacity ?? player.stats.throughput {
                        Text("\(capacity / 1_000_000, specifier: "%.0f") Mbit/s verfügbar").font(.subheadline)
                    }
                    Text("\(player.stats.required / 1_000_000, specifier: "%.0f") Mbit/s benötigt").font(.subheadline)
                    Text("„Original“ spielt die Datei unverändert. „Nur gewählte Tonspur“ bleibt verlustfrei. Bei einer Bitrate-Grenze rechnet der Server das Bild herunter – nur sinnvoll, wenn die Leitung nicht reicht.")
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                }
            }
        }
    }

    private var chaptersTab: some View {
        LazyVStack(spacing: 4) {
            ForEach(Array(player.chapters.enumerated()), id: \.offset) { index, chapter in
                let current = player.chapters.last(where: { $0.start <= ui.shownPosition }) == chapter
                Button {
                    player.seek(to: chapter.start)
                    ui.closePanel()
                } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            Theme.placeholder
                            if let tag = chapter.imageTag {
                                RemoteImage(url: model.client(for: player.item)?.url("Items/\(player.item.id)/Images/Chapter/\(index)", query: ["tag": tag, "maxWidth": "400"]))
                            } else {
                                Text(verbatim: "\(index + 1)").font(.title2.weight(.bold)).foregroundStyle(.white.opacity(0.35))
                            }
                        }
                        .frame(width: 112, height: 63)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Theme.accent, lineWidth: current ? 2 : 0))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(chapter.name ?? String(localized: "Kapitel \(index + 1)")).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text(Format.clock(chapter.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlayerRowStyle())
            }
        }
    }

    private var speedTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !player.isInGroup {
                let speeds = PlaybackSpeed.allCases
                PlayerTrackList(options: speeds.indices.map { TrackOption(id: $0, title: speeds[$0].title) },
                                selected: speeds.firstIndex(of: player.speed) ?? 1) { player.setSpeed(speeds[$0]) }
            }
            if player.canRememberSpeed {
                Toggle("Für diese Serie merken", isOn: Binding(get: { player.rememberedSpeed != nil }, set: { player.rememberSpeed($0) }))
                    .toggleStyle(.switch)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            Text(player.speedNote).font(.footnote).foregroundStyle(.secondary)
            #if os(iOS)
            if !player.isInGroup {
                Text("Tipp: Lass den Finger auf dem Bild liegen, dann läuft es doppelt so schnell, bis du loslässt.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #endif
        }
    }

    private var sleepTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            let choices = SleepTimer.choices
            PlayerTrackList(options: choices.indices.map { TrackOption(id: $0, title: choices[$0].title(isEpisode: player.item.isEpisode)) },
                            selected: choices.firstIndex(of: sleep.choice) ?? 0) { sleep.set(choices[$0]) }
            Text(sleep.status(isEpisode: player.item.isEpisode)).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var syncTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            if player.subtitleIndex != nil {
                PlayerDelayControl(title: String(localized: "Untertitel"), value: player.subtitleDelay, step: 0.1,
                                   hint: String(localized: "Positiv: Untertitel erscheinen später")) { player.setSubtitleDelay($0) }
            }
            if player.showsSecond {
                PlayerDelayControl(title: secondTitle, value: player.secondDelay, step: 0.1,
                                   hint: String(localized: "Positiv: Untertitel erscheinen später")) { player.setSecondDelay($0) }
            }
            if player.canDelayAudio {
                PlayerDelayControl(title: String(localized: "Ton", comment: "Sound (sync setting, diagnostics label)"), value: player.audioDelay,
                                   step: 0.05, hint: String(localized: "Positiv: Ton kommt später als das Bild")) { player.setAudioDelay($0) }
            } else {
                Text("Die Ton-Synchronisation übernimmt bei diesem Titel Apples Player selbst.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Pieces

/// A small uppercase heading over grouped content.
struct PlayerPanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// Selectable tracks with a check mark on the current one.
struct PlayerTrackList: View {
    let options: [TrackOption]
    let selected: Int
    let choose: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                if index > 0 { Divider().overlay(.white.opacity(0.06)).padding(.leading, 44) }
                Button { choose(option.id) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .opacity(option.id == selected ? 1 : 0)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title).font(.body)
                            if let detail = option.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlayerRowStyle())
                .accessibilityAddTraits(option.id == selected ? .isSelected : [])
            }
        }
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .sensoryFeedback(.selection, trigger: selected)
    }
}

/// A row that lights up while pressed.
struct PlayerRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(configuration.isPressed ? 0.12 : 0)))
    }
}

/// Minus, value, plus and reset for the audio and subtitle delay.
struct PlayerDelayControl: View {
    let title: String
    let value: Double
    let step: Double
    let hint: String
    let set: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                stepButton("minus") { set(value - step) }
                Text(String(format: "%+.2f s", locale: .current, value))
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .contentTransition(.numericText(value: value))
                stepButton("plus") { set(value + step) }
            }
            Button("Zurücksetzen") { set(0) }
                .font(.subheadline.weight(.semibold))
                .disabled(value == 0)
        }
        .padding(14)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(.easeOut(duration: 0.15), value: value)
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement(children: .contain)
    }

    private func stepButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.bold))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(Text(verbatim: "\(title) \(systemImage == "plus" ? "+" : "−")\(String(format: "%.2f", locale: .current, step)) s"))
    }
}

/// What plays and how: the file, the pipeline, what reaches the screen and the speakers.
struct PlayerInfoList: View {
    @ObservedObject var player: PlayerController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let badges = TechInfo.badges(player.source).filter { $0 != TechInfo.subtitlesBadge }
            if !badges.isEmpty { PlayerBadges(badges: badges) }
            row(String(localized: "Video", comment: "Info panel label"), TechInfo.videoDescription(player.source?.video))
            row(String(localized: "Audio", comment: "Audio (player panel tab, info label)"),
                TechInfo.audioDescription(player.source?.audioStreams.first { $0.index == player.audioIndex }))
            row(String(localized: "Ausgabe", comment: "Info panel label: audio output"), player.audioOutput)
            row(String(localized: "Datei", comment: "Info panel label: file"),
                [JellyfinClient.fileExtension(container: player.source?.container).uppercased(), TechInfo.bitrate(player.source)]
                    .compactMap { $0 }.joined(separator: " · "))
            row(String(localized: "Wiedergabe", comment: "Info panel label: playback pipeline"), player.streamTitle)
            row(String(localized: "Bildausgabe", comment: "Info panel label: video output"), player.outputVideo)
            row(String(localized: "Warum", comment: "Info panel label: reason for the playback pipeline"), player.plan?.reason)
        }
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(Self.forThisDevice(value)).font(.subheadline)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The engine's descriptions name the Apple TV ("auf dem Apple TV umverpackt"); here it's this iPhone or iPad.
    static func forThisDevice(_ text: String) -> String {
        text.replacingOccurrences(of: "Apple TV", with: UIDevice.current.model)
    }
}

/// Outlined format badges: 4K, Dolby Vision, Atmos, 5.1.
struct PlayerBadges: View {
    let badges: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(badges, id: \.self) { badge in
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.6), lineWidth: 1))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The four subtitle sizes, looking like the segmented pickers below it. A segmented picker makes all segments equally
/// wide and cuts off "Bardzo małe" or "Стандартний"; here each one is as wide as its name.
private struct SubtitleSizeBar: View {
    @Binding var selection: SubtitleSize

    var body: some View {
        NaturalWidthRow {
            ForEach(SubtitleSize.allCases) { size in
                Button { selection = size } label: {
                    Text(size.title)
                        .font(.system(size: 13, weight: size == selection ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 28)
                        .frame(maxWidth: .infinity)
                        .background(Capsule().fill(.white.opacity(size == selection ? 0.3 : 0)))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(size == selection ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.1)))
        .animation(.easeOut(duration: 0.15), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Größe", comment: "Subtitle size"))
    }
}

/// Fills the row: every view gets its natural width plus an equal share of what is left, or less in proportion when
/// the names need more than there is.
private struct NaturalWidthRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.map(\.width).reduce(0, +)
        return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? natural, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let natural = widths.reduce(0, +)
        guard natural > 0 else { return }
        let left = bounds.width - natural
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            let given = left >= 0 ? width + left / CGFloat(subviews.count) : width * bounds.width / natural
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: given, height: bounds.height))
            x += given
        }
    }
}

private extension TrackOption {
    var fullName: String { [title, detail].compactMap { $0 }.joined(separator: " · ") }
}
