import Foundation

/// The live line to the Jellyfin server while Jelly is open: this device shows up as a player that others can start
/// and steer ("Auf Apple TV abspielen" from the iPhone, Jellyfin's own remote control), and SyncPlay groups talk over it.
@MainActor
final class SessionLink {
    private weak var model: AppModel?
    private var task: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var connectedKey: String?
    /// SyncPlay messages go to the group logic.
    var onSyncPlay: ((_ type: String, _ data: [String: Any]) -> Void)?
    /// After a dropped line the group has to be asked again where it stands.
    var onReconnect: (() -> Void)?

    init(model: AppModel) { self.model = model }

    /// Connects for the active profile; call again after a profile change or when the app returns to the foreground.
    func connect() {
        guard let model, let client = model.client, let session = model.session else { return disconnect() }
        let key = session.key + "|" + client.server.absoluteString
        if key == connectedKey, task != nil { return }
        disconnect()
        connectedKey = key
        task = Task { [weak self] in await self?.run(client) }
    }

    func disconnect() {
        task?.cancel()
        task = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connectedKey = nil
    }

    private func run(_ client: JellyfinClient) async {
        var attempt = 0
        while !Task.isCancelled {
            do {
                // The token travels in the header: newer servers no longer take it from the address.
                var components = URLComponents(url: client.url("socket", query: ["deviceId": client.deviceID]), resolvingAgainstBaseURL: false)!
                components.scheme = components.scheme == "https" ? "wss" : "ws"
                var request = URLRequest(url: components.url!)
                request.setValue(client.authorization, forHTTPHeaderField: "Authorization")
                let socket = URLSession.shared.webSocketTask(with: request)
                self.socket = socket
                socket.resume()
                try await client.announceCapabilities()
                if attempt > 0 { onReconnect?() }
                attempt = 0
                var keepAlive: Task<Void, Never>?
                defer { keepAlive?.cancel() }
                while !Task.isCancelled {
                    guard case .string(let text) = try await socket.receive(),
                          let message = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                          let type = message["MessageType"] as? String else { continue }
                    if type == "ForceKeepAlive", keepAlive == nil {
                        let seconds = (message["Data"] as? Double) ?? 60
                        keepAlive = Task {
                            while !Task.isCancelled {
                                try? await socket.send(.string(#"{"MessageType":"KeepAlive"}"#))
                                try? await Task.sleep(for: .seconds(max(5, seconds / 2)))
                            }
                        }
                    } else {
                        handle(type, message["Data"])
                    }
                }
            } catch {
                if Task.isCancelled { return }
                attempt += 1
                // The server restarts, the phone changes networks: try again, slower each time.
                try? await Task.sleep(for: .seconds(min(60, 2 * Double(attempt * attempt))))
            }
        }
    }

    private func handle(_ type: String, _ data: Any?) {
        guard let model else { return }
        let data = data as? [String: Any] ?? [:]
        switch type {
        case "Play":
            guard let ids = data["ItemIds"] as? [String], !ids.isEmpty else { return }
            let index = min(max(0, data["StartIndex"] as? Int ?? 0), ids.count - 1)
            let seconds = (data["StartPositionTicks"] as? NSNumber).map { Ticks.seconds($0.int64Value) }
            Diagnostics.log("remote: play \(ids[index])")
            Task { await model.playRemotely(itemID: ids[index], seconds: seconds) }
        case "Playstate":
            guard let player = PlaybackHub.shared.player, let command = data["Command"] as? String else { return }
            switch command {
            case "Pause": player.requestPause()
            case "Unpause": player.resume()
            case "PlayPause": player.togglePlayPause()
            case "Stop": model.playback = nil
            case "NextTrack": player.playNextEpisode()
            case "PreviousTrack": player.playPreviousEpisode()
            case "Seek":
                if let ticks = data["SeekPositionTicks"] as? NSNumber { player.seek(to: Ticks.seconds(ticks.int64Value)) }
            case "FastForward": player.seek(to: player.position + 30)
            case "Rewind": player.seek(to: player.position - 10)
            default: break
            }
        case "GeneralCommand":
            guard let player = PlaybackHub.shared.player, let name = data["Name"] as? String else { return }
            let arguments = data["Arguments"] as? [String: Any] ?? [:]
            let index = (arguments["Index"] as? String).flatMap(Int.init) ?? (arguments["Index"] as? Int)
            switch name {
            case "SetAudioStreamIndex": if let index { player.selectAudio(index) }
            case "SetSubtitleStreamIndex": if let index { player.selectSubtitle(index) }
            case "DisplayMessage": player.notice = [arguments["Header"], arguments["Text"]].compactMap { $0 as? String }.joined(separator: " – ").nonEmpty
            default: break
            }
        case "SyncPlayCommand":
            onSyncPlay?("Command", data)
        case "SyncPlayGroupUpdate":
            onSyncPlay?(data["Type"] as? String ?? "", data)
        default:
            break
        }
    }
}

extension JellyfinClient {
    /// Tells the server what this device can be asked to do; with it Jelly appears under "Wiedergabe auf".
    func announceCapabilities() async throws {
        _ = try await send("Sessions/Capabilities/Full", method: "POST", body: [
            "PlayableMediaTypes": ["Video"], "SupportsMediaControl": true, "SupportsPersistentIdentifier": true,
            "SupportedCommands": ["DisplayMessage", "SetAudioStreamIndex", "SetSubtitleStreamIndex"]
        ])
    }

    /// Other devices of this account (or, for administrators, of anyone) that can be told what to play.
    func controllableSessions(user: String) async throws -> [RemoteSession] {
        let all: [RemoteSession] = try await get("Sessions", query: ["ControllableByUserId": user])
        var others = all.filter { $0.supportsRemoteControl == true && $0.deviceId != deviceID }
        let names = DeviceNames.distinct(others.map {
            .init(id: $0.id, name: $0.name, profile: $0.userName?.nonEmpty, order: $0.deviceId ?? $0.id)
        })
        for index in others.indices { others[index].distinctName = names[others[index].id] }
        return others.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func play(on session: String, itemID: String, seconds: Double) async throws {
        _ = try await send("Sessions/\(session)/Playing", method: "POST",
                           query: ["playCommand": "PlayNow", "itemIds": itemID, "startPositionTicks": "\(Ticks.from(seconds: seconds))"])
    }

    /// Starts a title on another device, also in place of the one running there. Jelly before 2.6 could hang when a new
    /// title arrived during playback, so there the running one ends first.
    func start(_ item: BaseItem, on session: RemoteSession, user: String) async throws {
        if session.nowPlayingItem != nil, session.client == "Jelly", let version = session.applicationVersion, Version.isOlder(version, than: "2.6") {
            try await control(session.id, "Stop")
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(500))
                let now = try? await controllableSessions(user: user).first { $0.id == session.id }
                if let now, now.nowPlayingItem == nil { break }
            }
            // The player's closing animation.
            try await Task.sleep(for: .seconds(1))
        }
        try await play(on: session.id, itemID: item.id, seconds: item.progress > 0.97 ? 0 : item.resumeSeconds)
    }

    /// Switches a track on another device; `subtitle` -1 turns subtitles off.
    func setTrack(on session: String, user: String, audio: Int? = nil, subtitle: Int? = nil) async throws {
        guard let index = audio ?? subtitle else { return }
        _ = try await send("Sessions/\(session)/Command", method: "POST", body: [
            "Name": audio != nil ? "SetAudioStreamIndex" : "SetSubtitleStreamIndex",
            "ControllingUserId": user, "Arguments": ["Index": "\(index)"]
        ])
    }

    /// `command`: Pause, Unpause, PlayPause, Stop, Seek (with `seconds`).
    func control(_ session: String, _ command: String, seconds: Double? = nil) async throws {
        var query: [String: String] = [:]
        if let seconds { query["seekPositionTicks"] = "\(Ticks.from(seconds: seconds))" }
        _ = try await send("Sessions/\(session)/Playing/\(command)", method: "POST", query: query)
    }
}

/// Another device signed in to the server, as far as the remote needs it.
struct RemoteSession: Decodable, Identifiable, Hashable {
    let id: String
    var deviceName: String?
    var deviceId: String?
    var client: String?
    var userName: String?
    var supportsRemoteControl: Bool?
    var applicationVersion: String?
    var nowPlayingItem: BaseItem?
    var playState: PlayState?
    /// When the player itself last reported, by the server's clock.
    var lastPlaybackCheckIn: String?
    /// Set where several devices have the same name (`DeviceNames`); not from the server.
    var distinctName: String?

    struct PlayState: Decodable, Hashable {
        var positionTicks: Int64?
        var isPaused: Bool?
        var audioStreamIndex: Int?
        var subtitleStreamIndex: Int?
        var mediaSourceId: String?
    }

    static func == (a: RemoteSession, b: RemoteSession) -> Bool {
        a.id == b.id && a.nowPlayingItem?.id == b.nowPlayingItem?.id && a.playState == b.playState && a.distinctName == b.distinctName
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// What the device calls itself.
    var name: String { deviceName ?? client ?? String(localized: "Gerät") }
    /// The same, told apart from others of that name.
    var title: String { distinctName ?? name }

    var isAppleTV: Bool { deviceName == "Apple TV" }
    var symbol: String {
        switch deviceName {
        case "Apple TV": return "appletv"
        case "iPhone": return "iphone"
        case "iPad": return "ipad"
        case "Mac": return "macbook"
        default: return "tv"
        }
    }
}
