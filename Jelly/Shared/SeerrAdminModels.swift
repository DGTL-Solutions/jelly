import SwiftUI

// What the Jellyseerr settings, the options for a wish and "Server & Updates" show, for both the Apple TV and the
// touch layout.

func describe(_ error: Error) -> String { (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }

/// The choices for one wish: which server, quality and folder. Loaded when a title's page opens, so the menu behind the
/// button is ready when it is held.
@MainActor
final class WishChoices: ObservableObject {
    @Published var options = WishOptions()
    @Published private(set) var details: SeerrClient.ServiceDetails?
    @Published private(set) var loading = false
    /// Radarr or Sonarr didn't answer.
    @Published private(set) var failed = false
    @Published private var services: [SeerrClient.Service] = []
    private var permissions: SeerrPermissions = []
    private var client: SeerrClient?
    private var series = false

    func load(_ title: SeerrClient.Title, model: AppModel) async {
        guard client == nil, model.seerr != nil else { return }
        await model.loadSeerrPermissions()
        guard let granted = model.seerrPermissions, granted.canChooseOptions || granted.canRequest4K(series: title.isSeries),
              let found = try? await model.askSeerr({ try await $0.services(series: title.isSeries) }), !found.isEmpty,
              let account = model.seerr else { return }
        (client, series, permissions, services) = (account.client, title.isSeries, granted, found)
        await loadDetails()
    }

    var canChoose: Bool { permissions.canChooseOptions && !candidates.isEmpty }
    var can4K: Bool { permissions.canRequest4K(series: series) && services.contains { $0.is4k == true } }
    var isAvailable: Bool { canChoose || can4K }

    /// The servers for the chosen kind of wish.
    var candidates: [SeerrClient.Service] { services.filter { ($0.is4k ?? false) == options.is4K } }
    /// The server a wish goes to when none is chosen.
    private var standard: SeerrClient.Service? { candidates.first { $0.isDefault == true } }
    var server: SeerrClient.Service? { candidates.first { $0.id == options.serverID } ?? standard ?? candidates.first }

    var profiles: [SeerrClient.Profile] { details?.profiles ?? [] }
    var folders: [SeerrClient.RootFolder] { details?.rootFolders ?? [] }

    /// "Voreingestellt · HD-1080p". Series may have a second default for anime, so theirs isn't named.
    var standardProfile: String { standardLabel(series ? nil : profiles.first { $0.id == details?.server.activeProfileId }?.name) }
    var standardFolder: String { standardLabel(series ? nil : details?.server.activeDirectory) }
    private func standardLabel(_ name: String?) -> String {
        let label = String(localized: "Voreingestellt", comment: "Option: whatever the server has set as default, e.g. Voreingestellt · HD-1080p")
        return name.map { "\(label) · \($0)" } ?? label
    }

    func profileName(_ id: Int?) -> String { profiles.first { $0.id == id }?.name ?? standardProfile }
    func folderName(_ path: String?) -> String { path ?? standardFolder }

    /// What to send: without a default server Jellyseerr has to be told whose profile and folder these are.
    var request: WishOptions {
        var request = options
        if standard == nil, request.profileID != nil || request.rootFolder != nil { request.serverID = server?.id }
        return request
    }

    /// Back to the server's own defaults.
    func reset() {
        let before = server?.id
        options = WishOptions()
        if server?.id != before { Task { await loadDetails() } }
    }

    /// Only another quality, everything else as usual.
    func pick(_ profile: SeerrClient.Profile) { options = WishOptions(is4K: options.is4K, serverID: options.serverID, profileID: profile.id) }

    func setServer(_ id: Int) async {
        guard id != server?.id else { return }
        options = WishOptions(is4K: options.is4K, serverID: id == standard?.id ? nil : id)
        await loadDetails()
    }

    func set4K(_ on: Bool) async {
        guard on != options.is4K else { return }
        options = WishOptions(is4K: on)
        await loadDetails()
    }

    func loadDetails() async {
        details = nil
        failed = false
        guard canChoose, let client, let server else { return }
        loading = true
        defer { loading = false }
        let loaded = try? await client.serviceDetails(server.id, series: series)
        // Another server was chosen meanwhile.
        guard server.id == self.server?.id else { return }
        details = loaded
        failed = loaded == nil
    }
}

/// One Radarr or Sonarr entry of Jellyseerr's settings; every change is saved at once.
@MainActor
final class ServiceEditor: ObservableObject, Identifiable {
    @Published private(set) var settings: SeerrClient.ServiceSettings
    @Published private(set) var details: SeerrClient.ServiceDetails?
    @Published private(set) var failed = false
    @Published private(set) var saving = false
    @Published var error: String?
    private let client: SeerrClient

    init(_ settings: SeerrClient.ServiceSettings, client: SeerrClient) {
        self.settings = settings
        self.client = client
    }

    var profiles: [SeerrClient.Profile] { details?.profiles ?? [] }
    var folders: [String] { details?.rootFolders.map(\.path) ?? [] }

    func load() async {
        guard details == nil else { return }
        failed = false
        details = try? await client.serviceDetails(settings.id, series: settings.isSeries)
        failed = details == nil
    }

    func profileName(_ id: Int?) -> String {
        guard let id else { return "–" }
        return profiles.first { $0.id == id }?.name ?? (id == settings.profileID ? settings.raw["activeProfileName"] as? String : nil) ?? "–"
    }

    func setProfile(_ id: Int) { if let profile = profiles.first(where: { $0.id == id }) { change { $0.setProfile(profile) } } }
    func setAnimeProfile(_ id: Int?) { change { settings in settings.setAnimeProfile(self.profiles.first { $0.id == id }) } }

    /// The entry as Jellyseerr has it now, unless a change is on its way there.
    func update(_ current: SeerrClient.ServiceSettings) { if !saving { settings = current } }

    /// Shows the change right away and takes it back when Jellyseerr refuses it. Jellyseerr only takes whole entries, so
    /// the change goes into a fresh copy: whatever was changed elsewhere meanwhile stays.
    func change(_ edit: @escaping (inout SeerrClient.ServiceSettings) -> Void) {
        guard !saving else { return }
        let before = settings
        edit(&settings)
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                guard var current = try await client.serviceSettings(series: before.isSeries).first(where: { $0.id == before.id }) else {
                    throw SeerrError.server(404, nil)
                }
                edit(&current)
                try await client.save(current)
                settings = current
                Diagnostics.log("jellyseerr settings saved for \(current.name)")
            } catch {
                settings = before
                self.error = describe(error)
            }
        }
    }

    static let availabilities = ["announced", "inCinemas", "released"]
    static func availabilityName(_ value: String) -> String {
        switch value {
        case "announced": String(localized: "Ab Ankündigung", comment: "Radarr minimum availability: announced")
        case "inCinemas": String(localized: "Ab Kinostart", comment: "Radarr minimum availability: in cinemas")
        default: String(localized: "Ab Veröffentlichung", comment: "Radarr minimum availability: released on disc or streaming")
        }
    }
}

/// Everything on Jellyseerr's settings page that needs an admin.
@MainActor
final class SeerrAdmin: ObservableObject {
    @Published private(set) var services: [ServiceEditor] = []
    @Published private(set) var main: SeerrClient.MainSettings?
    @Published private(set) var jobs: [SeerrClient.Job: Bool] = [:]
    @Published private(set) var loaded = false
    @Published var error: String?
    private var client: SeerrClient?

    func load(_ model: AppModel) async {
        await model.loadSeerrPermissions()
        guard model.seerrPermissions?.isAdmin == true, let account = model.seerr else { return }
        let client = account.client
        // Editors keep their session, so a renewed one needs new editors.
        let renewed = self.client.map { $0.cookie != client.cookie } ?? true
        self.client = client
        error = nil
        do {
            async let movies = client.serviceSettings(series: false)
            async let series = client.serviceSettings(series: true)
            let all = try await movies + series
            // Coming back from a subpage keeps the open editors.
            if all.map(\.name) != services.map(\.settings.name) || services.isEmpty || renewed {
                services = all.map { ServiceEditor($0, client: client) }
            } else {
                for (editor, current) in zip(services, all) { editor.update(current) }
            }
            main = try? await client.mainSettings()
            jobs = (try? await client.jobs()) ?? [:]
            loaded = true
        } catch SeerrError.signedOut {
            await model.seerrExpired(account)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = describe(error)
        }
    }

    /// Keeps the state of running jobs current while the page is open.
    func follow() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(jobs.values.contains(true) ? 3 : 20))
            guard !Task.isCancelled, let client, let fresh = try? await client.jobs() else { continue }
            jobs = fresh
        }
    }

    func set(_ key: String, _ path: WritableKeyPath<SeerrClient.MainSettings, Bool?>, _ value: Bool) {
        guard let client, let before = main else { return }
        main?[keyPath: path] = value
        error = nil
        Task {
            do { try await client.saveMain([key: value]) } catch {
                main = before
                self.error = describe(error)
            }
        }
    }

    func run(_ job: SeerrClient.Job) {
        guard let client, jobs[job] != true else { return }
        jobs[job] = true
        error = nil
        Task {
            do {
                try await client.run(job)
                try? await Task.sleep(for: .seconds(2))
                if let fresh = try? await client.jobs() { jobs = fresh }
            } catch {
                jobs[job] = false
                self.error = describe(error)
            }
        }
    }
}

extension AppModel {
    /// The hosts on which Radarr and Sonarr may answer when Jellyseerr only knows them by an address of its own machine.
    var serverHosts: [String] {
        [seerr?.server, homeAddress, session?.server].compactMap { $0?.host(percentEncoded: false) }.uniqued()
    }

    /// Whether the active profile administers its Jellyfin server.
    var administersServer: Bool { user?.policy?.isAdministrator == true && !isKids }
}

/// The indexers of one Radarr or Sonarr.
@MainActor
final class IndexerList: ObservableObject {
    enum State: Equatable { case loading, unreachable, ready }
    enum TestResult: Equatable { case running, passed, failed(String) }

    @Published private(set) var state = State.loading
    @Published private(set) var indexers: [ServarrClient.Indexer] = []
    @Published private(set) var tests: [Int: TestResult] = [:]
    @Published var error: String?
    private var client: ServarrClient?
    private var saving = false

    func load(_ settings: SeerrClient.ServiceSettings, near hosts: [String]) async {
        guard client == nil else { return }
        state = .loading
        error = nil
        guard let found = await ServarrClient.connect(settings, near: hosts) else { state = .unreachable; return }
        do {
            indexers = try await found.indexers()
            client = found
            state = .ready
        } catch {
            self.error = describe(error)
            state = .unreachable
        }
    }

    func change(_ id: Int, _ edit: (inout ServarrClient.Indexer) -> Void) {
        guard !saving, let client, let index = indexers.firstIndex(where: { $0.id == id }) else { return }
        let before = indexers[index]
        edit(&indexers[index])
        let changed = indexers[index]
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do { try await client.save(changed) } catch {
                if let index = indexers.firstIndex(where: { $0.id == id }) { indexers[index] = before }
                self.error = describe(error)
            }
        }
    }

    func test(_ id: Int) {
        guard let client, tests[id] != .running, let indexer = indexers.first(where: { $0.id == id }) else { return }
        tests[id] = .running
        Task {
            do {
                try await client.test(indexer)
                tests[id] = .passed
            } catch { tests[id] = .failed(describe(error)) }
        }
    }
}

/// "Server & Updates": which versions run, what is newer, and the updates that can be started from here. Jellyfin and
/// Jellyseerr have no way to update themselves; their plugins, Radarr and Sonarr do.
@MainActor
final class ServerCare: ObservableObject {
    struct Component: Identifiable {
        enum Kind: Hashable { case jellyfin, jellyseerr, servarr(series: Bool, id: Int) }
        var kind: Kind
        var name: String
        var version: String?
        var newest: String?
        /// Jellyseerr only says that there is something newer.
        var hasUpdate = false
        var updatesItself = false
        var installing = false
        var id: Kind { kind }

        var state: String {
            if installing { return String(localized: "Wird aktualisiert …", comment: "Server update is being installed") }
            guard let version else { return String(localized: "Nicht erreichbar") }
            guard hasUpdate else { return version }
            return newest.map { "\(version) → \($0)" } ?? String(localized: "\(version) · Update verfügbar", comment: "Installed version, a newer one exists")
        }
    }

    @Published private(set) var components: [Component] = []
    @Published private(set) var plugins: [JellyfinClient.PluginUpdate] = []
    @Published private(set) var installingPlugins = false
    @Published private(set) var needsRestart = false
    @Published private(set) var restarting = false
    @Published private(set) var viewers = 0
    @Published private(set) var loaded = false
    @Published var message: String?
    private var arrs: [Component.Kind: ServarrClient] = [:]

    /// Something is newer that can only be updated where the servers run.
    var needsHandwork: Bool { components.contains { $0.hasUpdate && !$0.updatesItself } }

    func load(_ model: AppModel) async {
        await model.loadSeerrPermissions()
        async let jellyfin = jellyfinState(model)
        async let others = seerrStates(model)
        let found = await [jellyfin].compactMap { $0 } + others
        // An installation that was started here is followed by its own task.
        components = found.map { fresh in components.first { $0.id == fresh.id && $0.installing } ?? fresh }
        loaded = true
    }

    private func jellyfinState(_ model: AppModel) async -> Component? {
        guard model.administersServer, let client = model.client else { return nil }
        async let updates = try? client.pluginUpdates()
        async let watching = try? client.viewerCount()
        let info = try? await client.systemInfo()
        plugins = await updates ?? []
        viewers = await watching ?? 0
        needsRestart = info?.hasPendingRestart ?? false
        // Jellyfin doesn't know about newer versions of itself, and Jelly asks nobody but the viewer's own servers.
        return Component(kind: .jellyfin, name: "Jellyfin", version: info?.version)
    }

    private func seerrStates(_ model: AppModel) async -> [Component] {
        guard model.seerrPermissions?.isAdmin == true, let account = model.seerr else { return [] }
        let client = account.client, hosts = model.serverHosts
        async let status = try? client.status()
        async let movies = try? client.serviceSettings(series: false)
        async let series = try? client.serviceSettings(series: true)
        let services = (await movies ?? []) + (await series ?? [])
        let states = await withTaskGroup(of: (Int, Component, ServarrClient?).self) { group in
            for (index, service) in services.enumerated() {
                group.addTask {
                    var component = Component(kind: .servarr(series: service.isSeries, id: service.id), name: service.name)
                    guard let arr = await ServarrClient.connect(service, near: hosts), let status = try? await arr.status() else { return (index, component, nil) }
                    component.version = status.version
                    component.newest = try? await arr.newestVersion()
                    component.hasUpdate = Version.isOlder(status.version, than: component.newest ?? "")
                    component.updatesItself = status.updatesItself
                    return (index, component, arr)
                }
            }
            var states: [(Int, Component, ServarrClient?)] = []
            for await state in group { states.append(state) }
            return states.sorted { $0.0 < $1.0 }
        }
        for (_, component, arr) in states { arrs[component.kind] = arr }
        let seerr = await status
        // Two entries for the same Radarr (HD and 4K profiles) are one server.
        var seen: Set<URL> = []
        let unique = states.filter { state in state.2.map { seen.insert($0.server).inserted } ?? true }.map(\.1)
        return [Component(kind: .jellyseerr, name: "Jellyseerr", version: seerr?.version, hasUpdate: seerr?.updateAvailable ?? false)] + unique
    }

    /// Has Radarr or Sonarr install its update and waits until it is back with another version.
    func install(_ kind: Component.Kind) {
        guard let arr = arrs[kind], let index = components.firstIndex(where: { $0.kind == kind }), !components[index].installing else { return }
        let before = components[index].version, name = components[index].name
        components[index].installing = true
        message = nil
        Task {
            @MainActor func finish(_ version: String?) {
                guard let index = components.firstIndex(where: { $0.kind == kind }) else { return }
                components[index].installing = false
                if let version {
                    components[index].version = version
                    components[index].hasUpdate = Version.isOlder(version, than: components[index].newest ?? "")
                }
            }
            do {
                try await arr.installUpdate()
                for _ in 0..<60 {
                    try await Task.sleep(for: .seconds(5))
                    if let status = try? await arr.status(), status.version != before {
                        finish(status.version)
                        message = String(localized: "\(name) läuft jetzt mit Version \(status.version).")
                        return
                    }
                }
                finish(nil)
                message = String(localized: "\(name) hat das Update nach fünf Minuten noch nicht gemeldet. Sieh dort im Protokoll nach.")
            } catch {
                finish(nil)
                message = describe(error)
            }
        }
    }

    func updatePlugins(_ model: AppModel) {
        guard let client = model.client, !installingPlugins, !plugins.isEmpty else { return }
        installingPlugins = true
        message = nil
        Task {
            defer { installingPlugins = false }
            var failed: [String] = []
            for plugin in plugins {
                do { try await client.install(plugin) } catch { failed.append(plugin.name) }
            }
            plugins = plugins.filter { failed.contains($0.name) }
            if !failed.isEmpty { message = String(localized: "Nicht aktualisiert: \(failed.joined(separator: ", "))", comment: "List of plugins whose update failed") }
            // The new versions load with the next start.
            let pending = (try? await client.systemInfo())?.hasPendingRestart == true
            needsRestart = needsRestart || failed.isEmpty || pending
        }
    }

    func restartJellyfin(_ model: AppModel) {
        guard let client = model.client, !restarting else { return }
        restarting = true
        message = nil
        Task {
            defer { restarting = false }
            do { try await client.restart() } catch { message = describe(error); return }
            // It keeps answering for a moment before it goes down.
            try? await Task.sleep(for: .seconds(8))
            for _ in 0..<60 {
                if let info = try? await client.systemInfo(), info.hasPendingRestart != true {
                    needsRestart = false
                    message = String(localized: "Jellyfin läuft wieder.")
                    await load(model)
                    return
                }
                try? await Task.sleep(for: .seconds(3))
            }
            message = String(localized: "Jellyfin antwortet nach dem Neustart noch nicht.")
        }
    }

    func scanLibrary(_ model: AppModel) {
        guard let client = model.client else { return }
        Task {
            do {
                try await client.scanLibrary()
                message = String(localized: "Jellyfin liest die Bibliothek neu ein.")
            } catch { message = describe(error) }
        }
    }

    var restartWarning: String {
        switch viewers {
        case 0: String(localized: "Jellyfin ist danach für etwa eine Minute nicht erreichbar.")
        case 1: String(localized: "Gerade schaut jemand. Die Wiedergabe bricht beim Neustart ab.")
        default: String(localized: "Gerade schauen \(viewers) Personen. Die Wiedergabe bricht beim Neustart ab.")
        }
    }

    static var handwork: String {
        String(localized: "Jellyfin und Jellyseerr können sich nicht selbst aktualisieren, ebenso Radarr und Sonarr in Docker. Spiele diese Updates dort ein, wo die Server laufen: in Docker mit dem neuen Image, sonst mit dem Installationsprogramm oder der Paketverwaltung.")
    }
}

// MARK: - Texts for both layouts

enum IndexerTexts {
    static var rss: String { String(localized: "Neue Veröffentlichungen (RSS)", comment: "Indexer switch: check for new releases regularly") }
    static var automatic: String { String(localized: "Automatische Suche", comment: "Indexer switch") }
    static var interactive: String { String(localized: "Manuelle Suche", comment: "Indexer switch: interactive search in Radarr/Sonarr") }
    static var priority: String { String(localized: "1 kommt zuerst, 50 zuletzt. Sie zählt nur, wenn zwei Indexer dasselbe gleich gut anbieten.") }

    static func unreachable(_ name: String) -> String {
        String(localized: "\(name) ist von diesem Gerät aus nicht erreichbar. Indexer liegen nicht in Jellyseerr, sondern in \(name) selbst; dafür musst du im Heimnetz oder per VPN verbunden sein.")
    }
    static func none(_ name: String) -> String { String(localized: "In \(name) ist noch kein Indexer eingerichtet.") }
    static func footer(_ name: String) -> String {
        String(localized: "Neue Indexer richtest du in \(name) oder Prowlarr ein. Verwaltet Prowlarr deine Indexer, kann es Änderungen von hier beim nächsten Abgleich überschreiben.")
    }
    static func result(_ result: IndexerList.TestResult?) -> String? {
        switch result {
        case nil: nil
        case .running: String(localized: "Läuft …", comment: "A job is running")
        case .passed: String(localized: "In Ordnung", comment: "Connection test passed")
        case .failed: String(localized: "Fehlgeschlagen", comment: "Connection test failed")
        }
    }
}

enum WishTexts {
    static var failed: String { String(localized: "Radarr oder Sonarr antwortet gerade nicht. Der Wunsch geht auch so, dann mit den Standardwerten.") }
}
