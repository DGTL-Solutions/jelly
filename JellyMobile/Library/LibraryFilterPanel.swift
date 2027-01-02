import SwiftUI

#if os(iOS)
/// The filters of a library on iPhone and iPad. A page of its own rather than a menu: a menu closes with the first tick,
/// because the titles behind it load again, and several genres are usually picked in a row.
struct LibraryFilterPanel: View {
    @Binding var filters: LibraryFilters
    let genres: [String]
    /// Film libraries: the switch for grouping film series.
    var grouping: Binding<Bool>?
    /// "Filme" and "Serien" with several servers connected: the switch for showing all of them at once.
    var allServers: Binding<Bool>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if allServers != nil || grouping != nil {
                    Section {
                        if let allServers { Toggle(isOn: allServers) { Label("Alle Server anzeigen", systemImage: "server.rack") } }
                        if let grouping { Toggle(isOn: grouping) { Label("Filmreihen gruppieren", systemImage: "rectangle.stack") } }
                    }
                }
                Section {
                    Toggle(isOn: $filters.unwatched) { Label("Ungesehen", systemImage: "eye.slash") }
                    Toggle(isOn: $filters.favorites) { Label("Favoriten", systemImage: "heart") }
                    Picker(selection: $filters.decade) {
                        Text("Alle", comment: "Library filter: all titles").tag(Int?.none)
                        ForEach(LibraryFilters.decades, id: \.self) { Text(verbatim: "\($0)–\($0 + 9)").tag(Int?.some($0)) }
                    } label: { Label("Jahrzehnt", systemImage: "calendar") }
                    Picker(selection: $filters.minRating) {
                        Text("Alle", comment: "Library filter: all titles").tag(Int?.none)
                        ForEach(LibraryFilters.ratings, id: \.self) { Text("ab \($0)", comment: "Library filter: rating at least N").tag(Int?.some($0)) }
                    } label: { Label(String(localized: "Bewertung", comment: "Library sort order: by rating"), systemImage: "star") }
                }
                if !genres.isEmpty {
                    Section("Genre") {
                        ForEach(genres, id: \.self) { genre in
                            let chosen = filters.genres.contains(genre)
                            Button { if chosen { filters.genres.remove(genre) } else { filters.genres.insert(genre) } } label: {
                                HStack {
                                    Text(genre).foregroundStyle(.primary)
                                    Spacer()
                                    if chosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zurücksetzen") { filters = LibraryFilters() }.disabled(filters.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
        }
        .tint(Theme.accent)
        // For the popover on iPad. Only a wish: a minimum would push the title bar out of the lower sheet on iPhone.
        .frame(idealWidth: 380, idealHeight: 580)
        .presentationDetents([.medium, .large])
        // The half-high sheet is glass by default: too restless to read over colourful posters.
        .presentationBackground(Theme.background)
    }
}
#endif
