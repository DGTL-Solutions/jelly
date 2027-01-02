import SwiftUI
import AVKit
import Combine
import AetherEngine

// MARK: - Picture in Picture

/// Picture in Picture around whichever pipeline plays: Apple's player layer on the native route, the engine's
/// sample-buffer layer on the software route. While the window is open the engine keeps the pipeline alive in the
/// background (`pictureInPictureActive`); on the software route it also draws the subtitles into the window.
@MainActor
final class PlayerPictureInPicture: NSObject, ObservableObject {
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    /// The window closed while the app is in the background: playback is paused and should be reported.
    var onStopInBackground: (@MainActor () -> Void)?

    /// Off while an AirPlay receiver shows the picture: then there is nothing to put into a window here.
    var isAllowed = true {
        didSet { if isAllowed != oldValue { refresh() } }
    }

    private weak var engine: AetherEngine?
    private var controller: AVPictureInPictureController?
    /// The layer the current controller is built around; a new layer (new session, other route) needs a new one.
    private var layer: CALayer?
    private var subscriptions = Set<AnyCancellable>()
    private var possibleObservation: NSKeyValueObservation?

    func bind(_ engine: AetherEngine) {
        guard isSupported else {
            Diagnostics.log("pip not supported on this device")
            return
        }
        guard self.engine !== engine else { return }
        self.engine = engine
        subscriptions.removeAll()
        engine.$videoRoute.map { _ in () }
            .merge(with: engine.$softwarePiPSource.map { _ in () }, engine.$currentAVPlayer.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &subscriptions)
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    /// The software route answers play/pause itself; the window asks again after a change from elsewhere.
    func invalidatePlaybackState() {
        guard engine?.videoRoute == .software else { return }
        controller?.invalidatePlaybackState()
    }

    func tearDown() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        engine?.pictureInPictureActive = false
        possibleObservation = nil
        controller = nil
        layer = nil
        subscriptions.removeAll()
        isActive = false
        isPossible = false
    }

    private func refresh() {
        // A running window keeps its controller; the engine hands the item over in place.
        guard let engine, !isActive else { return }
        var nextLayer: CALayer?
        var source: AVPictureInPictureController.ContentSource?
        switch engine.videoRoute {
        case _ where !isAllowed:
            break
        case .software:
            if let pipSource = engine.softwarePiPSource {
                nextLayer = pipSource.layer
                source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: pipSource.layer, playbackDelegate: self)
            }
        case .loopback, .remoteBypass:
            if let playerLayer = engine.nativePlayerLayer {
                nextLayer = playerLayer
                source = AVPictureInPictureController.ContentSource(playerLayer: playerLayer)
            }
        default:
            break
        }
        guard nextLayer !== layer else { return }
        possibleObservation = nil
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller = nil
        isPossible = false
        layer = nextLayer
        guard let source else { return }
        Diagnostics.log("pip source route=\(engine.videoRoute.rawValue)")
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        // Going home while a film plays opens the window (if the system setting allows it).
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor in self?.isPossible = possible }
        }
        self.controller = controller
    }

    private func started() {
        // Before the transition, so the engine never treats the inline layer as missing video.
        engine?.pictureInPictureActive = true
        engine?.setNativeSubtitleRendering(true)
        isActive = true
    }

    private func ended() {
        engine?.pictureInPictureActive = false
        engine?.setNativeSubtitleRendering(false)
        isActive = false
        if UIApplication.shared.applicationState == .background { onStopInBackground?() }
    }

    nonisolated private func onMain<T>(_ work: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(work) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }
}

extension PlayerPictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { started() }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { ended() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        onMain {
            Diagnostics.log("pip failed: \(error.localizedDescription)")
            ended()
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        // The player screen stays open underneath the window.
        completionHandler(true)
    }
}

extension PlayerPictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        onMain { engine?.softwarePiPSource?.setPlaying(playing) }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        onMain { engine?.softwarePiPSource?.timeRange() ?? CMTimeRange(start: .zero, duration: .zero) }
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        onMain { engine?.softwarePiPSource?.isPaused ?? true }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        onMain { engine?.softwarePiPSource?.skip(by: skipInterval.seconds) }
        completionHandler()
    }
}

// MARK: - AirPlay

/// The system's AirPlay picker, prioritising video receivers.
struct PlayerAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = .white
        view.activeTintColor = UIColor(Theme.accent)
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Orientation

/// iPhone turns to the shape of the picture – landscape for films, portrait for upright phone videos – and returns to
/// portrait afterwards. With the setting off it follows the phone. iPad keeps whatever the viewer holds.
@MainActor
enum PlayerOrientation {
    static let settingKey = "turnsForPlayback"

    /// What the player asked for last; nil while it leaves the orientation alone.
    private static var wanted: UIInterfaceOrientationMask?

    private static var turns: Bool {
        let defaults = UserDefaults.standard
        return UIDevice.current.userInterfaceIdiom == .phone && (defaults.object(forKey: settingKey) == nil || defaults.bool(forKey: settingKey))
    }

    /// Films and episodes turn right away. Any other video waits until its shape is known, so that an upright one
    /// doesn't turn the screen twice.
    static func enterPlayback(_ item: BaseItem) {
        if let video = item.mediaSources?.first?.video { return match(video) }
        if item.type == "Movie" || item.type == "Episode" { turn(to: .landscape) }
    }

    static func match(_ video: MediaStream) {
        turn(to: video.isUpright ? .portrait : .landscape)
    }

    /// Back from the background: the system shows the app the way the phone is held again.
    static func returned() {
        if turns, let wanted { request(wanted, attempt: 0) }
    }

    static func leavePlayback() {
        guard wanted != nil else { return }
        turn(to: .portrait)
        wanted = nil
    }

    private static func turn(to orientations: UIInterfaceOrientationMask) {
        guard turns, wanted != orientations else { return }
        wanted = orientations
        request(orientations, attempt: 0)
    }

    /// While the full-screen cover is still sliding in (or out), UIKit only allows the current orientation, so the
    /// request waits for the transition and tries again a few times.
    private static func request(_ orientations: UIInterfaceOrientationMask, attempt: Int) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(attempt == 0 ? 450 : 400))
            // Closed meanwhile (nil) still has to go back to portrait.
            guard (wanted ?? .portrait) == orientations else { return }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
            var top = scene.keyWindow?.rootViewController
            while let presented = top?.presentedViewController { top = presented }
            top?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations)) { error in
                Task { @MainActor in
                    if attempt < 4 {
                        request(orientations, attempt: attempt + 1)
                    } else {
                        Diagnostics.log("orientation request failed: \(error.localizedDescription)")
                    }
                }
            }
        }
    }
}
