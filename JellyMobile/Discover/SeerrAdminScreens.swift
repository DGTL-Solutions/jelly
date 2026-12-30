import SwiftUI

// Jellyseerr's settings, indexers, "Server & Updates" and the options for a wish, with a touch layout. Same behaviour
// and wording as the Apple TV version (Jelly/Views/SeerrAdminViews.swift).

/// The settings opened from "Erkunden".
struct SeerrSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SeerrSettingsScreen()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
        // Disconnected here: "Erkunden" behind the sheet shows the invitation again.
        .onChange(of: model.seerr == nil) { _, disconnected in if disconnected { dismiss() } }
    }
}

struct SeerrSettingsScreen: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(SeerrSuggestions.settingKey) private var seerrSuggestions = false
    @StateObject private var admin = SeerrAdmin()
    @State private var connecting = false

    private var isAdmin: Bool { model.seerrPermissions?.isAdmin == true }

    var body: some View {
        Form {
            if let error = admin.error { ProblemRow(error) }
            if isAdmin {
                if admin.loaded {
                    ForEach(admin.services) { ServiceSection(editor: $0) }
                    general
                    jobs
                } else if admin.error == nil {
                    Section { ProgressView().frame(maxWidth: .infinity) }
                }
            }
            if isAdmin || model.administersServer {
                Section { NavigationLink { ServerCareScreen() } label: { Label("Server & Updates", systemImage: "arrow.down.app") } }
            }
            connection
        }
        .accountReadableWidth()
        .navigationTitle(Text(verbatim: "Jellyseerr"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $connecting) { SeerrConnectSheet().macSheet() }
        .task(id: model.seerr) {
            await admin.load(model)
            await admin.follow()
        }
    }

    @ViewBuilder private var general: some View {
        if let main = admin.main {
            Section {
                Toggle("Einzelne Staffeln erlauben", isOn: Binding(get: { main.partialRequestsEnabled ?? true },
                    set: { admin.set("partialRequestsEnabled", \.partialRequestsEnabled, $0) }))
                Toggle(isOn: Binding(get: { main.enableSpecialEpisodes ?? false },
                    set: { admin.set("enableSpecialEpisodes", \.enableSpecialEpisodes, $0) })) { Text("Specials erlauben", comment: "Allow wishing for season 0") }
                Toggle("Vorhandene Titel ausblenden", isOn: Binding(get: { main.hideAvailable ?? false },
                    set: { admin.set("hideAvailable", \.hideAvailable, $0) }))
            } header: { Text("Wünsche", comment: "Settings section: options for wishes (requests)") }
        }
    }

    @ViewBuilder private var jobs: some View {
        if !admin.jobs.isEmpty {
            Section {
                ForEach(SeerrClient.Job.allCases.filter { admin.jobs[$0] != nil }) { job in
                    Button { admin.run(job) } label: {
                        HStack {
                            Text(job.title)
                            Spacer()
                            if admin.jobs[job] == true { ProgressView() } else { Image(systemName: "arrow.triangle.2.circlepath") }
                        }
                    }
                    .disabled(admin.jobs[job] == true)
                }
            } header: { Text("Abgleich", comment: "Settings section: Jellyseerr's sync jobs") } footer: {
                Text("Läuft regelmäßig von selbst. Hier startest du einen Abgleich sofort, zum Beispiel wenn ein neuer Titel in Jellyseerr noch fehlt.")
            }
        }
    }

    private var connection: some View {
        Section {
            if let seerr = model.seerr {
                LabeledContent(seerr.server.host(percentEncoded: false) ?? seerr.server.absoluteString,
                               value: String(localized: "Angemeldet als \(seerr.name)"))
                Toggle("Vorschläge von Jellyseerr", isOn: $seerrSuggestions)
                if model.seerrPermissions != nil, !isAdmin {
                    Text("Profile, Ordner und Indexer stellt ein Admin von Jellyseerr ein.").font(.footnote).foregroundStyle(.secondary)
                }
                Button(role: .destructive) { Task { await model.disconnectSeerr() } } label: {
                    Label("Jellyseerr trennen", systemImage: "xmark.circle").foregroundStyle(.red)
                }
            } else {
                Button { connecting = true } label: { Label("Jellyseerr verbinden", systemImage: "sparkles") }
            }
        } header: {
            Text("Verbindung")
        } footer: {
            if model.seerr == nil {
                Text("Zum Wünschen neuer Filme und Serien im Tab „Erkunden“. Die Anmeldung gilt für dieses Profil.")
            } else {
                Text("Zum Wünschen neuer Filme und Serien im Tab „Erkunden“. Die Anmeldung gilt für dieses Profil. Vorschläge: Die Seiten von Filmen, Serien und Personen zeigen dann auch, was noch nicht auf deinem Server ist – ähnliche Titel, fehlende Teile einer Filmreihe, weitere Filme der Person –, mit einem Plus markiert und direkt von dort zu wünschen.")
            }
        }
    }
}

private struct ProblemRow: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label { Text(text) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.subheadline)
    }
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
        Section {
            if let error = editor.error { ProblemRow(error) }
            if editor.failed {
                ProblemRow(String(localized: "\(settings.name) antwortet Jellyseerr gerade nicht."))
            } else if editor.details == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Picker("Qualitätsprofil", selection: Binding(get: { settings.profileID ?? -1 }, set: { editor.setProfile($0) })) {
                    ForEach(editor.profiles) { Text($0.name).tag($0.id) }
                }
                Picker(selection: Binding(get: { settings.directory }, set: { value in editor.change { $0.directory = value } })) {
                    ForEach(editor.folders, id: \.self) { Text($0).tag($0) }
                } label: { Text("Ordner", comment: "Folder new films or series are stored in") }
                if settings.isSeries {
                    Picker("Qualitätsprofil für Anime", selection: Binding(get: { settings.animeProfileID }, set: { editor.setAnimeProfile($0) })) {
                        Text("Wie andere Serien", comment: "Anime uses the same profile or folder as other series").tag(Int?.none)
                        ForEach(editor.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Picker("Ordner für Anime", selection: Binding(get: { settings.animeDirectory }, set: { value in editor.change { $0.animeDirectory = value } })) {
                        Text("Wie andere Serien", comment: "Anime uses the same profile or folder as other series").tag(String?.none)
                        ForEach(editor.folders, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Toggle("Ordner pro Staffel", isOn: Binding(get: { settings.usesSeasonFolders }, set: { value in editor.change { $0.usesSeasonFolders = value } }))
                } else {
                    Picker(selection: Binding(get: { settings.minimumAvailability }, set: { value in editor.change { $0.minimumAvailability = value } })) {
                        ForEach(ServiceEditor.availabilities, id: \.self) { Text(ServiceEditor.availabilityName($0)).tag($0) }
                    } label: { Text("Suchen", comment: "From when on Radarr searches for a film: announcement, cinema or release") }
                }
                Toggle("Nach der Freigabe sofort suchen", isOn: Binding(get: { settings.searchesRightAway }, set: { value in editor.change { $0.searchesRightAway = value } }))
            }
            NavigationLink { IndexersScreen(settings: settings) } label: { Text("Indexer", comment: "Radarr/Sonarr indexers") }
        } header: { Text(title) }
        .task { await editor.load() }
    }
}

// MARK: - Indexers

private struct IndexersScreen: View {
    let settings: SeerrClient.ServiceSettings
    @EnvironmentObject private var model: AppModel
    @StateObject private var list = IndexerList()

    var body: some View {
        Form {
            switch list.state {
            case .loading: Section { ProgressView().frame(maxWidth: .infinity) }
            case .unreachable:
                Section {
                    ProblemRow(list.error ?? IndexerTexts.unreachable(settings.name))
                    Button("Erneut versuchen") { Task { await list.load(settings, near: model.serverHosts) } }
                }
            case .ready:
                if let error = list.error { ProblemRow(error) }
                Section {
                    if list.indexers.isEmpty { Text(IndexerTexts.none(settings.name)).foregroundStyle(.secondary) }
                    ForEach(list.indexers) { indexer in
                        NavigationLink { IndexerScreen(list: list, id: indexer.id) } label: {
                            LabeledContent(indexer.name, value: indexer.isOn ? String(localized: "Ein", comment: "On") : String(localized: "Aus", comment: "Off"))
                        }
                    }
                } footer: { Text(IndexerTexts.footer(settings.name)) }
            }
        }
        .accountReadableWidth()
        .navigationTitle(Text("Indexer in \(settings.name)", comment: "Page title, e.g. Indexer in Radarr"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await list.load(settings, near: model.serverHosts) }
    }
}

private struct IndexerScreen: View {
    @ObservedObject var list: IndexerList
    let id: Int

    var body: some View {
        if let indexer = list.indexers.first(where: { $0.id == id }) {
            Form {
                if let error = list.error { ProblemRow(error) }
                Section {
                    if indexer.supportsRSS {
                        Toggle(IndexerTexts.rss, isOn: Binding(get: { indexer.rss }, set: { on in list.change(id) { $0.rss = on } }))
                    }
                    if indexer.supportsSearch {
                        Toggle(IndexerTexts.automatic, isOn: Binding(get: { indexer.automaticSearch }, set: { on in list.change(id) { $0.automaticSearch = on } }))
                        Toggle(IndexerTexts.interactive, isOn: Binding(get: { indexer.interactiveSearch }, set: { on in list.change(id) { $0.interactiveSearch = on } }))
                    }
                } header: { Text("Verwenden für", comment: "Section: what an indexer is used for") }
                Section {
                    Picker("Priorität", selection: Binding(get: { indexer.priority }, set: { value in list.change(id) { $0.priority = value } })) {
                        ForEach(1...50, id: \.self) { Text(verbatim: "\($0)").tag($0) }
                    }
                } footer: { Text(IndexerTexts.priority) }
                Section {
                    Button { list.test(id) } label: {
                        LabeledContent { Text(IndexerTexts.result(list.tests[id]) ?? "") } label: { Text("Verbindung testen") }
                    }
                    if case .failed(let reason) = list.tests[id] { ProblemRow(reason) }
                }
            }
            .accountReadableWidth()
            .navigationTitle(Text(verbatim: indexer.name))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Server & Updates

struct ServerCareScreen: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var care = ServerCare()
    @State private var confirming: ServerCare.Component?
    @State private var confirmingRestart = false

    var body: some View {
        Form {
            if !care.loaded { Section { ProgressView().frame(maxWidth: .infinity) } }
            if let message = care.message { Section { Label(message, systemImage: "info.circle").font(.subheadline) } }
            if !care.components.isEmpty {
                Section {
                    ForEach(care.components) { component in
                        VStack(alignment: .leading, spacing: 10) {
                            LabeledContent(component.name) {
                                Text(component.state).foregroundStyle(component.hasUpdate ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            }
                            if component.hasUpdate, component.updatesItself {
                                Button("Aktualisieren") { confirming = component }.buttonStyle(.bordered).disabled(component.installing)
                            }
                        }
                    }
                } header: { Text("Versionen") } footer: { if care.needsHandwork { Text(ServerCare.handwork) } }
            }
            if model.administersServer, care.loaded { jellyfin }
        }
        .accountReadableWidth()
        .navigationTitle("Server & Updates")
        .navigationBarTitleDisplayMode(.inline)
        .task { await care.load(model) }
        .refreshable { await care.load(model) }
        .alert(confirming.map { String(localized: "\($0.name) aktualisieren?") } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { component in
            Button("Aktualisieren") { care.install(component.kind) }
            Button("Abbrechen", role: .cancel) {}
        } message: { component in
            Text("\(component.name) startet danach neu. Laufende Downloads machen weiter.")
        }
        .alert("Jellyfin neu starten?", isPresented: $confirmingRestart) {
            Button("Neu starten", role: .destructive) { care.restartJellyfin(model) }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text(care.restartWarning) }
    }

    private var jellyfin: some View {
        Section {
            if care.plugins.isEmpty {
                LabeledContent("Plugins", value: String(localized: "Aktuell", comment: "Up to date"))
            } else {
                Button { care.updatePlugins(model) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Plugins aktualisieren")
                            Text(care.plugins.map { "\($0.name) \($0.newest)" }.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if care.installingPlugins { ProgressView() }
                    }
                }
                .disabled(care.installingPlugins)
            }
            Button("Bibliothek neu einlesen") { care.scanLibrary(model) }
            Button { confirmingRestart = true } label: {
                HStack {
                    Text("Jellyfin neu starten")
                    Spacer()
                    if care.restarting { ProgressView() } else if care.needsRestart { Text("Nötig", comment: "A restart is needed").foregroundStyle(.orange) }
                }
            }
            .disabled(care.restarting)
        } header: { Text(verbatim: "Jellyfin") } footer: {
            if care.needsRestart { Text("Aktualisierte Plugins laufen erst nach einem Neustart von Jellyfin.") }
        }
    }
}

// MARK: - Options for a wish

/// Server, quality and folder for one wish; opens from the menu behind "Wünschen".
struct WishOptionsSheet: View {
    let title: SeerrClient.Title
    @ObservedObject var choices: WishChoices
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if choices.can4K {
                        Toggle("In 4K", isOn: Binding(get: { choices.options.is4K }, set: { on in Task { await choices.set4K(on) } }))
                    }
                    if choices.canChoose {
                        if choices.candidates.count > 1 {
                            Picker(selection: Binding(get: { choices.server?.id ?? -1 }, set: { id in Task { await choices.setServer(id) } })) {
                                ForEach(choices.candidates) { Text($0.name).tag($0.id) }
                            } label: { Text("Server", comment: "Radarr or Sonarr server") }
                        }
                        if choices.loading { ProgressView().frame(maxWidth: .infinity) }
                        if choices.failed { ProblemRow(WishTexts.failed) }
                        if choices.details != nil {
                            Picker("Qualitätsprofil", selection: $choices.options.profileID) {
                                Text(choices.standardProfile).tag(Int?.none)
                                ForEach(choices.profiles) { Text($0.name).tag(Optional($0.id)) }
                            }
                            Picker(selection: $choices.options.rootFolder) {
                                Text(choices.standardFolder).tag(String?.none)
                                ForEach(choices.folders) { Text($0.path).tag(Optional($0.path)) }
                            } label: { Text("Ordner", comment: "Folder new films or series are stored in") }
                        }
                    }
                } header: { Text("Optionen für diesen Wunsch") }
            }
            .navigationTitle(Text(verbatim: title.displayTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(title.isSeries ? String(localized: "Staffeln wählen") : String(localized: "Wünschen"), action: onDone).fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
