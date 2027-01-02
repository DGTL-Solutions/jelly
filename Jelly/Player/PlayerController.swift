import SwiftUI
import Combine
import AVFoundation
import AetherEngine

/// Live numbers for the diagnostics overlay and the stall hint.
struct PlaybackStats: Equatable {
    /// Bits per second the line delivers while it delivers (the original file: bytes the engine pulls from the server;
    /// a server stream: Apple's player's own measurement).
    var throughput: Double?
    /// Bits a second of the film takes on average.
    var bitrate: Double = 0
    /// How fast the film runs.
    var speed = 1.0
    /// Bits per second the line has to deliver at this speed.
    var required: Double { bitrate * speed }
    /// Last explicit measurement of the connection.
    var capacity: Double?
    var bufferAhead: Double?
    var displayFPS: Double?
    var droppedFrames = 0
    var droppedPerMinute: Double = 0
    var stalls = 0
    var avSyncMs: Double?

    enum Verdict: Equatable { case good, tight, network, decoder }

    var verdict: Verdict {
        let available = capacity ?? throughput
        if stalls > 0, let available, available < required { return .network }
        // Faster than the screen can show, pictures are left out on purpose.
        if speed <= 1, droppedPerMinute > 30 { return .decoder }
        if stalls > 0 || (bufferAhead ?? 99) < 4 { return .tight }
        return .good
    }
}

struct TrackOption: Identifiable, Hashable {
    let id: Int
    let title: String
    var detail: String?
}

extension MediaSource {
    /// The tracks as every list in Jelly names them.
    var audioOptions: [TrackOption] {
        audioStreams.map { stream in
            let detail = [stream.languageName == nil ? nil : stream.title, TechInfo.audioFormat(stream), TechInfo.channels(stream)]
            return TrackOption(id: stream.index, title: stream.languageName ?? stream.title ?? String(localized: "Tonspur \(stream.index)"),
                               detail: detail.compactMap { $0 }.joined(separator: " · ").nonEmpty)
        }
    }

    func subtitleOptions(onServerStream: Bool = false) -> [TrackOption] {
        subtitleStreams.map { stream in
            let switches = onServerStream && stream.isImageSubtitle
            let detail = [stream.languageName == nil ? nil : stream.title,
                          stream.isForced == true ? String(localized: "Erzwungen", comment: "Forced subtitles") : nil,
                          stream.isHearingImpaired == true ? String(localized: "Für Hörgeschädigte", comment: "Subtitle search result with sound descriptions") : nil,
                          stream.isExternal == true ? String(localized: "Extern", comment: "Subtitles from a separate file") : nil,
                          stream.subtitleFormat,
                          switches ? String(localized: "Originaldatei", comment: "The original media file (not a server stream)") : nil]
            return TrackOption(id: stream.index, title: stream.languageName ?? stream.title ?? String(localized: "Untertitel \(stream.index)"),
                               detail: detail.compactMap { $0 }.joined(separator: " · ").nonEmpty)
        }
    }
}

/// One playback session: picks the stream, drives AetherEngine (Apple's player for what the Apple TV decodes – Dolby
/// Vision, HDR10+, Atmos, with the display following the content –, FFmpeg decoders for the rest) and reports to Jellyfin.
@MainActor
final class PlayerController: ObservableObject {
    enum Phase: Equatable { case preparing, playing, ended, failed(String) }

    @Published private(set) var phase = Phase.preparing
    @Published private(set) var item: BaseItem
    @Published private(set) var source: MediaSource?
    @Published private(set) var engine = PlaybackEngine.direct
    @Published private(set) var plan: PlaybackPlan?
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = true
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var audioIndex: Int?
    @Published private(set) var subtitleIndex: Int?
    @Published private(set) var nextEpisode: BaseItem?
    @Published private(set) var previousEpisode: BaseItem?
    @Published private(set) var intro: ClosedRange<Double>?
    @Published private(set) var creditsStart: Double?
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var trickplay: TrickplayInfo?
    @Published private(set) var audioDelay: Double = 0
    /// The second subtitles, above the first ones; they show only along with first ones.
    @Published private(set) var secondIndex: Int?
    /// "Was wurde gesagt?" is running, and the lines it shows.
    @Published private(set) var replay: Replay?
    @Published private var replayCues: [SubtitleCue] = []
    /// The last lines, to read again while the film goes on for the others.
    @Published private(set) var recall: [SubtitleCue]?
    /// Subtitle delays by track, so a correction stays with its file when the two trade places.
    @Published private var delays: [Int: Double] = [:]
    /// Short message shown over the video, e.g. when the pipeline changes.
    @Published var notice: String? {
        didSet { if notice == nil { showHint() } }
    }
    /// Shown on the loading screen while the connection is measured.
    @Published private(set) var status: String?
    @Published private(set) var stats = PlaybackStats()
    /// 0 = original, 1 = original without unused audio tracks, otherwise a limit in Mbit/s.
    @Published private(set) var quality = 0
    /// What reaches the screen, e.g. "Dolby Vision · Profil 7 als 8.1".
    @Published private(set) var outputVideo: String?
    /// Which of the engine's pipelines plays: Apple's player (repackaged on the Apple TV or a server stream) or software.
    @Published private(set) var route: VideoRoute = .none

    /// How far the picture has to be turned to stand upright (clockwise: 0, 90, 180 or 270).
    @Published private(set) var pictureTurn = 0

    /// Width to height of the picture as it is shown.
    var pictureAspect: CGFloat? { source?.video?.shownSize.map { $0.width / $0.height } }

    /// Opens another episode in place of this one; set by the screen that shows the player.
    var openEpisode: ((BaseItem) -> Void)?
    /// An AirPlay receiver shows the picture: the film goes on while this device is locked or shows another app.
    var playsOnReceiver = false {
        didSet { if playsOnReceiver != oldValue { subtitlesFollowPicture() } }
    }
    var inPictureInPicture = false {
        didSet { if inPictureInPicture != oldValue { subtitlesFollowPicture() } }
    }
    private var pictureIsElsewhere: Bool { playsOnReceiver || inPictureInPicture }
    /// AirPlay is on, but the software decoder's picture can't leave this device.
    private(set) var receiverGetsSoundOnly = false

    /// The engine; nil only if it couldn't be created, which `start` reports.
    private(set) var aether: AetherEngine!
    /// ASS/SSA tracks render through libass with the file's own fonts instead of the engine's plain cues.
    let assOverlay = ASSOverlayModel()

    /// The pipeline in words.
    var streamTitle: String {
        if plan?.maxBitrate != nil { return String(localized: "Apple-Player · vom Server umgerechnet", comment: "Apple-Player = Apple's AVPlayer") }
        if engine == .server { return String(localized: "Apple-Player · vom Server verpackt, Bild original") }
        switch route {
        case .loopback: return String(localized: "Apple-Player · Originaldatei, auf dem Apple TV umverpackt")
        case .software: return String(localized: "Software-Decoder · Originaldatei")
        case .remoteBypass: return String(localized: "Apple-Player · Originaldatei")
        default: return String(localized: "Originaldatei", comment: "The original media file (not a server stream)")
        }
    }

    private let client: JellyfinClient
    private let userID: String
    /// The profile that watches (`Session.key`: its server and user). What is kept for a series belongs to it alone.
    let account: String
    /// A downloaded copy on this device; then nothing but progress reports goes to the server.
    let offline: OfflineMedia?
    /// The film or series an extra was opened from, for its name and picture on screen.
    let extraOf: BaseItem?
    /// Trailers and bonus material play on their own: no group, no track rules, no intro and credits, no next episode, and
    /// the screens leave out the rating question and the lights. The server hears of them under their own number, so the
    /// film's position and watched flag are never touched.
    var isExtra: Bool { extraOf != nil || item.isExtra }
    /// The line above the title: the series of an episode, the film an extra belongs to.
    var shownParent: String? { isExtra ? extraOf?.name : item.isEpisode ? item.seriesName : nil }
    var shownTitle: String {
        if isExtra { return Extras.title(item, of: extraOf) }
        return item.isEpisode ? [item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " – ") : item.name
    }
    private var preference = EnginePreference.automatic
    private var playSessionID: String?
    private var directSessionID: String?
    private var didReportStart = false
    private var reportTask: Task<Void, Never>?
    /// The last player's goodbye to the server.
    private static var closing: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var introTask: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var thumbnails: [Int: UIImage] = [:]
    /// Subtitle files registered with the engine for the current stream, by Jellyfin stream index.
    private var externalTracks: [Int: Int] = [:]
    /// The ASS track libass draws; it keeps running across stream switches, the script doesn't depend on the stream.
    private var assTrack: Int?
    private var subtitleDownload: Task<Int?, Error>?
    /// To say once the picture runs and nothing more urgent stands there.
    private var hint: String?
    /// The picture subtitles the viewer picked, while the server's stream shows text in their place.
    private var replacedSubtitle: Int?
    /// What the viewer asked for last. The engine reports late and not at all during a jump, so this decides what follows it.
    private var wish = true
    private var wishDate = Date.distantPast
    private var seeksUnderWay = 0
    /// A stream opens, also for another audio track or quality: before it plays it stands still for a moment, and nobody
    /// paused it.
    private var opening = false
    /// Play was pressed meanwhile.
    private var playsWhenOpen = false
    /// The stream opens again after the background; until it stands, the player's own states are none of the viewer's.
    private var restoring = false
    private var wasInBackground = false
    private var lastRoute = VideoRoute.none
    /// Set while the software decoder's picture on screen is an old one, or none yet: how many it had drawn by then, and
    /// where its clock stood before the new ones came.
    private var oldPicture: (drawn: Int, clock: Double)?
    private var subtitleCatchUp: Task<Void, Never>?
    /// The track the engine's second subtitle channel was last given.
    private var loadedSecond: Int?
    /// A track borrowed from there to read what was said.
    private var readTrack: Int?
    private var reading: Task<Void, Never>?
    private var recallTask: Task<Void, Never>?
    private var loadingHint: Task<Void, Never>?
    /// Presses of "Was wurde gesagt?" that wait for one jump together.
    private var stepsBack = 0
    private var saidNothingToRead = false
    private var askedAt: Double?
    /// A track whose lines are read on once the film plays again.
    private var unread: MediaStream?
    private var sending: Task<Bool, Never>?
    /// The viewer asked what was said: an intro the jump lands in was asked for too and isn't skipped.
    func askedAfter(_ intro: ClosedRange<Double>) -> Bool { askedAt.map { $0 > intro.lowerBound } ?? false }
    /// Subtitles changed while the engine rebuilt itself for another audio track; it then brings back the earlier ones.
    private var tracksChangedMeanwhile = false
    /// The profile's subtitle language, for a track to read along with.
    private var subtitleLanguage: String?
    /// The plan before any adaptation to the connection, to return to "Original".
    private var originalPlan: PlaybackPlan?
    /// Buffering right after a jump the viewer asked for is expected, not a stall.
    private var lastSeek = Date.distantPast
    /// The jump after which the engine reported an end that wasn't one.
    private var doubtedEnd: Date?
    private var lastBytes: (bytes: Int64, time: Date)?
    /// Bytes per interval the engine pulled from the server, for the line's rate while it delivers.
    private var transfers: [(date: Date, bytes: Int64, seconds: Double)] = []
    private var droppedSamples: [(Date, Int)] = []
    private var stallHintShown = false
    private var stallTimes: [Date] = []
    private var bufferingSince: Date?
    private var stalling = false
    /// Whether the current stream has played at all; errors before that mean the file, after that the connection.
    private var streamStarted = false
    /// Where the stream that is open now began.
    private var openedAt = 0.0
    private var reconnectAttempts = 0
    private var reconnecting = false
    /// Between the decision to reconnect and the answer of that attempt.
    private var reopening = false
    private var stopped = false
    /// When the picture last ran, or the viewer moved it; nil while it never started. A player that stood paused for hours
    /// and is closed then wasn't watched at that moment.
    private(set) var lastWatched: Date?
    /// What the server knows about a download's title as far as this player can tell: its answer at the start, then what it
    /// took from here.
    private(set) var known: WatchState?
    /// A download is only reported live if the server answered at the start; otherwise `DownloadCenter` compares afterwards.
    private var reportsLive = true
    /// What the server said right after the pause began. Anything else later means that somebody went on elsewhere.
    private var agreed: WatchState?
    /// Set by the screen of a download: notes where it stands on the device itself, with or without a server.
    var onWatched: (() -> Void)?
    /// Watching together (SyncPlay, SharePlay): asked before play, pause and jumps. Looked up each time: a group may form or end
    /// while the film runs.
    private var coordinator: PlaybackCoordinator? { offline == nil && !isExtra ? PlaybackHub.shared.coordinator : nil }
    var isInGroup: Bool { coordinator != nil }
    /// The group this player has taken part in, and the only one that hears about its end.
    private weak var joinedGroup: PlaybackCoordinator?
    /// The viewer picked a quality in the panel; Jelly then never changes it on its own.
    private var qualityChosenByViewer = false
    private var adaptedDuringPlayback = false
    /// A better stream the line has carried for a while, waiting for a quiet moment: a jump, a pause or the next chapter.
    private var pendingUpgrade: (plan: PlaybackPlan, line: Double)?
    /// How long the line has to stay fast before Jelly steps back up; doubles whenever an upgrade had to be undone.
    private var upgradeWait: TimeInterval = 300
    private var upgradedDuringPlayback = false
    /// What the player received while playing, since the last stall or stream switch.
    private var lineSamples: [(date: Date, rate: Double)] = []
    /// How fast the film runs, as chosen. All times stay film times.
    @Published private(set) var speed = PlaybackSpeed.normal
    /// A finger rests on the picture: twice as fast until it lifts. Never remembered.
    @Published private(set) var hurries = false
    /// What the series begins with ("Für diese Serie merken"); nil: nothing is kept.
    @Published private(set) var rememberedSpeed: PlaybackSpeed?
    /// What the engine was told while it played; nil: it has to hear the speed again, as after a new stream.
    private var engineSpeed: PlaybackSpeed? = .normal
    private var paceGuard = PaceGuard()

    init(_ request: PlaybackRequest, client: JellyfinClient, session: Session) {
        item = request.item
        offline = request.offline
        extraOf = request.extraOf
        self.client = client
        userID = session.userID
        account = session.key
        aether = try? AetherEngine()
    }

    /// The series whose rule counts for this title; films and extras have none.
    private var ruledSeries: String? { isExtra ? nil : item.ruledSeries }
    private var rules: SeriesRules { SeriesRules(account: account) }

    /// Audio delay works where the engine holds the timestamps; a server stream belongs to Apple's player.
    var canDelayAudio: Bool { engine == .direct }

    var audioOptions: [TrackOption] {
        source?.audioOptions ?? []
    }

    var subtitleOptions: [TrackOption] {
        [TrackOption(id: -1, title: String(localized: "Aus", comment: "Subtitles off"))] + (source?.subtitleOptions(onServerStream: engine == .server) ?? [])
    }

    /// What reaches the receiver, for the info panel.
    var audioOutput: String? {
        guard let stream = source?.audioStreams.first(where: { $0.index == audioIndex }), let aether else { return nil }
        let format = TechInfo.audioFormat(stream) ?? "", channels = TechInfo.channels(stream) ?? ""
        if plan?.maxBitrate != nil { return String(localized: "AAC · vom Server umgerechnet") }
        // Stretched in time, no sound leaves the device the way it lies in the file.
        if speed != .normal, [.streamCopy, .playerManaged, .bridged].contains(aether.audioDelivery) { return nil }
        switch aether.audioDelivery {
        case .streamCopy, .playerManaged:
            return TechInfo.isAtmosPassthrough(stream) ? "Dolby Atmos (Bitstream)" : String(localized: "\(format) \(channels) · unverändert")
        case .bridged:
            return bridgeMode == .lossless ? String(localized: "Verlustfrei · PCM \(channels)")
                : String(localized: "Dolby Digital+ \(channels) · umgewandelt")
        case .decoded:
            return String(localized: "PCM \(channels) · auf dem Apple TV decodiert")
        case .droppedNoPipeline:
            return String(localized: "Diese Tonspur kann nicht wiedergegeben werden")
        default:
            return nil
        }
    }

    /// Codecs that can't travel into Apple's player as they are (TrueHD, DTS …) become lossless PCM for a receiver,
    /// Dolby Digital+ for two speakers.
    private var bridgeMode: AudioBridgeMode {
        #if os(macOS)
        // A Mac's own speakers and headphones: two channels.
        .surroundCompat
        #else
        AVAudioSession.sharedInstance().maximumOutputNumberOfChannels > 2 ? .lossless : .surroundCompat
        #endif
    }

    // MARK: Start

    /// `at` and `paused` come from watching together: everyone opens the film at the same second and waits for the others.
    func start(fromBeginning: Bool, mediaSourceID: String?, preference: EnginePreference, languages: ViewerLanguages,
               at groupStart: Double? = nil, paused: Bool = false) async {
        phase = .preparing
        self.preference = preference
        PlaybackHub.shared.player = self
        joinedGroup = coordinator
        guard aether != nil else {
            phase = .failed(String(localized: "Der Player konnte nicht gestartet werden."))
            return
        }
        bindEngine()
        do {
            let source: MediaSource
            var playSession: String?
            // Used once or not at all: whatever starts now, the last preparation has served its purpose.
            let prepared = Self.prepared
            Self.prepared = nil
            if let offline {
                source = offline.source
                // At home the server answers at once and may know a later position. On the road nothing waits for it: the
                // download plays from what this device knows.
                let server = try? await client.watchPlace(user: userID, id: item.id, version: source.id, timeout: 1).state
                known = server
                reportsLive = server != nil
                item.take(offline.latest(server, clock: ServerClock.offset(at: client.server)))
            } else {
                let info: JellyfinClient.PlaybackInfoResponse
                if let prepared, prepared.fits(.init(account: account, itemID: item.id, sourceID: mediaSourceID), shown: item) {
                    item = prepared.item
                    info = prepared.info
                } else {
                    async let fullItem = try? client.item(user: userID, id: item.id)
                    info = try await client.playbackInfo(user: userID, itemID: item.id, mediaSourceID: mediaSourceID)
                    if let full = await fullItem { item = full }
                }
                guard let found = info.mediaSources.first(where: { $0.id == mediaSourceID })
                    ?? info.mediaSources.first(where: { $0.requiresOpening != true }) ?? info.mediaSources.first
                else { throw JellyError.unsupported }
                source = found
                playSession = info.playSessionId
                // The second version of a film may have a position of its own.
                item = await client.standing(item, version: source.id, user: userID)
            }
            self.source = source

            // What the profile picked in this series, otherwise Jellyfin's default or the device's language. Read only now: another
            // device's pick may have arrived while the server answered.
            let rule = ruledSeries.flatMap { rules.rule(for: $0) }
            let choice = TrackSelection(rule, in: source, userLanguage: languages.audio)
            audioIndex = choice.audio
            var subtitleChoice = choice.subtitle
            secondIndex = choice.second
            subtitleLanguage = languages.subtitle
            if let missing = choice.hint, PlaybackHub.shared.toldMissing.insert("\(account)|\(ruledSeries ?? item.id)").inserted { hint = missing }
            chooseStartSpeed()
            #if DEBUG
            let env = ProcessInfo.processInfo.environment
            if let index = env["JELLY_SUBTITLE"].flatMap(Int.init) { subtitleChoice = index }
            if env["JELLY_SUBTITLE"] == "ass", let ass = source.subtitleStreams.first(where: \.isASS) { subtitleChoice = ass.index }
            if let index = env["JELLY_SECOND"].flatMap(Int.init) { secondIndex = index }
            #endif
            if let second = stream(secondIndex), !canRead(second) { secondIndex = nil }
            let audio = source.audioStreams.first { $0.index == audioIndex }
            let subtitle = source.subtitleStreams.first { $0.index == subtitleChoice }

            var start = fromBeginning || item.progress > 0.97 ? 0 : item.resumeSeconds
            #if DEBUG
            if let fromEnd = env["JELLY_FROM_END"].flatMap(Double.init) {
                start = max(0, Ticks.seconds(source.runTimeTicks ?? item.runTimeTicks) - fromEnd)
            }
            if let value = env["JELLY_START"].flatMap(Double.init) { start = value }
            if let value = env["JELLY_SPEED"].flatMap(Double.init).flatMap(PlaybackSpeed.init(rawValue:)) { speed = value }
            if let wait = env["JELLY_UPGRADE_WAIT"].flatMap(Double.init) { upgradeWait = wait }
            #endif
            if let groupStart { start = groupStart }
            directSessionID = playSession
            playSessionID = playSession
            var plan = PlaybackPlan.make(for: source, audio: audio)
            originalPlan = plan
            if offline == nil { plan = await adaptToConnection(plan, source: source, audio: audio) }
            #if DEBUG
            if env["JELLY_PLAN"] == "compact" { plan = .compact(audio: audio) }
            // Starts as if Jelly had lowered the quality itself, to try stepping back up on a fast line.
            if let limit = env["JELLY_LIMIT"].flatMap(Int.init) {
                plan = .limited(limit * 1_000_000)
                quality = limit
            }
            #endif
            Diagnostics.log("play \"\(item.name)\" \(source.container ?? "?") \(source.video?.codecName ?? "?")/"
                + "\(source.video?.videoRangeType ?? "?") audio=\(audio?.codecName ?? "-")/\(audio?.profile ?? "") "
                + "sub=\(subtitle?.codecName ?? "off") tracks=\(audioIndex ?? -1)/\(subtitleChoice)/\(secondIndex ?? -1) rule=\(rule?.log ?? "-") plan=\(plan.engine.rawValue) \"\(plan.reason)\"")
            duration = Ticks.seconds(source.runTimeTicks ?? item.runTimeTicks)
            position = start
            chapters = item.chapters ?? []
            trickplay = offline == nil ? Self.bestTrickplay(item.trickplay?[source.id]) : nil
            subtitleIndex = subtitle?.index
            try await open(plan, at: start, paused: paused)
            Task { await loadMarkers() }
        } catch is CancellationError {
            return
        } catch {
            Diagnostics.log("start failed \"\(item.name)\": \(error)")
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private static func bestTrickplay(_ layouts: [String: TrickplayInfo]?) -> TrickplayInfo? {
        layouts?.values.min { abs($0.width - 320) < abs($1.width - 320) }
    }

    /// Opens `newPlan` at `seconds` – the start, a quality change, a reconnect. The server only packages for the
    /// compact and limited plans; if it would re-encode without a limit, the original file plays instead.
    /// `paused` keeps a paused film paused on the new stream.
    private func open(_ newPlan: PlaybackPlan, at seconds: Double, paused: Bool = false) async throws {
        guard let source, let aether else { return }
        guard !stopped else { throw CancellationError() }
        wants(!paused)
        var plan = newPlan
        let previous = engine == .server ? playSessionID : nil
        var url = offline?.file ?? client.streamURL(itemID: item.id, source: source, playSessionID: directSessionID)
        var session = directSessionID
        if plan.engine == .server {
            do {
                let stream = try await client.remuxStream(user: userID, itemID: item.id, sourceID: source.id, audioIndex: audioIndex, plan: plan)
                url = stream.url
                session = stream.playSessionID
                Diagnostics.log("server stream reasons=\(stream.reasons.joined(separator: ",")) audio=\(plan.remuxAudio)")
            } catch {
                // Never accept re-encoded video without a limit: play the original file instead.
                Diagnostics.log("server stream refused: \(error) → original")
                plan = PlaybackPlan.make(for: source, audio: source.audioStreams.first { $0.index == audioIndex })
            }
        }
        // Closed or replaced meanwhile: nothing may start playing unseen.
        guard !stopped else { throw CancellationError() }
        self.plan = plan
        engine = plan.engine
        replacePictureSubtitles(in: source)
        pictureTurn = 0
        playSessionID = session
        stats.bitrate = plan.requiredBitrate(source: source, audio: source.audioStreams.first { $0.index == audioIndex })
        pendingUpgrade = nil
        lineSamples.removeAll()
        transfers.removeAll()
        lastBytes = nil
        externalTracks = [:]
        streamStarted = false
        openedAt = seconds
        if engineSpeed != .normal { engineSpeed = nil }
        tracksChangedMeanwhile = false
        loadedSecond = nil

        var options = LoadOptions()
        options.httpHeaders = ["Authorization": client.authorization]
        options.matchContentEnabled = DisplayCapabilities.current().matchingEnabled
        options.audioBridgeMode = bridgeMode
        options.autoplay = !paused
        options.audioDelaySeconds = audioDelay
        options.preferredDecodePath = preference == .software ? .software : .automatic
        // A server stream is HLS: straight to Apple's player, no probing as a file first.
        options.nativeRemoteHLS = plan.engine == .server
        // The original file, repackaged on the Apple TV: hand Apple's player each piece while it is still being written,
        // so a jump on a slow line (files with keyframes far apart) waits for the first fragment rather than the whole
        // piece – and AVPlayer doesn't give up after 4 s and ask again. Reading about two minutes ahead (instead of 40 s)
        // usually has the end of an intro cached before "Intro überspringen" is pressed.
        options.progressiveSegmentDelivery = true
        options.forwardBufferSegments = 30
        #if os(iOS)
        // Text subtitles travel along with the picture to AirPlay and Picture in Picture; on this screen Jelly draws them.
        options.prepareNativeSubtitles = plan.engine == .direct
        #endif
        // The engine picks the stream index Jellyfin names; a server stream carries only that one track.
        // A converted download carries only the one track it was saved with.
        let audioStream = plan.engine == .direct && offline?.keepsStreamIndexes != false
            ? source.audioStreams.first { $0.index == audioIndex }.flatMap(source.fileIndex(of:)).map(Int32.init) : nil
        _ = try await aether.load(url: url, startPosition: seconds > 1 ? seconds : nil, options: options, audioSourceStreamIndex: audioStream)
        applySpeed()
        if let previous { await client.stopEncoding(playSessionID: previous) }
        if let index = subtitleIndex { showSubtitle(index) }
        loadedSecond = nil
        followSecond()
    }

    /// Big files from a server outside the home network: measure what the line really delivers (cached for 30 min)
    /// and pick the best stream that fits, unless the viewer insists on the original.
    private func adaptToConnection(_ plan: PlaybackPlan, source: MediaSource, audio: MediaStream?) async -> PlaybackPlan {
        let policy = SlowConnectionPolicy(rawValue: UserDefaults.standard.string(forKey: "slowConnection") ?? "") ?? .adapt
        let required = plan.requiredBitrate(source: source, audio: audio)
        stats.bitrate = required
        guard required > 15_000_000, !ServerLocator.isPrivate(client.server) else { return plan }
        if NetworkProbe.recent(for: client.server) == nil { status = String(localized: "Verbindung wird geprüft …") }
        let measured: NetworkProbe.Result?
        if let recent = NetworkProbe.recent(for: client.server) {
            measured = recent
        } else {
            measured = await NetworkProbe.measure(client: client, itemID: item.id, source: source)
        }
        status = nil
        guard let measured else { return plan }
        stats.capacity = measured.throughput
        let fitted = plan.fitting(source: source, audio: audio, throughput: measured.throughput)
        guard fitted != plan else { return plan }
        if policy == .adapt { stats.bitrate = fitted.requiredBitrate(source: source, audio: audio) }
        let line = String(format: "%.0f", measured.megabits), need = String(format: "%.0f", required / 1_000_000)
        if policy == .original {
            notice = String(localized: "Deine Verbindung schafft \(line) von \(need) Mbit/s – es kann stocken")
            return plan
        }
        quality = fitted.maxBitrate.map { $0 / 1_000_000 } ?? 1
        notice = fitted.maxBitrate == nil
            ? String(localized: "Leitung: \(line) Mbit/s – Jelly lässt ungenutzte Tonspuren weg, das Bild bleibt original")
            : String(localized: "Leitung: \(line) von \(need) Mbit/s – angepasste Qualität. Original unter ↓ › Qualität",
                     comment: "↓ › Qualität: swipe down, then the Quality tab of the player panel")
        Diagnostics.log("adapt \(line)/\(need) Mbit/s → \(fitted.reason)")
        return fitted
    }

    // MARK: Engine state

    private func bindEngine() {
        guard let aether else { return }
        subscriptions.removeAll()
        aether.$playbackPhase
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.handle(phase) }
            .store(in: &subscriptions)
        aether.clock.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in self?.tick(time) }
            .store(in: &subscriptions)
        // The picture on screen, not the target of a jump: from it on the lines of a replay show and end.
        aether.clock.$sourceTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in self?.followReplay(time) }
            .store(in: &subscriptions)
        aether.$isLoadingSecondarySubtitles
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in if !loading { self?.secondArrived() } }
            .store(in: &subscriptions)
        aether.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self, value.isFinite, value > 0, abs(value - self.duration) > 1 else { return }
                self.duration = value
            }
            .store(in: &subscriptions)
        aether.$currentAVPlayer
            .map { player in
                player.map { $0.publisher(for: \.currentItem?.presentationSize).map { $0 ?? .zero }.eraseToAnyPublisher() }
                    ?? Just(CGSize.zero).eraseToAnyPublisher()
            }
            .switchToLatest()
            .merge(with: aether.$softwareDisplaySize.map { $0 ?? .zero })
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in self?.pictureArrived(size) }
            .store(in: &subscriptions)
        #if os(iOS)
        aether.$airPlayPictureStaysLocal
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] local in
                self?.receiverGetsSoundOnly = local
                // Also true for a HomePod, where sound alone is just right: say how to get the picture, change nothing.
                if local, self?.offline == nil { self?.notice = String(localized: "AirPlay überträgt hier nur den Ton. Für das Bild unter Qualität eine Grenze wählen.") }
            }
            .store(in: &subscriptions)
        #endif
        aether.$videoRoute
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] route in
                self?.route = route
                // The engine forgets it in the background, before the stream opens again.
                if route != .none { self?.lastRoute = route }
                self?.renewPausedPicture()
            }
            .store(in: &subscriptions)
        // A film opened paused (watching together) never reports "playing": its first picture ends the loading screen,
        // and a ready transport tells the group this device could start.
        aether.$hasFirstFrameReadyForDisplay.combineLatest(aether.$isSessionReady)
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] picture, ready in
                guard let self, !self.stopped, self.aether?.playbackPhase == .paused else { return }
                guard ready || picture else { return }
                if self.phase == .preparing { self.phase = .playing }
                self.tellGroupReady()
            }
            .store(in: &subscriptions)
        Publishers.CombineLatest3(aether.$videoFormat, aether.$sourceDVProfile, aether.$dolbyVisionConversion)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] format, profile, conversion in
                self?.outputVideo = Self.describe(format, profile: profile, conversion: conversion)
            }
            .store(in: &subscriptions)
    }

    /// Who turns a phone's video depends: Apple's player follows the note in the file on the Mac but not everywhere, the
    /// server turns what it encodes anew but not what it passes on. The shape of the picture that arrives tells.
    /// (Upside down, 180 degrees, has the same shape either way and is left alone.)
    private func pictureArrived(_ size: CGSize) {
        guard size.width > 0, size.height > 0, let video = source?.video, video.turn % 180 != 0 else { return }
        let turn = (size.height > size.width) == video.isUpright ? 0 : video.turn
        if turn != pictureTurn { pictureTurn = turn }
        Diagnostics.log("picture \(Int(size.width))x\(Int(size.height)) turned by \(turn)")
    }

    private static func describe(_ format: VideoFormat, profile: Int?, conversion: DolbyVisionConversion?) -> String {
        switch format {
        case .dolbyVision:
            if conversion == .profile7ToProfile81 { return String(localized: "Dolby Vision · Profil 7 als 8.1") }
            return profile.map { String(localized: "Dolby Vision · Profil \($0)") } ?? "Dolby Vision"
        case .hdr10Plus: return "HDR10+"
        case .hdr10: return "HDR10"
        case .hlg: return "HLG"
        case .sdr: return "SDR"
        }
    }

    private func handle(_ engineState: PlaybackPhase) {
        guard !stopped else { return }
        if engineState == .loading {
            opening = true
            oldPicture = (0, 0)
        }
        if restoring {
            if case .error = engineState {} else { return }
        }
        switch engineState {
        case .loading:
            isBuffering = true
        case .playing:
            // Every jump begins with the engine saying "playing" for an instant, also during a pause.
            guard wish || aether?.playbackPhase == .playing else { return }
            applySpeed()
            bringTracksBack()
            opening = false
            playsWhenOpen = false
            engineTurned(true)
            isPlaying = true
            isBuffering = false
            stalling = false
            bufferingSince = nil
            let first = !streamStarted
            streamStarted = true
            reconnectAttempts = 0
            if reconnecting {
                reconnecting = false
                notice = nil
                Diagnostics.log("reconnected at \(Int(position))s")
            }
            if phase == .preparing { phase = .playing }
            if first {
                logReady()
                showHint()
            }
            tellGroupReady()
            agreed = nil
            if didReportStart {
                Task { await report(.progress) }
            } else if wish {
                beginReporting()
            }
            if statsTask == nil { startStats() }
        case .paused:
            applySpeed()
            bringTracksBack()
            if phase == .preparing, streamStarted || aether?.hasFirstFrameReadyForDisplay == true { phase = .playing }
            let wasPlaying = isPlaying
            if !opening { engineTurned(false) }
            isPlaying = false
            isBuffering = false
            stalling = false
            if phase == .playing { tellGroupReady() }
            if wasPlaying, !wish { Task { await reportPause() } }
            if playsWhenOpen, wish { play() } else { renewPausedPicture() }
        case .seeking:
            isBuffering = true
        case .rebuffering, .stalled:
            isPlaying = wish
            isBuffering = true
            if bufferingSince == nil { bufferingSince = Date() }
            // A stall is buffering the viewer didn't ask for: not at the start, not right after a jump, not during a pause.
            if !stalling, wish, phase == .playing, streamStarted, Date().timeIntervalSince(lastSeek) > 4 {
                stalling = true
                recordStall()
                coordinator?.playerIsBuffering(self)
            }
        case .ended:
            // Very rarely the engine takes a jump into the middle for the end of the film: open the same second again, once.
            if let plan, lastSeek != doubtedEnd, Date().timeIntervalSince(lastSeek) < 4, duration - position > 30 {
                doubtedEnd = lastSeek
                Diagnostics.log("false end at \(Int(position))s of \(Int(duration))s")
                return reload(plan, at: position, paused: !wish)
            }
            isPlaying = false
            isBuffering = false
            // Over as soon as it began, far from its end: a broken file, not a film that was watched.
            guard streamStarted, duration - position < 30 || position - openedAt > 5 else {
                phase = .failed(String(localized: "Die Datei konnte nicht geöffnet werden."))
                return
            }
            phase = .ended
        case .error(let message):
            let kind = aether?.errorInfo.map { "\($0.kind)" } ?? "?"
            Diagnostics.log("player error \(kind) at \(Int(position))s started=\(streamStarted): \(message)")
            // The attempt under way hears of this itself.
            if reopening { return }
            if streamStarted || reconnecting {
                // It played before, so the file is fine: the connection dropped.
                Task { await reconnect() }
            } else if engine == .server, let originalPlan {
                // Apple's player refused the server's package, or it never arrived: the original file instead.
                notice = nil
                quality = 0
                Task { try? await open(originalPlan, at: position, paused: !wish) }
            } else {
                // It had played before this attempt, so it isn't the file.
                phase = .failed(reconnectAttempts > 0 ? String(localized: "Die Verbindung zum Server ist abgebrochen.")
                    : String(localized: "Die Datei konnte nicht geöffnet werden."))
            }
        case .idle:
            break
        }
    }

    private func logReady() {
        guard let aether else { return }
        Diagnostics.log("ready route=\(aether.videoRoute.rawValue) video=\(outputVideo ?? "?") decoder=\(aether.activeVideoDecoder ?? "?") "
            + "audio=\(aether.activeAudioDecoder ?? "?") delivery=\(aether.audioDelivery.rawValue) "
            + "outChannels=\(Self.outputChannels)")
    }

    private static var outputChannels: Int {
        #if os(macOS)
        2
        #else
        AVAudioSession.sharedInstance().outputNumberOfChannels
        #endif
    }

    private func tick(_ current: Double) {
        // Another audio track opens the stream again, and for a moment the engine's clock stands at zero.
        guard current.isFinite, !stopped, !restoring, current > 0 || (streamStarted && position < 1) else { return }
        // A new chapter is a scene change: the least noticeable moment for the short reload of an upgrade.
        if pendingUpgrade != nil, isPlaying, current > position, current - position < 2,
           chapters.contains(where: { $0.start > 1 && $0.start > position && $0.start <= current }) {
            upgrade(at: current, moment: "chapter")
        }
        if abs(current - position) >= 0.5 {
            position = current
            if isPlaying { lastWatched = Date() }
        }
        checkPicture()
        if !nextPrepared, nextEpisode != nil, duration > 0,
           current > (creditsStart ?? duration) - 45 || duration - current < 120 {
            prepareNextEpisode()
        }
    }

    // MARK: Quality

    var qualityOptions: [TrackOption] {
        guard let source, offline == nil else { return [] }
        let audio = source.audioStreams.first { $0.index == audioIndex }
        let original = Double(source.bitrate ?? 0) / 1_000_000
        var options = [TrackOption(id: 0, title: String(localized: "Original", comment: "Quality: the original file"),
                                   detail: original > 0 ? String(localized: "\(original, specifier: "%.0f") Mbit/s · Datei unverändert") : nil)]
        if let compact = PlaybackPlan.compactBitrate(source: source, audio: audio), Double(compact) / 1_000_000 < original - 2 {
            let rate = Double(compact) / 1_000_000
            let detail = String(localized: "\(rate, specifier: "%.0f") Mbit/s · verlustfrei, der Server lässt ungenutzte Spuren weg")
            options.append(TrackOption(id: 1, title: String(localized: "Original, nur gewählte Tonspur"), detail: detail))
        }
        for limit in [40, 30, 20, 15, 10, 6] where Double(limit) < original || (receiverGetsSoundOnly && limit == 20) {
            options.append(TrackOption(id: limit, title: String(localized: "Höchstens \(limit) Mbit/s"),
                                       detail: String(localized: "Der Server rechnet das Bild herunter")))
        }
        return options
    }

    func selectQuality(_ id: Int) {
        guard id != quality, let source, let base = originalPlan else { return }
        let audio = source.audioStreams.first { $0.index == audioIndex }
        let plan: PlaybackPlan = id == 0 ? base : id == 1 ? .compact(audio: audio) : .limited(id * 1_000_000)
        quality = id
        qualityChosenByViewer = true
        reload(plan, at: currentTime, paused: !wish)
    }

    /// The engine's own clock, read directly; `position` follows it at half-second steps.
    private var currentTime: Double {
        let time = aether?.clock.currentTime ?? position
        return time.isFinite && time > 1 ? time : position
    }

    private func reload(_ plan: PlaybackPlan, at seconds: Double, paused: Bool) {
        Diagnostics.log("reload at \(Int(seconds))s → \(plan.engine.rawValue) \"\(plan.reason)\"")
        Task {
            do { try await open(plan, at: seconds, paused: paused) } catch is CancellationError {} catch {
                Diagnostics.log("reload failed: \(error)")
                await reconnect()
            }
        }
    }

    // MARK: Transport

    func togglePlayPause() {
        guard let aether else { return }
        if restoring { return wants(!wish) }
        if plays {
            if coordinator?.viewerWantsPause(self) == true { return }
            wants(false)
            aether.pause()
            if pendingUpgrade != nil { upgradeWhilePaused() }
        } else {
            if coordinator?.viewerWantsPlay(self) == true { return }
            wants(true)
            play()
        }
    }

    /// While a stream is still opening (another audio track, another quality), the engine would start its clock at zero and
    /// not show a picture. Then the film goes on as soon as the stream stands.
    private func play() {
        guard let aether else { return }
        playsWhenOpen = aether.playbackPhase == .loading
        if !playsWhenOpen { aether.play() }
    }

    /// During a jump and while a stream opens, the engine's own state says nothing yet.
    private var plays: Bool { seeksUnderWay > 0 || aether?.playbackPhase == .loading ? wish : isPlaying }

    private func wants(_ playing: Bool) {
        wish = playing
        wishDate = Date()
    }

    /// The system and the Picture in Picture window act on the engine directly. Right after a wish from here, its report
    /// may still be the one from before.
    private func engineTurned(_ playing: Bool) {
        if seeksUnderWay == 0, Date().timeIntervalSince(wishDate) > 1 { wish = playing }
    }

    /// Pause from a remote or the system. Right after a jump the player may count as paused already although it is about to
    /// play on, so the wish always reaches the engine.
    func requestPause() {
        if restoring { return wants(false) }
        if plays { togglePlayPause() } else { pause() }
    }

    /// Play from the lock screen, Control Center or a remote: after a long pause in the background the picture was
    /// released, so the stream opens again at the same second.
    func resume() {
        guard !stopped, let aether else { return }
        if restoring { return wants(true) }
        guard !plays else { return }
        guard aether.needsForegroundVideoRestore else { return togglePlayPause() }
        Task { await restore(playing: true) }
    }

    #if os(tvOS)
    private var lastToggle: (date: Date, fromSystem: Bool)?

    /// The remote's play button may arrive twice, as a press and as a system command; the second is ignored.
    func acceptsToggle(fromSystem: Bool) -> Bool {
        if let last = lastToggle, last.fromSystem != fromSystem, Date().timeIntervalSince(last.date) < 0.4 { return false }
        lastToggle = (Date(), fromSystem)
        return true
    }
    #endif

    func playNextEpisode() {
        if let nextEpisode { switchTo(nextEpisode) }
    }

    /// The first episode has none before it; then the button starts it over.
    func playPreviousEpisode() {
        if let previousEpisode { switchTo(previousEpisode) } else { seek(to: 0) }
    }

    private func switchTo(_ episode: BaseItem) {
        guard !stopped, let openEpisode else { return }
        Diagnostics.log("episode → \(episode.episodeLabel ?? episode.name)")
        #if os(iOS)
        // Between two episodes nothing plays: without this a locked iPhone would put Jelly to sleep right there.
        let app = UIApplication.shared
        var assertion = UIBackgroundTaskIdentifier.invalid
        let end = { if assertion != .invalid { app.endBackgroundTask(assertion); assertion = .invalid } }
        assertion = app.beginBackgroundTask(withName: "Jelly.nextEpisode", expirationHandler: end)
        Task { try? await Task.sleep(for: .seconds(25)); end() }
        #endif
        // Closed first, so the server hears the end of this one before the start of the next.
        stop()
        openEpisode(episode)
    }

    func pause() {
        wants(false)
        aether?.pause()
    }

    private func tellGroupReady() {
        guard let coordinator else { return }
        joinedGroup = coordinator
        coordinator.playerIsReady(self)
    }

    // The group's commands: these act on the engine directly.

    func groupPlay() {
        followGroup()
        wants(true)
        play()
    }

    func groupPause(at seconds: Double? = nil) {
        followGroup()
        wants(false)
        // The server answers every jump during a pause with another pause; the new picture may just be drawing.
        if !restoring { aether?.pause() }
        if let seconds, abs(seconds - currentTime) > 1 { Task { await groupSeek(to: seconds) } }
    }

    func groupSeek(to seconds: Double) async {
        followGroup()
        let target = max(0, duration > 0 ? min(seconds, duration - 2) : seconds)
        position = target
        lastSeek = Date()
        agreed = nil
        seeksUnderWay += 1
        await aether?.seek(to: target)
        seeksUnderWay -= 1
        oldPicture = (aether?.softwareHostFramesEnqueued ?? 0, softwareClock)
        catchUpSubtitle()
        // A jump while the film runs is a short pause too until everyone is ready; only a real one needs the picture drawn.
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            // The clock lands a little beside the target, so "the same" means within a second.
            if !wish, seeksUnderWay == 0, abs(position - target) < 1 { await showPausedPicture() }
        }
    }

    /// The engine's clock at this instant, for comparing with the group.
    var exactPosition: Double { currentTime }

    /// `resume` also ends a pause: the viewer confirmed the new position with a click.
    func seek(to seconds: Double, resume: Bool = false) {
        let target = max(0, duration > 0 ? min(seconds, duration - 2) : seconds)
        let resumes = resume && !isPlaying
        let groupSeeks = coordinator?.viewerWantsSeek(self, to: target) == true
        let groupPlays = resumes && coordinator?.viewerWantsPlay(self) == true
        if groupSeeks { return }
        position = target
        lastSeek = Date()
        lastWatched = lastSeek
        agreed = nil
        // A jump buffers anyway, so a better stream that is waiting costs nothing extra here.
        if pendingUpgrade != nil {
            upgrade(at: target, moment: "jump", paused: !(wish || resumes))
            return
        }
        if resumes, !groupPlays { wants(true) }
        seeksUnderWay += 1
        Task {
            await aether?.seek(to: target)
            seeksUnderWay -= 1
            oldPicture = (aether?.softwareHostFramesEnqueued ?? 0, softwareClock)
            catchUpSubtitle()
            // A remote shows the new position right away, also while paused.
            if !stopped, !isPlaying {
                // Moved by hand after this player had fallen silent: it is in use again.
                if statsTask != nil, !didReportStart { beginReporting() } else { await reportPause() }
            }
            guard !stopped, seeksUnderWay == 0 else { return }
            guard wish else { return await showPausedPicture() }
            if !restoring { play() }
        }
    }

    /// Back from the Picture in Picture window while paused: its last picture still carries the subtitles drawn for the window.
    func redrawPausedPicture() {
        guard !wish, !stopped, lastRoute == .software else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !wish, !stopped, !restoring else { return }
            await redraw()
        }
    }

    /// The same second once more. The jump clears the pictures that are drawn already and only wait for their turn.
    private func redraw() async {
        position = currentTime
        await aether?.seek(to: position)
        await showPausedPicture()
    }

    /// The engine reports the time four times a second; this is the instant.
    private var softwareClock: Double { aether?.softwarePresentationTimebase.map { CMTimebaseGetTime($0).seconds } ?? 0 }

    /// A new picture is on screen once the clock has moved on behind it: the engine holds the clock until it has a few.
    private func checkPicture() {
        guard let old = oldPicture, let aether else { return }
        if aether.softwareHostFramesEnqueued < old.drawn + 2 || old.clock == 0 {
            oldPicture?.clock = softwareClock
        } else if softwareClock > old.clock + 0.1 {
            oldPicture = nil
        }
    }

    /// The film stands, but its picture is still the old one: paused right after a jump, before a new one was drawn, or a
    /// stream that opened during the pause (another audio track or quality).
    private func renewPausedPicture() {
        guard oldPicture != nil, !wish, seeksUnderWay == 0, !restoring, lastRoute == .software, aether?.playbackPhase == .paused else { return }
        if abs(currentTime - position) < 1 { position = currentTime }
        Task { await showPausedPicture() }
    }

    /// The software decoder only draws while it runs: after a jump during a pause it plays silently up to the new
    /// picture and stops there. Further jumps meanwhile move `position`, and it goes on from there.
    private func showPausedPicture() async {
        guard let aether, !restoring, !stopped, !wish, phase == .playing, engine == .direct, lastRoute == .software,
              !aether.needsForegroundVideoRestore else { return }
        #if !os(macOS)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        restoring = true
        let volume = aether.volume
        aether.volume = 0
        var target: Double
        repeat {
            while aether.playbackPhase == .loading, !stopped, !wish { try? await Task.sleep(for: .milliseconds(40)) }
            target = position
            oldPicture = (aether.softwareHostFramesEnqueued, softwareClock)
            play()
            for _ in 0..<200 where !stopped && !wish && position == target && oldPicture != nil {
                try? await Task.sleep(for: .milliseconds(40))
                checkPicture()
            }
            guard !stopped else { return }
            if !wish {
                aether.pause()
                // Back by the moment it ran; the picture stays.
                if position == target { await aether.seek(to: target) }
            }
            while seeksUnderWay > 0, !stopped { try? await Task.sleep(for: .milliseconds(40)) }
        } while position != target && !stopped && !wish
        guard !stopped else { return }
        aether.volume = volume
        if wish { play() } else {
            aether.pause()
            oldPicture = nil
        }
        restoring = false
        handle(aether.playbackPhase)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        openEpisode = nil
        onWatched = nil
        joinedGroup?.playerClosed(self)
        if PlaybackHub.shared.player === self { PlaybackHub.shared.player = nil }
        statsTask?.cancel()
        introTask?.cancel()
        prepareTask?.cancel()
        subtitleCatchUp?.cancel()
        reading?.cancel()
        recallTask?.cancel()
        loadingHint?.cancel()
        replay = nil
        recall = nil
        position = currentTime
        assOverlay.stop()
        aether?.stop()
        endReporting()
        if engine == .server, let session = playSessionID {
            let client = client, before = Self.closing
            Self.closing = Task.detached {
                await before?.value
                await client.stopEncoding(playSessionID: session)
            }
        }
        subscriptions.removeAll()
    }

    // MARK: Interruptions

    /// The TV button or the Apple TV going to sleep: pause and end the session on the server exactly where the film stands.
    /// "Weiterschauen" is right then even if tvOS ends the app later, and the server doesn't end the silent session itself
    /// after a while, which would bring this position back over a newer one from another device.
    func enterBackground() {
        guard phase == .playing, !stopped, !playsOnReceiver else { return }
        if !restoring { position = currentTime }
        wants(false)
        aether?.pause()
        wasInBackground = true
        Diagnostics.log("background at \(Int(position))s")
        onWatched?()
        endReporting()
        #if !os(macOS)
        // The last message still gets out before the app is put to sleep.
        let app = UIApplication.shared, sent = Self.closing
        var assertion = UIBackgroundTaskIdentifier.invalid
        let end = { if assertion != .invalid { app.endBackgroundTask(assertion); assertion = .invalid } }
        assertion = app.beginBackgroundTask(withName: "Jelly.position", expirationHandler: end)
        Task { await sent?.value; end() }
        #endif
    }

    /// Back from the home screen: tvOS released the picture meanwhile, so the stream reopens at the same second, paused.
    func enterForeground() {
        guard let aether, phase == .playing, !stopped else { return }
        defer { wasInBackground = false }
        guard aether.needsForegroundVideoRestore else {
            if !isPlaying {
                position = currentTime
                // The software decoder may have lost its last picture meanwhile; the same second again brings it back.
                if wasInBackground, route == .software { Task { await redraw() } }
            }
            return
        }
        Diagnostics.log("foreground restore at \(Int(position))s")
        Task { await restore(playing: false) }
    }

    /// Opens the stream again after the system released it in the background.
    private func restore(playing: Bool) async {
        guard let aether, let plan, !restoring else { return }
        let seconds = position
        restoring = true
        wants(playing)
        defer { restoring = false }
        do {
            // The software decoder shows its first picture only once it runs, so it starts silently and stops right there.
            let volume = aether.volume, peeks = engine == .direct && lastRoute == .software && !playing
            if peeks { aether.volume = 0 }
            defer { if peeks { aether.volume = volume } }
            if engine == .server {
                try await open(plan, at: seconds, paused: !playing)
            } else {
                try await aether.reloadAtCurrentPosition { $0.autoplay = playing || peeks }
            }
            if peeks {
                for _ in 0..<60 where !stopped && !(aether.playbackPhase == .playing && aether.hasFirstFrameReadyForDisplay) {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try? await Task.sleep(for: .milliseconds(150))
                guard !stopped else { return }
                if !wish {
                    aether.pause()
                    await aether.seek(to: seconds)
                    oldPicture = nil
                }
            }
        } catch {
            guard !stopped, !(error is CancellationError) else { return }
            Diagnostics.log("restore failed: \(error)")
            try? await open(plan, at: seconds, paused: !wish)
        }
        guard !stopped else { return }
        // What the viewer pressed meanwhile counts.
        if wish { aether.play() } else {
            aether.pause()
            position = seconds
        }
        restoring = false
        handle(aether.playbackPhase)
    }

    /// A dropped connection mid-film: open the same stream again at the same second, up to three times
    /// with growing pauses, before showing an error.
    private func reconnect() async {
        guard !stopped, !reopening, let plan else { return }
        guard reconnectAttempts < 3 else {
            reconnecting = false
            Diagnostics.log("reconnect gave up at \(Int(position))s")
            phase = .failed(String(localized: "Die Verbindung zum Server ist abgebrochen."))
            return
        }
        reconnectAttempts += 1
        reconnecting = true
        reopening = true
        notice = String(localized: "Verbindung unterbrochen – Jelly verbindet neu …")
        Diagnostics.log("reconnect #\(reconnectAttempts) at \(Int(position))s")
        try? await Task.sleep(for: .seconds(Double(1 << reconnectAttempts)))
        guard !stopped else { return }
        do {
            try await open(plan, at: position, paused: !wish)
            reopening = false
        } catch {
            Diagnostics.log("reconnect #\(reconnectAttempts) failed: \(error)")
            reopening = false
            await reconnect()
        }
    }

    private var hangs: [Date] = []

    /// Buffering that doesn't end: a slower line gets a fitting quality, otherwise the stream is opened again.
    private func recoverFromHang(at place: Double? = nil) async {
        guard !reconnecting, !stopped else { return }
        bufferingSince = nil
        Diagnostics.log("hang at \(Int(position))s")
        // Stuck again and again although every way out was tried: the line can't carry even the smallest stream.
        hangs.append(Date())
        hangs.removeAll { Date().timeIntervalSince($0) > 240 }
        if hangs.count > 3, let line = stats.throughput {
            hangs.removeAll()
            Diagnostics.log("gave up: line too slow")
            aether?.pause()
            phase = .failed(String(localized: "Netzwerk zu langsam: \(max(1, line / 1_000_000), specifier: "%.0f") von \(stats.required / 1_000_000, specifier: "%.0f") Mbit/s"))
            return
        }
        if pace > .normal {
            // Should normal speed not help either, the rest follows in twenty seconds.
            slowDown()
            bufferingSince = Date()
            return
        }
        if await adaptDuringPlayback(at: place) { return }
        if let place { position = place }
        await reconnect()
    }

    private var adaptsToConnection: Bool {
        offline == nil && (SlowConnectionPolicy(rawValue: UserDefaults.standard.string(forKey: "slowConnection") ?? "") ?? .adapt) == .adapt
    }

    /// The line got slower during the film (e.g. busy evenings): pick the best stream that fits now – only with
    /// "anpassen" and only if the viewer hasn't chosen a quality; again only after Jelly stepped back up in between.
    /// While stalling the engine downloads as fast as it can, so its own rate shows what the line manages.
    private func adaptDuringPlayback(at place: Double? = nil) async -> Bool {
        guard adaptsToConnection, !qualityChosenByViewer, !adaptedDuringPlayback, let source, let current = plan,
              let base = originalPlan, let line = stats.throughput, line > 0 else { return false }
        let audio = source.audioStreams.first { $0.index == audioIndex }
        let fitted = base.fitting(source: source, audio: audio, throughput: line)
        guard fitted.requiredBitrate(source: source, audio: audio) < current.requiredBitrate(source: source, audio: audio) * 0.9
        else { return false }
        adaptedDuringPlayback = true
        // The last upgrade came too early: wait twice as long before the next one.
        if upgradedDuringPlayback { upgradeWait *= 2 }
        stallHintShown = true
        stats.capacity = line
        quality = fitted.maxBitrate.map { $0 / 1_000_000 } ?? 1
        notice = String(localized:
            "Leitung gerade bei \(line / 1_000_000, specifier: "%.0f") Mbit/s – Jelly schaltet auf angepasste Qualität. Original unter ↓ › Qualität",
            comment: "↓ › Qualität: swipe down, then the Quality tab of the player panel")
        Diagnostics.log(String(format: "adapt during playback at %.0fs: line %.1f Mbit → %@", position, line / 1_000_000, fitted.reason))
        // The next film starts with the line as it is now instead of an older, faster measurement.
        NetworkProbe.remember(throughput: line, for: client.server)
        reload(fitted, at: place ?? currentTime, paused: !wish)
        return true
    }

    /// The line has carried clearly more than the reduced stream for `upgradeWait` without a stall: keep the better
    /// stream ready for the next quiet moment. Only for reductions Jelly made itself, and not in the last ten minutes,
    /// where a reload costs more than it brings. The slowest second of the window decides, so a brief peak doesn't count.
    private func checkForUpgrade(_ now: Date) {
        guard pendingUpgrade == nil, let current = plan, let limit = current.maxBitrate, adaptsToConnection, !qualityChosenByViewer,
              phase == .playing, !reconnecting, let source, let base = originalPlan, duration - position > 600,
              let first = lineSamples.first, now.timeIntervalSince(first.date) >= upgradeWait - 5,
              let line = lineSamples.map(\.rate).min() else { return }
        let audio = source.audioStreams.first { $0.index == audioIndex }
        let better = base.fitting(source: source, audio: audio, throughput: line / max(1, speed.rawValue))
        guard better != current, better.requiredBitrate(source: source, audio: audio) >= Double(limit) * 1.5 else { return }
        pendingUpgrade = (better, line)
        NetworkProbe.remember(throughput: line, for: client.server)
        Diagnostics.log(String(format: "upgrade ready at %.0fs: line %.1f Mbit for %.0f s → %@", position, line / 1_000_000,
                               upgradeWait, better.reason))
    }

    /// Returns to the better stream at `seconds`. The short reload happens at a moment the viewer chose (jump, pause)
    /// or at a scene change, never in the middle of a scene.
    private func upgrade(at seconds: Double, moment: String, paused: Bool = false) {
        guard let (better, line) = pendingUpgrade, let base = originalPlan else { return }
        pendingUpgrade = nil
        upgradedDuringPlayback = true
        // Should the line drop again, Jelly may step down again.
        adaptedDuringPlayback = false
        stallTimes.removeAll()
        stats.capacity = line
        quality = better.maxBitrate.map { $0 / 1_000_000 } ?? (better == base ? 0 : 1)
        notice = better.maxBitrate.map {
            String(localized: "Leitung wieder bei \(line / 1_000_000, specifier: "%.0f") Mbit/s – bessere Qualität (bis \($0 / 1_000_000) Mbit/s)")
        } ?? String(localized: "Leitung wieder bei \(line / 1_000_000, specifier: "%.0f") Mbit/s – zurück zur Originalqualität")
        Diagnostics.log(String(format: "upgrade at %.0fs (%@): line %.1f Mbit → %@", seconds, moment, line / 1_000_000, better.reason))
        reload(better, at: seconds, paused: paused)
    }

    /// The viewer paused: if the film stays paused for a moment, switch to the better stream meanwhile.
    private func upgradeWhilePaused() {
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard pendingUpgrade != nil, !stopped, !isPlaying, phase == .playing, UIApplication.shared.applicationState == .active
            else { return }
            upgrade(at: currentTime, moment: "pause", paused: true)
        }
    }

    // MARK: Speed

    /// The speed right now.
    var pace: PlaybackSpeed { hurries ? .double : speed }
    /// A choice belongs to the series, or to this one title.
    private var speedOwner: String { "\(account)|\(ruledSeries ?? item.id)" }
    var canRememberSpeed: Bool { ruledSeries != nil && !isInGroup }

    /// Series that run at normal speed on this device although another one is kept for them: it couldn't keep up last time.
    private static let tooFastKey = "seriesTooFast"
    private var isTooFastHere: Bool {
        get { (UserDefaults.standard.stringArray(forKey: Self.tooFastKey) ?? []).contains(speedOwner) }
        set {
            let others = (UserDefaults.standard.stringArray(forKey: Self.tooFastKey) ?? []).filter { $0 != speedOwner }
            UserDefaults.standard.set(newValue ? others.suffix(99) + [speedOwner] : others, forKey: Self.tooFastKey)
        }
    }

    private func chooseStartSpeed() {
        let hub = PlaybackHub.shared
        if isInGroup || hub.chosenSpeed?.owner != speedOwner { hub.chosenSpeed = nil }
        rememberedSpeed = ruledSeries.flatMap { rules.speed(of: $0) }.flatMap(PlaybackSpeed.init(rawValue:))
        speed = .atStart(together: isInGroup, chosen: hub.chosenSpeed?.speed, remembered: isTooFastHere ? nil : rememberedSpeed)
    }

    func setSpeed(_ speed: PlaybackSpeed) {
        guard phase == .playing, !isInGroup else { return }
        if let series = ruledSeries, rememberedSpeed != nil {
            // Also for the speed that is marked already: Jelly itself may have gone back to normal.
            isTooFastHere = false
            if rememberedSpeed != speed {
                rememberedSpeed = speed
                rules.setSpeed(speed.rawValue, of: series)
            }
        }
        guard speed != self.speed else { return }
        change(to: speed)
        // A remote on another device measures from here on.
        if isPlaying { Task { await report(.progress) } }
    }

    func rememberSpeed(_ on: Bool) {
        guard let series = ruledSeries else { return }
        isTooFastHere = false
        rememberedSpeed = on ? speed : nil
        rules.setSpeed(rememberedSpeed?.rawValue, of: series)
    }

    /// The Mac's menu and keys: no panel is open, so the result shows briefly over the picture.
    func announceSpeed(_ speed: PlaybackSpeed) {
        guard phase == .playing else { return }
        setSpeed(speed)
        notice = isInGroup ? speedNote : String(localized: "Geschwindigkeit: \(self.speed.title)", comment: "Shown briefly after a key press; a speed such as 1,5× or Normal")
    }

    func hurry(_ on: Bool) {
        guard on != hurries, !on || (phase == .playing && isPlaying && !isBuffering && speed < .double && !isInGroup) else { return }
        hurries = on
        applySpeed()
    }

    private func change(to speed: PlaybackSpeed) {
        self.speed = speed
        PlaybackHub.shared.chosenSpeed = (speedOwner, speed)
        // A faster film needs a better line: what it has proven so far doesn't count for the new speed.
        pendingUpgrade = nil
        lineSamples.removeAll()
        stallTimes.removeAll()
        Diagnostics.log("speed \(speed.rawValue) at \(Int(position))s")
        applySpeed()
    }

    /// Only while the film plays or rests: during a load or a jump the engine would take a speed for "play" and start a
    /// paused film. `handle` asks again once it has settled.
    private func applySpeed() {
        guard let aether, !stopped, pace != engineSpeed, aether.state == .playing || aether.state == .paused else { return }
        // Told during a pause, the engine keeps it for the next play. A server stream also counts as paused for a moment while it
        // opens, although Apple's player already starts at normal speed: so once it plays, it is told again.
        engineSpeed = aether.state == .playing ? pace : nil
        paceGuard = PaceGuard()
        droppedSamples.removeAll()
        aether.setRate(Float(pace.rawValue))
    }

    /// The film doesn't get ahead this fast: back to normal, also for the next episode. What the series keeps stays.
    private func slowDown() {
        if hurries { return hurry(false) }
        change(to: .normal)
        // An AirPlay receiver says nothing about this device.
        if rememberedSpeed != nil, !playsOnReceiver { isTooFastHere = true }
        notice = String(localized: "So schnell kommt das Bild nicht nach. Jelly spielt wieder in normaler Geschwindigkeit.")
    }

    /// Before a group moves this film, and once a second in case one has formed around it.
    private func followGroup() {
        guard pace != .normal else { return }
        hurries = false
        change(to: .normal)
        PlaybackHub.shared.chosenSpeed = nil
        notice = speedNote
    }

    /// Once a second.
    private func checkPace(_ now: Date) {
        if isInGroup {
            followGroup()
        } else if speed > .normal, !hurries, isPlaying, !isBuffering, streamStarted, let aether, now.timeIntervalSince(lastSeek) > 4 {
            if paceGuard.isBehind(position: aether.clock.currentTime, speed: speed, at: now) { slowDown() }
        } else {
            paceGuard = PaceGuard()
        }
    }

    /// How long the choice holds, for the panel.
    var speedNote: String {
        if isInGroup {
            return String(localized: "Beim gemeinsamen Schauen läuft alles in normaler Geschwindigkeit, damit alle dasselbe sehen.")
        }
        guard ruledSeries != nil else { return String(localized: "Gilt, bis du den Player schließt.", comment: "Under the playback speeds of a film") }
        guard let kept = rememberedSpeed else {
            return String(localized: "Gilt auch für die nächsten Folgen, bis du den Player schließt.", comment: "Under the playback speeds of an episode")
        }
        if kept == .normal { return String(localized: "Diese Serie startet immer in normaler Geschwindigkeit.") }
        return isTooFastHere
            ? String(localized: "Für diese Serie ist \(kept.short) gemerkt. Hier startet sie in normaler Geschwindigkeit, weil das Bild nicht nachkam.",
                     comment: "A speed such as 1,5× is kept for the series, but this device was too slow for it")
            : String(localized: "Diese Serie startet immer mit \(kept.short).", comment: "A speed such as 1,5×")
    }

    // MARK: Scrubbing thumbnails

    /// Thumbnail from Jellyfin's trickplay tiles (server setting "Trickplay-Bilder extrahieren").
    func thumbnail(at seconds: Double) async -> UIImage? {
        guard let info = trickplay, let source, info.interval > 0, info.thumbnailCount > 0 else { return nil }
        let index = min(info.thumbnailCount - 1, max(0, Int(seconds * 1000) / info.interval))
        if let cached = thumbnails[index] { return cached }
        let perTile = info.tileWidth * info.tileHeight
        let url = client.url("Videos/\(item.id)/Trickplay/\(info.width)/\(index / perTile).jpg", query: ["mediaSourceId": source.id])
        guard let tile = await ImagePipeline.shared.image(url, authorization: client.authorization)?.pixels else { return nil }
        let cell = index % perTile
        let scale = CGFloat(tile.width) / CGFloat(info.width * info.tileWidth)
        let frame = CGRect(x: CGFloat(cell % info.tileWidth * info.width) * scale, y: CGFloat(cell / info.tileWidth * info.height) * scale,
                           width: CGFloat(info.width) * scale, height: CGFloat(info.height) * scale)
        guard let cropped = tile.cropping(to: frame) else { return nil }
        let image = UIImage(pixels: cropped)
        thumbnails[index] = image
        return image
    }

    // MARK: Tracks

    /// The engine numbers tracks the way the file does; failing that, the n-th track of the kind.
    private func engineTrack(for stream: MediaStream, in tracks: [TrackInfo], among streams: [MediaStream]) -> Int? {
        let embedded = tracks.filter { !$0.isExternal }
        if let index = source?.fileIndex(of: stream), embedded.contains(where: { $0.id == index }) { return index }
        guard let order = streams.filter({ $0.isExternal != true }).firstIndex(where: { $0.index == stream.index }),
              order < embedded.count else { return nil }
        return embedded[order].id
    }

    func selectAudio(_ index: Int) {
        remember(audio: index)
        guard index != audioIndex, let source, let aether, let stream = source.audioStreams.first(where: { $0.index == index }) else { return }
        audioIndex = index
        if engine == .server, var next = plan {
            // The server's package carries one audio track, so switching asks for a new package at the same second.
            if next.maxBitrate == nil { next = .compact(audio: stream) }
            reload(next, at: currentTime, paused: !wish)
        } else if let id = engineTrack(for: stream, in: aether.audioTracks, among: source.audioStreams) {
            aether.selectAudioTrack(index: id)
        }
        Task { await report(.progress) }
    }

    func selectSubtitle(_ index: Int) {
        endReplay()
        // The second track moves down: the two trade places, unless the first one is a picture.
        let trades = index == secondIndex
        if trades { secondIndex = canSwap ? subtitleIndex : nil }
        remember(subtitle: index, second: trades ? secondIndex ?? -1 : nil)
        replacedSubtitle = nil
        subtitleIndex = index >= 0 ? index : nil
        Task { await report(.progress) }
        guard index >= 0, engine == .server, let base = originalPlan,
              source?.subtitleStreams.first(where: { $0.index == index })?.isImageSubtitle == true else {
            showSubtitle(index)
            followSecond()
            return
        }
        // Picture subtitles exist only in the original file, not in the server's package.
        notice = String(localized: "Für diese Untertitel spielt Jelly die Originaldatei")
        qualityChosenByViewer = true
        quality = 0
        reload(base, at: currentTime, paused: !wish)
    }

    /// Shows a subtitle track on the current stream: ASS through libass, everything else through the engine's cues –
    /// embedded tracks straight from the file, sidecar files (and every text track of a server stream) from Jellyfin.
    private func showSubtitle(_ index: Int) {
        guard let aether else { return }
        noteTrackChange()
        aether.clearSubtitle()
        let stream = index >= 0 ? source?.subtitleStreams.first(where: { $0.index == index }) : nil
        if let stream, stream.isASS, assTrack == stream.index, assOverlay.isActive { return }
        assOverlay.stop()
        assTrack = nil
        defer { if pictureIsElsewhere { subtitlesFollowPicture() } }
        guard let stream, !(engine == .server && stream.isImageSubtitle) else { return }
        if stream.isASS {
            assTrack = stream.index
            Task { await startASS(stream) }
        } else if let id = engineID(of: stream) {
            aether.selectSubtitleTrack(index: id)
        }
    }

    /// The engine's number for a track on the current stream; separate files are registered on first use.
    private func engineID(of stream: MediaStream) -> Int? {
        guard let source, let aether else { return nil }
        guard isSeparateFile(stream) else {
            let id = engineTrack(for: stream, in: aether.subtitleTracks, among: source.subtitleStreams)
            if id == nil { Diagnostics.log("subtitle \(stream.index) not found among \(aether.subtitleTracks.map(\.id))") }
            return id
        }
        if let id = externalTracks[stream.index] { return id }
        let track = aether.addExternalSubtitleTrack(ExternalSubtitleTrack(
            url: offline?.subtitles[stream.index] ?? client.subtitleURL(itemID: item.id, sourceID: source.id, stream: stream),
            name: stream.label,
            language: stream.languageCode, isForced: stream.isForced ?? false))
        externalTracks[stream.index] = track.id
        return track.id
    }

    /// Picture subtitles exist only in the original file. The server's stream shows text of the same language and kind instead;
    /// without any Jelly says so. Back on the original the viewer's own pick returns.
    private func replacePictureSubtitles(in source: MediaSource) {
        if engine == .direct, let own = replacedSubtitle {
            subtitleIndex = own
            replacedSubtitle = nil
        }
        guard engine == .server, let shown = source.subtitleStreams.first(where: { $0.index == subtitleIndex }), shown.isImageSubtitle else { return }
        if let text = TrackChoice(shown, among: source.subtitleStreams).match(in: source.subtitleStreams.filter { !$0.isImageSubtitle }) {
            replacedSubtitle = shown.index
            subtitleIndex = text.index
        } else {
            hint = String(localized: "Diese Untertitel gibt es nur in der Originaldatei. Wähle dafür unter Qualität „Original“.", comment: "Picture subtitles can't be part of a converted stream")
        }
    }

    private func showHint() {
        guard notice == nil, phase == .playing, streamStarted, let hint else { return }
        self.hint = nil
        notice = hint
    }

    /// After a jump the engine reads subtitles from the key frame before the new position on. A line that began even earlier
    /// reaches it only once it has gone past that line. So with none on screen a moment later, the track is chosen again:
    /// then the engine goes through everything it has by now.
    private func catchUpSubtitle() {
        subtitleCatchUp?.cancel()
        subtitleCatchUp = Task {
            for seconds in [1.5, 3] {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, !stopped, !pictureIsElsewhere, let aether else { return }
                @MainActor func isEmpty(_ cues: [SubtitleCue], _ delay: Double) -> Bool {
                    let time = aether.clock.sourceTime - delay
                    return !cues.contains { $0.startTime <= time && time < $0.endTime }
                }
                var chosen = false
                if let track = aether.activeSubtitleTrackIndex, track < AetherEngine.externalSubtitleTrackIDBase,
                   isEmpty(aether.subtitleCues, subtitleDelay) {
                    aether.selectSubtitleTrack(index: track)
                    chosen = true
                }
                if showsSecond, readTrack == nil, loadedSecond == secondIndex, let second = stream(secondIndex), !isSeparateFile(second),
                   isEmpty(aether.secondarySubtitleCues, secondDelay) {
                    loadedSecond = nil
                    followSecond()
                    chosen = true
                }
                guard chosen else { return }
                // A running film has reached the next line by the second try.
                if wish { return }
            }
        }
    }

    /// Jelly draws subtitles on its own screen only. On a receiver and in Picture in Picture Apple's player shows them,
    /// styled ones as plain text.
    private func subtitlesFollowPicture() {
        guard let aether else { return }
        let stream = source?.subtitleStreams.first { $0.index == subtitleIndex }
        if let stream, stream.isASS, engine == .direct {
            if pictureIsElsewhere, let id = engineTrack(for: stream, in: aether.subtitleTracks, among: source?.subtitleStreams ?? []) {
                aether.selectSubtitleTrack(index: id)
            } else if !pictureIsElsewhere {
                aether.clearSubtitle()
            }
        }
        aether.setNativeSubtitleRendering(pictureIsElsewhere)
        if playsOnReceiver, stream != nil, engine == .server {
            notice = String(localized: "Untertitel überträgt AirPlay nur bei der Originaldatei. Wähle unter Qualität „Original“.")
        }
    }

    // MARK: Second subtitles

    private func stream(_ index: Int?) -> MediaStream? {
        index.flatMap { index in source?.subtitleStreams.first { $0.index == index } }
    }

    /// A subtitle file of its own; on a server stream every text track is one, sent by Jellyfin.
    private func isSeparateFile(_ stream: MediaStream) -> Bool { stream.isExternal == true || engine == .server }

    /// Can be shown right now: of a download only what was saved, on a server stream only text.
    private func canRead(_ stream: MediaStream) -> Bool {
        if let offline { return !isSeparateFile(stream) || offline.subtitles[stream.index] != nil }
        return engine == .direct || !stream.isImageSubtitle
    }

    /// Above only text: picture subtitles stay where the disc put them, and that is below.
    var secondOptions: [TrackOption] {
        guard let source else { return [] }
        let fitting = Set(source.subtitleStreams.filter { !$0.isImageSubtitle && canRead($0) && $0.index != subtitleIndex }.map(\.index))
        return [TrackOption(id: -1, title: String(localized: "Aus", comment: "Subtitles off"))]
            + source.subtitleOptions().filter { fitting.contains($0.id) }
    }

    var hasPictureSubtitles: Bool { source?.subtitleStreams.contains(where: \.isImageSubtitle) == true }
    var offersSecond: Bool { subtitleIndex != nil && secondOptions.count > 1 }
    /// (On a server's stream a text may stand in for the first track that is already the second one.)
    var showsSecond: Bool { subtitleIndex != nil && secondIndex != nil && secondIndex != subtitleIndex }
    var canSwap: Bool { showsSecond && stream(subtitleIndex).map { !$0.isImageSubtitle && canRead($0) } == true }
    /// Apple's player takes only the first subtitles along to AirPlay and Picture in Picture; the software decoder's window gets both.
    var secondStaysHere: Bool { showsSecond && route != .software }

    /// -1 turns the second subtitles off.
    func selectSecond(_ index: Int) {
        endReplay()
        secondIndex = index >= 0 ? index : nil
        remember(second: index)
        followSecond()
    }

    func swapSubtitles() {
        if canSwap, let secondIndex { selectSubtitle(secondIndex) }
    }

    /// What the overlay draws besides the first subtitles, or in their place.
    var extraSubtitles: ExtraSubtitles {
        if let replay { return replay.landed ? .instead(replayCues.filter { $0.startTime < replay.mark }) : .none }
        // The card with the last lines takes the same place.
        guard recall == nil, readTrack == nil, showsSecond, let index = secondIndex, index == loadedSecond else { return .none }
        return .above(delay: delay(of: index), script: stream(index)?.isASS == true)
    }

    /// Gives the engine's second channel to whoever needs it: the track being read, else the second subtitles. The only
    /// place that touches it.
    private func followSecond() {
        guard let aether, !stopped else { return }
        let wanted = readTrack ?? (showsSecond ? secondIndex : nil)
        guard wanted != loadedSecond else { return }
        noteTrackChange()
        loadingHint?.cancel()
        // No longer needed but still on its way: it may arrive, so the server finishes preparing it for the next time.
        if wanted == nil, aether.isLoadingSecondarySubtitles { return }
        guard let stream = stream(wanted), canRead(stream), let id = engineID(of: stream) else {
            loadedSecond = nil
            return aether.clearSecondarySubtitle()
        }
        loadedSecond = stream.index
        if isSeparateFile(stream) { loadingHint = slowLoadingHint() }
        aether.selectSecondarySubtitleTrack(index: id)
    }

    /// A separate file arrived, or didn't.
    private func secondArrived() {
        loadingHint?.cancel()
        guard let aether, !stopped, aether.playbackPhase != .loading, let stream = stream(loadedSecond) else { return }
        if isSeparateFile(stream), aether.secondarySubtitleCues.isEmpty {
            notice = String(localized: "Untertitel konnten nicht geladen werden")
        }
        followSecond()
    }

    private func noteTrackChange() {
        if streamStarted, aether?.playbackPhase == .loading { tracksChangedMeanwhile = true }
    }

    /// The engine's rebuild for another audio track ends with the subtitles it began with; what was chosen since counts.
    private func bringTracksBack() {
        guard tracksChangedMeanwhile, aether?.playbackPhase != .loading else { return }
        tracksChangedMeanwhile = false
        showSubtitle(subtitleIndex ?? -1)
        loadedSecond = nil
        aether?.clearSecondarySubtitle()
        followSecond()
    }

    // MARK: "Was wurde gesagt?"

    /// The picture is where Jelly can't draw. (With the software decoder it is the engine that draws in the window.)
    private var isBeyondOverlay: Bool { pictureIsElsewhere && route != .software }

    /// Chosen is not enough: pictures don't come along on a server's stream, and separate files not to a receiver.
    private func isVisible(_ stream: MediaStream) -> Bool { canRead(stream) && (!isBeyondOverlay || !isSeparateFile(stream)) }

    /// The track on screen that shows all of what is said.
    private var shownDialogue: MediaStream? {
        if let first = stream(subtitleIndex), first.role.isDialogue, isVisible(first) { return first }
        guard showsSecond, !isBeyondOverlay, secondIndex == loadedSecond, let second = stream(secondIndex), second.role.isDialogue else { return nil }
        return second
    }

    /// Back to the start of the sentence about ten seconds ago, with subtitles until this point is reached again. In a group,
    /// where a jump would move others, the last lines are shown here to read.
    func whatWasSaid() {
        guard phase == .playing, !stopped, let aether else { return }
        if isInGroup {
            endReplay()
            return readLastLines()
        }
        askedAt = position
        // The stream is opening or a paused picture is being drawn: just one more step.
        guard !restoring, aether.playbackPhase != .loading else { return seek(to: position - 10) }
        let now = aether.clock.sourceTime
        if replay != nil || shownDialogue == nil {
            if isBeyondOverlay {
                sayOnce(String(localized: "Über AirPlay und als Bild-in-Bild springt Jelly nur zurück, ohne Untertitel einzublenden."))
            } else if let track = trackToRead() {
                if replay == nil {
                    replayCues = []
                    replay = Replay(mark: now)
                }
                Diagnostics.log("replay at \(Int(now))s track=\(track.index) \(track.codecName)")
                read(track)
            } else {
                sayOnce(String(localized: "Für diesen Titel gibt es keine passenden Untertitel. Jelly springt nur zurück."))
            }
        }
        jumpBack(from: now)
    }

    private func sayOnce(_ text: String) {
        guard !saidNothingToRead else { return }
        saidNothingToRead = true
        notice = text
    }

    /// `here`: only text this device can read without asking the server for anything new. In a group everybody streams from it.
    private func trackToRead(here: Bool = false) -> MediaStream? {
        guard let source else { return nil }
        let viewer = [subtitleLanguage, Locale.preferredLanguages.first].compactMap(MediaStream.languageCode(of:))
        let streams = source.subtitleStreams.filter { canRead($0) && (!here || !$0.isImageSubtitle && !isSeparateFile($0)) }
        // A styled script on screen keeps its lines to itself; the engine reads the same track as plain text.
        if here, let shown = shownDialogue, streams.contains(shown) { return shown }
        return MediaStream.toReadAlong(streams, spoken: source.audioStreams.first { $0.index == audioIndex }?.languageCode, preferred: viewer)
    }

    /// Fast presses add up to one jump.
    private func jumpBack(from now: Double) {
        let film = seeksUnderWay > 0 ? position : currentTime
        stepsBack += 1
        guard stepsBack == 1 else { return }
        Task {
            // A track inside the film has its lines within a moment; a separate file isn't waited for.
            for _ in 0..<15 where readTrack != nil && replayCues.isEmpty && aether?.isLoadingSecondarySubtitles == false {
                try? await Task.sleep(for: .milliseconds(20))
                keepLines()
            }
            let steps = stepsBack
            stepsBack = 0
            guard phase == .playing, !stopped, !isInGroup else { return }
            let lines = Self.lines(replay == nil ? shownCues : replayCues)
            // While paused the picture should carry the line, so it lands just inside it.
            let target = (0..<steps).reduce(now) { from, _ in SpokenLine.jumpBack(from: from, in: lines, lead: wish ? 0.4 : -0.1) }
            seek(to: film - (now - target))
        }
    }

    /// Borrows the engine's second channel until the lines up to the mark are known, and keeps copies of them. Given back early,
    /// its second connection to the server doesn't run for longer than it has to.
    private func read(_ track: MediaStream) {
        reading?.cancel()
        unread = nil
        readTrack = track.index
        followSecond()
        reading = Task {
            var landed: Date?, chosenAgain = false, stood = 0
            while !Task.isCancelled, !stopped, let replay, let track = stream(readTrack), canRead(track) {
                keepLines()
                // During a pause no new lines arrive: the channel goes back, what is known stays.
                stood = wish ? 0 : stood + 1
                if stood > 50, replay.landed { unread = track; break }
                // While the film is paused no clock says that the new picture is there.
                if let aether { followReplay(aether.clock.sourceTime) }
                if replay.landed, seeksUnderWay == 0, let aether, aether.playbackPhase != .loading, loadedSecond == track.index {
                    let now = aether.clock.sourceTime, since = landed ?? Date()
                    landed = since
                    if isSeparateFile(track) {
                        if !aether.isLoadingSecondarySubtitles { break }
                    } else if !chosenAgain, Date().timeIntervalSince(since) > 1 {
                        // As in `catchUpSubtitle`: a line that began before the key frame only comes this way.
                        chosenAgain = true
                        if !replayCues.contains(where: { $0.startTime <= now && now < $0.endTime }) {
                            loadedSecond = nil
                            followSecond()
                        }
                    } else if Date().timeIntervalSince(since) > 2.5, !track.isImageSubtitle, !inPictureInPicture,
                              replayCues.contains(where: { $0.startTime >= replay.mark }) {
                        // (Pictures come one by one, and the Picture in Picture window draws from the channel itself.)
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, !stopped else { return }
            Diagnostics.log("replay knows \(replayCues.count) lines at \(Int(aether?.clock.sourceTime ?? 0))s")
            readTrack = nil
            followSecond()
        }
    }

    /// The same line comes again with a new number after every jump; what it said last counts, pictures learn their end late.
    private func keepLines() {
        guard replay != nil, let readTrack, readTrack == loadedSecond, let aether else { return }
        let fresh = plainCues(aether.secondarySubtitleCues, of: readTrack)
        guard !fresh.isEmpty else { return }
        func isSame(_ a: SubtitleCue, _ b: SubtitleCue) -> Bool { abs(a.startTime - b.startTime) < 0.05 && a.text == b.text }
        let kept = replayCues.filter { old in !fresh.contains { isSame($0, old) } }
        let all = (kept + fresh).sorted { ($0.startTime, $0.id) < ($1.startTime, $1.id) }
        if all.map(\.id) != replayCues.map(\.id) || all.map(\.endTime) != replayCues.map(\.endTime) { replayCues = all }
    }

    /// Copies with the track's delay added; of a styled script only what is said.
    private func plainCues(_ cues: [SubtitleCue], of index: Int) -> [SubtitleCue] {
        let delay = delay(of: index), script = stream(index)?.isASS == true
        return (script ? cues.filter(\.isSpoken) : cues).map {
            SubtitleCue(id: $0.id, startTime: $0.startTime + delay, endTime: $0.endTime + delay, body: $0.body, placement: script ? nil : $0.placement)
        }
    }

    /// The lines of the subtitles on screen, as far as the engine knows them.
    private var shownCues: [SubtitleCue] {
        guard let aether, let shown = shownDialogue else { return [] }
        // libass keeps the lines of a styled script to itself; the second subtitles know where the sentences begin too.
        let knows = shown.index == subtitleIndex && !shown.isASS ? shown : showsSecond && secondIndex == loadedSecond ? stream(secondIndex) : nil
        guard let knows, knows.role.isDialogue else { return [] }
        return plainCues(knows.index == subtitleIndex ? aether.subtitleCues : aether.secondarySubtitleCues, of: knows.index)
    }

    private static func lines(_ cues: [SubtitleCue]) -> [SpokenLine] {
        cues.map { SpokenLine(id: $0.id, start: $0.startTime, end: $0.endTime, text: $0.text) }
    }

    private func followReplay(_ time: Double) {
        // A stream that is just opening starts counting at zero, and the software decoder's clock is at the target before its picture.
        guard var next = replay, time > 0, !stopped, aether?.playbackPhase != .loading else { return }
        if !next.landed, seeksUnderWay > 0 || (route == .software && oldPicture != nil) { return }
        if wish, let track = unread { read(track) }
        let over = next.follow(time) { Self.lines(replayCues) }
        // While a paused picture is drawn silently the clock runs ahead a little; that ends nothing.
        if over, !restoring { return endReplay() }
        if next != replay { replay = next }
    }

    private func endReplay() {
        guard let replay else { return }
        Diagnostics.log("replay over at \(Int(aether?.clock.sourceTime ?? 0))s of \(Int(replay.mark))s")
        self.replay = nil
        replayCues = []
        reading?.cancel()
        readTrack = nil
        followSecond()
    }

    /// The last lines to read here, while the film goes on for everybody. Nothing is fetched from the server for it.
    private func readLastLines() {
        guard let aether, !restoring, aether.playbackPhase != .loading else { return }
        recallTask?.cancel()
        let now = aether.clock.sourceTime
        let shown = shownDialogue.flatMap { $0.isImageSubtitle || $0.isASS && $0.index == subtitleIndex ? nil : $0 }
        readTrack = nil
        if shown == nil {
            guard let track = trackToRead(here: true) else {
                followSecond()
                notice = String(localized: "Für diesen Titel gibt es keine Untertitel zum Nachlesen.")
                return
            }
            readTrack = track.index
            followSecond()
        }
        recallTask = Task {
            @MainActor func known() -> [SubtitleCue] {
                guard let readTrack else { return shownCues }
                return readTrack == loadedSecond ? plainCues(aether.secondarySubtitleCues, of: readTrack) : []
            }
            for _ in 0..<5 where shown == nil && known().isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            guard !stopped else { return }
            let cues = known(), lines = SpokenLine.recent(before: now, in: Self.lines(cues))
            // Given back at once: its second connection must not slow this device down, or the group waits for it.
            readTrack = nil
            followSecond()
            recall = lines.isEmpty ? nil : lines.compactMap { line in cues.first { $0.id == line.id } }
            guard !lines.isEmpty else {
                notice = String(localized: "In den letzten Sekunden wurde nichts gesagt.")
                return
            }
            notice = nil
            try? await Task.sleep(for: .seconds(SpokenLine.readingTime(lines)))
            if !Task.isCancelled { recall = nil }
        }
    }

    func endRecall() {
        recallTask?.cancel()
        recall = nil
    }

    // MARK: Subtitles from the internet

    /// Another version of a title is an item of its own on the server.
    func findSubtitles(language: String) async throws -> [RemoteSubtitle] {
        try await client.remoteSubtitles(itemID: source?.id ?? item.id, language: language)
    }

    /// Has the server fetch the subtitles, waits until they belong to the title and shows them, without interrupting
    /// the picture. False if the server hasn't listed them after half a minute. Cancelled by the viewer, the subtitles
    /// still arrive on the server: the tracks are brought up to date then, but nothing is switched on.
    func addSubtitle(_ subtitle: RemoteSubtitle) async throws -> Bool {
        let earlier = subtitleDownload
        let download = Task {
            _ = try? await earlier?.value
            return try await fetchSubtitle(subtitle)
        }
        subtitleDownload = download
        guard let added = try await download.value else { return false }
        if !Task.isCancelled { selectSubtitle(added) }
        return true
    }

    /// The number of the new track, once the server lists it.
    private func fetchSubtitle(_ subtitle: RemoteSubtitle) async throws -> Int? {
        guard let before = source else { return nil }
        try await client.addRemoteSubtitle(subtitle.id, itemID: before.id)
        for _ in 0..<20 {
            try await Task.sleep(for: .seconds(1.5))
            guard !stopped, let info = try? await client.playbackInfo(user: userID, itemID: item.id, mediaSourceID: before.id),
                  let fresh = info.mediaSources.first(where: { $0.id == before.id }),
                  let added = fresh.addedSubtitle(since: before) else { continue }
            // One more file moves the numbers of all tracks, so those in use are looked up again.
            audioIndex = fresh.index(of: audioIndex, in: before) ?? audioIndex
            subtitleIndex = fresh.index(of: subtitleIndex, in: before)
            replacedSubtitle = fresh.index(of: replacedSubtitle, in: before)
            secondIndex = fresh.index(of: secondIndex, in: before)
            loadedSecond = fresh.index(of: loadedSecond, in: before)
            readTrack = fresh.index(of: readTrack, in: before)
            delays = delays.reduce(into: [:]) { moved, entry in
                if let index = fresh.index(of: entry.key, in: before) { moved[index] = entry.value }
            }
            assTrack = fresh.index(of: assTrack, in: before)
            externalTracks = externalTracks.reduce(into: [:]) { moved, track in
                if let index = fresh.index(of: track.key, in: before) { moved[index] = track.value }
            }
            source = fresh
            return added.index
        }
        return nil
    }

    func setAudioDelay(_ seconds: Double) {
        audioDelay = max(-2, min(2, (seconds * 20).rounded() / 20))
        aether?.setAudioDelay(audioDelay)
    }

    var subtitleDelay: Double { delay(of: subtitleIndex) }
    var secondDelay: Double { delay(of: secondIndex) }
    private func delay(of index: Int?) -> Double { index.flatMap { delays[$0] } ?? 0 }

    func setSubtitleDelay(_ seconds: Double) { setDelay(seconds, of: subtitleIndex) }
    func setSecondDelay(_ seconds: Double) { setDelay(seconds, of: secondIndex) }

    private func setDelay(_ seconds: Double, of index: Int?) {
        guard let index else { return }
        delays[index] = (seconds * 10).rounded() / 10
        assOverlay.delay = subtitleDelay
    }

    /// Loads the full ASS script plus the fonts embedded in the file, then hands both to libass.
    private func startASS(_ stream: MediaStream) async {
        guard let source else { return }
        func fetch(_ url: URL) async -> Data? {
            if url.isFileURL { return try? Data(contentsOf: url) }
            var request = URLRequest(url: url, timeoutInterval: 120)
            request.setValue(client.authorization, forHTTPHeaderField: "Authorization")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        }
        let hint = slowLoadingHint()
        defer { hint.cancel() }
        let scriptURL: URL? = if let offline { offline.subtitles[stream.index] }
            else { client.subtitleURL(itemID: item.id, sourceID: source.id, stream: stream) }
        guard let scriptURL, let script = await fetch(scriptURL) else {
            notice = String(localized: "Untertitel konnten nicht geladen werden")
            return
        }
        var fonts: [(name: String, data: Data)] = []
        for font in offline?.fonts ?? [] {
            if let data = await fetch(font) { fonts.append((font.lastPathComponent, data)) }
        }
        for attachment in (source.mediaAttachments ?? []).filter(\.isFont) where offline == nil {
            if let data = await fetch(client.url("Videos/\(item.id)/\(source.id)/Attachments/\(attachment.index)")) {
                fonts.append((attachment.fileName ?? "font\(attachment.index)", data))
            }
        }
        guard !stopped, subtitleIndex == stream.index else { return }
        let video = source.video?.shownSize ?? CGSize(width: 1920, height: 1080)
        // The source time of the frame on screen, the axis ASS events are timed on.
        assOverlay.clock = { [weak self] in self?.aether?.clock.sourceTime ?? 0 }
        assOverlay.delay = subtitleDelay
        assOverlay.start(script: script, fonts: fonts, video: video, screen: UIScreen.main.bounds.size, scale: UIScreen.main.scale)
        Diagnostics.log("ass track \(stream.index) bytes=\(script.count) fonts=\(fonts.count) active=\(assOverlay.isActive)")
    }

    /// What the viewer picked, by its number in the running title: -1 is "off", nil leaves a part alone. Kept for the series and for
    /// this profile only. Nothing Jelly switches by itself comes through here.
    private func remember(audio: Int? = nil, subtitle: Int? = nil, second: Int? = nil) {
        guard let series = ruledSeries, let source else { return }
        rules.change(series) { rule in
            if let choice = audio.flatMap(source.choice(audio:)) { rule.audio = choice }
            if let choice = subtitle.flatMap(source.choice(subtitle:)) { rule.subtitle = choice }
            if let choice = second.flatMap(source.choice(subtitle:)) { rule.secondSubtitle = choice.role == .off ? nil : choice }
        }
    }

    /// The server extracts embedded subtitles from the whole file the first time, which can take a while.
    private func slowLoadingHint() -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.notice = String(localized: "Untertitel werden vorbereitet – beim ersten Mal kann das etwas dauern")
        }
    }

    // MARK: Intro, credits, next episode

    private func loadMarkers() async {
        guard !isExtra else { return }
        if let offline {
            // Saved with the download: no server needed for "Intro überspringen" and "Nächste Folge".
            nextEpisode = offline.nextEpisode
            previousEpisode = offline.previousEpisode
            // With a connection the episode that really comes next, downloaded or not. Nobody waits for that.
            if let seriesID = item.seriesId, item.isEpisode {
                Task { [weak self] in
                    guard let self, let neighbours = try? await client.neighbours(user: userID, seriesID: seriesID, of: item.id), !stopped else { return }
                    previousEpisode = neighbours.previous ?? previousEpisode
                    nextEpisode = neighbours.next ?? nextEpisode
                }
            }
            intro = offline.intro
            creditsStart = offline.creditsStart
        } else if let seriesID = item.seriesId, item.isEpisode {
            let neighbours = try? await client.neighbours(user: userID, seriesID: seriesID, of: item.id)
            previousEpisode = neighbours?.previous
            nextEpisode = neighbours?.next
        }
        let segments = offline == nil ? await client.mediaSegments(itemID: item.id) : []
        if let introSegment = segments.first(where: { $0.type == "Intro" && $0.endTicks > $0.startTicks }) {
            intro = Ticks.seconds(introSegment.startTicks)...Ticks.seconds(introSegment.endTicks)
        }
        if let outro = segments.first(where: { $0.type == "Outro" }) {
            creditsStart = Ticks.seconds(outro.startTicks)
        }
        // Without the Intro Skipper plugin, chapters named "Intro" or "Credits" do the same job.
        let sorted = chapters.sorted { $0.startPositionTicks < $1.startPositionTicks }
        let runtime = max(duration, item.runtimeSeconds)
        if intro == nil, let index = sorted.firstIndex(where: \.isIntro), index + 1 < sorted.count, sorted[index].start < runtime * 0.3 {
            intro = sorted[index].start...sorted[index + 1].start
        }
        if creditsStart == nil, let credits = sorted.last(where: \.isCredits), duration > 0, credits.start > duration * 0.7 {
            creditsStart = credits.start
        }
        // Otherwise Jelly finds intro and credits itself by comparing the sound with neighbouring episodes – also more
        // exact than chapters.
        let findsIntro = offline == nil && !segments.contains { $0.type == "Intro" }
        let findsCredits = offline == nil && !segments.contains { $0.type == "Outro" }
        if item.isEpisode, findsIntro || findsCredits {
            introTask = Task { await findMarkers(intro: findsIntro, credits: findsCredits) }
        }
    }

    /// Stored results apply at once; a first analysis waits until playback has settled. Then the next episode's intro is
    /// prepared, so it's known from its first second, and finally this episode's credits, so "Nächste Folge" appears
    /// when they begin instead of at the very end.
    /// Episodes that sound alike all through would otherwise be skipped as a whole.
    private func takeIntro(_ found: ClosedRange<Double>) {
        if found.upperBound - found.lowerBound < max(duration, item.runtimeSeconds) * 0.35 { intro = found }
    }

    private func findMarkers(intro findsIntro: Bool, credits findsCredits: Bool) async {
        let finder = IntroFinder.shared
        if findsIntro {
            if let known = await finder.known(item.id, .intro) {
                if let known { takeIntro(known) }
            } else {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                if let found = await finder.find(.intro, for: item, client: client, user: userID) { takeIntro(found) }
            }
            if !Task.isCancelled, let next = nextEpisode, await finder.known(next.id, .intro) == nil {
                _ = await finder.find(.intro, for: next, client: client, user: userID)
            }
        }
        guard findsCredits, !Task.isCancelled, nextEpisode != nil else { return }
        let credits = await finder.find(.credits, for: item, client: client, user: userID)
        // Chapters may have filled the gap meanwhile; the sound comparison wins, it marks where the credits really start.
        // Episodes that sound alike all through would otherwise "end" in the middle.
        if let credits, credits.lowerBound > max(position, duration * 0.7) { creditsStart = credits.lowerBound }
    }

    /// The next episode's details and stream info, fetched while the credits run. One place is enough: only one follows.
    private static var prepared: PreparedEpisode?
    private var nextPrepared = false
    private var prepareTask: Task<Void, Never>?

    /// The profile changed: what was fetched for the last one is nobody's any more.
    static func forgetPrepared() {
        prepared = nil
        AetherEngine.discardPrewarmedSources()
    }

    /// Fetches what the next episode needs to start – and measures the line if the file is big and the last
    /// measurement is old, while this one still has buffer to spare – so it starts right away.
    func prepareNextEpisode() {
        guard let next = nextEpisode, !nextPrepared, offline == nil else { return }
        nextPrepared = true
        let client = client, user = userID, spare = stats.bufferAhead ?? 0
        // Only where this episode plays the original file: then the next one will too.
        let original = plan?.engine == .direct && quality == 0
        // It opens without a version picked, so that is what is fetched.
        let key = PreparedEpisode.Key(account: account, itemID: next.id)
        prepareTask = Task { [weak self] in
            async let full = try? client.item(user: user, id: next.id)
            guard let info = try? await client.playbackInfo(user: user, itemID: next.id), let item = await full else { return }
            // Closed or replaced meanwhile: an answer that comes now is nobody's.
            guard !Task.isCancelled, self?.stopped == false, PlaybackHub.shared.player === self else { return }
            Self.prepared = PreparedEpisode(key: key, item: item, info: info)
            Diagnostics.log("prepared next \"\(item.name)\"")
            // The first megabytes of the next episode, fetched while the credits run: it starts without waiting for them.
            if original, let source = info.mediaSources.first(where: { $0.requiresOpening != true }) ?? info.mediaSources.first {
                let url = client.streamURL(itemID: next.id, source: source, playSessionID: info.playSessionId)
                let report = await AetherEngine.prewarm(url: url, httpHeaders: ["Authorization": client.authorization])
                Diagnostics.log("prewarmed next: \(report)")
            }
            // Not while the next one already loads.
            guard !Task.isCancelled else { return }
            if let source = info.mediaSources.first, Double(source.bitrate ?? 0) > 15_000_000, !ServerLocator.isPrivate(client.server),
               NetworkProbe.recent(for: client.server) == nil, spare > 15 {
                _ = await NetworkProbe.measure(client: client, itemID: next.id, source: source)
            }
        }
    }

    // MARK: Live statistics

    private func startStats() {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.sampleStats()
            }
        }
    }

    private func sampleStats() {
        guard let aether, !stopped else { return }
        var next = stats
        let now = Date()
        let telemetry = aether.diagnostics.liveTelemetry
        if route == .remoteBypass {
            // A server stream: Apple's player measures the line itself.
            if let mbps = telemetry?.networkThroughputMbps { next.throughput = mbps * 1_000_000 }
        } else if let bytes = telemetry?.demuxerBytesFetched {
            // The original file: what the engine pulls from the server, over the seconds it actually received data.
            // It reads ahead in bursts and rests while the buffer is full, so a plain average would understate the line.
            if let last = lastBytes, bytes >= last.bytes {
                transfers.append((now, bytes - last.bytes, now.timeIntervalSince(last.time)))
            }
            lastBytes = (bytes, now)
            transfers.removeAll { now.timeIntervalSince($0.date) > 10 }
            let active = transfers.filter { $0.bytes > 0 }
            let seconds = active.reduce(0) { $0 + $1.seconds }
            if seconds > 0.5 { next.throughput = Double(active.reduce(0) { $0 + $1.bytes }) * 8 / seconds }
        }
        next.displayFPS = telemetry?.observedFps
        if let dropped = telemetry?.droppedFrameCount { next.droppedFrames = dropped }
        next.avSyncMs = telemetry?.avSyncGapMs
        next.bufferAhead = telemetry?.forwardBufferSeconds ?? max(0, aether.clock.bufferedPosition - aether.clock.currentTime)
        droppedSamples.append((now, next.droppedFrames))
        droppedSamples.removeAll { now.timeIntervalSince($0.0) > 60 }
        if let first = droppedSamples.first, now.timeIntervalSince(first.0) > 5 {
            next.droppedPerMinute = Double(next.droppedFrames - first.1) * 60 / now.timeIntervalSince(first.0)
        }
        next.speed = pace.rawValue
        if next != stats { stats = next }
        checkPace(now)
        if isPlaying, !isBuffering, streamStarted, let rate = next.throughput, rate > 0 { lineSamples.append((now, rate)) }
        lineSamples.removeAll { now.timeIntervalSince($0.date) > upgradeWait }
        checkForUpgrade(now)
        // 20 seconds of buffering without a jump the viewer asked for: the stream is stuck.
        if isBuffering, wish, phase == .playing, streamStarted, !reconnecting, let since = bufferingSince,
           now.timeIntervalSince(since) > 20, now.timeIntervalSince(lastSeek) > 20 {
            Task { await recoverFromHang() }
        }
        watchPicture(now)
    }

    /// What the software decoder had drawn over the last seconds, and where the film was.
    private var pictures: [(drawn: Int, date: Date, position: Double)] = []

    /// On a line far too slow for the file, the software decoder goes on with a single picture every few seconds or none at all,
    /// and nothing counts as buffering. Twelve seconds with hardly any pictures are a stuck stream too; the film goes back to
    /// where that began.
    private func watchPicture(_ now: Date) {
        #if !os(macOS)
        guard lastRoute == .software, isPlaying, !isBuffering, streamStarted, phase == .playing, !restoring, !reconnecting, seeksUnderWay == 0,
              !inPictureInPicture, UIApplication.shared.applicationState == .active, let drawn = aether?.softwareHostFramesEnqueued else {
            pictures.removeAll()
            return
        }
        if let last = pictures.last, drawn < last.drawn { pictures.removeAll() }
        pictures.append((drawn, now, position))
        pictures.removeAll { now.timeIntervalSince($0.date) > 13 }
        guard let first = pictures.first, now.timeIntervalSince(first.date) > 12, now.timeIntervalSince(lastSeek) > 12 else { return }
        let usual = Double(source?.video?.averageFrameRate ?? 24) * now.timeIntervalSince(first.date)
        guard Double(drawn - first.drawn) < usual * 0.2 else { return }
        pictures.removeAll()
        Diagnostics.log("hardly a picture since \(Int(first.position))s (\(drawn - first.drawn)), clock at \(Int(position))s")
        Task { await recoverFromHang(at: first.position) }
        #endif
    }

    /// Repeated buffering on a line slower than the stream: say why and where to change it.
    private func recordStall() {
        stats.stalls += 1
        Diagnostics.log(String(format: "stall #%d at %.0fs buffer=%.1fs rate=%.1fMbit need=%.1fMbit", stats.stalls, position,
                               stats.bufferAhead ?? 0, (stats.throughput ?? 0) / 1_000_000, stats.required / 1_000_000))
        stallTimes.append(Date())
        stallTimes.removeAll { Date().timeIntervalSince($0) > 300 }
        // The line isn't reliably fast: the time it has to prove itself starts over.
        lineSamples.removeAll()
        if pendingUpgrade != nil {
            pendingUpgrade = nil
            Diagnostics.log("upgrade dropped after stall")
        }
        // Faster playback needs a better line. The speed gives way first, the picture stays as it is.
        if pace > .normal {
            if hurries || stallTimes.count >= 2 { slowDown() }
            return
        }
        if stallTimes.count >= 2, !adaptedDuringPlayback, !qualityChosenByViewer {
            Task {
                // Give the stall a few seconds so the engine's download rate reflects the line.
                try? await Task.sleep(for: .seconds(3))
                if await adaptDuringPlayback() { return }
                showStallHint()
            }
            return
        }
        showStallHint()
    }

    private func showStallHint() {
        guard stats.stalls >= 2, !stallHintShown else { return }
        stallHintShown = true
        let available = stats.capacity ?? stats.throughput
        if let available, available < stats.required {
            let have = available / 1_000_000, need = stats.required / 1_000_000
            notice = String(localized: "Verbindung zu langsam: \(have, specifier: "%.0f") von \(need, specifier: "%.0f") Mbit/s – ↓ › Qualität",
                            comment: "↓ › Qualität: swipe down, then the Quality tab of the player panel")
        } else {
            notice = String(localized: "Die Wiedergabe stockt – Details unter ↓ › Info",
                            comment: "↓ › Info: swipe down, then the Info tab of the player panel")
        }
    }

    // MARK: Reporting

    /// Playing begins, or goes on after this player had fallen silent.
    private func beginReporting() {
        didReportStart = true
        // Else the last title's end arrives late and the server takes this one for ended.
        let before = Self.closing
        Self.closing = Task {
            await before?.value
            await report(.start)
        }
        startReporting()
    }

    /// Ends the session on the server with the position of this moment. `failed`: the server keeps the one it has.
    private func endReporting(failed: Bool = false) {
        reportTask?.cancel()
        guard didReportStart else { return }
        didReportStart = false
        let seen = failed ? nil : agreed
        agreed = nil
        guard Self.reportsProgress, reportsLive else { return }
        let before = Self.closing, sending = sending, client = client, user = userID, last = progressReport(paused: true)
        Self.closing = Task.detached { [weak self] in
            await before?.value
            // A report still on its way must not arrive after the end.
            _ = await sending?.value
            var last = last
            last.failed = failed
            // After a pause: unless somebody went on elsewhere. Without an answer the position sent at its beginning stays.
            if let seen { last.failed = await client.stands(last, user: user).map(seen.movedOn) ?? true }
            if (try? await client.report(.stopped, last)) != nil, !last.failed { await self?.told(last) }
        }
    }

    /// The film stands from here on: what the server says now is what later answers are compared with.
    private func reportPause() async {
        await report(.progress)
        guard didReportStart, reportsLive, Self.reportsProgress else { return }
        let state = await client.stands(progressReport(paused: true), user: userID)
        if !plays { agreed = state }
    }

    /// Every ten seconds. A player that stands paused looks first: if the title went on elsewhere, it ends its session and says
    /// nothing until it plays again, or the other device's position would be lost.
    private func reportRegularly() async {
        guard !plays, didReportStart, reportsLive, Self.reportsProgress else { return await report(.progress) }
        guard let now = await client.stands(progressReport(paused: true), user: userID), !plays, didReportStart else { return }
        if let agreed, agreed.movedOn(to: now) {
            Diagnostics.log("went on elsewhere: \(Int(now.position))s, here \(Int(position))s")
            return endReporting(failed: true)
        }
        agreed = agreed ?? now
        await report(.progress)
    }

    private func told(_ report: JellyfinClient.ProgressReport) {
        if offline != nil { known = (known ?? WatchState()).reported(report.seconds, of: duration, at: Date()) }
    }

    private func startReporting() {
        reportTask?.cancel()
        reportTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await self?.reportRegularly()
                tick += 1
                if tick % 3 == 0 { self?.logPerformance() }
            }
        }
    }

    /// Every 30 s: frame rate, dropped frames and the line, to judge e.g. software AV1 on real hardware.
    private func logPerformance() {
        guard isPlaying else { return }
        Diagnostics.log("perf \(route.rawValue) fps=\(stats.displayFPS.map { String(format: "%.1f", $0) } ?? "-") dropped=\(stats.droppedFrames) "
            + String(format: "line=%.1fMbit buffer=%.0fs stalls=%d", (stats.throughput ?? 0) / 1_000_000, stats.bufferAhead ?? 0, stats.stalls)
            + (speed == .normal ? "" : " speed=\(speed.rawValue)"))
    }

    private func progressReport(paused: Bool) -> JellyfinClient.ProgressReport {
        JellyfinClient.ProgressReport(itemID: item.id, sourceID: source?.id ?? item.id, playSessionID: playSessionID,
                                      seconds: position, isPaused: paused, audioIndex: audioIndex, subtitleIndex: replacedSubtitle ?? subtitleIndex,
                                      playMethod: plan?.playMethod ?? engine.playMethod)
    }

    /// Simulator test runs use a real account; they must not overwrite its "continue watching" positions.
    private static var reportsProgress: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["JELLY_REPORT"] != nil
        #else
        true
        #endif
    }

    private func report(_ kind: JellyfinClient.ReportKind) async {
        guard didReportStart else { return }
        onWatched?()
        guard Self.reportsProgress, reportsLive else { return }
        let sent = progressReport(paused: !plays)
        let task = Task { [client] in (try? await client.report(kind, sent)) != nil }
        sending = task
        if await task.value { told(sent) }
    }
}

extension JellyfinClient {
    /// Where the title of a report stands on the server.
    func stands(_ report: ProgressReport, user: String) async -> WatchState? {
        try? await watchPlace(user: user, id: report.itemID, version: report.sourceID, timeout: 5).state
    }
}

extension JellyfinClient {
    struct MediaSegment: Decodable {
        var type: String
        var startTicks: Int64
        var endTicks: Int64
    }

    /// Intro/credits markers (Jellyfin 10.10+, e.g. from the Intro Skipper plugin). Empty on older servers.
    func mediaSegments(itemID: String) async -> [MediaSegment] {
        struct Response: Decodable { var items: [MediaSegment] }
        let response: Response? = try? await get("MediaSegments/\(itemID)")
        return response?.items ?? []
    }

    /// The episodes before and after one, across seasons.
    func neighbours(user: String, seriesID: String, of episodeID: String) async throws -> (previous: BaseItem?, next: BaseItem?) {
        let page: ItemsResponse = try await get("Shows/\(seriesID)/Episodes", query: [
            "userId": user, "adjacentTo": episodeID, "Fields": Self.listFields, "EnableUserData": "true"
        ])
        guard let index = page.items.firstIndex(where: { $0.id == episodeID }) else { return (nil, nil) }
        return (index > 0 ? page.items[index - 1] : nil, index + 1 < page.items.count ? page.items[index + 1] : nil)
    }
}
