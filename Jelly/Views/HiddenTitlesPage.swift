import SwiftUI

/// Einstellungen › Bibliothek › Ausgeblendete Titel: what was taken out of "Weiterschauen", each one click away from coming back.
struct HiddenTitlesPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var items: [BaseItem]?
    @State private var error: String?

    var body: some View {
        SettingsPage(String(localized: "Ausgeblendete Titel")) {
            if let error, items == nil {
                ErrorView(message: error) { Task { await load() } }
            } else {
                SettingsSection(String(localized: "Weiterschauen"), footer: HiddenTitles.explanation) {
                    // Every state has a row: without one the remote would have nothing to hold on to.
                    if items?.isEmpty != false {
                        SettingsInfo(items == nil ? String(localized: "Wird geladen …") : String(localized: "Keine ausgeblendeten Titel"), value: "")
                    }
                    // A title that comes back keeps its row until the page is left, so the focus stays and a second click hides it again.
                    ForEach(items ?? []) { item in
                        let isHidden = model.hidden.contains(item.id)
                        Button { model.setHidden(item, !isHidden) } label: {
                            SettingsRowLabel(item.hiddenTitle, icon: item.isSeries || item.isEpisode ? "tv" : "film", detail: detail(of: item, isHidden),
                                             value: isHidden ? String(localized: "Wieder anzeigen", comment: "Button in the list of hidden titles")
                                                 : String(localized: "Wird wieder angezeigt", comment: "State in the list of hidden titles: this one is back in Continue Watching"),
                                             checked: !isHidden)
                        }
                    }
                }
            }
        }
        .task { await load() }
    }

    /// "Serie pausiert" only as long as it is.
    private func detail(of item: BaseItem, _ isHidden: Bool) -> String? {
        item.isSeries && !isHidden ? String(localized: "Serie", comment: "Item type: TV series") : item.hiddenDetail
    }

    private func load() async {
        error = nil
        do { items = try await model.hiddenTitles() } catch {
            if !Task.isCancelled { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }
}
