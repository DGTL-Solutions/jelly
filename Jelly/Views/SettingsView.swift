import SwiftUI
import AVKit

/// The settings the way the Apple TV's own are built: a short list of topics, each opening a page of its own.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var purchases: Purchases
    @State private var settingUpKids = ProcessInfo.processInfo.environment["JELLY_KIDS_SETUP"] != nil

    var body: some View {
        NavigationStack {
            ScrollView {
                HStack(alignment: .top, spacing: 90) {
                    profile.frame(width: 440).padding(.top, 60)
                    VStack(alignment: .leading, spacing: 12) {
                        topic(String(localized: "Profile & Server"), icon: "person.crop.circle", value: model.session?.name) { AccountSettingsPage() }
                        topic(String(localized: "Wiedergabe"), icon: "play.circle") { PlaybackSettingsPage() }
                        topic(String(localized: "Untertitel"), icon: "captions.bubble") { SubtitleSettingsPage() }
                        topic(String(localized: "Bibliothek"), icon: "square.grid.2x2") { LibrarySettingsPage() }
                        topic("Jellyseerr", icon: "sparkles",
                              value: model.seerr == nil ? String(localized: "Nicht verbunden") : String(localized: "Verbunden")) { SeerrSettingsPage() }
                        topic(String(localized: "Verbindung & Diagnose"), icon: "waveform.path.ecg") { DiagnosticsSettingsPage() }
                        if purchases.isActive {
                            topic(String(localized: "Jahresabo"), icon: "star", value: PurchaseSettingsPage.status(purchases.access)) { PurchaseSettingsPage() }
                        }
                        topic(String(localized: "Info", comment: "Settings section: about the app"), icon: "info.circle",
                              value: String(localized: "Version \(AppInfo.version)")) { AboutSettingsPage() }
                    }
                    .frame(maxWidth: 1100)
                    .padding(.top, 60)
                }
                .padding(.horizontal, Theme.edge)
                .padding(.top, 30)
                .padding(.bottom, 80)
            }
            .buttonStyle(SettingsRowStyle())
            .background(Theme.background.ignoresSafeArea())
            .fullScreenCover(isPresented: $settingUpKids) { KidsSetupView { settingUpKids = false } }
        }
    }

    private func topic<Page: View>(_ title: String, icon: String, value: String? = nil, @ViewBuilder page: @escaping () -> Page) -> some View {
        NavigationLink(destination: page) { SettingsRowLabel(title, icon: icon, value: value, chevron: true) }
    }

    private var profile: some View {
        VStack(spacing: 30) {
            if let session = model.session {
                Avatar(user: model.user ?? UserDto(id: session.userID, name: session.name, primaryImageTag: session.imageTag),
                       server: session.server, size: 260)
                VStack(spacing: 8) {
                    Text(session.name).font(.title2.weight(.bold))
                    Text(model.serverInfo?.serverName ?? session.serverName ?? session.server.host() ?? "")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Pages

/// One topic of the settings: its title and its groups of rows, every row there up front so the focus never loses its way.
/// Choices open Jelly's own pages instead of the system picker lists.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                Text(title).font(.title2.weight(.bold)).padding(.leading, 28)
                content
            }
            .frame(maxWidth: 1100)
            .padding(.vertical, 80)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SettingsRowStyle())
        .background(Theme.background.ignoresSafeArea())
    }
}

private struct AccountSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("askProfileOnLaunch") private var askProfileOnLaunch = true
    @AppStorage(AppModel.allServersKey) private var allServers = false
    @State private var settingUpKids = false

    var body: some View {
        SettingsPage(String(localized: "Profile & Server")) {
            servers
            profiles
            kids
        }
    }

    private var servers: some View {
        SettingsSection(String(localized: "Server", comment: "Settings section: Jellyfin servers"), footer: model.servers.count > 1
                        ? String(localized: "Wähle einen Server, um zu wechseln – Bibliothek, Weiterschauen und Top Shelf folgen dem aktiven Server. Die Anmeldungen bleiben gespeichert.")
                            + (model.canCombineServers ? "\n\n" + AppModel.allServersExplanation : "")
                        : String(localized: "Jelly kann mit mehreren Jellyfin-Servern verbunden bleiben, zum Beispiel deinem eigenen und dem von Freunden. Gewechselt wird hier, ohne neue Anmeldung.")) {
            ForEach(model.servers) { server in
                Button { model.switchTo(server: server) } label: {
                    SettingsRowLabel(server.name, icon: "server.rack", detail: serverDetail(server), checked: server.id == model.session?.serverKey)
                }
            }
            Button { model.addServer() } label: { SettingsRowLabel(String(localized: "Server hinzufügen"), icon: "plus") }
            if model.canCombineServers { SettingsToggle(String(localized: "Alle Server anzeigen"), isOn: $allServers) }
        }
    }

    private func serverDetail(_ server: AppModel.ServerGroup) -> String {
        let host = server.url.host(percentEncoded: false).map { host in server.url.port.map { "\(host):\($0)" } ?? host }
        let version = server.id == model.session?.serverKey ? model.serverInfo?.version : model.knownServers.first { $0.id == server.id }?.version
        let profiles = server.accounts.count > 1 ? String(localized: "\(server.accounts.count) Profile") : nil
        return [host, version.map { "Jellyfin \($0)" }, profiles].compactMap { $0 }.joined(separator: "  ·  ")
    }

    private var profiles: some View {
        let current = model.servers.first { $0.id == model.session?.serverKey }
        return SettingsSection(current.map { String(localized: "Profile auf \($0.name)") } ?? String(localized: "Profile auf diesem Server")) {
            ForEach(current?.accounts ?? [], id: \.key) { account in
                Button { model.switchTo(account) } label: {
                    SettingsRowLabel(account.name, icon: "person.crop.circle", checked: account.key == model.session?.key)
                }
            }
            Button { model.addProfile() } label: { SettingsRowLabel(String(localized: "Profil hinzufügen"), icon: "person.badge.plus") }
            if model.accounts.count > 1 {
                SettingsToggle(String(localized: "Beim Start nach Profil fragen"), isOn: $askProfileOnLaunch)
            }
            Button(role: .destructive) { Task { await model.signOut() } } label: {
                SettingsRowLabel(model.session.map { String(localized: "\($0.name) abmelden") } ?? String(localized: "Profil abmelden"),
                                 icon: "rectangle.portrait.and.arrow.right", destructive: true)
            }
        }
    }

    private var kids: some View {
        SettingsSection(String(localized: "Kinderprofil"), footer: model.isKids
                        ? String(localized: "Dieses Profil zeigt nur Titel bis \(model.kidsRating ?? ""). Einstellungen, andere Profile und Erkunden öffnen nur mit dem PIN.")
                        : String(localized: "Begrenzt dieses Profil auf eine Altersfreigabe. Einstellungen, andere Profile und Erkunden sind dann nur mit einem PIN der Eltern zugänglich.")) {
            if model.isKids {
                Button { model.disableKids() } label: { SettingsRowLabel(String(localized: "Kinderprofil beenden"), icon: "lock.open") }
            } else {
                Button { settingUpKids = true } label: { SettingsRowLabel(String(localized: "Kinderprofil einrichten"), icon: "figure.and.child.holdinghands", chevron: true) }
            }
        }
        .fullScreenCover(isPresented: $settingUpKids) { KidsSetupView { settingUpKids = false } }
    }

}

private struct PlaybackSettingsPage: View {
    @AppStorage("autoplayNext") private var autoplayNext = true
    @AppStorage("skipIntros") private var skipIntros = false
    @AppStorage(SyncPlay.settingKey) private var syncPlay = false
    @AppStorage("enginePreference") private var engine = EnginePreference.automatic
    @AppStorage("slowConnection") private var slowConnection = SlowConnectionPolicy.adapt
    @State private var display = DisplayCapabilities.current()

    var body: some View {
        SettingsPage(String(localized: "Wiedergabe")) {
            SettingsSection(String(localized: "Allgemein", comment: "Settings group: general"), footer: String(localized: "Jelly spielt immer das Original – Video wird nie neu kodiert. Was das Apple TV selbst decodiert, läuft über Apples Player mit echtem Dolby Vision (Profil 7 als 8.1), HDR10+ und Dolby Atmos; die Datei wird dafür auf dem Apple TV umverpackt, nicht auf dem Server. Alles andere – AV1, VC-1, MPEG-2 und mehr – decodiert Jelly selbst. Intros erkennt Jelly selbst, indem es den Ton benachbarter Folgen vergleicht – auch ohne Server-Plugin.")) {
                SettingsToggle(String(localized: "Nächste Folge automatisch abspielen"), isOn: $autoplayNext)
                SettingsToggle(String(localized: "Intros automatisch überspringen"), isOn: $skipIntros)
                SettingsChoice(String(localized: "Decoder", comment: "Settings row: video decoder choice"), selection: $engine,
                               options: EnginePreference.allCases) { $0.title }
            }
            SettingsSection(String(localized: "Langsame Verbindung"), footer: String(localized: "Vor großen Dateien misst Jelly kurz, was die Leitung zum Server schafft. Reicht sie nicht, lässt Jelly zuerst ungenutzte Tonspuren weg (verlustfrei) und lässt erst danach den Server herunterrechnen. Im Player unter ↓ › Qualität jederzeit änderbar.")) {
                SettingsChoice(String(localized: "Bei zu langsamer Verbindung"), selection: $slowConnection,
                               options: SlowConnectionPolicy.allCases) { $0.title }
            }
            SettingsSection(String(localized: "Gemeinsam schauen"), footer: String(localized: "Mit SyncPlay sehen alle in einer Gruppe auf deinem Server dieselbe Sekunde – der Knopf dafür erscheint auf der Detailseite.")) {
                SettingsToggle(String(localized: "Gemeinsam schauen (SyncPlay)"), isOn: $syncPlay)
            }
            HomeScenesSettings()
            SettingsSection(String(localized: "Bild & Ton"), footer: display.matchingEnabled
                            ? String(localized: "Das Apple TV schaltet für jeden Film automatisch auf Dolby Vision, HDR10 oder SDR und die passende Bildfrequenz um.")
                            : String(localized: "Für automatisches Umschalten auf HDR, Dolby Vision und 24 Hz: Apple-TV-Einstellungen › Video und Audio › An Inhalt anpassen › „An Dynamikbereich anpassen“ und „An Bildrate anpassen“ aktivieren.")) {
                SettingsInfo(String(localized: "An Inhalt anpassen", comment: "Name of the Apple TV setting Match Content"),
                             value: display.matchingEnabled ? String(localized: "Aktiv") : String(localized: "Aus", comment: "Off"))
                SettingsInfo(String(localized: "HDR-Formate des Fernsehers"),
                             value: display.hdrFormats.isEmpty
                                 ? String(localized: "Keine erkannt") : display.hdrFormats.joined(separator: ", "))
            }
        }
        .onAppear { display = DisplayCapabilities.current() }
    }
}

private struct SubtitleSettingsPage: View {
    @AppStorage("subtitleSize") private var subtitleSize = SubtitleSize.standard
    @AppStorage("subtitleBackground") private var subtitleBackground = SubtitleBackground.shadow
    @AppStorage("subtitleColor") private var subtitleColor = SubtitleColor.white

    var body: some View {
        SettingsPage(String(localized: "Untertitel")) {
            SettingsSection(String(localized: "Darstellung")) {
                    SettingsChoice(String(localized: "Untertitelgröße"), selection: $subtitleSize,
                                   options: SubtitleSize.allCases) { $0.title }
                    SettingsChoice(String(localized: "Untertitel-Hintergrund"), selection: $subtitleBackground,
                                   options: SubtitleBackground.allCases) { $0.title }
                    SettingsChoice(String(localized: "Untertitelfarbe"), selection: $subtitleColor,
                                   options: SubtitleColor.allCases) { $0.title }
            }
        }
    }
}

private struct LibrarySettingsPage: View {
    @AppStorage(LibraryFilters.groupingKey) private var groupsCollections = true
    @AppStorage(ThemeMusic.settingKey) private var themeMusic = false
    @AppStorage("showIMDb") private var showIMDb = true
    @AppStorage("showRottenTomatoes") private var showRottenTomatoes = true
    @AppStorage("screensaverMinutes") private var screensaverMinutes = 5

    var body: some View {
        SettingsPage(String(localized: "Bibliothek")) {
            SettingsSection(String(localized: "Darstellung"), footer: String(localized: "Filmreihen: Filme, die dein Server als Sammlung führt – etwa alle Harry-Potter-Filme –, erscheinen in der Filmbibliothek als ein Eintrag. Titelmusik: Hat dein Server zu einer Serie oder einem Film eine Titelmelodie, läuft sie leise auf der Detailseite.")) {
                SettingsToggle(String(localized: "Filmreihen gruppieren"), isOn: $groupsCollections)
                SettingsToggle(String(localized: "Titelmusik"), isOn: $themeMusic)
            }
            SettingsSection(String(localized: "Bewertungen bei Filmen und Serien"), footer: IMDbRatings.isAvailable
                            ? String(localized: "IMDb-Werte kommen aus IMDbs öffentlichem Bewertungs-Datensatz und werden wöchentlich aktualisiert. Rotten Tomatoes stammt aus den Metadaten deines Jellyfin-Servers und fehlt bei Titeln, für die der Server keinen Kritikerwert hat.")
                            : String(localized: "Beide Werte stammen aus den Metadaten deines Jellyfin-Servers und fehlen bei Titeln, für die der Server keine Bewertung hat.")) {
                SettingsToggle(IMDbRatings.isAvailable ? String(localized: "IMDb-Bewertung")
                                                        : String(localized: "Bewertung", comment: "Rating"), isOn: $showIMDb)
                SettingsToggle(IMDbRatings.isAvailable ? "Rotten Tomatoes" : String(localized: "Kritikerwertung"),
                               isOn: $showRottenTomatoes)
            }
            SettingsSection(String(localized: "Bildschirmschoner"), footer: String(localized: "Wenn du im Menü nichts tust, füllen deine Film- und Serien-Cover den Bildschirm und drehen sich nacheinander um – wie früher bei iTunes. Jeder Tastendruck beendet ihn; nach einer Stunde übernimmt der Ruhezustand des Apple TV.")) {
                SettingsChoice(String(localized: "Cover-Wand starten"), selection: $screensaverMinutes, options: [0, 2, 5, 10, 15]) {
                    $0 == 0 ? String(localized: "Nie", comment: "Screensaver: never start") : String(localized: "Nach \($0) Minuten")
                }
                Button { IdleMonitor.shared.activate() } label: { SettingsRowLabel(String(localized: "Jetzt anzeigen")) }
            }
        }
    }
}

private struct SeerrSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(SeerrSuggestions.settingKey) private var seerrSuggestions = false

    var body: some View {
        SettingsPage("Jellyseerr") { jellyseerr }
    }

    private var jellyseerr: some View {
        SettingsSection(String(localized: "Verbindung"), footer: model.seerr == nil
                        ? String(localized: "Zum Wünschen neuer Filme und Serien im Tab „Erkunden“. Die Anmeldung gilt für dieses Profil.")
                        : String(localized: "Zum Wünschen neuer Filme und Serien im Tab „Erkunden“. Die Anmeldung gilt für dieses Profil. Vorschläge: Die Seiten von Filmen, Serien und Personen zeigen dann auch, was noch nicht auf deinem Server ist – ähnliche Titel, fehlende Teile einer Filmreihe, weitere Filme der Person –, mit einem Plus markiert und direkt von dort zu wünschen.")) {
            if let seerr = model.seerr {
                SettingsToggle(String(localized: "Vorschläge von Jellyseerr"), isOn: $seerrSuggestions)
                SettingsInfo(seerr.server.host(percentEncoded: false) ?? seerr.server.absoluteString,
                             value: String(localized: "Angemeldet als \(seerr.name)"))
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

private struct DiagnosticsSettingsPage: View {
    @AppStorage("debugOverlay") private var debugOverlay = false

    var body: some View {
        SettingsPage(String(localized: "Verbindung & Diagnose")) {
            SettingsSection(String(localized: "Verbindung"), footer: String(localized: "Misst den Weg zu deinem Server und zeigt, was in Originalqualität läuft, was angepasst wird, woran es hakt und zu welcher Tageszeit die Leitung am schnellsten ist.")) {
                NavigationLink { ConnectionAnalysisView() } label: {
                    SettingsRowLabel(String(localized: "Verbindungsanalyse"), icon: "waveform.path.ecg", chevron: true)
                }
            }
            SettingsSection(String(localized: "Diagnose"), footer: String(localized: "Das Overlay zeigt während der Wiedergabe, was die Leitung liefert, was der Film braucht, Puffer, Hänger und verlorene Bilder – und in Klartext, woran ein Stocken liegt.")) {
                SettingsToggle(String(localized: "Diagnose-Overlay im Player"), isOn: $debugOverlay)
                NavigationLink { DiagnosticsLogView() } label: {
                    SettingsRowLabel(String(localized: "Protokoll anzeigen"), chevron: true)
                }
            }
        }
    }
}

/// The App Store version's subscription.
private struct PurchaseSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var purchases: Purchases

    var body: some View {
        SettingsPage(String(localized: "Jahresabo")) { purchase }
    }

    private var purchase: some View {
        SettingsSection(String(localized: "Jahresabo"), footer: purchases.message ?? footer) {
            SettingsInfo("Jelly", value: Self.status(purchases.access))
            Button { model.showsPaywall = true } label: {
                SettingsRowLabel(purchases.access == .lifetime ? String(localized: "Kauf, Nutzungsbedingungen & Datenschutz")
                                 : purchases.access.isActive ? String(localized: "Abo, Nutzungsbedingungen & Datenschutz")
                                 : purchases.trialAvailable ? String(localized: "Kostenlos testen") : String(localized: "Jahresabo abschließen"),
                                 icon: purchases.access.isActive ? "doc.text" : "star", chevron: true)
            }
            if !purchases.access.isActive {
                Button { Task { await purchases.restore() } } label: {
                    SettingsRowLabel(String(localized: "Käufe wiederherstellen"), icon: "arrow.clockwise", value: purchases.busy ? "…" : nil)
                }
            }
        }
    }

    private var footer: String {
        guard purchases.access == .lifetime else {
            return String(localized: "\(purchases.price) pro Jahr, verlängert sich automatisch. Gilt auf Apple TV, iPhone, iPad und Mac mit deinem Apple Account. Kündigen: Apple-TV-Einstellungen › Profile und Accounts › dein Profil › Abonnements.")
        }
        guard purchases.subscriptionRenews else { return purchases.lifetimeExplanation }
        return String(localized: "Dein Jahresabo läuft noch und würde sich verlängern. Kündige es, damit du nicht doppelt zahlst: Apple-TV-Einstellungen › Profile und Accounts › dein Profil › Abonnements.")
    }

    static func status(_ access: Access) -> String {
        switch access {
        case .checking: return String(localized: "Wird geprüft …")
        case .notSubscribed: return String(localized: "Kein Abo")
        case .trial(let days): return days == 1 ? String(localized: "Probezeit: noch 1 Tag") : String(localized: "Probezeit: noch \(days) Tage")
        case .subscribed: return String(localized: "Abo aktiv")
        case .expired: return String(localized: "Abo abgelaufen")
        case .lifetime: return String(localized: "Für immer freigeschaltet")
        case .unlocked: return String(localized: "Freigeschaltet")
        }
    }

}

private struct AboutSettingsPage: View {
    var body: some View {
        SettingsPage(String(localized: "Info", comment: "Settings section: about the app")) {
            SettingsSection(String(localized: "Info", comment: "Settings section: about the app"),
                            footer: String(localized: "Jelly ist eine unabhängige App und kein offizielles Produkt des Jellyfin-Projekts. \(AppInfo.copyright)")) {
                SettingsInfo("Jelly", value: String(localized: "Version \(AppInfo.version)"))
                // tvOS has no in-app rating request; a code to rate on the phone, only for those who look for it.
                NavigationLink { RateAppView() } label: {
                    SettingsRowLabel(String(localized: "Jelly bewerten"), icon: "star", chevron: true)
                }
                NavigationLink { LicensesView() } label: {
                    SettingsRowLabel(String(localized: "Open-Source-Lizenzen"), icon: "doc.text",
                                     detail: String(localized: "Jelly, AetherEngine, FFmpeg und \(OpenSourceComponent.all.count - 3) weitere"),
                                     chevron: true)
                }
                NavigationLink { PrivacyNoticeView() } label: {
                    SettingsRowLabel(String(localized: "Datenschutz"), icon: "hand.raised", chevron: true)
                }
            }
        }
    }
}

// MARK: - Settings rows

/// A titled group of rows with an optional explanation below, like the Apple TV's own settings.
struct SettingsSection<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading, 28).padding(.bottom, 4)
            content
            if let footer {
                Text(footer)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 28).padding(.top, 6)
            }
        }
    }
}

/// White with dark text when focused, translucent otherwise.
struct SettingsRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsRowBackground(pressed: configuration.isPressed) { configuration.label }
    }
}

private struct SettingsRowBackground<Label: View>: View {
    let pressed: Bool
    @ViewBuilder let label: Label
    @Environment(\.isFocused) private var focused

    var body: some View {
        label
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(focused ? Color.white : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .scaleEffect(pressed ? 0.98 : focused ? 1.02 : 1)
            .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 10)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

struct SettingsRowLabel: View {
    let title: String
    var icon: String?
    var detail: String?
    var value: String?
    var chevron = false
    var checked = false
    var destructive = false
    @Environment(\.isFocused) private var focused

    init(_ title: String, icon: String? = nil, detail: String? = nil, value: String? = nil, chevron: Bool = false,
         checked: Bool = false, destructive: Bool = false) {
        self.title = title
        self.icon = icon
        self.detail = detail
        self.value = value
        self.chevron = chevron
        self.checked = checked
        self.destructive = destructive
    }

    var body: some View {
        HStack(spacing: 22) {
            if let icon {
                Image(systemName: icon).font(.title3).frame(width: 44)
                    .foregroundStyle(destructive ? .red : focused ? .black : Theme.accent)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).foregroundStyle(destructive ? Color.red : focused ? .black : .white)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(focused ? Color.black.opacity(0.6) : .secondary)
                }
            }
            .padding(.vertical, detail == nil ? 0 : 14)
            Spacer(minLength: 20)
            if let value { Text(value).foregroundStyle(focused ? Color.black.opacity(0.6) : .secondary).lineLimit(1) }
            if checked { Image(systemName: "checkmark").font(.headline).foregroundStyle(focused ? .black : Theme.accent) }
            if chevron { Image(systemName: "chevron.right").font(.headline).foregroundStyle(focused ? Color.black.opacity(0.5) : .secondary) }
        }
    }
}

/// On/off row: a click flips the value.
struct SettingsToggle: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Button { isOn.toggle() } label: {
            SettingsRowLabel(title, value: isOn ? String(localized: "Ein", comment: "On") : String(localized: "Aus", comment: "Off"))
        }
    }
}

/// Row showing the current choice; a click opens a page with all options.
struct SettingsChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let name: (Value) -> String

    init(_ title: String, selection: Binding<Value>, options: [Value], name: @escaping (Value) -> String) {
        self.title = title
        _selection = selection
        self.options = options
        self.name = name
    }

    var body: some View {
        NavigationLink {
            SettingsChoicePage(title: title, selection: $selection, options: options, name: name)
        } label: {
            SettingsRowLabel(title, value: name(selection), chevron: true)
        }
    }
}

private struct SettingsChoicePage<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let name: (Value) -> String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Value?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title2.weight(.bold)).padding(.leading, 28).padding(.bottom, 24)
                ForEach(options, id: \.self) { option in
                    Button {
                        selection = option
                        dismiss()
                    } label: {
                        SettingsRowLabel(name(option), checked: option == selection)
                    }
                    .focused($focused, equals: option)
                }
            }
            .frame(maxWidth: 1000)
            .padding(.vertical, 80)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SettingsRowStyle())
        .background(Theme.background.ignoresSafeArea())
        .defaultFocus($focused, selection)
    }
}

/// Read-only row; a button without action so the remote can scroll to it and it lights up like the others.
struct SettingsInfo: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        Button {} label: { SettingsRowLabel(title, value: value) }
    }
}

/// The diagnostics log on the TV itself, newest entries first.
struct DiagnosticsLogView: View {
    @State private var lines: [String] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Diagnose-Protokoll").font(.title2.weight(.bold))
                    Spacer()
                    Button("Löschen", role: .destructive) {
                        try? FileManager.default.removeItem(at: Diagnostics.url)
                        lines = []
                    }
                }
                if lines.isEmpty { Text("Noch keine Einträge.").foregroundStyle(.secondary) }
                // Blocks of lines are focusable so the remote can scroll through them.
                ForEach(Array(stride(from: 0, to: lines.count, by: 6)), id: \.self) { start in
                    Text(lines[start..<min(start + 6, lines.count)].joined(separator: "\n"))
                        .font(.system(size: 20, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .focusable()
                }
            }
            .padding(60)
        }
        .onAppear {
            let text = (try? String(contentsOf: Diagnostics.url, encoding: .utf8)) ?? ""
            lines = text.split(separator: "\n").map(String.init).reversed()
        }
    }
}

