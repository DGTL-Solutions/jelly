import SwiftUI
import AetherEngine

/// The touch player. Hosts one playback session at a time; "Nächste Folge" and "Erneut versuchen" swap in a fresh
/// session, like the Apple TV player. On iPhone it turns the screen to the shape of the picture while it is open.
struct MobilePlayerScreen: View {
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
        MobilePlaybackSession(request: request, client: account?.client ?? client, session: account?.session ?? session) { new in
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
            .onAppear { PlayerOrientation.enterPlayback(request.item) }
            .onDisappear { PlayerOrientation.leavePlayback() }
    }
}

enum MobilePanelTab: String, CaseIterable, Identifiable {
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

// MARK: - Interface state

/// What the player's interface shows around the picture: controls, panel, a pending jump, the scrub preview.
/// Owns the session's `PlayerController`, so both live exactly as long as the screen.
@MainActor
final class PlaybackUI: ObservableObject {
    let player: PlayerController

    @Published var controlsVisible = false
    @Published var panelOpen = false
    @Published var panelTab = MobilePanelTab.subtitles
    /// Where the next jump goes (scrubbing, double taps, the ±10 buttons); nil while nothing is pending.
    @Published var seekTarget: Double?
    @Published var scrubbing = false
    @Published var thumbnail: UIImage?
    /// Aspect fill instead of fit, toggled by pinching.
    @Published var fills = false
    @Published var skipFeedback: SkipFeedback?
    /// VoiceOver can't tap the picture to bring the controls back, so they stay.
    var keepsControls = false

    /// The tab the options button opens: the last one used from there.
    private(set) var optionsTab = MobilePanelTab.audio
    /// When a finger that rested on the picture was lifted.
    var holdEnded = Date.distantPast
    private var hideTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?

    struct SkipFeedback: Equatable {
        var forward: Bool
        var seconds: Int
    }

    init(_ request: PlaybackRequest, client: JellyfinClient, session: Session) {
        player = PlayerController(request, client: client, session: session)
    }

    var shownPosition: Double { seekTarget ?? player.position }

    func showControls(autoHide: Bool = true) {
        controlsVisible = true
        if autoHide { scheduleHide() } else { hideTask?.cancel() }
    }

    func toggleControls() {
        if controlsVisible && !keepsControls {
            hideTask?.cancel()
            controlsVisible = false
        } else {
            showControls()
        }
    }

    func scheduleHide() {
        hideTask?.cancel()
        guard !keepsControls else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, self.player.isPlaying, self.seekTarget == nil, !self.panelOpen else { return }
            self.controlsVisible = false
        }
    }

    /// Taps add up; the jump happens once the viewer stops tapping.
    func skip(_ seconds: Double) {
        guard player.phase == .playing else { return }
        let base = seekTarget ?? player.position
        seekTarget = min(max(0, base + seconds), max(0, player.duration - 2))
        seekTask?.cancel()
        seekTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            self?.commitSeek()
        }
        if controlsVisible { scheduleHide() }
    }

    /// Double tap on the left or right half: ∓10 seconds, with a short indicator on that side.
    func doubleTap(forward: Bool) {
        guard player.phase == .playing else { return }
        let previous = skipFeedback.flatMap { $0.forward == forward ? $0.seconds : nil } ?? 0
        skipFeedback = SkipFeedback(forward: forward, seconds: previous + 10)
        skip(forward ? 10 : -10)
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.skipFeedback = nil
        }
    }

    func scrub(toFraction fraction: Double) {
        guard player.duration > 0 else { return }
        if !scrubbing {
            scrubbing = true
            seekTask?.cancel()
            hideTask?.cancel()
        }
        seekTarget = min(max(0, fraction * player.duration), max(0, player.duration - 2))
    }

    func commitSeek() {
        seekTask?.cancel()
        guard let target = seekTarget else { return }
        player.seek(to: target)
        seekTarget = nil
        scrubbing = false
        if controlsVisible { scheduleHide() }
    }

    func whatWasSaid() {
        // A jump still being counted gives way: the question is about what was heard last.
        seekTask?.cancel()
        seekTarget = nil
        player.whatWasSaid()
        if controlsVisible { scheduleHide() }
    }

    func openPanel(_ tab: MobilePanelTab) {
        hideTask?.cancel()
        selectTab(tab)
        panelOpen = true
    }

    func selectTab(_ tab: MobilePanelTab) {
        panelTab = tab
        // These two have buttons of their own.
        if tab != .subtitles, tab != .speed { optionsTab = tab }
    }

    func closePanel() {
        panelOpen = false
        scheduleHide()
    }

    func setFill(_ fill: Bool) {
        guard fill != fills else { return }
        fills = fill
        player.aether?.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }

    func cancelTasks() {
        hideTask?.cancel()
        seekTask?.cancel()
        feedbackTask?.cancel()
    }
}

// MARK: - Session

/// Owns one session's state objects; the stage observes them.
struct MobilePlaybackSession: View {
    let request: PlaybackRequest
    let replace: (PlaybackRequest) -> Void
    @StateObject private var ui: PlaybackUI
    @StateObject private var pip = PlayerPictureInPicture()
    @StateObject private var system = PlayerSystemBridge()

    init(request: PlaybackRequest, client: JellyfinClient, session: Session, replace: @escaping (PlaybackRequest) -> Void) {
        self.request = request
        self.replace = replace
        _ui = StateObject(wrappedValue: PlaybackUI(request, client: client, session: session))
    }

    var body: some View {
        PlaybackStage(request: request, replace: replace, ui: ui, player: ui.player, pip: pip, system: system)
    }
}

/// The session logic of the Apple TV player (start with the preferred audio language, skip intro, up next with
/// countdown, notices, failure with a software retry, background handling) with a touch interface.
struct PlaybackStage: View {
    let request: PlaybackRequest
    let replace: (PlaybackRequest) -> Void
    @ObservedObject var ui: PlaybackUI
    @ObservedObject var player: PlayerController
    @ObservedObject var pip: PlayerPictureInPicture
    @ObservedObject var system: PlayerSystemBridge

    @EnvironmentObject private var model: AppModel
    /// Closes the player by clearing what it was presented for – the same on iPhone, iPad and Mac.
    private func dismiss() { model.playback = nil }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("autoplayNext") private var autoplayNext = true
    @AppStorage(DownloadCenter.autoDeleteWatchedKey) private var autoDeleteWatchedDownloads = false
    @AppStorage("skipIntros") private var skipIntros = false
    @AppStorage("subtitleSize") private var subtitleSize = SubtitleSize.standard
    @AppStorage("subtitleBackground") private var subtitleBackground = SubtitleBackground.shadow
    @AppStorage("subtitleColor") private var subtitleColor = SubtitleColor.white
    @AppStorage("enginePreference") private var enginePreference = EnginePreference.automatic
    @AppStorage("debugOverlay") private var debugOverlay = false

    @ObservedObject private var sleep = SleepTimer.shared
    @State private var upNextDismissed = false
    /// Automatic skipping happens once; seeking back into the intro afterwards is deliberate.
    @State private var introSkipped = false
    @State private var countdown = 10
    /// "Abspann überspringen" counts as watched, also where the credits begin early.
    @State private var creditsSkipped = false
    /// How far the picture follows a downward swipe that closes the player.
    @State private var dismissDrag: CGFloat = 0
    @State private var backgroundTask: Task<Void, Never>?

    private var showsSkipIntro: Bool {
        guard let intro = player.intro, player.phase == .playing, !ui.panelOpen, ui.seekTarget == nil else { return false }
        return intro.contains(player.position) && intro.upperBound - player.position > 2
    }

    private var showsUpNext: Bool {
        guard autoplayNext, !sleep.stopsAtEnd, player.nextEpisode != nil, !upNextDismissed, !ui.panelOpen else { return false }
        if player.phase == .ended { return true }
        if let credits = player.creditsStart, player.phase == .playing { return player.position >= credits }
        return false
    }

    private enum CreditsAction { case nextEpisode, skipCredits }

    /// During the credits without the up-next card: the next episode right away, or – for a film or a last episode –
    /// skipping the credits (counts as watched and closes).
    private var creditsAction: CreditsAction? {
        guard let credits = player.creditsStart, player.phase == .playing, !showsUpNext, !ui.panelOpen, ui.seekTarget == nil,
              player.position >= credits, player.duration - player.position > 5 else { return nil }
        return player.nextEpisode != nil ? .nextEpisode : .skipCredits
    }

    private var showsControls: Bool {
        ui.controlsVisible && !ui.panelOpen && player.phase == .playing && dismissDrag == 0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            picture
                .offset(y: dismissDrag)
                .scaleEffect(1 - min(dismissDrag, 600) / 3000)
            gestureLayer
            if player.isBuffering && player.phase == .playing && !showsControls && !pip.isActive {
                ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
            }
            PlayerControlsOverlay(ui: ui, player: player, pip: pip, close: { dismiss() })
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
            if let feedback = ui.skipFeedback { PlayerSkipFeedback(feedback: feedback) }
            if debugOverlay && player.phase == .playing && !ui.panelOpen {
                PlayerDiagnosticsOverlay(player: player).transition(.opacity)
            }
            if showsSkipIntro {
                PlayerSkipButton(title: String(localized: "Intro überspringen"), systemImage: "forward.fill", lifted: showsControls) {
                    if let intro = player.intro { player.seek(to: intro.upperBound) }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let action = creditsAction {
                creditsButton(action).transition(.move(edge: .trailing).combined(with: .opacity))
            }
            upNextOverlay
            if let cues = player.recall, !ui.panelOpen {
                SpokenLinesCard(cues: cues, size: 17)
                    .onTapGesture { player.endRecall() }
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 20)
                    .padding(.top, (showsControls ? 64 : 10) + (player.notice != nil ? 54 : 0))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let notice = player.notice {
                PlayerNotice(text: notice, lifted: showsControls).transition(.move(edge: .top).combined(with: .opacity))
            }
            if player.hurries {
                PlayerHurryHint(lifted: showsControls, belowNotice: player.notice != nil).transition(.opacity)
            }
            PlayerOptionsPanel(ui: ui, player: player)
            if player.phase == .preparing {
                PlayerPreparingView(item: player.extraOf ?? player.item, line: player.shownParent == nil ? nil : player.shownTitle,
                                    source: player.source, status: player.status) { dismiss() }
                    .transition(.opacity)
            }
            if case .failed(let message) = player.phase {
                PlayerFailureView(message: message, retry: {
                    // Once more, with the software decoder for everything.
                    replace(PlaybackRequest(item: player.item, mediaSourceID: request.mediaSourceID, forceSoftware: true,
                                            offline: request.offline == nil ? nil : model.offlineCopy(player.item), extraOf: request.extraOf))
                }, close: { dismiss() })
                .transition(.opacity)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #if os(macOS)
        // Moving the pointer brings the controls up, as every Mac player does.
        .onContinuousHover { phase in
            if case .active = phase, player.phase == .playing, !ui.panelOpen { ui.showControls() }
        }
        #endif
        .animation(.easeInOut(duration: 0.25), value: showsControls)
        .animation(.spring(response: 0.38, dampingFraction: 0.9), value: ui.panelOpen)
        .animation(.easeInOut(duration: 0.4), value: player.phase)
        .animation(.easeInOut(duration: 0.3), value: showsSkipIntro)
        .animation(.easeInOut(duration: 0.3), value: creditsAction != nil)
        .animation(.easeInOut(duration: 0.3), value: showsUpNext)
        .animation(.easeInOut(duration: 0.3), value: player.notice)
        .animation(.easeInOut(duration: 0.3), value: player.recall != nil)
        .animation(.easeOut(duration: 0.2), value: ui.skipFeedback)
        .animation(.easeOut(duration: 0.2), value: player.hurries)
        .sensoryFeedback(.impact(weight: .light), trigger: player.hurries) { _, now in now }
        .sensoryFeedback(.impact(weight: .light), trigger: ui.skipFeedback) { _, new in new != nil }
        .sensoryFeedback(.impact(weight: .medium), trigger: ui.fills)
        .task {
            player.openEpisode = open
            // Now Playing, AirPlay and Picture in Picture hook into the engine before it loads anything.
            system.bind(player: player, client: model.client(for: player.item))
            if let engine = player.aether { pip.bind(engine) }
            pip.onStopInBackground = { [weak player] in player?.enterBackground() }
            // Every few seconds: without a server nobody else would know, should Jelly be ended in the middle.
            if player.offline != nil { player.onWatched = { note(closing: false) } }
            await player.start(fromBeginning: request.fromBeginning, mediaSourceID: request.mediaSourceID,
                               preference: request.forceSoftware ? .software : enginePreference,
                               languages: model.languages(of: request.item.origin),
                               at: request.startSeconds, paused: request.startsPaused)
            if player.isExtra, model.hasGroup { player.notice = Extras.groupHint }
        }
        .onDisappear {
            backgroundTask?.cancel()
            ui.cancelTasks()
            pip.tearDown()
            system.tearDown()
            ReviewPrompt.notePlayback(fraction: player.duration > 0 ? player.position / player.duration : 0,
                                      ended: player.phase == .ended, isExtra: player.isExtra)
            note(closing: true)
            player.stop()
            model.contentChanged()
        }
        .onChange(of: voiceOver || system.externalRoute != nil, initial: true) { _, keeps in
            // With the picture on the television this screen is the remote.
            ui.keepsControls = keeps
            guard player.phase == .playing else { return }
            ui.showControls(autoHide: !keeps)
        }
        .onChange(of: player.source?.video) { _, video in if let video { PlayerOrientation.match(video) } }
        .onChange(of: player.phase) { _, phase in
            switch phase {
            case .playing:
                ui.showControls()
                runDebugActions()
            case .ended:
                // Auto-delete when the player is about to close (last episode, or autoplay off). When the up-next
                // card carries on to the next episode, playNext() removes the watched one instead.
                if autoDeleteWatchedDownloads, !showsUpNext { deleteCurrentDownload() }
                if sleep.stopsAtEnd, !player.isExtra { sleep.clear(); dismiss() } else if !showsUpNext { dismiss() }
            case .preparing, .failed:
                break
            }
        }
        .onChange(of: scenePhase) { _, phase in
            handle(phase)
            #if os(iOS)
            if phase == .active { PlayerOrientation.returned() }
            #endif
        }
        .onChange(of: player.isPlaying) { _, playing in
            if playing { ui.scheduleHide() } else if player.phase == .playing { ui.showControls(autoHide: false) }
            pip.invalidatePlaybackState()
        }
        .onChange(of: pip.isActive) { _, active in
            player.inPictureInPicture = active
            if !active { player.redrawPausedPicture() }
        }
        .onChange(of: system.externalRoute == nil, initial: true) { _, here in pip.isAllowed = here }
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
        .task(id: ui.scrubbing ? ui.seekTarget.map { Int($0 / 5) } : nil) {
            // Thumbnail for the scrub position, at most every 5 seconds of film time: Jellyfin's trickplay tiles,
            // otherwise a still from what the engine already holds.
            guard ui.scrubbing, let target = ui.seekTarget else { ui.thumbnail = nil; return }
            if let image = await player.thumbnail(at: target) {
                ui.thumbnail = image
            } else if let engine = player.aether, engine.supportsCacheBackedStills,
                      let still = await engine.scrubThumbnail(atSeconds: target, maxWidth: 320), !Task.isCancelled {
                ui.thumbnail = UIImage(pixels: still.turned(player.pictureTurn))
            }
        }
    }

    /// The end-of-episode card: for a download it also offers "Löschen & Weiter".
    @ViewBuilder private var upNextOverlay: some View {
        if showsUpNext, let next = player.nextEpisode {
            if player.phase == .ended {
                PlayerBackdrop(item: next).transition(.opacity)
            }
            PlayerUpNextCard(episode: next, countdown: countdown, lifted: showsControls,
                             slim: showsControls && verticalSizeClass == .compact, delete: upNextDelete, play: playNext) {
                upNextDismissed = true
                if player.phase == .ended { dismiss() }
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    // MARK: Picture

    private var picture: some View {
        ZStack {
            if let engine = player.aether {
                PlayerPicture(engine: engine, turn: player.pictureTurn)
            }
            PlayerControlsScrim().opacity(showsControls ? 1 : 0)
            if !pip.isActive {
                // "Was wurde gesagt?" shows its lines in place of the first subtitles.
                PlayerASSLayer(model: player.assOverlay, fills: ui.fills).opacity(player.extraSubtitles.replacesFirst ? 0 : 1)
                if let engine = player.aether {
                    PlayerSubtitleLayer(engine: engine, delay: player.subtitleDelay, size: subtitleSize, background: subtitleBackground,
                                        color: subtitleColor == .yellow ? Color(red: 1, green: 0.88, blue: 0.3) : .white,
                                        lifted: showsControls, covered: (showsControls ? 64 : 0) + (player.notice != nil ? 54 : 0) + (player.hurries ? 54 : 0),
                                        aspect: player.pictureAspect, fills: ui.fills,
                                        extra: player.extraSubtitles, script: player.assOverlay)
                }
            }
            if pip.isActive {
                PlayerPictureInPicturePlaceholder()
            } else if let route = system.externalRoute {
                PlayerExternalPlaybackPlaceholder(route: route, item: player.item)
            }
        }
    }

    // MARK: Gestures

    /// Tap: controls. Double tap left/right: ∓10 s. Pinch: fill or fit. Swipe down: close. Resting finger: twice as fast.
    private var gestureLayer: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { location in
                    guard !pip.isActive, mayTap else { return }
                    ui.doubleTap(forward: location.x > proxy.size.width / 2)
                }
                .onTapGesture { if mayTap { ui.toggleControls() } }
                .gesture(dismissGesture)
                .simultaneousGesture(
                    MagnifyGesture().onEnded { value in
                        guard player.phase == .playing else { return }
                        if value.magnification > 1.08 { ui.setFill(true) } else if value.magnification < 0.92 { ui.setFill(false) }
                    }
                )
                #if os(iOS)
                .gesture(HoldGesture { hold($0) })
                #endif
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Lifting a finger that rested on the picture is no tap. A single tap arrives late, it waits for a second one.
    private var mayTap: Bool { !player.hurries && Date().timeIntervalSince(ui.holdEnded) > 0.6 }

    #if os(iOS)
    /// On a receiver the delay would make it feel broken, and the window has buttons of its own.
    private func hold(_ on: Bool) {
        if !on { ui.holdEnded = Date() }
        player.hurry(on && !pip.isActive && system.externalRoute == nil)
    }
    #endif

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard !player.hurries else { return }
                guard value.translation.height > 0, value.translation.height > abs(value.translation.width) else {
                    if dismissDrag != 0 { dismissDrag = 0 }
                    return
                }
                dismissDrag = value.translation.height
            }
            .onEnded { value in
                if dismissDrag > 0, value.translation.height > 140 || value.predictedEndTranslation.height > 420 {
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dismissDrag = 0 }
                }
            }
    }

    // MARK: Actions

    private func playNext() { player.playNextEpisode() }

    /// Where the title stands, for a download of it on this device. A picture that never ran leaves it as it was.
    private func note(closing: Bool) {
        guard let date = player.lastWatched else { return }
        DownloadCenter.shared.notePlayback(itemID: player.item.id, profileKey: player.account, seconds: player.position,
                                           ended: player.phase == .ended || creditsSkipped, date: date, known: player.known,
                                           offline: player.offline != nil, closing: closing)
    }

    private func open(_ episode: BaseItem) {
        // The new episode's own download is untouched; capture it before removing the one just watched.
        let offline = model.offlineCopy(episode)
        let watched = player.phase == .ended || (player.duration > 0 && player.position > player.duration * 0.9)
        if autoDeleteWatchedDownloads, watched { deleteCurrentDownload() }
        replace(PlaybackRequest(item: episode, offline: offline))
    }

    /// The "Löschen & Weiter" button on the up-next card: remove the watched download, then play on.
    private func deleteAndNext() {
        deleteCurrentDownload()
        playNext()
    }

    /// The delete action the up-next card offers – only while playing from a download.
    private var upNextDelete: (() -> Void)? { player.offline != nil ? deleteAndNext : nil }

    /// Removes this device's download of the episode just watched – only when it was played from the download
    /// (not while streaming), and only its own file.
    private func deleteCurrentDownload() {
        guard player.offline != nil,
              let record = DownloadCenter.shared.record(itemID: player.item.id, profileKey: player.account)
        else { return }
        // Without a connection the viewing waits longer than the file.
        note(closing: false)
        DownloadCenter.shared.remove(record)
    }

    @ViewBuilder private func creditsButton(_ action: CreditsAction) -> some View {
        switch action {
        case .nextEpisode:
            PlayerSkipButton(title: String(localized: "Nächste Folge"), systemImage: "forward.end.fill", lifted: showsControls, action: playNext)
        case .skipCredits:
            PlayerSkipButton(title: String(localized: "Abspann überspringen"), systemImage: "forward.fill", lifted: showsControls) {
                let item = player.item
                creditsSkipped = true
                Task { await model.setWatched(item, true) }
                dismiss()
            }
        }
    }

    /// Leaving the app pauses and reports the position, as on Apple TV – unless Picture in Picture takes over, which
    /// the system starts a moment after the app leaves.
    private func handle(_ phase: ScenePhase) {
        switch phase {
        case .background:
            backgroundTask?.cancel()
            guard !pip.isActive else { return }
            guard player.isPlaying, pip.isPossible else {
                player.enterBackground()
                return
            }
            backgroundTask = Task {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, !pip.isActive else { return }
                player.enterBackground()
            }
        case .active:
            backgroundTask?.cancel()
            player.enterForeground()
        default:
            break
        }
    }

    private func runDebugActions() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        func later(_ action: @escaping @MainActor () -> Void) {
            Task { try? await Task.sleep(for: .seconds(4)); action() }
        }
        if let tab = env["JELLY_PANEL"] { later { ui.openPanel(MobilePanelTab(rawValue: tab) ?? .subtitles) } }
        if let wait = env["JELLY_REPLAY"].flatMap(Double.init) { Task { try? await Task.sleep(for: .seconds(wait)); ui.whatWasSaid() } }
        if env["JELLY_CONTROLS"] != nil { later { ui.showControls(autoHide: false) } }
        if env["JELLY_FILL"] != nil { later { ui.setFill(true) } }
        if env["JELLY_DOUBLETAP"] != nil { later { ui.doubleTap(forward: true); ui.doubleTap(forward: true) } }
        if env["JELLY_PIP"] != nil { later { pip.toggle() } }
        if env["JELLY_TEST_SUBTITLES"] != nil, let engine = player.aether {
            // The demo server has no subtitles: a local file with one long cue shows how they are laid out.
            later {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("jelly-test.srt")
                try? Data("1\n00:00:00,000 --> 05:00:00,000\nI never drink … wine.\nListen to them – children of the night.\n".utf8).write(to: url)
                let track = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: url, name: "Test", language: "en"))
                engine.selectSubtitleTrack(index: track.id)
            }
        }
        if let offset = env["JELLY_SCRUB"].flatMap(Double.init) {
            later {
                player.pause()
                ui.showControls(autoHide: false)
                ui.scrub(toFraction: (player.position + offset) / max(player.duration, 1))
            }
        }
        #endif
    }
}

#if os(iOS)
/// A finger that rests on the picture. Ends by itself when the system takes the touch away.
struct HoldGesture: UIGestureRecognizerRepresentable {
    let changed: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.45
        recognizer.allowableMovement = 12
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began: changed(true)
        case .ended, .cancelled, .failed: changed(false)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Beside taps, pinches and swipes, as if it weren't there.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// Thumbs rest at the edges of an iPhone held sideways.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = touch.window else { return true }
            return (30...max(30, window.bounds.width - 30)).contains(touch.location(in: window).x)
        }
    }
}
#endif
