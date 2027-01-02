import SwiftUI
import AetherEngine

/// Hosts one playback session at a time. "Nächste Folge" and "Erneut versuchen" swap in a fresh session.
struct PlayerView: View {
    let client: JellyfinClient
    let session: Session
    @EnvironmentObject private var model: AppModel
    @State private var request: PlaybackRequest
    /// Closed: what starts from now on gets a player of its own.
    @State private var closed = false

    init(request: PlaybackRequest, client: JellyfinClient, session: Session) {
        self.client = client
        self.session = session
        _request = State(initialValue: request)
    }

    var body: some View {
        // The title picked meanwhile may lie on another server than the one this began with.
        let account = model.account(request.item.origin)
        PlaybackScreen(request: request, client: account?.client ?? client, session: account?.session ?? session) { new in
            // The next episode, started in here: like one started outside it comes back to "Weiterschauen".
            model.bringBack(new.item)
            request = new
        }
            .id(request.id)
            // Remote control or the group picked another title while this one plays.
            .onChange(of: model.playback?.id) { _, _ in
                if model.playback == nil { closed = true }
                guard !closed, let new = model.playback, new.id != request.id else { return }
                PlaybackHub.shared.player?.stop()
                request = new
            }
    }
}

enum PanelTab: String, CaseIterable, Identifiable {
    case subtitles, audio, speed, quality, chapters, sync, sleep, info
    var id: String { rawValue }
    var title: String {
        switch self {
        case .subtitles: return String(localized: "Untertitel")
        case .audio: return String(localized: "Audio", comment: "Audio (player panel tab, info label)")
        case .speed: return String(localized: "Geschwindigkeit", comment: "Player panel: playback speed")
        case .quality: return String(localized: "Qualität", comment: "Player panel tab: stream quality")
        case .chapters: return String(localized: "Kapitel", comment: "Player panel tab: chapters")
        case .sync: return String(localized: "Synchronisation", comment: "Player panel tab: audio/subtitle delay")
        case .sleep: return String(localized: "Einschlaf-Timer", comment: "Player panel tab: sleep timer")
        case .info: return String(localized: "Info", comment: "Player panel tab: playback details")
        }
    }
}

struct PlaybackScreen: View {
    let request: PlaybackRequest
    let replace: (PlaybackRequest) -> Void

    @StateObject private var player: PlayerController
    @StateObject private var system = PlayerSystemBridge()
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("autoplayNext") private var autoplayNext = true
    @AppStorage("skipIntros") private var skipIntros = false
    @AppStorage("subtitleSize") private var subtitleSize = SubtitleSize.standard
    @AppStorage("subtitleBackground") private var subtitleBackground = SubtitleBackground.shadow
    @AppStorage("subtitleColor") private var subtitleColor = SubtitleColor.white
    @AppStorage("enginePreference") private var enginePreference = EnginePreference.automatic
    @AppStorage("debugOverlay") private var debugOverlay = false

    @ObservedObject private var sleep = SleepTimer.shared
    @State private var controlsVisible = false
    @State private var panelOpen = false
    @State private var panelTab = PanelTab.subtitles
    @State private var seekTarget: Double?
    @State private var scrubbing = false
    @State private var scrubBase: Double = 0
    @State private var thumbnail: UIImage?
    @State private var hideTask: Task<Void, Never>?
    @State private var seekTask: Task<Void, Never>?
    @State private var upNextDismissed = false
    @State private var lastExit: (date: Date, fromRemoteLayer: Bool)?
    /// Automatic skipping happens once; seeking back into the intro afterwards is deliberate.
    @State private var introSkipped = false
    @State private var countdown = 10
    @StateObject private var subtitleSearch = SubtitleSearch()
    /// What stands in the subtitles tab in place of the tracks.
    @State private var subtitlePage = SubtitlePage.tracks
    @FocusState private var focus: Focus?

    enum Focus: Hashable { case tab(PanelTab), subtitle(Int), audio(Int), quality(Int), chapter(Int), retry
        case findSubtitles, language(Int), result(Int), second(Int), secondMenu }
    private enum SubtitlePage { case tracks, search, second }

    init(request: PlaybackRequest, client: JellyfinClient, session: Session, replace: @escaping (PlaybackRequest) -> Void) {
        self.request = request
        self.replace = replace
        _player = StateObject(wrappedValue: PlayerController(request, client: client, session: session))
    }

    private var shownPosition: Double { seekTarget ?? player.position }

    private var showsSkipIntro: Bool {
        guard let intro = player.intro, player.phase == .playing, !panelOpen, seekTarget == nil else { return false }
        return intro.contains(player.position) && intro.upperBound - player.position > 2
    }

    private var showsUpNext: Bool {
        guard autoplayNext, !sleep.stopsAtEnd, player.nextEpisode != nil, !upNextDismissed, !panelOpen else { return false }
        if player.phase == .ended { return true }
        if let credits = player.creditsStart, player.phase == .playing { return player.position >= credits }
        return false
    }

    /// What lies over the top of the picture, from the edge of the screen on: the panel, a message, the hints of the controls.
    /// Messages and hints stand inside the television's safe area, 60 points further down.
    private var covered: CGFloat { panelOpen ? 760 : player.notice != nil ? 60 + 131 : controlsVisible ? 60 + 82 : 0 }

    private var tabs: [PanelTab] { PanelTab.allCases.filter { $0 != .chapters || !player.chapters.isEmpty } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let engine = player.aether {
                PlayerPicture(engine: engine, turn: player.pictureTurn)
            }
            RemoteInput(isActive: !panelOpen && (player.phase == .playing || player.phase == .ended),
                        onSelect: select, onPlayPause: playPause, onMenu: { exit(fromRemoteLayer: true) }, onMove: move, onPan: pan)
                .ignoresSafeArea()
            // "Was wurde gesagt?" shows its lines in place of the first subtitles.
            ASSOverlay(model: player.assOverlay).opacity(player.extraSubtitles.replacesFirst ? 0 : 1)
            if let engine = player.aether {
                SubtitleOverlay(engine: engine, clock: engine.clock, delay: player.subtitleDelay, size: subtitleSize.points,
                                background: subtitleBackground,
                                color: subtitleColor == .yellow ? Color(red: 1, green: 0.88, blue: 0.3) : .white,
                                lifted: controlsVisible && !panelOpen, covered: covered, aspect: player.pictureAspect,
                                extra: player.extraSubtitles, script: player.assOverlay)
            }
            if player.isBuffering && player.phase == .playing {
                ProgressView().controlSize(.large)
            }
            controls
                .opacity(controlsVisible && !panelOpen && player.phase == .playing ? 1 : 0)
                .allowsHitTesting(false)
            if debugOverlay && player.phase == .playing { DiagnosticsOverlay(player: player).transition(.opacity) }
            if showsSkipIntro { skipIntroHint.transition(.move(edge: .trailing).combined(with: .opacity)) }
            if showsUpNext, let next = player.nextEpisode {
                if player.phase == .ended {
                    BackdropView(item: next, receded: false).opacity(0.6).transition(.opacity)
                }
                UpNextCard(episode: next, countdown: countdown, lifted: controlsVisible && player.phase == .playing).transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if let cues = player.recall {
                SpokenLinesCard(cues: cues, size: 38)
                    .frame(maxWidth: 1200)
                    .padding(.top, player.notice != nil ? 131 : controlsVisible ? 90 : 60)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let notice = player.notice { noticeView(notice).transition(.move(edge: .top).combined(with: .opacity)) }
            if panelOpen { panel.transition(.move(edge: .top).combined(with: .opacity)) }
            if player.phase == .preparing {
                PreparingView(item: player.extraOf ?? player.item, line: player.shownParent == nil ? nil : player.shownTitle,
                              source: player.source, status: player.status).transition(.opacity)
            }
            if case .failed(let message) = player.phase { failure(message) }
        }
        .animation(.easeInOut(duration: 0.3), value: controlsVisible)
        .animation(.easeInOut(duration: 0.35), value: panelOpen)
        .animation(.easeInOut(duration: 0.4), value: player.phase)
        .animation(.easeInOut(duration: 0.3), value: showsSkipIntro)
        .animation(.easeInOut(duration: 0.3), value: showsUpNext)
        .animation(.easeInOut(duration: 0.3), value: player.notice)
        .animation(.easeInOut(duration: 0.3), value: player.recall != nil)
        .persistentSystemOverlays(.hidden)
        // The remote layer handles presses while the panel is closed; these cover the open panel.
        .onPlayPauseCommand(perform: playPause)
        .onExitCommand { exit(fromRemoteLayer: false) }
        .task {
            player.openEpisode = { replace(PlaybackRequest(item: $0)) }
            system.bind(player: player, client: model.client(for: player.item))
            await player.start(fromBeginning: request.fromBeginning, mediaSourceID: request.mediaSourceID,
                               preference: request.forceSoftware ? .software : enginePreference,
                               languages: model.languages(of: request.item.origin),
                               at: request.startSeconds, paused: request.startsPaused)
            if player.isExtra, model.hasGroup { player.notice = Extras.groupHint }
        }
        // Home-cinema scenes (optional): lights follow play, pause and the end – of a film, not of every trailer.
        .onChange(of: player.isPlaying) { _, playing in
            guard player.phase == .playing, !player.isExtra else { return }
            HomeScenes.shared.run(playing ? .play : .pause)
        }
        .onDisappear {
            if !player.isExtra {
                HomeScenes.shared.run(.end)
                HomeScenes.shared.reset()
            }
            hideTask?.cancel()
            seekTask?.cancel()
            system.tearDown()
            ReviewPrompt.notePlayback(fraction: player.duration > 0 ? player.position / player.duration : 0,
                                      ended: player.phase == .ended, isExtra: player.isExtra)
            player.stop()
            model.contentChanged()
        }
        .onChange(of: player.phase) { _, phase in
            switch phase {
            case .playing:
                showControls()
                #if DEBUG
                let env = ProcessInfo.processInfo.environment
                if env["JELLY_PANEL"] != nil { Task { try? await Task.sleep(for: .seconds(4)); openPanel(env["JELLY_PANEL"].flatMap { PanelTab(rawValue: $0) } ?? .subtitles) } }
                if let wait = env["JELLY_REPLAY"].flatMap(Double.init) { Task { try? await Task.sleep(for: .seconds(wait)); whatWasSaid() } }
                if env["JELLY_CONTROLS"] != nil { Task { try? await Task.sleep(for: .seconds(4)); showControls(autoHide: false) } }
                if let offset = env["JELLY_SCRUB"].flatMap(Double.init) {
                    Task { try? await Task.sleep(for: .seconds(4)); player.pause(); scrubbing = true; seekTarget = player.position + offset; showControls(autoHide: false) }
                }
                #endif
            case .ended:
                if sleep.stopsAtEnd, !player.isExtra { sleep.clear(); dismiss() } else if !showsUpNext { dismiss() }
            case .failed:
                focus = .retry
            case .preparing:
                break
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { player.enterBackground() }
            if phase == .active { player.enterForeground() }
        }
        .onChange(of: player.isPlaying) { _, playing in
            if playing { scheduleHide() } else if player.phase == .playing { showControls(autoHide: false) }
        }
        .onChange(of: showsSkipIntro) { _, shown in
            guard shown, skipIntros, !introSkipped, let intro = player.intro, !player.askedAfter(intro) else { return }
            introSkipped = true
            player.seek(to: intro.upperBound)
            player.notice = String(localized: "Intro übersprungen")
        }
        .task(id: player.notice) {
            // A message that follows another one gets its own four seconds.
            guard player.notice != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { player.notice = nil }
        }
        .sleepTimer(sleep, player: player)
        .task(id: showsUpNext) {
            guard showsUpNext else { return }
            countdown = 10
            while countdown > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                // Paused in the credits: the next episode waits too.
                if player.phase == .playing, !player.isPlaying, !player.isBuffering { continue }
                countdown -= 1
            }
            playNext()
        }
        .task(id: seekTarget.map { Int($0 / 5) }) {
            // Trickplay thumbnail for the scrub position, at most every 5 seconds of movie time.
            guard let target = seekTarget else { thumbnail = nil; return }
            thumbnail = await player.thumbnail(at: target)
        }
    }

    // MARK: Remote

    private func select() {
        if seekTarget != nil {
            commitSeek(resume: true)
        } else if showsSkipIntro, let intro = player.intro {
            player.seek(to: intro.upperBound)
        } else if showsUpNext {
            playNext()
        } else {
            player.togglePlayPause()
            showControls()
        }
    }

    private func playPause() {
        guard player.phase == .playing, player.acceptsToggle(fromSystem: false) else { return }
        if seekTarget != nil { commitSeek(resume: true); return }
        player.togglePlayPause()
        showControls()
    }

    private func move(_ direction: MoveCommandDirection) {
        guard player.phase == .playing, !panelOpen else { return }
        switch direction {
        case .left: skip(-10)
        case .right: skip(10)
        case .down: openPanel(.subtitles)
        case .up: if controlsVisible, !scrubbing { whatWasSaid() } else { showControls() }
        @unknown default: break
        }
    }

    private func whatWasSaid() {
        // A jump still being counted gives way: the question is about what was heard last.
        seekTask?.cancel()
        seekTarget = nil
        player.whatWasSaid()
        showControls()
    }

    /// Swipes on the touch surface: scrub while paused, otherwise just reveal the controls.
    private func pan(_ phase: RemoteInput.Pan) {
        guard player.phase == .playing, !panelOpen else { return }
        switch phase {
        case .began:
            if !player.isPlaying || scrubbing {
                seekTask?.cancel()
                scrubbing = true
                scrubBase = seekTarget ?? player.position
            }
            showControls(autoHide: !scrubbing)
        case .changed(let distance):
            guard scrubbing else { return }
            // A full swipe covers about 8 % of the runtime, at least two minutes.
            let secondsPerPoint = max(120, player.duration * 0.08) / 1000
            seekTarget = min(max(0, scrubBase + Double(distance) * secondsPerPoint), max(0, player.duration - 2))
        case .ended:
            break
        }
    }

    /// While the panel is closed, one press of the back button arrives twice: here and through the remote layer. The second
    /// is ignored, else it would go one step too far and end the film.
    private func exit(fromRemoteLayer: Bool) {
        if let last = lastExit, last.fromRemoteLayer != fromRemoteLayer, Date().timeIntervalSince(last.date) < 0.4 { return }
        lastExit = (Date(), fromRemoteLayer)
        if panelOpen, subtitlePage == .search {
            closeSubtitleSearch()
        } else if panelOpen, subtitlePage == .second {
            subtitlePage = .tracks
            setFocus(.secondMenu)
        } else if panelOpen {
            closePanel()
        } else if player.recall != nil {
            player.endRecall()
        } else if seekTarget != nil {
            // Cancel scrubbing and stay where playback was.
            seekTask?.cancel()
            seekTarget = nil
            scrubbing = false
            scheduleHide()
        } else if showsUpNext {
            upNextDismissed = true
            if player.phase == .ended { dismiss() }
        } else if controlsVisible && player.isPlaying {
            controlsVisible = false
        } else {
            dismiss()
        }
    }

    /// Repeated presses add up; the seek happens once the viewer stops pressing (or right away when scrubbing).
    private func skip(_ seconds: Double) {
        let base = seekTarget ?? player.position
        seekTarget = min(max(0, base + seconds), max(0, player.duration - 2))
        showControls(autoHide: false)
        seekTask?.cancel()
        guard !scrubbing else { return }
        seekTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            commitSeek()
        }
    }

    /// A click on the new position also ends the pause; jumps that settle on their own leave it.
    private func commitSeek(resume: Bool = false) {
        seekTask?.cancel()
        guard let target = seekTarget else { return }
        player.seek(to: target, resume: resume)
        seekTarget = nil
        scrubbing = false
        scheduleHide()
    }

    private func showControls(autoHide: Bool = true) {
        controlsVisible = true
        if autoHide { scheduleHide() } else { hideTask?.cancel() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, player.isPlaying, seekTarget == nil, !panelOpen else { return }
            controlsVisible = false
        }
    }

    private func openPanel(_ tab: PanelTab) {
        hideTask?.cancel()
        panelTab = tab
        panelOpen = true
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            focus = .tab(tab)
        }
    }

    private func closePanel() {
        panelOpen = false
        subtitlePage = .tracks
        subtitleSearch.close()
        focus = nil
        scheduleHide()
    }

    private func playNext() {
        guard let next = player.nextEpisode else { return }
        replace(PlaybackRequest(item: next))
    }

    // MARK: Overlays

    private var controls: some View {
        ZStack(alignment: .top) {
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.25),
                                   .init(color: .clear, location: 0.5), .init(color: .black.opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            HStack(spacing: 16) {
                hint(Label("Was wurde gesagt?", systemImage: "chevron.compact.up"))
                hint(Label("Untertitel, Audio & Geschwindigkeit", systemImage: "chevron.compact.down"))
            }
            .padding(.top, 20)
            VStack(alignment: .leading, spacing: 22) {
                Spacer()
                HStack(alignment: .bottom, spacing: 30) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let parent = player.shownParent {
                            Text(parent).font(.callout).foregroundStyle(.secondary)
                            Text(player.shownTitle).font(.title3.weight(.bold))
                        } else {
                            Text(player.shownTitle).font(.title2.weight(.bold))
                        }
                        if let chapter = currentChapter { Text(chapter).font(.caption).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1)
                    Spacer()
                    TechBadges(badges: TechInfo.badges(player.source).filter { $0 != TechInfo.subtitlesBadge })
                }
                ProgressTrack(progress: player.duration > 0 ? shownPosition / player.duration : 0, emphasized: seekTarget != nil,
                              intro: player.intro.map { ($0.lowerBound / max(player.duration, 1))...($0.upperBound / max(player.duration, 1)) },
                              chapters: player.chapters.map { $0.start / max(player.duration, 1) }, thumbnail: seekTarget == nil ? nil : thumbnail,
                              label: seekTarget.map { Format.clock($0) })
                    // Room for the time bubble (and thumbnail) above the playhead while seeking.
                    .padding(.top, seekTarget == nil ? 0 : thumbnail == nil ? 54 : 200)
                    .animation(.easeOut(duration: 0.2), value: seekTarget == nil)
                HStack(spacing: 16) {
                    Image(systemName: scrubbing ? "hand.draw" : player.isPlaying ? "play.fill" : "pause.fill")
                    Text(Format.clock(shownPosition))
                    if player.speed != .normal { Text(player.speed.short).fontWeight(.semibold).foregroundStyle(.white) }
                    if let target = seekTarget {
                        let delta = Int((target - player.position).rounded())
                        Text(delta >= 0 ? "+\(Format.clock(Double(delta)))" : "−\(Format.clock(Double(-delta)))").foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    let end = player.speed.end(of: player.duration - shownPosition).formatted(date: .omitted, time: .shortened)
                    Text(scrubbing ? String(localized: "Klicken zum Springen · Zurück zum Abbrechen") : String(localized: "Endet um \(end)"))
                    Spacer()
                    Text("−" + Format.clock(player.duration - shownPosition))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 90)
            .padding(.bottom, 60)
        }
    }

    private func hint(_ label: some View) -> some View {
        label
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 26).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
    }

    private var currentChapter: String? {
        player.chapters.last { $0.start <= shownPosition }?.name.flatMap { name in
            name.lowercased().hasPrefix("chapter") ? nil : name
        }
    }

    private var skipIntroHint: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Label("Intro überspringen", systemImage: "forward.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 34).padding(.vertical, 18)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
            }
        }
        .padding(.trailing, 90)
        .padding(.bottom, controlsVisible ? 250 : 110)
    }

    private func noticeView(_ text: String) -> some View {
        VStack {
            Label(text, systemImage: "info.circle")
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 30).padding(.vertical, 16)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 50)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    // MARK: Panel

    private var panel: some View {
        VStack {
            VStack(alignment: .leading, spacing: 26) {
                // More tabs than fit side by side; the rest fades out at the edges.
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(tabs) { tab in
                            Button(tab.title) { panelTab = tab; subtitlePage = .tracks }
                                .buttonStyle(PillButtonStyle(selected: panelTab == tab))
                                .focused($focus, equals: .tab(tab))
                        }
                    }
                    .padding(.horizontal, 44).padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.025),
                                             .init(color: .black, location: 0.96), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
                // Out to the panel's edges, and room for the focused tab to grow.
                .padding(.horizontal, -44).padding(.vertical, -12)
                .focusSection()
                // Going up from the content leads back to the tab it belongs to, not to the one that happens to be above.
                .defaultFocus($focus, .tab(panelTab), priority: .userInitiated)
                .onChange(of: focus) { _, value in
                    // Tabs switch on focus, like Apple's info panel.
                    // Opening the subtitle search moves the focus over its own tab for a moment; only another tab closes it.
                    if case .tab(let tab) = value, tab != panelTab { panelTab = tab; subtitlePage = .tracks }
                }
                Group {
                    switch panelTab {
                    case .subtitles:
                        switch subtitlePage {
                        case .tracks: subtitlesTab
                        case .search: subtitleSearchTab
                        case .second: secondSubtitlesTab
                        }
                    case .audio: audioTab
                    case .speed: speedTab
                    case .quality: qualityTab
                    case .chapters: chaptersTab
                    case .sync: syncTab
                    case .sleep: sleepTab
                    case .info: PlaybackInfoColumn(player: player)
                    }
                }
                // As wide as the tabs: "down" from one on the right finds even a short row on the left.
                .frame(maxWidth: .infinity, minHeight: 470, maxHeight: 470, alignment: .topLeading)
                .focusSection()
            }
            .padding(44)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
            .padding(.horizontal, 70)
            .padding(.top, 40)
            Spacer()
        }
    }

    private var subtitlesTab: some View {
        HStack(alignment: .top, spacing: 60) {
            TrackColumn(title: String(localized: "Spur", comment: "Column header: subtitle/audio tracks"),
                        options: player.subtitleOptions, selected: player.subtitleIndex ?? -1,
                        focus: $focus, focusValue: Focus.subtitle, width: 560,
                        extra: SubtitleSearch.isOffered(for: player, model: model)
                            ? (String(localized: "Untertitel suchen"), .findSubtitles, openSubtitleSearch) : nil) { player.selectSubtitle($0) }
            VStack(alignment: .leading, spacing: player.offersSecond ? 18 : 26) {
                choice(String(localized: "Größe", comment: "Subtitle size"), SubtitleSize.allCases, $subtitleSize) { $0.title }
                choice(String(localized: "Hintergrund", comment: "Subtitle background"), SubtitleBackground.allCases,
                       $subtitleBackground) { $0.title }
                choice(String(localized: "Farbe", comment: "Subtitle colour"), SubtitleColor.allCases, $subtitleColor) { $0.title }
                if player.offersSecond { secondSubtitles }
            }
        }
    }

    // MARK: Second subtitles

    private var secondTitle: String { String(localized: "Zweite Untertitel", comment: "A second subtitle track, shown at the top at the same time as the first") }

    private var secondSubtitles: some View {
        let chosen = player.secondOptions.first { $0.id == player.secondIndex }?.title
        return VStack(alignment: .leading, spacing: 12) {
            Text(secondTitle.uppercased()).font(.caption.weight(.bold)).tracking(2).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button(String(localized: "Aus", comment: "Subtitles off")) { player.selectSecond(-1) }
                    .buttonStyle(PillButtonStyle(selected: chosen == nil))
                Button {
                    subtitlePage = .second
                    setFocus(.second(player.secondIndex ?? -1))
                } label: {
                    Text(chosen ?? String(localized: "Auswählen", comment: "Opens the list of tracks for the second subtitles")).lineLimit(1)
                }
                .buttonStyle(PillButtonStyle(selected: chosen != nil))
                .focused($focus, equals: .secondMenu)
                .accessibilityLabel(Text(secondTitle))
                .accessibilityValue(Text(chosen ?? ""))
                if player.canSwap {
                    Button(String(localized: "Tauschen", comment: "Swaps the lower and the upper subtitles")) { player.swapSubtitles() }
                        .buttonStyle(PillButtonStyle(selected: false))
                        .accessibilityLabel(Text("Erste und zweite Untertitel tauschen"))
                }
            }
            .focusSection()
        }
    }

    private var secondSubtitlesTab: some View {
        HStack(alignment: .top, spacing: 60) {
            TrackColumn(title: secondTitle, options: player.secondOptions, selected: player.secondIndex ?? -1,
                        focus: $focus, focusValue: Focus.second, width: 560) { player.selectSecond($0) }
            VStack(alignment: .leading, spacing: 14) {
                Text("Die ersten Untertitel stehen unten, die zweiten oben.")
                if player.hasPictureSubtitles { Text("Untertitel, die als Bild gespeichert sind, gibt es nur unten.") }
            }
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: 900, alignment: .leading)
        }
    }

    /// Languages on the left, what the server's providers have on the right.
    private var subtitleSearchTab: some View {
        HStack(alignment: .top, spacing: 60) {
            TrackColumn(title: String(localized: "Sprache", comment: "Column header: language to search subtitles in"),
                        options: subtitleSearch.languages.indices.map { TrackOption(id: $0, title: subtitleSearch.languages[$0].name) },
                        selected: subtitleSearch.languages.firstIndex { $0.code == subtitleSearch.language } ?? -1,
                        focus: $focus, focusValue: Focus.language, width: 420) {
                subtitleSearch.choose(subtitleSearch.languages[$0].code, player: player)
            }
            VStack(alignment: .leading, spacing: 20) {
                if !subtitleSearch.results.isEmpty {
                    TrackColumn(title: String(localized: "Gefunden", comment: "Column header: subtitles found"),
                                options: subtitleSearch.results.indices.map { index in
                                    TrackOption(id: index, title: subtitleSearch.results[index].title, detail: subtitleSearch.results[index].detail)
                                },
                                selected: -1, focus: $focus, focusValue: Focus.result, width: 1060,
                                height: subtitleSearch.hint == nil ? 420 : 350) { index in
                        subtitleSearch.add(subtitleSearch.results[index], player: player) { closeSubtitleSearch() }
                    }
                }
                if let hint = subtitleSearch.hint {
                    HStack(spacing: 20) {
                        if subtitleSearch.state == .searching || subtitleSearch.isLoading { ProgressView() }
                        Text(hint).font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 1000, alignment: .leading)
                }
            }
        }
    }

    private func openSubtitleSearch() {
        subtitleSearch.open(player, preferred: model.user?.configuration?.subtitleLanguagePreference)
        subtitlePage = .search
        setFocus(.language(subtitleSearch.languages.firstIndex { $0.code == subtitleSearch.language } ?? 0))
    }

    private func closeSubtitleSearch() {
        subtitleSearch.close()
        guard panelOpen, subtitlePage == .search else { return }
        subtitlePage = .tracks
        setFocus(.findSubtitles)
    }

    /// After the content of the panel was swapped: once the new rows exist.
    private func setFocus(_ target: Focus) {
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            focus = target
        }
    }

    private var audioTab: some View {
        HStack(alignment: .top, spacing: 60) {
            TrackColumn(title: String(localized: "Spur", comment: "Column header: subtitle/audio tracks"),
                        options: player.audioOptions, selected: player.audioIndex ?? Int.min,
                        focus: $focus, focusValue: Focus.audio) { player.selectAudio($0) }
            VStack(alignment: .leading, spacing: 10) {
                Text("AUSGABE").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.secondary)
                Text(player.audioOutput ?? "–").font(.callout)
                Text("TrueHD und DTS gibt das Apple TV verlustfrei als Mehrkanal-PCM aus; Atmos-Objekte überträgt tvOS nur aus Dolby Digital Plus.")
                    .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: 560, alignment: .leading)
            }
        }
    }

    private var qualityTab: some View {
        HStack(alignment: .top, spacing: 60) {
            TrackColumn(title: String(localized: "Stream", comment: "Column header: stream quality options"),
                        options: player.qualityOptions, selected: player.quality,
                        focus: $focus, focusValue: Focus.quality) { player.selectQuality($0) }
            VStack(alignment: .leading, spacing: 14) {
                Text("VERBINDUNG").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.secondary)
                if let capacity = player.stats.capacity ?? player.stats.throughput {
                    Text("\(capacity / 1_000_000, specifier: "%.0f") Mbit/s verfügbar").font(.callout)
                }
                Text("\(player.stats.required / 1_000_000, specifier: "%.0f") Mbit/s benötigt").font(.callout)
                Text("„Original“ spielt die Datei unverändert. „Nur gewählte Tonspur“ bleibt verlustfrei. Bei einer Bitrate-Grenze rechnet der Server das Bild herunter – nur sinnvoll, wenn die Leitung nicht reicht.")
                    .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: 560, alignment: .leading)
            }
        }
    }

    private var chaptersTab: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 30) {
                ForEach(Array(player.chapters.enumerated()), id: \.offset) { index, chapter in
                    Button {
                        player.seek(to: chapter.start)
                        closePanel()
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            ZStack {
                                Theme.placeholder
                                if let tag = chapter.imageTag {
                                    RemoteImage(url: model.client(for: player.item)?.url("Items/\(player.item.id)/Images/Chapter/\(index)", query: ["tag": tag, "maxWidth": "600"]))
                                } else {
                                    Text("\(index + 1)").font(.system(size: 64, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.35))
                                }
                            }
                            .frame(width: 360, height: 202)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            Text(chapter.name ?? String(localized: "Kapitel \(index + 1)")).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(Format.clock(chapter.start)).font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(width: 360)
                    }
                    .buttonStyle(.card)
                    .focused($focus, equals: .chapter(index))
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 30)
        }
    }

    private var syncTab: some View {
        VStack(alignment: .leading, spacing: 34) {
            if player.subtitleIndex != nil {
                stepper(String(localized: "Untertitel"), value: player.subtitleDelay, step: 0.1, unit: "s",
                        hint: String(localized: "Positiv: Untertitel erscheinen später")) { player.setSubtitleDelay($0) }
            }
            if player.showsSecond {
                stepper(secondTitle, value: player.secondDelay, step: 0.1, unit: "s",
                        hint: String(localized: "Positiv: Untertitel erscheinen später")) { player.setSecondDelay($0) }
            }
            if player.canDelayAudio {
                stepper(String(localized: "Ton", comment: "Sound (sync setting, diagnostics label)"), value: player.audioDelay, step: 0.05, unit: "s",
                        hint: String(localized: "Positiv: Ton kommt später als das Bild")) { player.setAudioDelay($0) }
            } else {
                Text("Die Ton-Synchronisation übernimmt bei diesem Titel Apples Player selbst.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var speedTab: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !player.isInGroup {
                HStack(spacing: 12) {
                    ForEach(PlaybackSpeed.allCases) { speed in
                        Button(speed.title) { player.setSpeed(speed) }
                            .buttonStyle(PillButtonStyle(selected: player.speed == speed))
                            .accessibilityAddTraits(player.speed == speed ? .isSelected : [])
                    }
                }
                .focusSection()
            }
            if player.canRememberSpeed {
                let remembers = player.rememberedSpeed != nil
                Button { player.rememberSpeed(!remembers) } label: {
                    HStack {
                        Text("Für diese Serie merken")
                        Spacer()
                        Text(remembers ? String(localized: "Ein", comment: "On") : String(localized: "Aus", comment: "Off")).opacity(0.65)
                    }
                    .font(.callout).frame(width: 600)
                }
                .buttonStyle(PanelRowStyle())
                // As wide as the speeds above, so "down" from the last one finds it.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            }
            Text(player.speedNote).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var sleepTab: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 12) {
                ForEach(SleepTimer.choices) { choice in
                    Button(choice.title(isEpisode: player.item.isEpisode)) { sleep.set(choice) }
                        .buttonStyle(PillButtonStyle(selected: sleep.choice == choice))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            Text(sleep.status(isEpisode: player.item.isEpisode)).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func stepper(_ title: String, value: Double, step: Double, unit: String, hint: String, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.semibold))
                Text(hint).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: 520, alignment: .leading)
            Button { set(value - step) } label: { Image(systemName: "minus") }.buttonBorderShape(.circle)
            Text(String(format: "%+.2f %@", locale: .current, value, unit)).font(.callout.monospacedDigit()).frame(width: 180)
            Button { set(value + step) } label: { Image(systemName: "plus") }.buttonBorderShape(.circle)
            Button("Zurücksetzen") { set(0) }.disabled(value == 0)
        }
        .focusSection()
    }

    private func choice<Value: Hashable & Identifiable>(_ title: String, _ values: [Value], _ binding: Binding<Value>,
                                                         label: @escaping (Value) -> String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased()).font(.caption.weight(.bold)).tracking(2).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(values) { value in
                    Button { binding.wrappedValue = value } label: { Text(label(value)).lineLimit(1).minimumScaleFactor(0.8) }
                        .buttonStyle(PillButtonStyle(selected: binding.wrappedValue == value))
                }
            }
            .focusSection()
        }
    }

    private func failure(_ message: String) -> some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 26) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 72)).foregroundStyle(.orange)
                Text("Wiedergabe nicht möglich").font(.title2.weight(.bold))
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 900)
                HStack(spacing: 30) {
                    Button("Erneut versuchen") {
                        // Once more, with the software decoder for everything.
                        replace(PlaybackRequest(item: player.item, mediaSourceID: request.mediaSourceID, forceSoftware: true, extraOf: request.extraOf))
                    }
                    .focused($focus, equals: .retry)
                    Button("Zurück") { dismiss() }
                }
                .padding(.top, 10)
            }
            .padding(60)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
        }
    }
}

// MARK: - Pieces

struct ProgressTrack: View {
    let progress: Double
    var emphasized = false
    var intro: ClosedRange<Double>?
    var chapters: [Double] = []
    var thumbnail: UIImage?
    var label: String?

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(1, max(0, progress))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                if let intro {
                    Capsule().fill(.white.opacity(0.18))
                        .frame(width: proxy.size.width * (intro.upperBound - intro.lowerBound))
                        .offset(x: proxy.size.width * intro.lowerBound)
                }
                Capsule().fill(.white).frame(width: max(14, proxy.size.width * clamped))
                ForEach(chapters.filter { $0 > 0.005 && $0 < 0.995 }, id: \.self) { mark in
                    Rectangle().fill(.black.opacity(0.6)).frame(width: 3).offset(x: proxy.size.width * mark)
                }
                if let label {
                    preview(label)
                        .position(x: min(max(170, proxy.size.width * clamped), proxy.size.width - 170), y: thumbnail == nil ? -40 : -130)
                }
            }
        }
        .frame(height: emphasized ? 16 : 10)
        .animation(.easeOut(duration: 0.15), value: emphasized)
    }

    private func preview(_ time: String) -> some View {
        VStack(spacing: 8) {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 320, height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.8), lineWidth: 3))
            }
            Text(time).font(.callout.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(.white, in: Capsule())
                .foregroundStyle(.black)
        }
    }
}

struct TrackColumn: View {
    let title: String
    let options: [TrackOption]
    let selected: Int
    let focus: FocusState<PlaybackScreen.Focus?>.Binding
    let focusValue: (Int) -> PlaybackScreen.Focus
    /// The subtitles tab has a narrower column, so four sizes fit next to it in every language.
    var width: CGFloat = 640
    var height: CGFloat = 420
    /// A row below the tracks that does something else.
    var extra: (title: String, focus: PlaybackScreen.Focus, action: () -> Void)?
    let choose: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title.uppercased()).font(.caption.weight(.bold)).tracking(2).foregroundStyle(.secondary).padding(.leading, 22)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(options) { option in
                        Button { choose(option.id) } label: {
                            HStack(spacing: 18) {
                                Image(systemName: "checkmark").font(.callout.weight(.bold)).opacity(option.id == selected ? 1 : 0)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.title).font(.callout).lineLimit(1)
                                    if let detail = option.detail { Text(detail).font(.caption2).opacity(0.65).lineLimit(1) }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(PanelRowStyle())
                        .focused(focus, equals: focusValue(option.id))
                    }
                    if let extra {
                        Button(action: extra.action) {
                            HStack(spacing: 18) {
                                Image(systemName: "magnifyingglass").font(.callout.weight(.bold))
                                Text(extra.title).font(.callout).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(PanelRowStyle())
                        .focused(focus, equals: extra.focus)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: height)
            .padding(.horizontal, -10)
        }
        .frame(width: width)
        .focusSection()
    }
}

struct PanelRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .padding(.horizontal, 22).padding(.vertical, 14)
                .foregroundStyle(focused ? .black : .white)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(focused ? .white : .clear))
                .scaleEffect(focused ? 1.03 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

struct PlaybackInfoColumn: View {
    @ObservedObject var player: PlayerController
    @State private var display = DisplayCapabilities(matchingEnabled: false, hdrFormats: [])

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 18) {
                row(String(localized: "Video", comment: "Info panel label"), TechInfo.videoDescription(player.source?.video))
                row(String(localized: "Audio", comment: "Audio (player panel tab, info label)"),
                    TechInfo.audioDescription(player.source?.audioStreams.first { $0.index == player.audioIndex }))
                row(String(localized: "Ausgabe", comment: "Info panel label: audio output"), player.audioOutput)
                row(String(localized: "Datei", comment: "Info panel label: file"),
                    [JellyfinClient.fileExtension(container: player.source?.container).uppercased(), TechInfo.bitrate(player.source)]
                        .compactMap { $0 }.joined(separator: " · "))
            }
            .frame(width: 760, alignment: .leading)
            VStack(alignment: .leading, spacing: 18) {
                row(String(localized: "Wiedergabe", comment: "Info panel label: playback pipeline"), player.streamTitle)
                row(String(localized: "Bildausgabe", comment: "Info panel label: video output"), player.outputVideo)
                row(String(localized: "Warum", comment: "Info panel label: reason for the playback pipeline"), player.plan?.reason)
                row(String(localized: "Bildschirm", comment: "Info panel label: TV display"),
                    display.matchingEnabled ? String(localized: "Passt sich dem Inhalt an", comment: "tvOS Match Content is on")
                        : String(localized: "„An Inhalt anpassen“ ist aus", comment: "tvOS Match Content setting is off"))
            }
        }
        .onAppear { display = DisplayCapabilities.current() }
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(value).font(.caption)
            }
        }
    }
}

struct PreparingView: View {
    let item: BaseItem
    /// Below the logo: the episode, or which extra.
    var line: String?
    let source: MediaSource?
    var status: String?

    var body: some View {
        ZStack {
            BackdropView(item: item)
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 36) {
                TitleLogo(item: item, maxWidth: 720, maxHeight: 240, font: .system(size: 64, weight: .bold))
                if let line { Text(line).font(.title3) }
                ProgressView().controlSize(.large)
                if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
                TechBadges(badges: TechInfo.badges(source).filter { $0 != TechInfo.subtitlesBadge })
            }
        }
    }
}

/// Live numbers that explain stutter: what the line delivers versus what the stream needs, buffer, stalls,
/// dropped frames. Enabled in Einstellungen › Diagnose.
struct DiagnosticsOverlay: View {
    @ObservedObject var player: PlayerController

    var body: some View {
        let stats = player.stats
        VStack(alignment: .leading, spacing: 6) {
            Label(verdictText(stats), systemImage: verdictIcon(stats.verdict))
                .font(.caption.weight(.bold))
                .foregroundStyle(verdictColor(stats.verdict))
            Divider().overlay(.white.opacity(0.3))
            row(String(localized: "Weg", comment: "Diagnostics label: playback pipeline"), player.streamTitle)
            row(String(localized: "Grund", comment: "Diagnostics label: reason"), player.plan?.reason)
            row(String(localized: "Datei", comment: "Info panel label: file"),
                [TechInfo.videoDescription(player.source?.video), rate(Double(player.source?.bitrate ?? 0))]
                .compactMap { $0 }.joined(separator: " · "))
            row(String(localized: "Bild", comment: "Diagnostics label: video output"), player.outputVideo)
            row(String(localized: "Ton", comment: "Sound (sync setting, diagnostics label)"), player.audioOutput)
            row(String(localized: "Netz", comment: "Diagnostics label: network throughput"),
                rate(stats.throughput).map { String(localized: "\($0) ankommend", comment: "Network rate arriving, e.g. 12.3 Mbit/s") })
            row(String(localized: "Leitung", comment: "Diagnostics label: measured connection"),
                rate(stats.capacity).map { String(localized: "\($0) gemessen", comment: "Measured connection rate") })
            row(String(localized: "Bedarf", comment: "Diagnostics label: required bitrate"),
                rate(stats.required).map { String(localized: "\($0) für diesen Stream") })
            row(String(localized: "Puffer", comment: "Diagnostics label: buffer"),
                stats.bufferAhead.map { String(localized: "\($0, specifier: "%.1f") s voraus", comment: "Seconds buffered ahead") })
            row(String(localized: "Hänger", comment: "Diagnostics label: number of stalls"), "\(stats.stalls)")
            row(String(localized: "Bilder", comment: "Diagnostics label: video frames"),
                [stats.displayFPS.map { String(format: "%.1f fps", locale: .current, $0) },
                 String(localized: "\(stats.droppedFrames) verloren", comment: "Dropped frames"), String(format: "%.0f/min", stats.droppedPerMinute)]
                .compactMap { $0 }.joined(separator: " · "))
            row(String(localized: "A/V-Sync", comment: "Diagnostics label: audio/video sync offset"),
                stats.avSyncMs.map { String(format: "%+.0f ms", $0) })
        }
        .font(.system(size: 20, design: .monospaced))
        .padding(22)
        .frame(width: 720, alignment: .leading)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.leading, 60)
        .padding(.top, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).foregroundStyle(.white.opacity(0.55)).frame(width: 120, alignment: .leading)
                Text(value).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }

    private func rate(_ bits: Double?) -> String? {
        guard let bits, bits > 0 else { return nil }
        return String(format: "%.1f Mbit/s", locale: .current, bits / 1_000_000)
    }

    private func verdictText(_ stats: PlaybackStats) -> String {
        switch stats.verdict {
        case .good: return String(localized: "Läuft flüssig")
        case .tight: return String(localized: "Puffer knapp – Leitung am Limit")
        case .network:
            let available = (stats.capacity ?? stats.throughput ?? 0) / 1_000_000, required = stats.required / 1_000_000
            return String(localized: "Netzwerk zu langsam: \(available, specifier: "%.0f") von \(required, specifier: "%.0f") Mbit/s")
        case .decoder: return String(localized: "Decoder kommt nicht hinterher")
        }
    }

    private func verdictIcon(_ verdict: PlaybackStats.Verdict) -> String {
        verdict == .good ? "checkmark.circle.fill" : verdict == .tight ? "exclamationmark.circle.fill" : "xmark.octagon.fill"
    }

    private func verdictColor(_ verdict: PlaybackStats.Verdict) -> Color {
        verdict == .good ? .green : verdict == .tight ? .yellow : Color(red: 1, green: 0.4, blue: 0.35)
    }
}

struct UpNextCard: View {
    let episode: BaseItem
    let countdown: Int
    /// Above title and timeline while they show.
    let lifted: Bool

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                HStack(spacing: 28) {
                    ItemArtwork(item: episode, style: .landscape, pixelWidth: 640)
                        .frame(width: 320, height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("NÄCHSTE FOLGE IN \(countdown) S").font(.caption2.weight(.bold)).tracking(1.5).foregroundStyle(.secondary)
                        Text([episode.episodeLabel, episode.name].compactMap { $0 }.joined(separator: " – "))
                            .font(.callout.weight(.semibold)).lineLimit(2)
                        Text("Klicken: jetzt abspielen · Zurück: schließen").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(width: 480, alignment: .leading)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            }
        }
        .padding(.trailing, 90)
        .padding(.bottom, lifted ? 370 : 90)
    }
}
