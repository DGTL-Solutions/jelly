import SwiftUI

/// A season's name, with a check mark once all of its episodes are watched.
struct SeasonLabel: View {
    let season: BaseItem

    var body: some View {
        HStack(spacing: 6) {
            Text(season.name)
            if season.isWatched {
                Image(systemName: "checkmark").imageScale(.small)
                    .accessibilityLabel(Text("Gesehen", comment: "VoiceOver: this title has been watched"))
            }
        }
        // One element for VoiceOver: "Staffel 1, Gesehen".
        .accessibilityElement(children: .combine)
    }
}

/// Long press on a season: marks all of its episodes at once.
struct SeasonActions: View {
    let season: BaseItem
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button { Task { await model.setWatched(season, !season.isWatched) } } label: {
            Label(season.isWatched ? "Staffel als ungesehen markieren" : "Staffel als gesehen markieren",
                  systemImage: season.isWatched ? "eye.slash" : "checkmark.circle")
        }
    }
}
