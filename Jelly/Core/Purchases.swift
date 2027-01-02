import Foundation
import StoreKit

/// What the App Store version sells, through StoreKit 2: the yearly subscription (14,99 € a year, auto-renewing) with two
/// free weeks as its introductory offer, and the one-time purchase "Jelly für immer" (69,99 €). Both belong to the Apple
/// ID: they unlock Jelly on every Apple TV, iPhone, iPad and Mac of that Apple ID, reinstalling doesn't restart the
/// trial, and cancelling the subscription happens in the system's own settings.
@MainActor
final class Purchases: ObservableObject {
    @Published private(set) var access: Access
    @Published private(set) var product: Product?
    /// The one-time purchase; nil until the App Store lists it, and then it isn't offered.
    @Published private(set) var lifetime: Product?
    /// "Jelly für immer" is owned while the subscription (or its trial) is still set to renew: the App Store doesn't end
    /// it on its own, so the viewer is told to cancel it.
    @Published private(set) var subscriptionRenews = false
    /// The Apple ID hasn't used the subscription's free trial yet.
    @Published private(set) var trialAvailable = true
    @Published private(set) var busy = false
    @Published var message: String?

    /// Only the App Store build sells; a build from source plays without limits.
    static let isEnforced: Bool = {
        #if APPSTORE
        return true
        #else
        return false
        #endif
    }()

    let productID: String
    let lifetimeID: String
    private var updates: Task<Void, Never>?
    private var forcedForTesting = false

    var isActive: Bool { Self.isEnforced || forcedForTesting }

    /// Shown until the App Store answers with the local price.
    var price: String { product?.displayPrice ?? Decimal(string: "14.99")!.formatted(.currency(code: "EUR")) }
    var lifetimePrice: String { lifetime?.displayPrice ?? Decimal(string: "69.99")!.formatted(.currency(code: "EUR")) }
    /// Only what the App Store really sells is offered.
    var offersLifetime: Bool { lifetime != nil || forcedForTesting }
    /// Whoever doesn't own it may buy it at any time, subscribers and trial users too.
    var canBuyLifetime: Bool { offersLifetime && access != .lifetime && access != .unlocked }

    init(bundleID: String = Bundle.main.bundleIdentifier ?? "net.dgtl24.jelly") {
        productID = "\(bundleID).yearly"
        lifetimeID = "\(bundleID).lifetime"
        access = Self.isEnforced ? .checking : .unlocked
        #if DEBUG
        // Screens and review screenshots of every state, without App Store products: none, trial, active, expired,
        // lifetime, and lifetime-renews (bought once while the subscription still renews).
        if let forced = ProcessInfo.processInfo.environment["JELLY_ACCESS"] {
            forcedForTesting = true
            access = ["none": .notSubscribed, "trial": .trial(daysLeft: 9), "active": .subscribed, "expired": .expired,
                      "lifetime": .lifetime, "lifetime-renews": .lifetime][forced] ?? .unlocked
            subscriptionRenews = forced == "lifetime-renews"
            trialAvailable = forced == "none"
            return
        }
        #endif
        guard Self.isEnforced else { return }
        updates = Task { [weak self] in
            // Renewals, cancellations, refunds and purchases from other devices or Ask to Buy arrive here.
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task { await load() }
    }

    func load() async {
        if let products = try? await Product.products(for: [productID, lifetimeID]) {
            product = products.first { $0.id == productID } ?? product
            lifetime = products.first { $0.id == lifetimeID } ?? lifetime
        }
        await refresh()
    }

    /// Back in the app, which may have been open for days: the days left of the trial went down meanwhile, and a start
    /// without the App Store left the one-time purchase out of the offer.
    func appReturned() async {
        guard isActive, !forcedForTesting else { return }
        if product == nil || lifetime == nil { await load() } else { await refresh() }
    }

    /// Reads what Apple has verified for this Apple ID: the one-time purchase or an active subscription (refunded or
    /// revoked ones don't count), whether its current period is the free trial, and whether the trial is still available.
    func refresh() async {
        guard isActive, !forcedForTesting else { return }
        var entitled = false
        var owned = false
        var trialEnds: Date?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result, transaction.revocationDate == nil else { continue }
            if transaction.productID == lifetimeID { owned = true }
            guard transaction.productID == productID else { continue }
            entitled = true
            if transaction.offer?.type == .introductory { trialEnds = transaction.expirationDate }
        }
        var eligible = true
        if let subscription = product?.subscription {
            eligible = await subscription.isEligibleForIntroOffer
        } else {
            // Without the product (App Store unreachable), any earlier transaction means the trial is used up.
            for await result in Transaction.all {
                if case .verified(let transaction) = result, transaction.productID == productID { eligible = false; break }
            }
        }
        // The free weeks are offered as long as Apple says this Apple ID may still take them.
        trialAvailable = eligible && (product == nil || product?.subscription?.introductoryOffer?.paymentMode == .freeTrial)
        subscriptionRenews = owned && entitled ? await renews() : false
        access = Access.state(entitled: entitled, trialEnds: trialEnds, everSubscribed: !eligible, lifetime: owned)
    }

    /// Whether the running subscription will renew; unknown (App Store unreachable) counts as yes, so the hint to cancel
    /// is rather shown once too often.
    private func renews() async -> Bool {
        guard let statuses = try? await product?.subscription?.status else { return true }
        return statuses.contains { status in
            guard case .verified(let renewal) = status.renewalInfo else { return false }
            return renewal.willAutoRenew && status.state != .expired && status.state != .revoked
        }
    }

    func subscribe() async { await buy(product) }

    /// "Jelly für immer": paid once, never renews.
    func buyLifetime() async { await buy(lifetime) }

    private func buy(_ product: Product?) async {
        message = nil
        guard let product else {
            message = String(localized: "Der App Store ist gerade nicht erreichbar. Bitte versuch es gleich noch einmal.")
            if isActive, !forcedForTesting { await load() }
            return
        }
        busy = true
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .verified(let transaction) = result { await transaction.finish() }
                await refresh()
            case .pending:
                message = String(localized: "Der Kauf wartet noch auf eine Bestätigung, zum Beispiel aus der Familienfreigabe.")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = error.localizedDescription
        }
    }

    /// Asks the App Store for this Apple ID's purchases again, e.g. on a new Apple TV.
    func restore() async {
        message = nil
        busy = true
        defer { busy = false }
        try? await AppStore.sync()
        await refresh()
        if !access.isActive { message = String(localized: "Für diesen Apple Account ist weder ein aktives Abo noch ein Kauf gespeichert.") }
    }
}
