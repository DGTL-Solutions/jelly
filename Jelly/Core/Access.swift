import Foundation

/// What the App Store version lets the viewer do: a yearly subscription that starts with two free weeks, or the one-time
/// purchase "Jelly für immer". Builds from source (without the `APPSTORE` flag) are always unlocked.
enum Access: Equatable {
    /// The App Store's answer is still on its way; playback isn't held up for it.
    case checking
    /// Never subscribed: browsing works, playback offers the free trial.
    case notSubscribed
    /// The free trial of the subscription is running.
    case trial(daysLeft: Int)
    case subscribed
    /// The subscription (or its trial) ended without renewal.
    case expired
    /// Bought once ("Jelly für immer"): no period, no renewal.
    case lifetime
    case unlocked

    static let trialDays = 14

    /// `entitled`: StoreKit lists an active subscription (including a billing grace period); `trialEnds`: when that
    /// period ends, if it is the free introductory offer; `everSubscribed`: the Apple ID has used this subscription before;
    /// `lifetime`: the one-time purchase is owned, which outranks whatever the subscription says.
    static func state(entitled: Bool, trialEnds: Date?, everSubscribed: Bool, lifetime: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> Access {
        if lifetime { return .lifetime }
        if entitled {
            guard let trialEnds, trialEnds > now else { return .subscribed }
            // Counted by the calendar, so the number fits the date Apple names as the end.
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: trialEnds)).day ?? 1
            return .trial(daysLeft: max(1, days))
        }
        return everSubscribed ? .expired : .notSubscribed
    }

    var canPlay: Bool {
        switch self {
        case .checking, .trial, .subscribed, .lifetime, .unlocked: return true
        case .notSubscribed, .expired: return false
        }
    }

    /// Something was bought (or its trial runs): nothing is left to offer except, to subscribers, the one-time purchase.
    var isActive: Bool {
        switch self {
        case .trial, .subscribed, .lifetime: return true
        default: return false
        }
    }

    /// The yearly subscription or its trial is what unlocks the app.
    var isSubscription: Bool {
        switch self {
        case .trial, .subscribed: return true
        default: return false
        }
    }
}
