import Foundation

/// Where the film on another device stands. The server hears from a player only every ten seconds, so in between the
/// position runs on by itself; a jump sent from here holds until the player confirms it.
struct RemoteTimeline: Equatable {
    private(set) var paused = false
    /// How fast the film runs there. No server passes that on, so it is measured between the player's own reports.
    private(set) var speed = PlaybackSpeed.normal
    private var seconds = 0.0
    private var since = Date.distantPast
    private var itemID: String?
    private var reported: Double?
    /// Until when reports from before the last command are ignored.
    private var trustsReportsFrom = Date.distantPast
    /// The player's last own report: when the server got it, and the position it named (nil: not certain).
    private var checkIn: Date?
    private var checkedIn: Double?
    /// The speed the last stretch came to; the second one in a row counts.
    private var measured: PlaybackSpeed?

    func position(at now: Date, duration: Double) -> Double {
        guard itemID != nil else { return 0 }
        let position = paused ? seconds : seconds + max(0, now.timeIntervalSince(since)) * speed.rawValue
        return max(0, duration > 0 ? min(position, duration) : position)
    }

    /// What the server says, again and again; only news moves the position. `checkIn` is when the player itself last reported.
    mutating func report(itemID: String, position: Double, paused: Bool, checkIn: Date? = nil, at now: Date) {
        if itemID != self.itemID {
            // The server has counted on since the report, so this position doesn't belong to that moment.
            self = RemoteTimeline(paused: paused, seconds: position, since: now, itemID: itemID, reported: position, checkIn: checkIn)
            return
        }
        if let checkIn {
            // Between two reports the server counts on by itself, always a second per second. That is no news, unless a
            // command from here still waits for its answer.
            let isOwn = checkIn != self.checkIn
            guard isOwn || paused != self.paused || trustsReportsFrom != .distantPast else { return }
            if isOwn { measure(position, paused: paused, at: checkIn, now: now) }
        }
        let isNews = reported != position || paused != self.paused
        guard isNews else { return }
        if now < trustsReportsFrom {
            // The answer to the command counts at once, anything else is still the old state.
            guard paused == self.paused, abs(position - self.position(at: now, duration: 0)) < 3 else { return }
        }
        trustsReportsFrom = .distantPast
        reported = position
        // A report is up to a poll old: small differences don't make the time jump. At a higher speed that is more film.
        let smooth = !paused && !self.paused && abs(position - self.position(at: now, duration: 0)) < 2 * max(1, speed.rawValue)
        self.paused = paused
        guard !smooth else { return }
        seconds = position
        since = now
    }

    mutating func seek(to position: Double, at now: Date) {
        seconds = max(0, position)
        since = now
        trustsReportsFrom = now.addingTimeInterval(5)
    }

    mutating func setPaused(_ value: Bool, at now: Date) {
        guard value != paused else { return }
        seconds = position(at: now, duration: 0)
        since = now
        paused = value
        trustsReportsFrom = now.addingTimeInterval(5)
    }

    /// The way between two reports against the time between them. A jump may look like another speed once, so the same
    /// result has to come twice in a row.
    private mutating func measure(_ position: Double, paused: Bool, at date: Date, now: Date) {
        defer { (checkIn, checkedIn) = (date, paused ? nil : position) }
        guard !paused, let from = checkedIn, let start = checkIn, date.timeIntervalSince(start) >= 5 else { measured = nil; return }
        let result = PlaybackSpeed(pace: (position - from) / date.timeIntervalSince(start))
        if let result, result == measured, result != speed {
            // From here on with the new speed; what has passed so far ran with the old one.
            seconds = self.position(at: now, duration: 0)
            since = now
            speed = result
        }
        measured = result
    }
}

/// Names for the devices to choose from. Every iPhone calls itself "iPhone": only where a name comes up twice, the profile
/// on the device is added, and a number where that is the same as well.
enum DeviceNames {
    struct Device {
        let id: String, name: String
        var profile: String?
        /// Stays the same while the device is known to the server, so its number does too.
        var order: String
    }

    static func distinct(_ devices: [Device]) -> [String: String] {
        var names: [String: String] = [:]
        for (name, same) in Dictionary(grouping: devices, by: \.name) {
            let differ = Set(same.map(\.profile)).count > 1
            let labels = Dictionary(grouping: same) { device in
                differ ? device.profile.map { "\(name) (\($0))" } ?? name : name
            }
            for (label, equal) in labels {
                for (index, device) in equal.sorted(by: { ($0.order, $0.id) < ($1.order, $1.id) }).enumerated() {
                    names[device.id] = equal.count > 1 ? "\(label) \(index + 1)" : label
                }
            }
        }
        return names
    }
}
