import SwiftUI

/// Looks for subtitles through the server while a title plays, and adds the chosen one to it.
@MainActor
final class SubtitleSearch: ObservableObject {
    enum State: Equatable { case searching, found, nothing, failed(String), loading(String) }

    @Published private(set) var state = State.searching
    @Published private(set) var results: [RemoteSubtitle] = []
    @Published private(set) var languages: [SubtitleLanguage] = []
    @Published private(set) var language = ""
    private var task: Task<Void, Never>?
    private static let rememberedKey = "subtitleSearchLanguage"

    /// Whether to offer the search: the title streams from a server and the account may add subtitles there. For a
    /// title of another server only that server knows; it answers when asked.
    static func isOffered(for player: PlayerController, model: AppModel) -> Bool {
        guard player.offline == nil, !player.isExtra, !model.isKids else { return false }
        guard player.item.origin == nil, let policy = model.user?.policy else { return true }
        return policy.isAdministrator == true || policy.enableSubtitleManagement == true
    }

    func open(_ player: PlayerController, preferred: String?) {
        languages = SubtitleLanguage.all(preferred: preferred)
        let remembered = UserDefaults.standard.string(forKey: Self.rememberedKey)
        search(languages.first { $0.code == remembered }?.code ?? languages.first?.code ?? "eng", player: player)
    }

    func choose(_ code: String, player: PlayerController) {
        // The same language again only where the last search came to nothing.
        if code == language {
            switch state {
            case .nothing, .failed: break
            default: return
            }
        }
        UserDefaults.standard.set(code, forKey: Self.rememberedKey)
        search(code, player: player)
    }

    private func search(_ code: String, player: PlayerController) {
        task?.cancel()
        language = code
        results = []
        state = .searching
        task = Task {
            do {
                let found = RemoteSubtitle.ranked(try await player.findSubtitles(language: code))
                guard !Task.isCancelled else { return }
                results = found
                state = found.isEmpty ? .nothing : .found
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(Self.message(error))
            }
        }
    }

    /// Adds the subtitles; `done` runs once they are on screen.
    func add(_ subtitle: RemoteSubtitle, player: PlayerController, done: @escaping () -> Void) {
        if case .loading = state { return }
        state = .loading(subtitle.id)
        task = Task {
            do {
                let shown = try await player.addSubtitle(subtitle)
                guard !Task.isCancelled else { return }
                state = .found
                player.notice = shown ? String(localized: "Untertitel hinzugefügt")
                    : String(localized: "Der Server hat die Untertitel geladen. Sie erscheinen, wenn du den Titel neu startest.")
                done()
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(Self.message(error))
            }
        }
    }

    func close() { task?.cancel() }

    var isLoading: Bool { if case .loading = state { true } else { false } }

    /// What to say below or instead of the results.
    var hint: String? {
        switch state {
        case .found: nil
        case .searching: String(localized: "Suche läuft …", comment: "Searching for subtitles")
        case .loading: String(localized: "Untertitel werden geladen …")
        case .failed(let message): message
        case .nothing:
            String(localized: "Nichts gefunden. Dein Jellyfin-Server sucht nur, wenn dort das Plugin „Open Subtitles“ installiert und mit einem Konto von opensubtitles.com verbunden ist.")
        }
    }

    private static func message(_ error: Error) -> String {
        if case JellyError.forbidden = error {
            return String(localized: "Dein Konto darf auf diesem Server keine Untertitel laden. Freigeben kann das der Admin des Servers.")
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
