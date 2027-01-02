import Foundation

/// Asks for an App Store rating once per device and never again, at a moment when Jelly has just proved useful: the first film
/// or episode ran (almost) to the end, or, on iPhone and iPad, the remote steered another device, or somebody who has bought Jelly
/// (or tries it) opens it on a third day. Most people watch on the Apple TV, where a rating takes the detour over the phone.
enum ReviewPrompt {
    private static let watchedKey = "watchedToEnd"
    private static let askedVersionKey = "reviewAskedVersion"
    /// The player that just closed ran to the end; reset by every playback.
    nonisolated(unsafe) private static var lastFinished = false

    /// A trailer never leads to the question, and the one a film may just have earned is over with it.
    static func notePlayback(fraction: Double, ended: Bool, isExtra: Bool) {
        lastFinished = !isExtra && (ended || fraction >= 0.85)
        guard lastFinished else { return }
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: watchedKey) + 1, forKey: watchedKey)
    }

    /// How many films and episodes ran to the end on this device; the Apple TV's page names the number.
    static var finishedTitles: Int { UserDefaults.standard.integer(forKey: watchedKey) }

    private static let daysKey = "daysOpened"

    /// The app came to the front: counts the days, not the times.
    static func noteOpened(now: Date = Date()) {
        let defaults = UserDefaults.standard, day = Int(now.timeIntervalSince1970 / 86_400)
        let days = defaults.array(forKey: daysKey) as? [Int] ?? []
        if !days.contains(day), days.count < 3 { defaults.set(days + [day], forKey: daysKey) }
    }

    enum Moment { case finished, remote, regular }

    /// Whether to ask now; remembers that it did. The key holds the version it asked in, from when that could happen once per version.
    static func shouldAsk(_ moment: Moment = .finished) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: askedVersionKey) == nil else { return false }
        switch moment {
        case .finished: guard lastFinished else { return false }
        case .remote: break
        case .regular: guard (defaults.array(forKey: daysKey) ?? []).count >= 3 else { return false }
        }
        defaults.set(JellyfinClient.version, forKey: askedVersionKey)
        return true
    }
}
