import Foundation

/// The rules of one profile: read from the store that keeps them on the profile's own server, without waiting for it.
@MainActor
struct SeriesRules {
    /// The profile (`Session.key`): its server and user. For a title of another server that server's profile.
    let account: String

    /// The profile's own rule, also an empty one ("Automatisch"). Without one, the rule everyone shared before 2.6.
    func rule(for series: String) -> SeriesRule? {
        own(series) ?? SeriesRule.shared(series: series, account: account)
    }

    private func own(_ series: String) -> SeriesRule? {
        SyncCenter.shared.entry(series, in: .tracks, of: account, as: SeriesRule.self)
    }

    /// A choice of the viewer. The first one starts from what counted so far, so nothing else changes along with it.
    func change(_ series: String, _ edit: (inout SeriesRule) -> Void) {
        var rule = rule(for: series) ?? SeriesRule()
        edit(&rule)
        save(rule, for: series)
    }

    /// "Automatisch": an empty rule, kept like any other, so the old shared one doesn't come back.
    func reset(_ series: String) { save(SeriesRule(), for: series) }

    func speed(of series: String) -> Double? { rule(for: series)?.speed }
    /// Nil: no longer kept for the series.
    func setSpeed(_ speed: Double?, of series: String) { change(series) { $0.speed = speed } }

    private func save(_ rule: SeriesRule, for series: String) {
        // The same track picked again is nothing new for the server.
        guard own(series) != rule else { return }
        SyncCenter.shared.set([series: rule], in: .tracks, of: account)
        Diagnostics.log("series rule \(rule.log)")
    }
}
