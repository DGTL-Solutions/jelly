import SwiftUI

/// "Meine Liste" on Apple TV: every title that was kept, by what can be done with it right now. Opens from the last card of
/// the row on the start page.
struct MyListView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var myList: MyList
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [ListCard] = []
    @State private var explained: ListCard?

    private let columns = Array(repeating: GridItem(.fixed(250), spacing: 50, alignment: .top), count: 6)

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 56) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 30) {
                        Text(MyList.title).font(.title2.weight(.bold))
                        Text("\(cards.count) Titel").font(.callout).foregroundStyle(.secondary)
                        if !myList.missing.isEmpty { MissingServers(names: myList.missing).font(.callout) }
                    }
                    if myList.wishesAreOld, model.seerr != nil { OldWishes().font(.callout) }
                }
                ForEach(BookmarkState.allCases) { state in
                    let group = cards.filter { $0.group == state }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 28) {
                            Text(state.title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 56) {
                                ForEach(group) { ListCardView(card: $0, explained: $explained) }
                            }
                            // The whole width, so "down" also gets here from the right end of a longer row above.
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.edge)
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .horizontal)
        .background(Theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .tabBar)
        .followsMyList($cards, myList, model)
        .explains($explained)
        // Entered again with nothing left: nothing could hold the focus, so back to the start page.
        .onChange(of: cards.isEmpty) { _, isEmpty in if isEmpty { dismiss() } }
    }
}

/// One title of the list: the library's card, or Jellyseerr's for what isn't there.
struct ListCardView: View {
    let card: ListCard
    @Binding var explained: ListCard?
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var myList: MyList
    @Environment(\.openItem) private var openItem

    var body: some View {
        Group {
            switch card.content {
            case .library(let item):
                MediaCard(item: item, style: .poster, width: 250, note: card.note)
            case .wish(let title):
                // VoiceOver says where the title stands also where the eye has the plus or the heading for it.
                SeerrCard(title: title, width: 250, marksMissing: true, note: card.note, spoken: card.note ?? card.state.title,
                          onWish: model.seerr == nil ? nil : { wish(title) }) {
                    if model.seerr == nil { explained = card } else { openItem(.wish(title)) }
                }
            }
        }
        .opacity(myList.contains(card.subject) ? 1 : 0.4)
    }

    /// As on all cards: if Jellyseerr refuses, the title's page says why.
    private func wish(_ title: SeerrClient.Title) {
        Task {
            if await SeerrSuggestions.wish(title, model: model) == nil { openItem(.wish(title)) } else { model.contentChanged() }
        }
    }
}

/// The row on the start page: the first titles, then the way to all of them.
enum ListRowEntry: Identifiable {
    case card(ListCard), all(Int)
    var id: String {
        switch self {
        case .card(let card): card.id
        case .all: "all"
        }
    }

    static func row(_ cards: [ListCard]) -> [ListRowEntry] { ListCard.row(cards).map(ListRowEntry.card) + [.all(cards.count)] }
}
