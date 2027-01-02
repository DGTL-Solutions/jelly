import Combine
import SwiftUI

/// What this device found out about a profile's list, besides the bookmarks: the server's last answer for its titles, where
/// wishes were found and what Jellyseerr said. With it the row is there at once after the start, and without a connection.
/// Losing it costs nothing but a few questions.
struct ListMemory: Codable {
    /// The age limit the answers were given for.
    var rating: String?
    var answers: [Data] = []
    /// The numbers those answers are about; a title among them that wasn't answered isn't in the library.
    var asked: Set<String> = []
    var found: [String: String] = [:]
    /// The bookmarks the library was last searched for by TMDB number, and when.
    var searched: Set<String> = []
    var searchedAt: Date?
    /// Numbers Jellyseerr named that this library doesn't have; asked for again with the next search.
    var refused: Set<String> = []
    /// Everything this account asked Jellyseerr for lately, on the list or not.
    var wishes: [String: WishState] = [:]
    var wishesAt: Date?
    /// The Jellyseerr and the account there that the wishes are from.
    var jellyseerr: String?

    static func read(_ profile: String, rating: String?) -> ListMemory {
        var memory = ResponseCache.read(address(profile)).flatMap { try? JSONDecoder().decode(ListMemory.self, from: $0) } ?? ListMemory()
        if memory.rating != rating { (memory.rating, memory.answers, memory.asked, memory.searched) = (rating, [], [], []) }
        return memory
    }

    func write(_ profile: String) {
        if let data = try? JSONEncoder().encode(self) { ResponseCache.write(data, for: Self.address(profile)) }
    }

    static func remove(_ profile: String) { ResponseCache.remove(address(profile)) }

    private static func address(_ profile: String) -> URL {
        URL(string: "jelly-list:///" + (profile.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))!
    }
}

/// "Meine Liste" of the active profile, with "Alle Server anzeigen" together with what was kept on the other servers.
/// Keeping a title never asks Jellyseerr for it, and taking it off cancels no request and deletes nothing.
@MainActor
final class MyList: ObservableObject {
    typealias Subject = MyListSubject

    /// The list as it stands. Pages don't show this directly: see `showsMyList`.
    @Published private(set) var cards: [ListCard] = []
    /// Servers that didn't answer, by name.
    @Published private(set) var missing: [String] = []
    /// Jellyseerr didn't answer: what is said about wishes may have changed since.
    @Published private(set) var wishesAreOld = false
    /// Counts what is done by hand on this device. From then on a page keeps its cards where they are.
    @Published private(set) var edits = 0
    /// Counts other profiles and other age limits: nothing shown before may stay.
    @Published private(set) var run = 0
    var isFetching: Bool { cards.contains(where: \.isFetched) }

    /// One profile's list as this device knows it.
    private struct Shelf {
        var bookmarks = Bookmarks()
        var memory = ListMemory()
        var items: [String: BaseItem] = [:]
    }

    private weak var model: AppModel?
    private let store = SyncCenter.shared
    private var shelves: [String: Shelf] = [:]
    private var running: Task<Void, Never>?
    /// Someone asked while a look was under way: one more follows, `true` if it doesn't accept older answers.
    private var again: Bool?
    private var changes: AnyCancellable?
    /// Writing and deleting one after the other, off the main thread.
    private static let disk = DispatchQueue(label: "jelly.list", qos: .utility)

    init(model: AppModel) {
        self.model = model
        changes = store.changed.filter { $0.kind == .list }.sink { [weak self] in self?.reread($0.profile) }
        show()
    }

    /// Another profile, or another age limit for this one.
    func reset() {
        running?.cancel()
        (running, again, shelves, missing, wishesAreOld) = (nil, nil, [:], [], false)
        show()
        run += 1
    }

    /// Signed out: nothing of that profile stays here. (The bookmarks themselves are `SyncCenter`'s.)
    func forget(_ session: Session) {
        shelves[session.key] = nil
        Self.disk.async { ListMemory.remove(session.key) }
    }

    // MARK: Keeping

    /// Films, series and home videos; not episodes, seasons, collections and playlists.
    static func canKeep(_ subject: Subject) -> Bool { key(subject) != nil }

    func contains(_ subject: Subject) -> Bool { !sources(subject).isEmpty }

    func toggle(_ subject: Subject) {
        edits += 1
        let sources = sources(subject)
        if sources.isEmpty { keep(subject) } else { remove(sources) }
    }

    /// Something else was changed by hand that the order of the list goes by: watched or not.
    func noteEdit() { edits += 1 }

    /// A wish was just sent from this device. The list says so at once and has Jellyseerr asked at the next look.
    func wished(_ title: SeerrClient.Title, approved: Bool, in4K: Bool = false) {
        guard let active = model?.session?.key else { return }
        edits += 1
        change(active) { shelf in
            var state = shelf.memory.wishes[title.id] ?? WishState()
            (state.isOpen, state.isApproved, state.needsMore, state.ending) = (true, state.isApproved || approved, state.needsMore || !in4K, nil)
            shelf.memory.wishes[title.id] = state
            shelf.memory.wishesAt = nil
        }
        show()
    }

    /// Jellyseerr didn't confirm a wish. It may have arrived there all the same, so the next look asks.
    func wishIsUnclear() {
        guard let active = model?.session?.key else { return }
        change(active) { $0.memory.wishesAt = nil }
        Task { await refresh() }
    }

    private static func key(_ subject: Subject) -> String? {
        switch subject {
        case .item(let item): BookmarkKey.make(item)
        case .title(let title): BookmarkKey.make(title)
        }
    }

    /// A title belongs to the list of the profile whose server has it, a wish to the active one.
    private func keep(_ subject: Subject) {
        guard let active = model?.session?.key, let key = Self.key(subject) else { return }
        switch subject {
        case .item(let item):
            let profile = item.origin ?? active
            change(profile) { $0.items[item.id] = item }
            store.set([key: Bookmark(item)], in: .list, of: profile)
        case .title(let title):
            store.set([key: Bookmark(title)], in: .list, of: active)
        }
    }

    private func remove(_ sources: [BookmarkSource]) {
        for (profile, group) in Dictionary(grouping: sources, by: \.profile) {
            store.set(Dictionary(uniqueKeysWithValues: group.map { ($0.key, Bookmark?.none) }), in: .list, of: profile)
        }
    }

    /// Every bookmark about this title: here, and on the servers its card knows of.
    private func sources(_ subject: Subject) -> [BookmarkSource] {
        guard let active = model?.session?.key, let key = Self.key(subject) else { return [] }
        func kept(_ profile: String, _ id: String?) -> [BookmarkSource] {
            shelf(profile).bookmarks.keys(id: id, key: key).map { BookmarkSource(profile: profile, key: $0) }
        }
        guard case .item(let item) = subject else { return kept(active, nil) }
        let places = [ItemCopy(origin: item.origin, id: item.id)] + (item.copies ?? [])
        // A wish of this profile for a title that lies on another server is about the same title.
        return (places.flatMap { kept($0.origin ?? active, $0.id) } + kept(active, nil)).uniqued()
    }

    // MARK: State on this device

    private func shelf(_ profile: String) -> Shelf {
        if let known = shelves[profile] { return known }
        guard let model else { return Shelf() }
        var shelf = Shelf()
        shelf.memory = ListMemory.read(profile, rating: profile == model.session?.key ? model.kidsRating : nil)
        for answer in shelf.memory.answers {
            for item in model.account(profile)?.client.titles(answer, asked: shelf.memory.asked) ?? [] { shelf.items[item.id] = item }
        }
        shelf.bookmarks = Bookmarks(store.entries(.list, of: profile, as: Bookmark.self), found: shelf.memory.found)
        shelves[profile] = shelf
        return shelf
    }

    private func change(_ profile: String, _ edit: (inout Shelf) -> Void) {
        var shelf = shelf(profile)
        edit(&shelf)
        shelves[profile] = shelf
    }

    private func account(_ profile: String, _ origin: String?) -> ListCard.Account {
        let shelf = shelf(profile)
        return ListCard.Account(profile: profile, origin: origin, bookmarks: shelf.bookmarks, items: shelf.items, asked: shelf.memory.asked,
                                wishes: model?.isKids == true ? [:] : shelf.memory.wishes)
    }

    /// The list changed, here or on another device.
    private func reread(_ profile: String) {
        change(profile) { $0.bookmarks = Bookmarks(store.entries(.list, of: profile, as: Bookmark.self), found: $0.memory.found) }
        show()
        let list = account(profile, nil), isActive = profile == model?.session?.key
        if !Set(list.bookmarks.allIDs).isSubset(of: list.asked) || (isActive && !Set(list.open.keys).isSubset(of: shelf(profile).memory.searched)) {
            Task { await refresh() }
        }
    }

    private func show() {
        guard let model, let active = model.session?.key else { cards = []; return }
        let fresh = ListCard.all(model.shownOrigins.map { account($0 ?? active, $0) }, onlyLibrary: model.isKids)
        if fresh != cards { cards = fresh }
    }

    private func remember() {
        for (profile, shelf) in shelves {
            let memory = shelf.memory
            Self.disk.async { memory.write(profile) }
        }
    }

    // MARK: Asking

    /// Looks where the titles stand. The libraries are asked every time. Jellyseerr is left alone for 5 minutes and the search for wishes that
    /// arrived for 15, unless something new turned up or the viewer wants to know right now (`forced`).
    /// One look at a time: who comes while one is under way waits for it, and one more follows.
    func refresh(forced: Bool = false) async {
        if let running {
            again = again == true || forced
            return await running.value
        }
        let run = run
        let task = Task {
            var next: Bool? = forced
            while let forced = next, run == self.run {
                again = nil
                await load(forced, run)
                next = run == self.run ? again : nil
            }
            if run == self.run { running = nil }
        }
        running = task
        await task.value
    }

    private func load(_ forced: Bool, _ run: Int) async {
        guard let model, let active = model.session?.key else { return }
        show()
        let kept = model.shownOrigins.filter { !shelf($0 ?? active).bookmarks.entries.isEmpty }
        guard !kept.isEmpty else { missing = []; return }
        async let wishes: Void = askJellyseerr(active, forced, run)
        var silent: [String] = [], isReachable = true
        for origin in kept {
            let answered = await askLibrary(origin ?? active, origin, run)
            guard run == self.run else { return }
            if !answered { silent.append(model.serverName(origin)) }
            if origin == nil { isReachable = answered }
        }
        if isReachable { await search(active, byYears: true, forced, run) }
        guard run == self.run else { return }
        missing = silent
        // What the library says is on screen without waiting for Jellyseerr.
        show()
        await wishes
        // Jellyseerr may know where a title lies that has no TMDB number there.
        if isReachable, run == self.run { await search(active, byYears: false, forced, run) }
        guard run == self.run else { return }
        show()
        remember()
    }

    private func client(_ origin: String?) async -> (client: JellyfinClient, user: String)? {
        guard let model, let (client, session) = model.account(origin) else { return nil }
        guard origin != nil else { return (client, session.userID) }
        return await model.reach(session).map { ($0, session.userID) }
    }

    /// Off the main thread: reading a hundred titles takes a moment on an older Apple TV.
    private nonisolated static func fetch(_ ids: [String], single: Set<String> = [], _ client: JellyfinClient, _ user: String) async throws
        -> (answers: [Data], items: [String: BaseItem]) {
        var answers: [Data] = [], items: [String: BaseItem] = [:]
        let asked = Set(ids)
        func take(_ answer: Data) {
            answers.append(answer)
            for item in client.titles(answer, asked: asked) { items[item.id] = item }
        }
        for start in stride(from: 0, to: ids.count, by: 100) {
            if let answer = try await client.titlesData(user: user, ids: Array(ids[start..<min(start + 100, ids.count)])) { take(answer) }
        }
        for id in ids.filter({ single.contains($0) && items[$0] == nil }).prefix(20) {
            if let answer = try await client.singleData(user: user, id: id) { take(answer) }
        }
        return (answers, items)
    }

    /// `false` when the server didn't answer: then everything stays as it was. Only an answer can say that a title is gone.
    private func askLibrary(_ profile: String, _ origin: String?, _ run: Int) async -> Bool {
        let bookmarks = shelf(profile).bookmarks, ids = Set(bookmarks.allIDs)
        // Without a TMDB number nothing but the id leads to a title, and Jellyfin 12 leaves the second version of a film out of lists.
        let single = Set(bookmarks.entries.keys.filter { BookmarkKey.number($0) == nil }.flatMap(bookmarks.ids))
        guard let (client, user) = await client(origin), let (answers, items) = try? await Self.fetch(ids.sorted(), single: single, client, user) else { return false }
        guard run == self.run else { return true }
        change(profile) {
            // Titles kept while the server was answering stay until the next question.
            $0.items = items.merging($0.items.filter { !ids.contains($0.key) }) { first, _ in first }
            ($0.memory.answers, $0.memory.asked) = (answers, ids)
        }
        return true
    }

    private func askJellyseerr(_ active: String, _ forced: Bool, _ run: Int) async {
        guard let model, !model.isKids else { return }
        checkOwner(active)
        guard let userID = model.seerr?.userID else { return }
        // A film that is there needs no answer. A series does: more of it may have been asked for.
        let known = shelf(active), list = account(active, nil)
        let numbers = Set(list.bookmarks.entries.keys).union(known.items.values.compactMap(BookmarkKey.make))
        guard numbers.contains(where: { $0.hasPrefix("tv-") }) || !list.open.isEmpty, forced || Self.age(known.memory.wishesAt) >= 300 else { return }
        let requests = try? await model.askSeerr { try await $0.myRequests(userID: userID, take: 100) }
        guard run == self.run, !Task.isCancelled else { return }
        // The sign-in may have ended for good meanwhile.
        checkOwner(active)
        wishesAreOld = requests == nil && model.seerr != nil
        guard let requests else { return }
        change(active) { ($0.memory.wishes, $0.memory.wishesAt) = (WishState.all(requests), Date()) }
    }

    /// Another Jellyseerr, or none any more: nobody knows what was asked for.
    private func checkOwner(_ active: String) {
        let owner = model?.seerr.map { "\($0.server.absoluteString) \($0.userID)" }
        guard shelf(active).memory.jellyseerr != owner else { return }
        change(active) { ($0.memory.wishes, $0.memory.wishesAt, $0.memory.jellyseerr) = ([:], nil, owner) }
        wishesAreOld = false
    }

    /// Wishes that have arrived, and titles whose file was replaced: found by their TMDB numbers, or where Jellyseerr says they are.
    private func search(_ active: String, byYears: Bool, _ forced: Bool, _ run: Int) async {
        let known = shelf(active), open = account(active, nil).open
        guard !open.isEmpty, let (client, user) = await client(nil) else { return }
        let due = byYears && (forced || !Set(open.keys).isSubset(of: known.memory.searched) || Self.age(known.memory.searchedAt) >= 900)
        var places: [String: String] = [:]
        if due {
            guard let titles = try? await client.numberedTitles(user: user, years: Set(open.values.flatMap { Array($0.years()) }).sorted()) else { return }
            for title in titles { if let key = BookmarkKey.make(title), open[key] != nil, places[key] == nil { places[key] = title.id } }
        }
        for key in open.keys where places[key] == nil {
            if let id = known.memory.wishes[key]?.libraryID, due || !known.memory.refused.contains(id) { places[key] = id }
        }
        guard due || !places.isEmpty else { return }
        let ids = JellyfinClient.usableIDs(Array(places.values)).uniqued()
        guard let (answers, items) = try? await Self.fetch(ids, client, user), run == self.run else { return }
        change(active) { shelf in
            if due { (shelf.memory.searched, shelf.memory.searchedAt, shelf.memory.refused) = (Set(open.keys), Date(), []) }
            shelf.memory.answers += answers
            shelf.memory.asked.formUnion(ids)
            for (key, id) in places {
                // Jellyseerr may belong to another Jellyfin: kind and number have to fit.
                guard let item = items[id], BookmarkKey.fits(key, item) else { shelf.memory.refused.insert(id); continue }
                (shelf.memory.found[key], shelf.items[id]) = (id, item)
            }
            shelf.bookmarks = Bookmarks(shelf.bookmarks.entries, found: shelf.memory.found)
        }
    }

    private static func age(_ date: Date?) -> TimeInterval { date.map { abs(Date().timeIntervalSince($0)) } ?? .infinity }
}
