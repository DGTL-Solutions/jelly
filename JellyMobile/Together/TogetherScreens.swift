import SwiftUI

/// On a title's page: play it on another device (the Apple TV in the living room) or start it for a group.
struct PlayElsewhereMenu: View {
    let item: BaseItem
    @Binding var isEmpty: Bool
    @EnvironmentObject private var model: AppModel
    @AppStorage(SyncPlay.settingKey) private var syncPlayEnabled = false
    @State private var sessions: [RemoteSession] = []
    @State private var remote: RemoteSession?
    @State private var showsGroups = false
    @State private var sent = 0

    private var showsSyncPlay: Bool { syncPlayEnabled && SyncPlay.isAllowed(model.user) }

    var body: some View {
        // A stack, not a group: it exists (and loads) even while it shows nothing.
        ZStack {
            if !sessions.isEmpty || showsSyncPlay {
                Menu {
                    ForEach(sessions) { session in
                        Button { play(on: session) } label: {
                            Label("Auf \(session.deviceName ?? session.client ?? String(localized: "Gerät")) abspielen", systemImage: session.symbol)
                        }
                    }
                    if showsSyncPlay {
                        Button { showsGroups = true } label: { Label("Gemeinsam schauen …", systemImage: "person.2") }
                    }
                } label: {
                    Image(systemName: model.syncPlay.group != nil ? "person.2.fill" : "tv.badge.wifi")
                }
                .accessibilityLabel("Woanders abspielen")
            }
        }
        .task(id: model.refreshID) {
            guard let (client, session) = model.account(item.origin) else { return }
            sessions = (try? await client.controllableSessions(user: session.userID)) ?? []
        }
        .onChange(of: sessions.isEmpty && !showsSyncPlay, initial: true) { _, value in isEmpty = value }
        .sheet(item: $remote) { RemoteSheet(session: $0, origin: item.origin).macSheet(width: 440, height: 560) }
        .sheet(isPresented: $showsGroups) { SyncPlayGroupsView(onClose: { showsGroups = false }, syncPlay: model.syncPlay).macSheet() }
        .sensoryFeedback(.success, trigger: sent)
    }

    private func play(on session: RemoteSession) {
        guard let (client, account) = model.account(item.origin) else { return }
        Task {
            // What plays there now, not when this page opened.
            let current = (try? await client.controllableSessions(user: account.userID))?.first { $0.id == session.id } ?? session
            try? await client.start(item, on: current, user: account.userID)
            sent += 1
            remote = session
        }
    }
}

/// On the start page: appears while something of this account plays on another device, or while in a SyncPlay group.
struct TogetherStatusButton: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var syncPlay: SyncPlay
    @Environment(\.scenePhase) private var scenePhase
    @State private var playing: [RemoteSession] = []
    @State private var remote: RemoteSession?
    @State private var showsGroups = false

    var body: some View {
        // A stack, not a group: it exists (and loads) even while it shows nothing.
        ZStack {
            if syncPlay.group != nil {
                button("person.2.fill", label: "Gemeinsam schauen") { showsGroups = true }
            } else if playing.count > 1 {
                Menu {
                    ForEach(playing) { session in
                        Button { remote = session } label: {
                            Label([session.deviceName, session.nowPlayingItem?.seriesName ?? session.nowPlayingItem?.name].compactMap { $0 }.joined(separator: " · "),
                                  systemImage: session.symbol)
                        }
                    }
                } label: { symbol("appletvremote.gen4") }
                .foregroundStyle(Theme.accent)
                .accessibilityLabel(Text("Fernbedienung"))
            } else if let session = playing.first {
                button(session.symbol, label: "Fernbedienung") { remote = session }
            }
        }
        .task(id: "\(model.refreshID)-\(scenePhase == .active)") {
            guard scenePhase == .active, let client = model.client, let user = model.session?.userID else { return }
            // Also appears when the film starts on the television while this page is open.
            while !Task.isCancelled {
                if model.playback == nil, let all = try? await client.controllableSessions(user: user) {
                    playing = all.filter { $0.nowPlayingItem != nil }
                }
                try? await Task.sleep(for: .seconds(8))
            }
        }
        .sheet(item: $remote) { RemoteSheet(session: $0, origin: nil).macSheet(width: 440, height: 560) }
        .sheet(isPresented: $showsGroups) { SyncPlayGroupsView(onClose: { showsGroups = false }, syncPlay: syncPlay).macSheet() }
    }

    private func button(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            self.symbol(symbol)
        }
        .foregroundStyle(Theme.accent)
        .accessibilityLabel(Text(label))
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 17, weight: .medium)).frame(width: 40, height: 40)
            .background { Circle().fill(.ultraThinMaterial) }
    }
}
