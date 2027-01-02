import SwiftUI

/// What the remote knows about a film on another device, and what it can tell that device.
@MainActor
final class RemoteControl: ObservableObject {
    enum State: Equatable { case waiting, playing, idle, silent }

    @Published private(set) var session: RemoteSession
    @Published private(set) var state = State.waiting
    @Published private(set) var item: BaseItem?
    @Published private(set) var source: MediaSource?
    @Published private(set) var timeline = RemoteTimeline()
    @Published private(set) var previous: BaseItem?
    @Published private(set) var next: BaseItem?
    @Published private(set) var intro: ClosedRange<Double>?
    @Published private(set) var credits: Double?
    /// An episode was asked for and hasn't started yet.
    @Published private(set) var switching = false
    /// The tracks as chosen here, until the device confirms them.
    @Published private(set) var audio: Int?
    @Published private(set) var subtitle: Int?

    let client: JellyfinClient
    private let userID: String
    private var quietSince = Date()
    private var switchedAt = Date.distantPast
    private var trackChosenAt = Date.distantPast
    private var details: Task<Void, Never>?

    init(session: RemoteSession, client: JellyfinClient, userID: String) {
        self.session = session
        self.client = client
        self.userID = userID
    }

    var duration: Double { item?.runtimeSeconds ?? 0 }
    func position(at now: Date) -> Double { timeline.position(at: now, duration: duration) }

    func run() async {
        quietSince = Date()
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func refresh() async {
        guard let all = try? await client.controllableSessions(user: userID) else { return quiet(.silent) }
        // After the other device reconnects, its session may carry a new number.
        guard let found = all.first(where: { $0.id == session.id }) ?? all.first(where: { $0.deviceId != nil && $0.deviceId == session.deviceId })
        else { return quiet(.silent) }
        session = found
        guard let playing = found.nowPlayingItem else { return quiet(.idle) }
        quietSince = Date()
        // The episode before the one just asked for may be reported once more.
        if switching, playing.id == item?.id, Date().timeIntervalSince(switchedAt) < 15 { return }
        if playing.id != item?.id {
            item = playing
            source = nil
            previous = nil; next = nil; intro = nil; credits = nil
            details?.cancel()
            details = Task { await loadDetails(playing) }
        }
        switching = false
        state = .playing
        timeline.report(itemID: playing.id, position: Ticks.seconds(found.playState?.positionTicks), paused: found.playState?.isPaused ?? false,
                        checkIn: found.lastPlaybackCheckIn.flatMap(JellyDate.parse), at: Date())
        let playingAudio = found.playState?.audioStreamIndex, playingSubtitle = found.playState?.subtitleStreamIndex.flatMap { $0 >= 0 ? $0 : nil }
        // Older players tell the server about new tracks only with their next report.
        if Date().timeIntervalSince(trackChosenAt) > 12 || (playingAudio == audio && playingSubtitle == subtitle) {
            trackChosenAt = .distantPast
            audio = playingAudio
            subtitle = playingSubtitle
        }
    }

    /// Between two episodes the device is silent for a moment; only a longer silence means something.
    private func quiet(_ result: State) {
        guard state != result, Date().timeIntervalSince(quietSince) > (state == .waiting || switching ? 20 : 6) else { return }
        state = result
        switching = false
        item = nil
    }

    private func loadDetails(_ playing: BaseItem) async {
        async let full = try? client.item(user: userID, id: playing.id)
        async let segments = client.mediaSegments(itemID: playing.id)
        if let series = playing.seriesId, playing.isEpisode, let around = try? await client.neighbours(user: userID, seriesID: series, of: playing.id),
           item?.id == playing.id {
            (previous, next) = around
        }
        let (details, marks) = await (full, segments)
        guard !Task.isCancelled, item?.id == playing.id else { return }
        let sources = details?.mediaSources ?? []
        source = sources.first { $0.id == session.playState?.mediaSourceId } ?? sources.first
        let chapters = (details?.chapters ?? []).sorted { $0.start < $1.start }
        if let mark = marks.first(where: { $0.type == "Intro" }), mark.endTicks > mark.startTicks {
            intro = Ticks.seconds(mark.startTicks)...Ticks.seconds(mark.endTicks)
        } else if let index = chapters.firstIndex(where: \.isIntro), index + 1 < chapters.count, chapters[index].start < duration * 0.3 {
            intro = chapters[index].start...chapters[index + 1].start
        }
        credits = marks.first { $0.type == "Outro" }.map { Ticks.seconds($0.startTicks) }
            ?? chapters.last { $0.isCredits && $0.start > duration * 0.7 }?.start
    }

    // MARK: Commands

    func togglePause() {
        let pause = !timeline.paused
        timeline.setPaused(pause, at: Date())
        command(pause ? "Pause" : "Unpause")
    }

    func seek(to seconds: Double) {
        let target = max(0, duration > 0 ? min(seconds, duration - 2) : seconds)
        timeline.seek(to: target, at: Date())
        command("Seek", seconds: target)
    }

    func skip(_ seconds: Double) { seek(to: position(at: Date()) + seconds) }

    /// Starts the episode by its number instead of asking for "the next one": that works with every version of Jelly
    /// and every other Jellyfin app.
    func open(_ episode: BaseItem) {
        guard !switching else { return }
        switching = true
        switchedAt = Date()
        Task {
            do { try await client.start(episode, on: session, user: userID) } catch { switching = false }
        }
    }

    func choose(audio index: Int) {
        audio = index
        trackChosenAt = Date()
        Task { try? await client.setTrack(on: session.id, user: userID, audio: index) }
    }

    func choose(subtitle index: Int?) {
        subtitle = index
        trackChosenAt = Date()
        Task { try? await client.setTrack(on: session.id, user: userID, subtitle: index ?? -1) }
    }

    func stop() { command("Stop") }

    private func command(_ name: String, seconds: Double? = nil) {
        Task { try? await client.control(session.id, name, seconds: seconds) }
    }
}

/// A remote for what plays on another device: picture, time, jumps, episodes, intro, tracks, stop.
struct RemoteSheet: View {
    let session: RemoteSession
    let origin: String?
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let (client, account) = model.account(origin) {
            RemoteScreen(remote: RemoteControl(session: session, client: client, userID: account.userID)) { model.remoteWasUsed += 1 }
        }
    }
}

private struct RemoteScreen: View {
    @StateObject private var remote: RemoteControl
    @Environment(\.dismiss) private var dismiss
    @State private var scrub: Double?
    @State private var presses = 0

    /// Closed after it steered a film that plays.
    let onUsed: () -> Void

    init(remote: @autoclosure @escaping () -> RemoteControl, onUsed: @escaping () -> Void) {
        _remote = StateObject(wrappedValue: remote())
        self.onUsed = onUsed
    }

    private var name: String { remote.session.title }

    var body: some View {
        GeometryReader { proxy in
            // An iPhone held sideways has no room below the picture.
            let sideways = proxy.size.width > proxy.size.height * 1.2 && proxy.size.height < 460
            ScrollView {
                VStack(spacing: sideways ? 10 : 16) {
                    Label(name, systemImage: remote.session.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    if let item = remote.item, remote.state == .playing {
                        if sideways {
                            HStack(alignment: .center, spacing: 30) {
                                about(item, height: 150).frame(maxWidth: .infinity)
                                controls(item).frame(maxWidth: .infinity)
                            }
                        } else {
                            about(item, height: 170)
                            controls(item)
                        }
                    } else {
                        waiting
                    }
                }
                .padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 16)
                .frame(maxWidth: sideways ? .infinity : 520)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    .frame(width: 32, height: 32).background(.white.opacity(0.1), in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(String(localized: "Schließen"))
            .padding(18)
        }
        .presentationDetents([.height(590), .large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.impact(weight: .light), trigger: presses)
        .onDisappear { if presses > 0, remote.item != nil { onUsed() } }
        .task { await remote.run() }
    }

    private func press(_ action: () -> Void) {
        presses += 1
        action()
    }

    // MARK: Playing

    private func about(_ item: BaseItem, height: CGFloat) -> some View {
        VStack(spacing: 14) {
            Color.white.opacity(0.06)
                .overlay {
                    RemoteImage(url: remote.client.artworkURL(item, .landscape, width: 800)).aspectRatio(contentMode: .fill)
                }
                .overlay { if remote.switching { ZStack { Color.black.opacity(0.5); ProgressView().controlSize(.large) } } }
                .frame(width: height * 16 / 9, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(item.isEpisode ? item.seriesName ?? item.name : item.name).font(.title3.bold())
                if item.isEpisode {
                    Text([item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " – ")).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).multilineTextAlignment(.center)
        }
    }

    private func controls(_ item: BaseItem) -> some View {
        VStack(spacing: 14) {
            // Twice a second is enough for a clock that shows whole seconds.
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let position = scrub ?? remote.position(at: context.date)
                VStack(spacing: 2) {
                    RemoteScrubber(position: position, duration: remote.duration, scrub: $scrub) { target in press { remote.seek(to: target) } }
                    HStack {
                        Text(verbatim: Format.clock(position)); Spacer()
                        // Why this clock runs faster than a clock.
                        if remote.timeline.speed != .normal { Text(verbatim: remote.timeline.speed.short); Spacer() }
                        Text(verbatim: "−" + Format.clock(max(0, remote.duration - position)))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(scrub == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
                }
            }
            transport(item)
            TimelineView(.periodic(from: .now, by: 0.5)) { offer(at: scrub ?? remote.position(at: $0.date)) }
            // On a narrow screen the symbols alone, rather than cut words.
            ViewThatFits(in: .horizontal) {
                choices.labelStyle(.titleAndIcon)
                choices.labelStyle(.iconOnly)
            }
        }
        .disabled(remote.switching)
    }

    private var choices: some View {
        HStack(spacing: 12) {
            tracks
            Button(role: .destructive) { press { remote.stop() }; dismiss() } label: { chip(String(localized: "Beenden"), "stop.fill") }
        }
    }

    private func transport(_ item: BaseItem) -> some View {
        HStack(spacing: 0) {
            if item.isEpisode {
                button("backward.end.fill", String(localized: "Vorherige Folge"), size: 22) { if let episode = remote.previous { remote.open(episode) } }
                    .disabled(remote.previous == nil)
            }
            button("gobackward.10", String(localized: "10 Sekunden zurück"), size: 28) { remote.skip(-10) }
            button(remote.timeline.paused ? "play.fill" : "pause.fill",
                   remote.timeline.paused ? String(localized: "Abspielen") : String(localized: "Pause"), size: 44) { remote.togglePause() }
                .contentTransition(.symbolEffect(.replace))
            button("goforward.30", String(localized: "30 Sekunden vor"), size: 28) { remote.skip(30) }
            if item.isEpisode {
                button("forward.end.fill", String(localized: "Nächste Folge"), size: 22) { if let episode = remote.next { remote.open(episode) } }
                    .disabled(remote.next == nil)
            }
        }
        .buttonStyle(.plain)
    }

    private func button(_ symbol: String, _ label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        RemoteButton(symbol: symbol, label: label, size: size) { press(action) }
    }

    /// The same offers as on the television: skip the intro, and during the credits the next episode. The place is kept,
    /// so nothing moves under the thumb when they come and go.
    private func offer(at position: Double) -> some View {
        Group {
            if let intro = remote.intro, intro.contains(position), intro.upperBound - position > 2 {
                Button { press { remote.seek(to: intro.upperBound) } } label: { Label("Intro überspringen", systemImage: "forward.fill") }
            } else if let credits = remote.credits, position >= credits, let next = remote.next {
                Button { press { remote.open(next) } } label: { Label("Nächste Folge", systemImage: "forward.end.fill") }
            } else {
                Color.clear
            }
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .frame(height: 36)
    }

    @ViewBuilder private var tracks: some View {
        if let source = remote.source {
            if source.audioStreams.count > 1 {
                Menu {
                    Picker("Audio", selection: Binding(get: { remote.audio ?? -1 }, set: { remote.choose(audio: $0) })) {
                        ForEach(source.audioOptions) { trackName($0) }
                    }
                    .pickerStyle(.inline)
                } label: { chip(String(localized: "Audio", comment: "Audio (player panel tab, info label)"), "speaker.wave.2.fill") }
            }
            if !source.subtitleStreams.isEmpty {
                Menu {
                    Picker("Untertitel", selection: Binding(get: { remote.subtitle ?? -1 }, set: { remote.choose(subtitle: $0 >= 0 ? $0 : nil) })) {
                        Text("Aus", comment: "Subtitles off").tag(-1)
                        ForEach(source.subtitleOptions()) { trackName($0) }
                    }
                    .pickerStyle(.inline)
                } label: { chip(String(localized: "Untertitel"), "captions.bubble.fill") }
            }
        }
    }

    private func trackName(_ option: TrackOption) -> some View {
        Text(verbatim: [option.title, option.detail].compactMap { $0 }.joined(separator: " · ")).tag(option.id)
    }

    private func chip(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 14).frame(height: 40)
            .background(.white.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
    }

    // MARK: Nothing playing

    @ViewBuilder private var waiting: some View {
        VStack(spacing: 18) {
            switch remote.state {
            case .waiting, .playing:
                ProgressView().controlSize(.large)
                Text("Wartet auf \(name) …")
            case .idle:
                Image(systemName: remote.session.symbol).font(.system(size: 48, weight: .light))
                Text("Auf \(name) läuft gerade nichts.")
            case .silent:
                Image(systemName: "wifi.exclamationmark").font(.system(size: 48, weight: .light))
                Text("\(name) ist nicht erreichbar. Öffne dort Jelly, dann geht es hier weiter.")
            }
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(minHeight: 300)
    }
}

/// The position on the other device; it moves there once the finger lifts.
private struct RemoteScrubber: View {
    let position: Double
    let duration: Double
    @Binding var scrub: Double?
    let seek: (Double) -> Void
    /// Resets by itself when the system takes the touch away, so the bar never stays where the finger was.
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width), progress = duration > 0 ? min(1, max(0, position / duration)) : 0
            let track: CGFloat = dragging ? 9 : 6, knob: CGFloat = dragging ? 24 : 16
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18)).frame(height: track)
                Capsule().fill(Theme.accent).frame(width: max(track, width * progress), height: track)
                Circle().fill(.white).frame(width: knob, height: knob).offset(x: min(max(0, width * progress - knob / 2), width - knob))
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { scrub = min(1, max(0, $0.location.x / width)) * duration }
                    .onEnded { value in
                        seek(min(1, max(0, value.location.x / width)) * duration)
                        scrub = nil
                    }
            )
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .frame(height: 34)
        .onChange(of: dragging) { _, active in if !active { scrub = nil } }
        .accessibilityElement()
        .accessibilityLabel(Text("Wiedergabeposition"))
        .accessibilityValue(Text(verbatim: "\(Format.clock(position)) / \(Format.clock(duration))"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: seek(position + 30)
            case .decrement: seek(position - 10)
            @unknown default: break
            }
        }
    }
}

private struct RemoteButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(maxWidth: .infinity).frame(height: 60)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.3)
        }
        .accessibilityLabel(label)
    }
}
