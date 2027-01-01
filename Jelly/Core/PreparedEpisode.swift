import Foundation

/// The next episode's details and stream info, fetched while the credits run. The server answered one profile, with its
/// position, its tracks and its play session, and for one version of the title. So nobody else may start with it.
struct PreparedEpisode {
    struct Key: Equatable {
        /// `Session.key`: server and user.
        let account: String
        let itemID: String
        /// The version asked for; nil for the one the server picks.
        var sourceID: String?
    }

    let key: Key
    let item: BaseItem
    let info: JellyfinClient.PlaybackInfoResponse
    var date = Date()

    /// For ten minutes, and only while nothing moved: another position on the page means the episode went on elsewhere.
    func fits(_ key: Key, shown item: BaseItem, now: Date = Date()) -> Bool {
        self.key == key && now.timeIntervalSince(date) < 600 && self.item.resumeSeconds == item.resumeSeconds
    }
}
