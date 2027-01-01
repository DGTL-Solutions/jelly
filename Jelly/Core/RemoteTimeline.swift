import Foundation

/// Where the film on another device stands. The server hears from a player only every ten seconds, so in between the
/// position runs on by itself; a jump sent from here holds until the player confirms it.
struct RemoteTimeline: Equatable {
    private(set) var paused = false
    private var seconds = 0.0
    private var since = Date.distantPast
    private var itemID: String?
    private var reported: Double?
    /// Until when reports from before the last command are ignored.
    private var trustsReportsFrom = Date.distantPast

    func position(at now: Date, duration: Double) -> Double {
        guard itemID != nil else { return 0 }
        let position = paused ? seconds : seconds + max(0, now.timeIntervalSince(since))
        return max(0, duration > 0 ? min(position, duration) : position)
    }

    /// What the server says, again and again; only news moves the position.
    mutating func report(itemID: String, position: Double, paused: Bool, at now: Date) {
        if itemID != self.itemID {
            self = RemoteTimeline(paused: paused, seconds: position, since: now, itemID: itemID, reported: position)
            return
        }
        let isNews = reported != position || paused != self.paused
        guard isNews else { return }
        if now < trustsReportsFrom {
            // The answer to the command counts at once, anything else is still the old state.
            guard paused == self.paused, abs(position - self.position(at: now, duration: 0)) < 3 else { return }
        }
        trustsReportsFrom = .distantPast
        reported = position
        // A report is up to a poll old: small differences don't make the time jump.
        let smooth = !paused && !self.paused && abs(position - self.position(at: now, duration: 0)) < 2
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
