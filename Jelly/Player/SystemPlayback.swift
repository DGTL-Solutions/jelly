import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import AetherEngine

/// What the system knows about the film: title, picture and buttons on the lock screen, in Control Center and the
/// Dynamic Island, on the Mac's media keys – and, from an Apple TV, on the remote of every iPhone nearby.
/// Apple's player brings a session of its own; for the software decoder and on the Mac, Jelly publishes the state itself.
/// Also tells the screen when an AirPlay receiver shows the picture.
@MainActor
final class PlayerSystemBridge: ObservableObject {
    /// Name of the AirPlay receiver showing the picture, nil while it plays here.
    @Published private(set) var externalRoute: String?

    private weak var player: PlayerController?
    /// Whose buttons answer: the session of Apple's player, or the shared ones.
    private var center: MPRemoteCommandCenter?
    private var targets: [(command: MPRemoteCommand, target: Any)] = []
    private var subscriptions = Set<AnyCancellable>()
    private var externalObservation: NSKeyValueObservation?
    private var routeEnds: Task<Void, Never>?
    private var info: [String: Any] = [:]
    /// The next episode's bridge may start before this one ends; only the latest may clear what the system shows.
    private static weak var sharedOwner: PlayerSystemBridge?
    /// What was last published to the shared info: position and moment, to notice jumps.
    private var published: (position: Double, date: Date, rate: Double)?

    func bind(player: PlayerController, client: JellyfinClient?) {
        guard let engine = player.aether, self.player !== player else { return }
        self.player = player
        #if !os(macOS)
        // Read when the engine creates its native host, so before the first load.
        engine.ownsVideoNowPlayingSession = true
        #endif
        stage(player.item, client: client)
        engine.$currentAVPlayer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] avPlayer in
                self?.chooseCenter()
                self?.observeExternalPlayback(avPlayer)
            }
            .store(in: &subscriptions)
        engine.$videoRoute.map { _ in () }
            .merge(with: player.$nextEpisode.map { _ in () }, player.$previousEpisode.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.chooseCenter() }
            .store(in: &subscriptions)
        player.$isPlaying.map { _ in () }
            .merge(with: player.$isBuffering.map { _ in () }, player.$position.map { _ in () }, player.$duration.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.publishShared() }
            .store(in: &subscriptions)
    }

    func tearDown() {
        subscriptions.removeAll()
        release()
        externalObservation = nil
        routeEnds?.cancel()
        externalRoute = nil
        player?.playsOnReceiver = false
        if Self.sharedOwner === self {
            Self.sharedOwner = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            #if os(macOS)
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            #endif
        }
        player = nil
    }

    // MARK: Title and picture

    private func stage(_ item: BaseItem, client: JellyfinClient?) {
        info = [MPMediaItemPropertyTitle: item.isEpisode ? [item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " – ") : item.name,
                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue]
        if item.isEpisode, let series = item.seriesName { info[MPMediaItemPropertyArtist] = series }
        staged()
        guard let url = client?.artworkURL(item, item.isEpisode ? .landscape : .poster, width: 600) else { return }
        Task { [weak self] in
            guard let image = await ImagePipeline.shared.image(url), let self else { return }
            // The system asks for the picture on a queue of its own.
            self.info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
            self.staged()
        }
    }

    private func staged() {
        #if !os(macOS)
        player?.aether?.setVideoNowPlayingInfo(info)
        #endif
        published = nil
        publishShared()
    }

    /// Position and speed for the shared info; Apple's player publishes its own.
    private func publishShared() {
        guard let player, usesShared, player.phase == .playing else { return }
        let rate = player.isPlaying && !player.isBuffering ? 1.0 : 0
        if let last = published, last.rate == rate, Self.sharedOwner === self,
           abs(last.position + Date().timeIntervalSince(last.date) * last.rate - player.position) < 2 { return }
        published = (player.position, Date(), rate)
        Self.sharedOwner = self
        var state = info
        state[MPMediaItemPropertyPlaybackDuration] = player.duration
        state[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.position
        state[MPNowPlayingInfoPropertyPlaybackRate] = rate
        state[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        let shared = MPNowPlayingInfoCenter.default()
        shared.nowPlayingInfo = state
        #if os(macOS)
        shared.playbackState = player.isPlaying ? .playing : .paused
        #endif
    }

    // MARK: Buttons

    private var usesShared: Bool {
        #if os(macOS)
        true
        #else
        player?.aether?.videoRoute == .software
        #endif
    }

    /// The session lives with the engine's native host; a new host (after the route changed) brings a new one.
    private func chooseCenter() {
        guard let player else { return }
        var next: MPRemoteCommandCenter?
        #if os(macOS)
        next = .shared()
        #else
        let session = usesShared ? nil : player.aether?.videoNowPlayingSession
        next = usesShared ? .shared() : session?.remoteCommandCenter
        #endif
        if next !== center {
            release()
            center = next
            if let next { register(on: next) }
            #if !os(macOS)
            session?.becomeActiveIfPossible { _ in }
            #endif
            publishShared()
        }
        center?.nextTrackCommand.isEnabled = player.nextEpisode != nil
        center?.previousTrackCommand.isEnabled = player.item.isEpisode
    }

    private func release() {
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        center = nil
    }

    private func register(on center: MPRemoteCommandCenter) {
        add(center.playCommand) { $0.systemToggle(playing: true) }
        add(center.pauseCommand) { $0.systemToggle(playing: false) }
        add(center.togglePlayPauseCommand) { $0.systemToggle(playing: !$0.isPlaying) }
        center.skipForwardCommand.preferredIntervals = [10]
        add(center.skipForwardCommand) { $0.seek(to: $0.position + 10) }
        center.skipBackwardCommand.preferredIntervals = [10]
        add(center.skipBackwardCommand) { $0.seek(to: $0.position - 10) }
        add(center.nextTrackCommand) { $0.playNextEpisode() }
        add(center.previousTrackCommand) { $0.playPreviousEpisode() }
        let command = center.changePlaybackPositionCommand
        targets.append((command, command.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.player?.seek(to: position) }
            return .success
        }))
    }

    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerController) -> Void) {
        targets.append((command, command.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let player = self?.player, player.phase == .playing else { return }
                #if os(tvOS)
                // The picture is gone once the home screen shows; nothing may start unseen.
                guard UIApplication.shared.applicationState != .background else { return }
                #endif
                action(player)
            }
            return .success
        }))
    }

    // MARK: AirPlay

    private func observeExternalPlayback(_ avPlayer: AVPlayer?) {
        #if os(iOS)
        #if DEBUG
        // Simulators have no AirPlay: JELLY_AIRPLAY=<name> acts as if a receiver showed the picture.
        if ProcessInfo.processInfo.environment["JELLY_AIRPLAY"] != nil {
            if avPlayer != nil { receiverChanged(true) }
            return
        }
        #endif
        externalObservation = avPlayer?.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] avPlayer, _ in
            let active = avPlayer.isExternalPlaybackActive
            Task { @MainActor in self?.receiverChanged(active) }
        }
        if avPlayer == nil { receiverChanged(false) }
        #endif
    }

    #if os(iOS)
    /// The engine opens the stream anew for the receiver, and for a moment the player reports it gone. Only when it
    /// stays away does the picture come back here – and a locked iPhone then pauses, as without AirPlay.
    private func receiverChanged(_ active: Bool) {
        routeEnds?.cancel()
        if active {
            let output = AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay || $0.portType == .HDMI }
            externalRoute = output?.portName ?? ProcessInfo.processInfo.environment["JELLY_AIRPLAY"] ?? "AirPlay"
            player?.playsOnReceiver = true
            // Otherwise Apple's player may pause itself when the iPhone is locked, as it does for a picture on its own screen.
            player?.aether?.currentAVPlayer?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            Diagnostics.log("receiver shows the picture")
        } else if externalRoute != nil {
            routeEnds = Task { [weak self] in
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(500))
                    if Task.isCancelled { return }
                    let held = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
                    if !held { break }
                }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.externalRoute = nil
                self.player?.playsOnReceiver = false
                self.player?.aether?.currentAVPlayer?.audiovisualBackgroundPlaybackPolicy = .automatic
                Diagnostics.log("receiver gone")
                if UIApplication.shared.applicationState == .background { self.player?.enterBackground() }
            }
        }
    }
    #endif
}

extension PlayerController {
    /// Play and pause from outside the app.
    func systemToggle(playing: Bool) {
        #if os(tvOS)
        guard acceptsToggle(fromSystem: true) else { return }
        #endif
        if playing { resume() } else { requestPause() }
    }
}
