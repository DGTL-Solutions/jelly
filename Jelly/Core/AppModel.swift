import Combine
import SwiftUI
#if os(tvOS)
import TVServices
#else
import WidgetKit
#endif

struct PlaybackRequest: Identifiable {
    let id = UUID()
    var item: BaseItem
    var fromBeginning = false
    var mediaSourceID: String?
    /// The retry after a failure: every stream through the software decoder.
    var forceSoftware = false
    /// A copy saved on this iPhone or iPad, played instead of the server's file.
    var offline: OfflineMedia?
    /// Remote control and watching together: start at this second.
    var startSeconds: Double?
    /// Watching together: load, then wait for the group.
    var startsPaused = false
    /// The film or series an extra belongs to.
    var extraOf: BaseItem?
}

/// The languages set in a profile's Jellyfin settings; nil or empty where none is set.
struct ViewerLanguages: Codable {
    var audio: String?
    var subtitle: String?

    init(_ user: UserDto?) {
        audio = user?.configuration?.audioLanguagePreference
        subtitle = user?.configuration?.subtitleLanguagePreference
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var session: Session? {
        didSet { if session?.key != oldValue?.key { loadHidden() } }
    }
    @Published private(set) var accounts: [Session]
    @Published private(set) var user: UserDto?
    @Published private(set) var serverInfo: PublicSystemInfo?
    @Published private(set) var knownServers: [KnownServer]
    /// "Wer schaut gerade?" before the library, at launch with several profiles or after "Profil wechseln".
    @Published var choosingProfile: Bool
    /// The server ended the sign-in of the kids profile in use here: nothing of the others shows until a parent entered the PIN or it signed in again.
    @Published private(set) var endedKids: Session?
    /// Onboarding shown on top of an existing account to add another profile.
    @Published var addingAccount = false
    /// Server whose user picker should open directly, e.g. when adding a profile.
    @Published var preselectedServer: KnownServer?
    @Published var playback: PlaybackRequest? {
        didSet {
            guard let playback else {
                PlaybackHub.shared.toldMissing = []
                PlaybackHub.shared.chosenSpeed = nil
                return
            }
            latestPlayback = playback
            bringBack(playback.item)
        }
    }
    /// What the player shows; stays while it slides away.
    private(set) var latestPlayback: PlaybackRequest?
    /// What a kids profile only allows after the PIN: set while the PIN page is up.
    @Published var parentAction: (() -> Void)?
    /// A parent entered the PIN a moment ago (to open the settings).
    var parentUnlockedUntil = Date.distantPast
    /// A Jellyseerr wish that has just become available, announced once.
    @Published var arrivedWish: ArrivedWish?
    var lastWishCheck = Date.distantPast
    /// A sign-in code scanned from an Apple TV's QR code, waiting for this phone's approval.
    @Published var pendingSignIn: SignInLink?
    /// Detail page to open on the start tab (Top Shelf links, debug launch arguments).
    @Published var pendingOpen: BaseItem?
    /// For the page it opens: no card was selected before, so that page brings the focus along (Apple TV).
    var openedByLink = false
    /// Changes after playback or watched-state edits so screens reload resume positions.
    @Published private(set) var refreshID = UUID()
    /// What "Weiterschauen" and "Nächste Folgen" leave out for the active profile.
    @Published var hidden = HiddenTitles()
    /// The tile that was just taken out of its row, as long as it offers to come back.
    @Published var justHidden: JustHidden?
    private var listChanges: AnyCancellable?
    /// The server's address in the home network while it is reachable; otherwise the saved (public) address is used.
    @Published private(set) var homeAddress: URL?
    /// The active profile's Jellyseerr sign-in, for "Erkunden".
    @Published private(set) var seerr: SeerrAccount?
    /// What the Jellyseerr account may do; `nil` until Jellyseerr was asked.
    @Published private(set) var seerrPermissions: SeerrPermissions?
    private var seerrRenewal: Task<Void, Never>?
    private var seerrRenewedAt: Date?
    /// The title whose page should open with the options for wishing (from a card's menu).
    @Published var choosingOptionsFor: SeerrClient.Title.ID?
    /// The App Store version's trial and purchase (always unlocked in builds from source).
    let purchases = Purchases()
    /// The remote was closed after it steered another device: a good moment for the rating question.
    @Published var remoteWasUsed = 0
    /// The offer: trial, full version, restore.
    @Published var showsPaywall = false
    /// The offer was opened through "Einmal kaufen": on Apple TV the focus starts there, not on the subscription.
    var wantsLifetime = false
    /// iPhone and iPad: a finished download of the item, played instead of streaming it.
    var offlineCopy: (BaseItem) -> OfflineMedia? = { _ in nil }

    let deviceID: String
    private var store: AccountStore
    /// The live line to the server: remote control and SyncPlay.
    private(set) lazy var link = SessionLink(model: self)
    private(set) lazy var syncPlay = SyncPlay(model: self)
    private(set) lazy var sharePlay = SharePlay(model: self)
    /// "Meine Liste" of the active profile.
    private(set) lazy var myList = MyList(model: self)
    #if DEBUG
    private var debugJoining = false
    #endif

    init() {
        let defaults = UserDefaults.standard
        store = SecureStore.load(fallbackDeviceID: defaults.string(forKey: "deviceID") ?? UUID().uuidString)
        deviceID = store.deviceID
        defaults.set(deviceID, forKey: "deviceID")
        accounts = store.accounts
        session = store.active
        endedKids = store.endedKids
        choosingProfile = store.accounts.count > 1 && (defaults.object(forKey: "askProfileOnLaunch") as? Bool ?? true)
        knownServers = (defaults.data(forKey: "knownServers")).flatMap { try? JSONDecoder().decode([KnownServer].self, from: $0) } ?? []
        // Only the profiles from before 2.6 go on with the track memory everyone shared (`SeriesRule.shared`).
        if defaults.object(forKey: SeriesRule.heirsKey) == nil, !accounts.isEmpty {
            defaults.set(accounts.map(\.key), forKey: SeriesRule.heirsKey)
        }
        loadSeerr()
        loadHidden()
        SyncStorage.keep(only: accounts.map(\.key))
        SyncCenter.shared.account = { [weak self] in self?.account($0) }
        listChanges = SyncCenter.shared.changed.sink { [weak self] in self?.listChanged($0) }
        #if DEBUG
        if ProcessInfo.processInfo.environment["JELLY_SIGN_OUT"] != nil, session != nil {
            Task { await signOut() }
        }
        debugAutoLogin()
        // A copy of the signed-in account that poses as a second server, to try switching without another server.
        // An address instead signs in there too, for "Alle Server anzeigen" (see debugSecondLogin).
        if let second = ProcessInfo.processInfo.environment["JELLY_SECOND_SERVER"], !second.hasPrefix("http"), let session, !store.accounts.contains(where: { $0.serverID == "debug-second" }) {
            var copy = session
            copy.serverID = "debug-second"
            copy.serverName = "Testserver"
            store.accounts.append(copy)
            persistAccounts()
        }
        #endif
    }

    var showsOnboarding: Bool { session == nil || addingAccount }

    var client: JellyfinClient? {
        session.map { JellyfinClient(server: homeAddress ?? $0.server, token: $0.token, deviceID: deviceID, maxRating: kidsRating) }
    }

    // MARK: Other servers

    /// Connections to the other servers, with the address that answered last and when (`nil` client: none did).
    private var others: [String: (client: JellyfinClient?, checked: Date)] = [:]

    /// One account per other server, for "Alle Server anzeigen": the profile of the same name, otherwise the one used
    /// last there. Never a kids profile.
    var otherAccounts: [Session] {
        guard let session else { return [] }
        return servers.filter { $0.id != session.serverKey }.compactMap { server in
            let accounts = server.accounts.filter { KidsPIN.rating(for: $0) == nil }
            return accounts.first { $0.name.caseInsensitiveCompare(session.name) == .orderedSame }
                ?? accounts.first { $0.key == lastProfiles[server.id] } ?? accounts.first
        }
    }

    /// The server and profile a title belongs to: `item.origin`, or the active one.
    func account(_ origin: String?) -> (client: JellyfinClient, session: Session)? {
        guard let origin, origin != session?.key else {
            guard let client, let session else { return nil }
            return (client, session)
        }
        guard let account = accounts.first(where: { $0.key == origin }) else { return nil }
        return (others[origin]?.client ?? otherClient(account, at: account.server), account)
    }

    func client(for item: BaseItem) -> JellyfinClient? { account(item.origin)?.client }

    func serverName(_ origin: String?) -> String {
        let account = origin == nil ? session : accounts.first { $0.key == origin }
        return servers.first { $0.id == account?.serverKey }?.name ?? "Jellyfin"
    }

    private func otherClient(_ account: Session, at address: URL) -> JellyfinClient {
        var client = JellyfinClient(server: address, token: account.token, deviceID: deviceID)
        client.origin = account.key
        return client
    }

    /// Finds the address another server answers at, in the home network or outside; `nil` after three seconds without
    /// an answer. Asked again after a minute.
    func reach(_ account: Session) async -> JellyfinClient? {
        if let known = others[account.key], Date().timeIntervalSince(known.checked) < 60 { return known.client }
        let lan = account.serverID.flatMap { lanAddresses[$0] }?.compactMap(URL.init(string:)) ?? []
        let address = await withTaskGroup(of: URL?.self) { group -> URL? in
            for url in ([account.server] + lan).uniqued() {
                let client = anonymousClient(url)
                group.addTask {
                    guard let info = try? await client.publicInfo(timeout: 3) else { return nil }
                    return account.serverID == nil || info.id == account.serverID ? url : nil
                }
            }
            for await case let url? in group { group.cancelAll(); return url }
            return nil
        }
        guard !Task.isCancelled else { return nil }
        let client = address.map { otherClient(account, at: $0) }
        others[account.key] = (client, Date())
        return client
    }

    // MARK: Home network

    /// LAN addresses seen per server ID, e.g. from discovery during setup.
    private var lanAddresses: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: "lanAddresses") as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "lanAddresses") }
    }

    func noteDiscovered(_ server: DiscoveredServer) {
        guard ServerLocator.isPrivate(server.url) else { return }
        var addresses = lanAddresses
        addresses[server.id] = ([server.url.absoluteString] + (addresses[server.id] ?? [])).uniqued()
        lanAddresses = addresses
    }

    /// At home, talk to the server directly instead of through the internet (and a proxy such as Cloudflare):
    /// faster, no upload limit, and Jellyfin recognises the Apple TV as local.
    func preferHomeNetwork() async {
        guard let session, let serverID = session.serverID else {
            Diagnostics.log("home network: no server id")
            homeAddress = nil
            return
        }
        if ServerLocator.isPrivate(session.server) { homeAddress = nil; return }
        var candidates = (lanAddresses[serverID] ?? []).compactMap(URL.init(string:))
        if candidates.isEmpty {
            // Learn the LAN address once by scanning the local network.
            await LocalNetwork.scan { [weak self] found in
                guard found.id == serverID else { return }
                await self?.noteDiscovered(found)
            }
            candidates = (lanAddresses[serverID] ?? []).compactMap(URL.init(string:))
            Diagnostics.log("home network scan for \(serverID): \(candidates.map(\.absoluteString))")
        }
        for url in candidates {
            if let info = try? await anonymousClient(url).publicInfo(timeout: 2), info.id == serverID {
                if homeAddress != url { Diagnostics.log("home network: \(url.absoluteString)") }
                homeAddress = url
                return
            }
        }
        homeAddress = nil
    }

    func anonymousClient(_ server: URL) -> JellyfinClient {
        JellyfinClient(server: server, deviceID: deviceID)
    }

    // MARK: Accounts

    /// `password` is only passed on to sign in to Jellyseerr with the same account; it is never stored.
    func signIn(server: URL, info: PublicSystemInfo?, result: AuthenticationResult, password: String? = nil) {
        let session = Session(server: server, token: result.accessToken, userID: result.user.id, name: result.user.name,
                              serverID: result.serverId ?? info?.id, serverName: info?.serverName, imageTag: result.user.primaryImageTag)
        store.accounts.removeAll { $0.key == session.key }
        store.accounts.append(session)
        store.activeKey = session.key
        lastProfiles[session.serverKey] = session.key
        persistAccounts()
        remember(KnownServer(id: session.serverID ?? server.absoluteString, name: info?.serverName ?? server.host() ?? "Jellyfin",
                             url: server, version: info?.version))
        preselectedServer = nil
        user = result.user
        note(ViewerLanguages(result.user), of: session.key)
        serverInfo = info
        withAnimation(.easeInOut(duration: 0.4)) {
            addingAccount = false
            choosingProfile = false
            endedKids = nil
            self.session = session
        }
        loadSeerr()
        myList.reset()
        contentChanged()
        if let password {
            Task { await connectSeerrAutomatically(username: result.user.name, password: password, user: result.user) }
        }
    }

    /// Saved profiles grouped by server, in the order the servers were added.
    struct ServerGroup: Identifiable {
        let id: String
        var name: String
        var url: URL
        var accounts: [Session]
    }

    var servers: [ServerGroup] {
        var groups: [ServerGroup] = []
        for account in accounts {
            if let index = groups.firstIndex(where: { $0.id == account.serverKey }) {
                groups[index].accounts.append(account)
            } else {
                let name = account.serverName ?? knownServers.first { $0.id == account.serverKey }?.name ?? account.server.host() ?? "Jellyfin"
                groups.append(ServerGroup(id: account.serverKey, name: name, url: account.server, accounts: [account]))
            }
        }
        return groups
    }

    /// Changes to another server with the profile last used there.
    func switchTo(server: ServerGroup) {
        guard server.id != session?.serverKey, let first = server.accounts.first else { return }
        let last = lastProfiles[server.id]
        switchTo(server.accounts.first { $0.key == last } ?? first)
    }

    /// Opens the onboarding at the server choice to connect one more server.
    func addServer() {
        preselectedServer = nil
        withAnimation { addingAccount = true; choosingProfile = false }
    }

    private var lastProfiles: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "lastProfileByServer") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "lastProfileByServer") }
    }

    func switchTo(_ account: Session) {
        guard !isKids || account.key == session?.key else { return requireParent { [weak self] in self?.performSwitch(to: account) } }
        performSwitch(to: account)
    }

    private func performSwitch(to account: Session) {
        syncPlay.reset()
        PlayerController.forgetPrepared()
        homeAddress = nil
        lastProfiles[account.serverKey] = account.key
        store.activeKey = account.key
        persistAccounts()
        user = nil
        serverInfo = nil
        withAnimation(.easeInOut(duration: 0.4)) {
            session = account
            choosingProfile = false
        }
        loadSeerr()
        myList.reset()
        contentChanged()
        Task { await refreshAccount() }
    }

    /// Opens the onboarding for another profile, starting at the current server's user picker.
    func addProfile() {
        requireParent { [weak self] in self?.performAddProfile() }
    }

    private func performAddProfile() {
        // The server list lives in user defaults, the profiles in the keychain: after a reinstall only the profiles
        // remain, so the active session stands in for its server.
        let current = session ?? store.endedKids
        preselectedServer = knownServers.first { $0.url == current?.server } ?? current.map {
            KnownServer(id: $0.serverID ?? $0.server.absoluteString, name: $0.serverName ?? $0.server.host() ?? $0.server.absoluteString,
                        url: $0.server, version: nil)
        }
        addsFromChoice = choosingProfile
        withAnimation { addingAccount = true; choosingProfile = false }
    }

    /// "Profil hinzufügen" was chosen on "Wer schaut gerade?", so giving up leads back there.
    private var addsFromChoice = false

    func cancelAddingProfile() {
        withAnimation {
            addingAccount = false
            // After the sign-in of a kids profile ended there is no profile to go back to, only the choice.
            if session == nil || addsFromChoice { choosingProfile = true }
        }
    }

    /// The PIN was entered on the page of a kids profile whose sign-in ended. Until a profile is chosen nothing is saved: after a restart the page is back.
    func leaveEndedKids() {
        withAnimation(.easeInOut(duration: 0.4)) {
            endedKids = nil
            choosingProfile = true
        }
    }

    private var leftAt: Date?

    func appLeft() { leftAt = Date() }

    /// Back in the app: meanwhile something may have been watched elsewhere, or the server ended the sign-in. A running film is left alone.
    func appReturned() {
        let away = leftAt.map { Date().timeIntervalSince($0) } ?? 0
        leftAt = nil
        Task { await purchases.appReturned() }
        guard playback == nil, session != nil else { return }
        if away > 60 { contentChanged() }
        Task { await refreshAccount() }
    }

    /// Validates the stored token and loads the user's preferences.
    func refreshAccount() async {
        guard let client, let session else { return }
        do {
            let fresh = try await client.currentUser()
            // The viewer may have switched or signed in again meanwhile; then this is about someone else.
            guard self.session == session else { return }
            user = fresh
            note(ViewerLanguages(fresh), of: session.key)
            let info = try? await client.publicInfo()
            guard self.session == session else { return }
            serverInfo = info
        } catch JellyError.unauthorized {
            guard self.session == session else { return }
            await signOut(expired: true)
        } catch {}
    }

    /// Signs the active profile out on the server and removes it from this Apple TV; `expired` when the server already ended the sign-in itself.
    func signOut(expired: Bool = false) async {
        guard let session else { return }
        syncPlay.reset()
        link.disconnect()
        PlayerController.forgetPrepared()
        // Where the server ended the sign-in, the age limit waits for the profile to sign in again.
        if expired { KidsPIN.signInEnded(session) } else { KidsPIN.setRating(nil, for: session) }
        note(nil, of: session.key)
        let client = client
        store.accounts.removeAll { $0.key == session.key }
        // A kids profile stays the one in use, so a child doesn't land on someone else's.
        if store.endedKids == nil { store.activeKey = store.accounts.first?.key }
        persistAccounts()
        user = nil
        serverInfo = nil
        if store.endedKids != nil {
            playback = nil
            parentAction = nil
            addingAccount = false
            showsPaywall = false
        }
        withAnimation(.easeInOut(duration: 0.4)) {
            endedKids = store.endedKids
            self.session = store.active
            choosingProfile = store.accounts.count > 1
        }
        SecureStore.setData(nil, for: "seerr:\(session.key)")
        // Who signs out takes the lists off this device. Where the server ended the sign-in they stay for a while, and nothing can be sent any more.
        if expired { SyncCenter.shared.signInEnded(session.key) }
        let unsent = expired ? [:] : SyncCenter.shared.forget(session.key)
        myList.forget(session)
        loadSeerr()
        myList.reset()
        contentChanged()
        guard !expired else { return }
        await client?.add(unsent, user: session.userID)
        await client?.logout()
    }

    private static let languagesKey = "viewerLanguages"

    private var knownLanguages: [String: ViewerLanguages] {
        UserDefaults.standard.data(forKey: Self.languagesKey).flatMap { try? JSONDecoder().decode([String: ViewerLanguages].self, from: $0) } ?? [:]
    }

    private func note(_ languages: ViewerLanguages?, of profile: String) {
        var known = knownLanguages
        known[profile] = languages
        UserDefaults.standard.set(try? JSONEncoder().encode(known), forKey: Self.languagesKey)
    }

    /// The languages of the profile a title belongs to (`item.origin`), also right after a switch, at launch and without a connection.
    /// A profile that was never in use here most likely belongs to the same person as the active one.
    func languages(of origin: String?) -> ViewerLanguages {
        if origin == nil || origin == session?.key, let user { return ViewerLanguages(user) }
        let known = knownLanguages
        return (origin ?? session?.key).flatMap { known[$0] } ?? user.map { ViewerLanguages($0) } ?? session.flatMap { known[$0.key] } ?? ViewerLanguages(nil)
    }

    // MARK: Lists kept on the server

    /// Hidden titles, "Meine Liste" and the track rules: what other devices changed comes in, what is missing there goes out.
    func refreshLists() {
        guard let session else { return }
        SyncCenter.shared.refresh(session.key)
        // With "Alle Server anzeigen" those of the other accounts count too, where their server answers.
        for other in combinesServers ? otherAccounts : [] {
            Task { if await reach(other) != nil { SyncCenter.shared.refresh(other.key) } }
        }
    }

    private func loadHidden() {
        justHidden = nil
        hidden = HiddenTitles(session.map { SyncCenter.shared.document(.hidden, of: $0.key) } ?? SyncDocument())
    }

    private func listChanged(_ change: SyncCenter.Change) {
        guard change.kind == .hidden, change.profile == session?.key else { return }
        hidden = HiddenTitles(SyncCenter.shared.document(.hidden, of: change.profile))
        // Played or shown again meanwhile, here or elsewhere: nothing is left to take back.
        if let last = justHidden, !hidden.contains(last.id) { justHidden = nil }
        // A change from elsewhere loads the rows again. One made here leaves its tile in place for a moment first.
        if change.isFromServer { contentChanged() } else { extensionsChanged() }
    }

    private func persistAccounts() {
        others = [:]
        accounts = store.accounts
        if (try? SecureStore.save(store)) == nil {
            // A keychain failure only costs the automatic sign-in on the next launch; the session itself is valid.
            Diagnostics.log("keychain save failed")
        }
    }

    // MARK: Jellyseerr

    private func loadSeerr() {
        seerrPermissions = nil
        seerrRenewedAt = nil
        seerr = session.flatMap { SecureStore.data(for: "seerr:\($0.key)") }.flatMap { try? JSONDecoder().decode(SeerrAccount.self, from: $0) }
    }

    /// The Jellyseerr address this profile used last, to offer it again after signing out or an expired session.
    var lastSeerrServer: URL? {
        session.flatMap { UserDefaults.standard.url(forKey: "seerrServer:\($0.key)") }
    }

    /// Asks Jellyseerr once per connection what the account may do.
    func loadSeerrPermissions() async {
        guard seerrPermissions == nil, let account = seerr else { return }
        do {
            let user = try await account.client.me()
            guard seerr == account else { return }
            seerrPermissions = SeerrPermissions(rawValue: user.permissions ?? 0)
        } catch SeerrError.signedOut {
            await seerrExpired(account)
        } catch {}
    }

    func connectSeerr(_ account: SeerrAccount) {
        guard let session else { return }
        seerrPermissions = nil
        SecureStore.setData(try? JSONEncoder().encode(account), for: "seerr:\(session.key)")
        UserDefaults.standard.set(account.server, forKey: "seerrServer:\(session.key)")
        withAnimation { seerr = account }
    }

    /// Right after a Jellyfin sign-in with a password: signs in to the Jellyseerr next to that server with the same
    /// account, so "Erkunden" works without a second sign-in. Only where the Jellyseerr provably belongs to this
    /// Jellyfin (`SeerrClient.belongs`), and never for accounts with a limit on simultaneous sign-ins – Jellyseerr's
    /// check opens a Jellyfin session of its own that stays until the server restarts and would use up one of them.
    private func connectSeerrAutomatically(username: String, password: String, user: UserDto) async {
        guard let session, seerr == nil else { return }
        #if DEBUG
        // Test runs use real accounts: signing in to their Jellyseerr has to be asked for.
        guard ProcessInfo.processInfo.environment["JELLY_SEERR_AUTO"] != nil else { return }
        #endif
        guard let policy = user.policy, (policy.maxActiveSessions ?? 0) <= 0 else {
            Diagnostics.log("jellyseerr auto: skipped, account allows \(user.policy?.maxActiveSessions.map(String.init) ?? "?") sessions")
            return
        }
        let lan = session.serverID.flatMap { lanAddresses[$0] }?.compactMap(URL.init(string:)) ?? []
        let jellyfin = [session.server] + lan
        guard let (server, _) = await SeerrClient.find(near: jellyfin) else {
            Diagnostics.log("jellyseerr auto: none found")
            return
        }
        guard let settings = try? await SeerrClient(server: server).publicSettings(),
              SeerrClient.belongs(server, settings: settings, to: jellyfin) else {
            Diagnostics.log("jellyseerr auto: \(server.host() ?? "?") not linked to this Jellyfin")
            return
        }
        do {
            let (seerrUser, cookie) = try await SeerrClient(server: server).signIn(username: username, password: password, local: false)
            // The viewer may have switched to another profile meanwhile.
            guard self.session?.key == session.key, seerr == nil else {
                await SeerrClient(server: server, cookie: cookie).signOut()
                return
            }
            connectSeerr(SeerrAccount(server: server, cookie: cookie, user: seerrUser))
            Diagnostics.log("jellyseerr auto-connected \(server.host() ?? "") as \(seerrUser.name)")
        } catch {
            Diagnostics.log("jellyseerr auto: \(error)")
        }
    }

    /// Jellyseerr ends every session after 30 days. The profile then signs in again by itself where it can; otherwise
    /// "Erkunden" asks for it. Several pages may notice at once: they all wait for the same attempt.
    func seerrExpired(_ account: SeerrAccount) async {
        while let seerrRenewal { await seerrRenewal.value }
        guard seerr == account else { return }
        let renewal = Task {
            await renewSeerr(account)
            seerrRenewal = nil
        }
        seerrRenewal = renewal
        await renewal.value
    }

    /// One question to the connected Jellyseerr. If its session has ended, it is asked again after signing in anew.
    func askSeerr<Answer>(_ question: (SeerrClient) async throws -> Answer) async throws -> Answer {
        guard let account = seerr else { throw SeerrError.signedOut }
        do {
            return try await question(account.client)
        } catch SeerrError.signedOut {
            await seerrExpired(account)
            guard let renewed = seerr else { throw SeerrError.signedOut }
            return try await question(renewed.client)
        }
    }

    private func renewSeerr(_ account: SeerrAccount) async {
        guard let session, let client else { return }
        Diagnostics.log("jellyseerr session expired")
        // A session that ends right after it was renewed would go round in circles.
        if account.belongs(toJellyfinUser: session.name), seerrRenewedAt.map({ Date.now.timeIntervalSince($0) > 300 }) ?? true {
            do {
                // Like the automatic sign-in: Jellyseerr's Jellyfin session would use up one of a limited account's places.
                let limit = try await client.currentUser().policy?.maxActiveSessions ?? 0
                guard limit <= 0 else { throw SeerrError.signedOut }
                let (user, cookie) = try await account.client.signedOut.signIn { try await client.quickConnectAuthorize(code: $0) }
                let renewed = SeerrAccount(server: account.server, cookie: cookie, user: user)
                guard user.id == account.userID, self.session?.key == session.key, seerr == account else {
                    await renewed.client.signOut()
                    throw SeerrError.signedOut
                }
                seerrRenewedAt = .now
                connectSeerr(renewed)
                seerrPermissions = user.permissions.map(SeerrPermissions.init(rawValue:))
                contentChanged()
                Diagnostics.log("jellyseerr session renewed")
                return
            } catch {
                Diagnostics.log("jellyseerr renewal: \(error)")
            }
        }
        // The viewer may have switched to another profile or signed in again meanwhile.
        if self.session?.key == session.key, seerr == account { await disconnectSeerr(expired: true) }
    }

    /// Signs out of Jellyseerr; `expired` when Jellyseerr already ended the session itself.
    func disconnectSeerr(expired: Bool = false) async {
        guard let session, let account = seerr else { return }
        SecureStore.setData(nil, for: "seerr:\(session.key)")
        seerrPermissions = nil
        withAnimation { seerr = nil }
        if !expired { await account.client.signOut() }
    }

    func forget(_ server: KnownServer) {
        knownServers.removeAll { $0.id == server.id }
        persistServers()
    }

    private func remember(_ server: KnownServer) {
        knownServers.removeAll { $0.id == server.id || $0.url == server.url }
        knownServers.insert(server, at: 0)
        persistServers()
    }

    private func persistServers() {
        UserDefaults.standard.set(try? JSONEncoder().encode(knownServers), forKey: "knownServers")
    }

    // MARK: Playback & content

    func play(_ item: BaseItem, fromBeginning: Bool = false, mediaSourceID: String? = nil) {
        if item.isExtra { return playExtra(item, of: nil, fromBeginning: fromBeginning) }
        // Without a running trial or the full version, playing asks for one of them first.
        guard purchases.access.canPlay else {
            showsPaywall = true
            return
        }
        let start = fromBeginning || item.progress > 0.97 ? 0 : item.resumeSeconds
        // In a FaceTime call the system asks whether to start for everyone (SharePlay).
        // It and SyncPlay go through the active server; a title of another one plays for this device alone.
        if item.origin == nil, sharePlay.isEligible, offlineCopy(item) == nil {
            Task {
                if await sharePlay.offer(item, seconds: start) { return }
                playback = PlaybackRequest(item: item, fromBeginning: fromBeginning, mediaSourceID: mediaSourceID)
            }
            return
        }
        // (The detail page always names a version; for the others it is the title that counts.)
        // In a SyncPlay group the title starts for everyone; the server then tells each member – this device too – to open it.
        if item.origin == nil, syncPlay.group != nil {
            groupVersion = mediaSourceID.map { (item.id, $0) }
            syncPlay.start(item, at: start)
            return
        }
        let offline = offlineCopy(item).flatMap { mediaSourceID == nil || mediaSourceID == $0.source.id ? $0 : nil }
        playback = PlaybackRequest(item: item, fromBeginning: fromBeginning, mediaSourceID: mediaSourceID, offline: offline)
    }

    /// A trailer or other bonus material from a title's page. It plays on this device alone, also during a call or in a group.
    func playExtra(_ extra: BaseItem, of title: BaseItem?, fromBeginning: Bool = false) {
        guard purchases.access.canPlay else {
            showsPaywall = true
            return
        }
        playback = PlaybackRequest(item: extra, fromBeginning: fromBeginning, extraOf: title)
    }

    /// The iPhone (or Jellyfin's own remote control) told this device to play something.
    func playRemotely(itemID: String, seconds: Double?) async {
        guard purchases.access.canPlay, let client, let session,
              let item = try? await client.item(user: session.userID, id: itemID) else { return }
        choosingProfile = false
        if item.isSeries { await playSeries(item); return }
        playback = PlaybackRequest(item: item, fromBeginning: seconds == 0, startSeconds: seconds)
    }

    private var groupVersion: (item: String, version: String)?

    /// The SyncPlay group picked a title: open it at the group's second and wait for the others.
    func playForGroup(itemID: String, seconds: Double) async {
        guard purchases.access.canPlay else { showsPaywall = true; return }
        guard let item = await linked(itemID) else { return }
        // Whoever picked the title watches the version picked; the others get the usual one.
        let version = groupVersion?.item == itemID ? groupVersion?.version : nil
        groupVersion = nil
        playback = PlaybackRequest(item: item, mediaSourceID: version, startSeconds: seconds, startsPaused: true)
    }

    /// A group exists on this device, whether or not the title that plays belongs to it (`PlayerController.isInGroup`).
    var hasGroup: Bool { syncPlay.group != nil || sharePlay.isActive }

    private var playsTogether: Bool { playback?.item.origin == nil && playback?.item.isExtra != true }

    /// Opens the line to the server for the active profile (remote control, SyncPlay).
    func connectLink() {
        link.onSyncPlay = { [weak self] type, data in self?.syncPlay.handle(type, data) }
        if PlaybackHub.shared.coordinators.isEmpty {
            PlaybackHub.shared.coordinators = [{ [weak self] in self?.playsTogether == true && self?.sharePlay.isActive == true ? self?.sharePlay : nil },
                                               { [weak self] in self?.playsTogether == true && self?.syncPlay.group != nil ? self?.syncPlay : nil }]
            sharePlay.listen()
        }
        link.connect()
        #if DEBUG
        // Simulator testing only: JELLY_SYNCPLAY joins the first SyncPlay group that appears on the server.
        if ProcessInfo.processInfo.environment["JELLY_SYNCPLAY"] != nil, !debugJoining {
            debugJoining = true
            Task {
                for _ in 0..<60 where syncPlay.group == nil {
                    await syncPlay.refresh()
                    if let group = syncPlay.available.first { await syncPlay.join(group) }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        #endif
    }

    /// Right after the first sign-in, the App Store version presents its subscription offer once; later playback asks again.
    func offerTrialIfNeeded() async {
        #if DEBUG
        // Screens of the offer in every state (with JELLY_ACCESS): JELLY_PAYWALL opens it after signing in.
        if ProcessInfo.processInfo.environment["JELLY_PAYWALL"] != nil, session != nil { showsPaywall = true; return }
        #endif
        guard purchases.isActive, session != nil, !UserDefaults.standard.bool(forKey: "trialOffered") else { return }
        for _ in 0..<20 where purchases.access == .checking { try? await Task.sleep(for: .milliseconds(250)) }
        guard purchases.access == .notSubscribed else { return }
        UserDefaults.standard.set(true, forKey: "trialOffered")
        showsPaywall = true
    }

    func contentChanged() {
        refreshID = UUID()
        extensionsChanged()
    }

    /// Only what stands outside of Jelly.
    func extensionsChanged() {
        // Keeps "Weiterschauen" on the Apple TV home screen current.
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #else
        // … and the "Weiterschauen" widget on iPhone, iPad and Mac.
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// Approves the Apple TV's code with the active profile – only where this profile signs in to the same server.
    func approve(_ link: SignInLink) async throws {
        guard let client, let session else { throw JellyError.unauthorized }
        guard link.serverID == nil || session.serverID == nil || link.serverID == session.serverID else { throw JellyError.wrongServer }
        try await client.quickConnectAuthorize(code: link.code)
    }

    func setWatched(_ item: BaseItem, _ watched: Bool) async {
        guard let (client, session) = account(item.origin) else { return }
        let done = (try? await client.setPlayed(user: session.userID, id: item.id, watched)) != nil
        if watched, done { noteWatched(item, in: session.key) }
        myList.noteEdit()
        contentChanged()
    }

    func setFavorite(_ item: BaseItem, _ favorite: Bool) async {
        guard let (client, session) = account(item.origin) else { return }
        try? await client.setFavorite(user: session.userID, id: item.id, favorite)
        contentChanged()
    }

    /// Links from the Top Shelf: `jelly://play/<id>` starts playback, `jelly://item/<id>` opens the detail page.
    func open(_ url: URL) async {
        if let link = SignInLink(url) {
            pendingSignIn = link
            return
        }
        if url.scheme == "jelly", url.host() == "downloads" {
            NotificationCenter.default.post(name: Notification.Name("jellyShowDownloads"), object: nil)
            return
        }
        guard url.scheme == "jelly", let action = url.host(), let id = url.pathComponents.dropFirst().first,
              let item = await linked(id) else { return }
        choosingProfile = false
        if action == "play" {
            // A series from "Neu in deiner Mediathek" starts with its next episode.
            if item.isSeries { await playSeries(item) } else { play(item) }
        } else {
            pendingOpen = item
        }
    }

    /// A title named from outside (link, Spotlight, Handoff, notification). The server answers for one title without looking at the age limit of a
    /// kids profile, so what is above it doesn't open.
    func linked(_ id: String) async -> BaseItem? {
        guard let client, let session, let item = try? await client.item(user: session.userID, id: id) else { return nil }
        guard isKids else { return item }
        return await client.singles([id], user: session.userID).first
    }

    #if DEBUG
    /// Simulator testing only: JELLY_OPEN / JELLY_PLAY take an item id from the launch environment.
    func runDebugActions() async {
        let env = ProcessInfo.processInfo.environment
        guard let client, let session else { return }
        // JELLY_KIDS=<rating name>:<pin> turns the profile into a kids profile, JELLY_KIDS=off ends it.
        if let kids = env["JELLY_KIDS"] {
            let parts = kids.split(separator: ":").map(String.init)
            if parts.count == 2, let ratings = try? await client.parentalRatings() { enableKids(rating: parts[0], pin: parts[1], ratings: ratings) }
            if kids == "off" { disableKids() }
        }
        if let id = env["JELLY_OPEN"] { pendingOpen = try? await client.item(user: session.userID, id: id) }
        if let id = env["JELLY_PLAY"], let item = try? await client.item(user: session.userID, id: id) { play(item) }
    }

    /// Simulator testing only: JELLY_SECOND_SERVER=http://… adds that server with the same user, without switching to it.
    private func debugSecondLogin() async {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["JELLY_SECOND_SERVER"], address.hasPrefix("http"), let username = env["JELLY_USER"],
              let (url, info) = try? await ServerLocator.resolve(address), !store.accounts.contains(where: { $0.serverID == info.id }),
              let result = try? await anonymousClient(url).authenticate(username: username, password: env["JELLY_PASSWORD"] ?? "") else { return }
        store.accounts.append(Session(server: url, token: result.accessToken, userID: result.user.id, name: result.user.name,
                                      serverID: info.id, serverName: info.serverName, imageTag: result.user.primaryImageTag))
        persistAccounts()
        contentChanged()
    }

    /// Simulator testing only: JELLY_SERVER / JELLY_USER / JELLY_PASSWORD from the launch environment.
    private func debugAutoLogin() {
        let env = ProcessInfo.processInfo.environment
        guard session == nil, let address = env["JELLY_SERVER"], let username = env["JELLY_USER"] else { return }
        Task {
            do {
                let (url, info) = try await ServerLocator.resolve(address)
                // An API key instead of a password: JELLY_TOKEN plus the user's id in JELLY_USER.
                if let token = env["JELLY_TOKEN"] {
                    let json = ["AccessToken": token, "ServerId": info.id, "User": ["Id": username, "Name": username]] as [String: Any]
                    let result = try JSONDecoder.jellyfin.decode(AuthenticationResult.self, from: JSONSerialization.data(withJSONObject: json))
                    signIn(server: url, info: info, result: result)
                    return
                }
                let password = env["JELLY_PASSWORD"] ?? ""
                let result = try await anonymousClient(url).authenticate(username: username, password: password)
                signIn(server: url, info: info, result: result, password: password)
                await debugSecondLogin()
            } catch {
                print("[Jelly] Debug login failed: \(error)")
            }
        }
    }
    #endif
}

extension AppModel {
    /// Plays the next unwatched episode of a series, or its first episode.
    func playSeries(_ series: BaseItem) async {
        guard let (client, session) = account(series.origin) else { return }
        if let next = try? await client.nextUp(user: session.userID, seriesID: series.id, limit: 1).first {
            play(next)
        } else if let first = try? await client.episodes(user: session.userID, seriesID: series.id).first {
            play(first)
        }
    }
}
