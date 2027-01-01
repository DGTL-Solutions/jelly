import SwiftUI

extension MyList {
    /// What the bookmark does next: the label of the round button (VoiceOver) and of the menu entry.
    static func label(_ isKept: Bool) -> String {
        isKept ? String(localized: "Aus meiner Liste entfernen", comment: "Takes a film or series off the viewer's own list “Meine Liste”. Deletes nothing and cancels no request.")
               : String(localized: "Merken", comment: "Button: puts a film or series on the viewer's own list “Meine Liste” to watch later, like Netflix's “My List”. Neither a download nor a request.")
    }
    static func symbol(_ isKept: Bool) -> String { isKept ? "bookmark.fill" : "bookmark" }
    static var title: String {
        String(localized: "Meine Liste", comment: "The viewer's own list of titles to watch, like Netflix's “My List”")
    }
}

/// "Merken" in the menus of cards, for titles of the library and of Jellyseerr.
struct BookmarkMenuButton: View {
    let subject: MyListSubject
    @EnvironmentObject private var myList: MyList

    var body: some View {
        if MyList.canKeep(subject) {
            let isKept = myList.contains(subject)
            Button { myList.toggle(subject) } label: {
                Label(MyList.label(isKept), systemImage: isKept ? "bookmark.slash" : "bookmark")
            }
        }
    }
}

/// The round bookmark on the pages of titles; each page brings its own style.
struct BookmarkButton: View {
    let subject: MyListSubject
    @EnvironmentObject private var myList: MyList

    var body: some View {
        let isKept = myList.contains(subject)
        Button { myList.toggle(subject) } label: {
            // As wide as the heart next to it: where the button takes its size from the symbol, the circles are equal.
            Image(systemName: "heart").hidden().overlay { Image(systemName: MyList.symbol(isKept)).contentTransition(.symbolEffect(.replace)) }
        }
        .accessibilityLabel(MyList.label(isKept))
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: isKept)
        #endif
    }
}

/// For a title on the list that has no page to open (not in the library, and no Jellyseerr connected): what is the matter,
/// and the way to take it off.
private struct ListExplanation: ViewModifier {
    @Binding var card: ListCard?
    @EnvironmentObject private var myList: MyList

    func body(content: Content) -> some View {
        content.alert(card?.title ?? "", isPresented: Binding(get: { card != nil }, set: { if !$0 { card = nil } }), presenting: card) { card in
            // Once taken off, the card stays where it is until the page is opened again, and can be put back.
            if myList.contains(card.subject) {
                Button(MyList.label(true), role: .destructive) { myList.toggle(card.subject) }
            } else {
                Button(MyList.label(false)) { myList.toggle(card.subject) }
            }
            Button("OK", role: .cancel) {}
        } message: { card in
            Text(card.isGone ? "Der Titel ist nicht mehr in deiner Mediathek. Kommt er zurück, findest du ihn in deiner Liste wieder unter „Jetzt abspielbar“."
                             : "Der Titel ist noch nicht in deiner Mediathek. Sobald er da ist, findest du ihn in deiner Liste unter „Jetzt abspielbar“.")
        }
    }
}

/// What is said about wishes may be from before.
struct OldWishes: View {
    var body: some View {
        Label("Jellyseerr antwortet gerade nicht. Der Stand deiner Wünsche kann sich geändert haben.", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
    }
}

/// Fills `shown` with the cards of "Meine Liste". They are taken over when the page loads or is entered. After that only what stands on them changes:
/// no card comes, goes or moves while the focus or a finger may be on it. One that was taken off stays, paler, until the page is entered again.
private struct ShowsMyList: ViewModifier {
    @Binding var shown: [ListCard]
    /// The list's own page wants to know right now where everything stands.
    let isPage: Bool
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var myList: MyList
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppModel.allServersKey) private var allServers = false
    @State private var entered = (at: Date.distantPast, edits: 0)

    /// As long as the answers may take that belong to loading the page: the library, Jellyseerr, and what other devices changed.
    private static let loading: TimeInterval = 20

    func body(content: Content) -> some View {
        content
            .onAppear { enter() }
            .onChange(of: myList.run) { enter() }
            .onChange(of: allServers) { enter() }
            .onChange(of: myList.cards) { follow() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                enter()
                Task { await myList.refresh(forced: isPage) }
            }
            .task(id: "\(model.refreshID)-\(allServers)") {
                // A server that only just joined hasn't told its list yet.
                if model.combinesServers { model.refreshLists() }
                await myList.refresh(forced: isPage)
            }
    }

    private func enter() {
        entered = (Date(), myList.edits)
        shown = myList.cards
    }

    private func follow() {
        let isLoading = entered.edits == myList.edits && abs(entered.at.timeIntervalSinceNow) < Self.loading
        withAnimation(.easeOut(duration: 0.3)) { shown = isLoading ? myList.cards : ListCard.updated(shown, with: myList.cards) }
    }
}

extension View {
    func explains(_ card: Binding<ListCard?>) -> some View { modifier(ListExplanation(card: card)) }

    /// The row on the start page.
    func showsMyList(_ shown: Binding<[ListCard]>) -> some View { modifier(ShowsMyList(shown: shown, isPage: false)) }

    /// The page of the list. It looks again every minute while something is being fetched; that is how often Jellyseerr itself looks.
    func followsMyList(_ shown: Binding<[ListCard]>, _ myList: MyList, _ model: AppModel) -> some View {
        modifier(ShowsMyList(shown: shown, isPage: true))
            // The cards' menu offers options to accounts that may choose them.
            .task { await model.loadSeerrPermissions() }
            .task(id: myList.isFetching) {
                while myList.isFetching, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    await myList.refresh(forced: true)
                }
            }
    }
}
