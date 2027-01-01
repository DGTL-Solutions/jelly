import SwiftUI

/// "Meine Liste" on iPhone, iPad and Mac: every title that was kept, by what can be done with it right now. Opens from the
/// heading of the row on the start page.
struct MyListScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var myList: MyList
    @State private var cards: [ListCard] = []
    @State private var explained: ListCard?
    @State private var width: CGFloat = 358

    private var isWide: Bool { width >= 660 }
    private var spacing: CGFloat { isWide ? 18 : 12 }
    /// As many posters as fit at their smallest width, like the library's grid: three on an iPhone.
    private var count: Int { max(3, Int((width + spacing) / ((isWide ? 136 : 104) + spacing))) }
    private var cardWidth: CGFloat { ((width - spacing * CGFloat(count - 1)) / CGFloat(count)).rounded(.down) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                Color.clear.frame(maxWidth: .infinity).frame(height: 0)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
                if !myList.missing.isEmpty { MissingServers(names: myList.missing).font(.footnote) }
                if myList.wishesAreOld, model.seerr != nil { OldWishes().font(.footnote) }
                ForEach(BookmarkState.allCases) { state in
                    let group = cards.filter { $0.group == state }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(state.title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 40), spacing: spacing, alignment: .top), count: count),
                                      alignment: .leading, spacing: 20) {
                                ForEach(group) { MobileListCard(card: $0, width: cardWidth, explained: $explained) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, isWide ? 20 : 16)
            .padding(.bottom, 32)
        }
        .overlay {
            if cards.isEmpty {
                ContentUnavailableView("Noch nichts gemerkt", systemImage: "bookmark",
                                       description: Text("Mit dem Lesezeichen auf der Seite eines Films oder einer Serie kommt der Titel auf deine Liste."))
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(MyList.title)
        .refreshable {
            await myList.refresh(forced: true)
            withAnimation { cards = myList.cards }
        }
        .followsMyList($cards, myList, model)
        .explains($explained)
    }
}

/// One title of the list: the library's poster, or Jellyseerr's for what isn't there.
struct MobileListCard: View {
    let card: ListCard
    let width: CGFloat
    @Binding var explained: ListCard?
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var myList: MyList
    @Environment(\.openMobileItem) private var openItem

    var body: some View {
        Group {
            switch card.content {
            case .library(let item):
                PosterCard(item: item, width: width, note: card.note)
            case .wish(let title):
                SeerrSuggestionCard(title: title, width: width, note: card.note, action: model.seerr == nil ? { explained = card } : nil,
                                    onWish: { wish(title) }, onOptions: { openItem(.wish(title)) })
                    // VoiceOver says where the title stands also where the eye has the plus or the heading for it.
                    .accessibilityValue(card.note == nil ? card.state.title : "")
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
