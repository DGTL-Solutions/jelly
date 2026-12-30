import SwiftUI

/// Everything about Jellyseerr: for its admins the settings for films and series, indexers and jobs, for everyone the
/// connection. Opens from "Erkunden" and from the settings.
struct SeerrSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(SeerrSuggestions.settingKey) private var seerrSuggestions = false
    @StateObject private var admin = SeerrAdmin()

    private var isAdmin: Bool { model.seerrPermissions?.isAdmin == true }

    var body: some View {
        SettingsPage("Jellyseerr") {
            if let error = admin.error { SettingsProblem(error) }
            if isAdmin {
                if admin.loaded {
                    ForEach(admin.services) { ServiceSection(editor: $0) }
                    general
                    jobs
                } else if admin.error == nil {
                    SettingsLoadingRow()
                }
            }
            if isAdmin || model.administersServer { ServerCareLinkSection() }
            connection
        }
        .task(id: model.seerr) {
            await admin.load(model)
            await admin.follow()
        }
    }

    @ViewBuilder private var general: some View {
        if let main = admin.main {
            SettingsSection(String(localized: "Wünsche", comment: "Settings section: options for wishes (requests)")) {
                SettingsToggle(String(localized: "Einzelne Staffeln erlauben"), isOn: Binding(get: { main.partialRequestsEnabled ?? true },
                    set: { admin.set("partialRequestsEnabled", \.partialRequestsEnabled, $0) }))
                SettingsToggle(String(localized: "Specials erlauben", comment: "Allow wishing for season 0"), isOn: Binding(get: { main.enableSpecialEpisodes ?? false },
                    set: { admin.set("enableSpecialEpisodes", \.enableSpecialEpisodes, $0) }))
                SettingsToggle(String(localized: "Vorhandene Titel ausblenden"), isOn: Binding(get: { main.hideAvailable ?? false },
                    set: { admin.set("hideAvailable", \.hideAvailable, $0) }))
            }
        }
    }

    @ViewBuilder private var jobs: some View {
        if !admin.jobs.isEmpty {
            SettingsSection(String(localized: "Abgleich", comment: "Settings section: Jellyseerr's sync jobs"),
                            footer: String(localized: "Läuft regelmäßig von selbst. Hier startest du einen Abgleich sofort, zum Beispiel wenn ein neuer Titel in Jellyseerr noch fehlt.")) {
                ForEach(SeerrClient.Job.allCases.filter { admin.jobs[$0] != nil }) { job in
                    Button { admin.run(job) } label: {
                        SettingsRowLabel(job.title, icon: "arrow.triangle.2.circlepath",
                                         value: admin.jobs[job] == true ? String(localized: "Läuft …", comment: "A job is running") : nil)
                    }
                }
            }
        }
    }

    private var connection: some View {
        SettingsSection(String(localized: "Verbindung"), footer: model.seerr == nil
                        ? String(localized: "Zum Wünschen neuer Filme und Serien im Tab „Erkunden“. Die Anmeldung gilt für dieses Profil.")
                        : String(localized: "Zum Wünschen neuer Filme und Serien im Tab „Erkunden“. Die Anmeldung gilt für dieses Profil. Vorschläge: Die Seiten von Filmen, Serien und Personen zeigen dann auch, was noch nicht auf deinem Server ist – ähnliche Titel, fehlende Teile einer Filmreihe, weitere Filme der Person –, mit einem Plus markiert und direkt von dort zu wünschen.")) {
            if let seerr = model.seerr {
                SettingsToggle(String(localized: "Vorschläge von Jellyseerr"), isOn: $seerrSuggestions)
                SettingsInfo(seerr.server.host(percentEncoded: false) ?? seerr.server.absoluteString,
                             value: String(localized: "Angemeldet als \(seerr.name)"))
                if model.seerrPermissions != nil, !isAdmin {
                    SettingsProblem(String(localized: "Profile, Ordner und Indexer stellt ein Admin von Jellyseerr ein."), icon: "info.circle")
                }
                Button(role: .destructive) { Task { await model.disconnectSeerr() } } label: {
                    SettingsRowLabel(String(localized: "Jellyseerr trennen"), icon: "xmark.circle", destructive: true)
                }
            } else {
                NavigationLink { SeerrConnectView() } label: {
                    SettingsRowLabel(String(localized: "Jellyseerr verbinden"), icon: "sparkles", chevron: true)
                }
            }
        }
    }
}

/// A line of text between the rows: what went wrong, or a hint.
struct SettingsProblem: View {
    let text: String
    var icon = "exclamationmark.triangle"

    init(_ text: String, icon: String = "exclamationmark.triangle") { self.text = text; self.icon = icon }

    var body: some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(icon == "info.circle" ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 28)
    }
}

/// Holds the focus on a page whose rows are still loading; without a row it would jump up to the tabs.
private struct SettingsLoadingRow: View {
    var body: some View { SettingsInfo(String(localized: "Wird geprüft …"), value: "") }
}

/// The defaults of one Radarr or Sonarr server: what a wish gets when nothing else is chosen.
private struct ServiceSection: View {
    @ObservedObject var editor: ServiceEditor

    private var settings: SeerrClient.ServiceSettings { editor.settings }

    private var title: String {
        let kind = settings.isSeries ? String(localized: "Serien") : String(localized: "Filme")
        return [kind, settings.name, settings.is4K && !settings.name.localizedCaseInsensitiveContains("4K") ? "4K" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        SettingsSection(title) {
            if let error = editor.error { SettingsProblem(error) }
            if editor.failed {
                SettingsProblem(String(localized: "\(settings.name) antwortet Jellyseerr gerade nicht."))
            } else if editor.details == nil {
                ProgressView().padding(.leading, 28)
            } else {
                SettingsChoice(String(localized: "Qualitätsprofil"), selection: Binding(get: { settings.profileID ?? -1 }, set: { editor.setProfile($0) }),
                               options: editor.profiles.map(\.id)) { editor.profileName($0) }
                SettingsChoice(String(localized: "Ordner", comment: "Folder new films or series are stored in"),
                               selection: Binding(get: { settings.directory }, set: { value in editor.change { $0.directory = value } }),
                               options: editor.folders) { $0 }
                if settings.isSeries {
                    let same = String(localized: "Wie andere Serien", comment: "Anime uses the same profile or folder as other series")
                    SettingsChoice(String(localized: "Qualitätsprofil für Anime"),
                                   selection: Binding(get: { settings.animeProfileID }, set: { editor.setAnimeProfile($0) }),
                                   options: [nil] + editor.profiles.map { Optional($0.id) }) { $0 == nil ? same : editor.profileName($0) }
                    SettingsChoice(String(localized: "Ordner für Anime"),
                                   selection: Binding(get: { settings.animeDirectory }, set: { value in editor.change { $0.animeDirectory = value } }),
                                   options: [nil] + editor.folders.map(Optional.init)) { $0 ?? same }
                    SettingsToggle(String(localized: "Ordner pro Staffel"),
                                   isOn: Binding(get: { settings.usesSeasonFolders }, set: { value in editor.change { $0.usesSeasonFolders = value } }))
                } else {
                    SettingsChoice(String(localized: "Suchen", comment: "From when on Radarr searches for a film: announcement, cinema or release"),
                                   selection: Binding(get: { settings.minimumAvailability }, set: { value in editor.change { $0.minimumAvailability = value } }),
                                   options: ServiceEditor.availabilities, name: ServiceEditor.availabilityName)
                }
                SettingsToggle(String(localized: "Nach der Freigabe sofort suchen"),
                               isOn: Binding(get: { settings.searchesRightAway }, set: { value in editor.change { $0.searchesRightAway = value } }))
            }
            NavigationLink { IndexersPage(settings: settings) } label: {
                SettingsRowLabel(String(localized: "Indexer", comment: "Radarr/Sonarr indexers"), icon: "list.bullet.rectangle", chevron: true)
            }
        }
        .task { await editor.load() }
    }
}

// MARK: - Indexers

private struct IndexersPage: View {
    let settings: SeerrClient.ServiceSettings
    @EnvironmentObject private var model: AppModel
    @StateObject private var list = IndexerList()

    var body: some View {
        SettingsPage(String(localized: "Indexer in \(settings.name)", comment: "Page title, e.g. Indexer in Radarr")) {
            switch list.state {
            case .loading: SettingsLoadingRow()
            case .unreachable:
                SettingsProblem(list.error ?? IndexerTexts.unreachable(settings.name))
                Button { Task { await list.load(settings, near: model.serverHosts) } } label: {
                    SettingsRowLabel(String(localized: "Erneut versuchen"), icon: "arrow.clockwise")
                }
            case .ready:
                if let error = list.error { SettingsProblem(error) }
                SettingsSection(String(localized: "Indexer", comment: "Radarr/Sonarr indexers"), footer: IndexerTexts.footer(settings.name)) {
                    if list.indexers.isEmpty { SettingsProblem(IndexerTexts.none(settings.name), icon: "info.circle") }
                    ForEach(list.indexers) { indexer in
                        NavigationLink { IndexerPage(list: list, id: indexer.id) } label: {
                            SettingsRowLabel(indexer.name, value: indexer.isOn ? String(localized: "Ein", comment: "On") : String(localized: "Aus", comment: "Off"), chevron: true)
                        }
                    }
                }
            }
        }
        .task { await list.load(settings, near: model.serverHosts) }
    }
}

private struct IndexerPage: View {
    @ObservedObject var list: IndexerList
    let id: Int

    var body: some View {
        if let indexer = list.indexers.first(where: { $0.id == id }) {
            SettingsPage(indexer.name) {
                if let error = list.error { SettingsProblem(error) }
                SettingsSection(String(localized: "Verwenden für", comment: "Section: what an indexer is used for")) {
                    if indexer.supportsRSS {
                        SettingsToggle(IndexerTexts.rss, isOn: Binding(get: { indexer.rss }, set: { on in list.change(id) { $0.rss = on } }))
                    }
                    if indexer.supportsSearch {
                        SettingsToggle(IndexerTexts.automatic, isOn: Binding(get: { indexer.automaticSearch }, set: { on in list.change(id) { $0.automaticSearch = on } }))
                        SettingsToggle(IndexerTexts.interactive, isOn: Binding(get: { indexer.interactiveSearch }, set: { on in list.change(id) { $0.interactiveSearch = on } }))
                    }
                }
                SettingsSection(String(localized: "Priorität"), footer: IndexerTexts.priority) {
                    SettingsChoice(String(localized: "Priorität"), selection: Binding(get: { indexer.priority }, set: { value in list.change(id) { $0.priority = value } }),
                                   options: Array(1...50)) { "\($0)" }
                }
                SettingsSection(String(localized: "Verbindung")) {
                    Button { list.test(id) } label: { SettingsRowLabel(String(localized: "Verbindung testen"), icon: "bolt.horizontal", value: IndexerTexts.result(list.tests[id])) }
                    if case .failed(let reason) = list.tests[id] { SettingsProblem(reason) }
                }
            }
        }
    }
}

// MARK: - Server & Updates

struct ServerCareLinkSection: View {
    var body: some View {
        SettingsSection(String(localized: "Server", comment: "Settings section: Jellyfin servers")) {
            NavigationLink { ServerCarePage() } label: {
                SettingsRowLabel(String(localized: "Server & Updates"), icon: "arrow.down.app", chevron: true)
            }
        }
    }
}

struct ServerCarePage: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var care = ServerCare()
    @State private var confirming: ServerCare.Component?
    @State private var confirmingRestart = false

    var body: some View {
        SettingsPage(String(localized: "Server & Updates")) {
            if !care.loaded { SettingsLoadingRow() }
            if let message = care.message { SettingsProblem(message, icon: "info.circle") }
            if !care.components.isEmpty {
                SettingsSection(String(localized: "Versionen"), footer: care.needsHandwork ? ServerCare.handwork : nil) {
                    ForEach(care.components) { component in
                        if component.hasUpdate, component.updatesItself {
                            Button { confirming = component } label: {
                                SettingsRowLabel(component.name, icon: "arrow.down.circle.fill", detail: component.installing ? nil : String(localized: "Klicken zum Aktualisieren"),
                                                 value: component.state)
                            }
                        } else {
                            Button {} label: {
                                SettingsRowLabel(component.name, icon: component.version == nil ? "questionmark.circle" : component.hasUpdate ? "exclamationmark.circle" : "checkmark.circle",
                                                 value: component.state)
                            }
                        }
                    }
                }
            }
            if model.administersServer, care.loaded { jellyfin }
        }
        .task { await care.load(model) }
        .confirmationDialog(confirming.map { String(localized: "\($0.name) aktualisieren?") } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { component in
            Button("Aktualisieren") { care.install(component.kind) }
            Button("Abbrechen", role: .cancel) {}
        } message: { component in
            Text("\(component.name) startet danach neu. Laufende Downloads machen weiter.")
        }
        .confirmationDialog("Jellyfin neu starten?", isPresented: $confirmingRestart, titleVisibility: .visible) {
            Button("Neu starten", role: .destructive) { care.restartJellyfin(model) }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text(care.restartWarning) }
    }

    private var jellyfin: some View {
        SettingsSection("Jellyfin", footer: care.needsRestart ? String(localized: "Aktualisierte Plugins laufen erst nach einem Neustart von Jellyfin.") : nil) {
            if care.plugins.isEmpty {
                Button {} label: { SettingsRowLabel(String(localized: "Plugins"), icon: "puzzlepiece.extension", value: String(localized: "Aktuell", comment: "Up to date")) }
            } else {
                Button { care.updatePlugins(model) } label: {
                    SettingsRowLabel(String(localized: "Plugins aktualisieren"), icon: "puzzlepiece.extension",
                                     detail: care.plugins.map { "\($0.name) \($0.newest)" }.joined(separator: ", "),
                                     value: care.installingPlugins ? String(localized: "Läuft …", comment: "A job is running") : "\(care.plugins.count)")
                }
            }
            Button { care.scanLibrary(model) } label: { SettingsRowLabel(String(localized: "Bibliothek neu einlesen"), icon: "arrow.triangle.2.circlepath") }
            Button { confirmingRestart = true } label: {
                SettingsRowLabel(String(localized: "Jellyfin neu starten"), icon: "power",
                                 value: care.restarting ? String(localized: "Läuft …", comment: "A job is running")
                                      : care.needsRestart ? String(localized: "Nötig", comment: "A restart is needed") : nil)
            }
        }
    }
}

// MARK: - Options for a wish

/// Server, quality and folder for one wish; opens from the menu behind "Wünschen".
struct WishOptionsPage: View {
    let title: SeerrClient.Title
    @ObservedObject var choices: WishChoices
    /// Goes on with the wish; the remote's back button leaves the page without it.
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            SettingsPage(title.displayTitle) {
                SettingsSection(String(localized: "Optionen für diesen Wunsch")) {
                    if choices.can4K {
                        SettingsToggle(String(localized: "In 4K"), isOn: Binding(get: { choices.options.is4K }, set: { on in Task { await choices.set4K(on) } }))
                    }
                    if choices.canChoose {
                        if choices.candidates.count > 1 {
                            SettingsChoice(String(localized: "Server", comment: "Radarr or Sonarr server"), selection: Binding(get: { choices.server?.id ?? -1 }, set: { id in Task { await choices.setServer(id) } }),
                                           options: choices.candidates.map(\.id)) { id in choices.candidates.first { $0.id == id }?.name ?? "" }
                        }
                        if choices.loading { ProgressView().padding(.leading, 28) }
                        if choices.failed { SettingsProblem(WishTexts.failed) }
                        if choices.details != nil {
                            SettingsChoice(String(localized: "Qualitätsprofil"), selection: $choices.options.profileID,
                                           options: [nil] + choices.profiles.map { Optional($0.id) }) { choices.profileName($0) }
                            SettingsChoice(String(localized: "Ordner", comment: "Folder new films or series are stored in"), selection: $choices.options.rootFolder,
                                           options: [nil] + choices.folders.map { Optional($0.path) }) { choices.folderName($0) }
                        }
                    }
                }
                Button(action: onDone) {
                    SettingsRowLabel(title.isSeries ? String(localized: "Weiter zu den Staffeln") : String(localized: "Wünschen"), icon: "plus")
                }
            }
        }
    }
}
