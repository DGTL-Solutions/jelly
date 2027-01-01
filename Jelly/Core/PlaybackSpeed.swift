import Foundation

/// How fast a film runs. The engine plays video up to twice as fast and keeps the pitch of the voices.
enum PlaybackSpeed: Double, CaseIterable, Identifiable, Comparable {
    case slow = 0.75, normal = 1, quick = 1.25, quicker = 1.5, fast = 1.75, double = 2

    var id: Double { rawValue }
    static func < (a: PlaybackSpeed, b: PlaybackSpeed) -> Bool { a.rawValue < b.rawValue }

    /// "1,5×"
    var short: String { "\(rawValue.formatted())×" }
    var title: String { self == .normal ? String(localized: "Normal", comment: "Playback speed: normal. Keep it short") : short }

    /// One step up or down; the ends hold.
    func stepped(_ count: Int) -> PlaybackSpeed {
        let all = Self.allCases, index = all.firstIndex(of: self)! + count
        return all[min(max(0, index), all.count - 1)]
    }

    /// The speed a measured pace stands for; nil when a jump, a pause or a stall lay in between.
    init?(pace: Double) {
        guard let match = Self.allCases.first(where: { abs($0.rawValue - pace) < 0.12 }) else { return nil }
        self = match
    }

    /// What a title begins with: the choice made for it or its series since the player opened, else what the series
    /// remembers. In a group everyone sees the same second, so there it is always normal.
    static func atStart(together: Bool, chosen: PlaybackSpeed?, remembered: PlaybackSpeed?) -> PlaybackSpeed {
        together ? .normal : chosen ?? remembered ?? .normal
    }

    /// The time of day at which `remaining` seconds of film are over.
    func end(of remaining: Double, from now: Date = Date()) -> Date { now.addingTimeInterval(max(0, remaining) / rawValue) }
}

/// Notices that a film doesn't reach the speed it was given: the software decoder is too slow for it, or an AirPlay
/// receiver plays at normal speed regardless. Buffering is a different matter and is not counted here.
struct PaceGuard {
    private static let stretch = 8.0
    private var film = 0.0
    private var time = 0.0
    private var slowStretches = 0
    private var last: (position: Double, date: Date)?

    /// Asked about once a second while the film runs. True after two stretches in a row clearly below the speed.
    mutating func isBehind(position: Double, speed: PlaybackSpeed, at now: Date) -> Bool {
        defer { last = (position, now) }
        guard let last, case let step = now.timeIntervalSince(last.date), step < 3 else {
            self = PaceGuard()
            return false
        }
        film += position - last.position
        time += step
        guard time >= Self.stretch else { return false }
        // A receiver that ignores 1.25× reaches 0.8 of it.
        slowStretches = film < time * speed.rawValue * 0.85 ? slowStretches + 1 : 0
        (film, time) = (0, 0)
        return slowStretches >= 2
    }
}
