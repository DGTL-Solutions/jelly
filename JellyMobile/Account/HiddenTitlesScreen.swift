import SwiftUI

/// Einstellungen › Bibliothek › Ausgeblendete Titel: what was taken out of "Weiterschauen", each one tap away from coming back.
struct HiddenTitlesScreen: View {
    @EnvironmentObject private var model: AppModel
    @State private var items: [BaseItem]?
    @State private var error: String?

    var body: some View {
        Group {
            if let error, items == nil {
                MobileErrorView(message: error) { Task { await load() } }
            } else {
                Form {
                    Section {
                        if let items {
                            if items.isEmpty { Text("Keine ausgeblendeten Titel").foregroundStyle(.secondary) }
                            ForEach(items) { row($0) }
                        } else {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    } footer: {
                        Text(HiddenTitles.explanation)
                    }
                }
                .accountReadableWidth()
            }
        }
        .navigationTitle("Ausgeblendete Titel")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func row(_ item: BaseItem) -> some View {
        HStack(spacing: 14) {
            ArtworkImage(item: item, style: .landscape, pixelWidth: 300)
                .frame(width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.hiddenTitle).lineLimit(2)
                if let detail = item.hiddenDetail { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Button(String(localized: "Wieder anzeigen", comment: "Button in the list of hidden titles")) {
                model.setHidden(item, false)
                withAnimation { items?.removeAll { $0.id == item.id } }
            }
            .buttonStyle(.bordered)
        }
        // One element for VoiceOver: title, detail, and the button as what a double tap does.
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        error = nil
        do { items = try await model.hiddenTitles() } catch {
            if !Task.isCancelled { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }
}
