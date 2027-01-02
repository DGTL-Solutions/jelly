import SwiftUI
import StoreKit

/// The App Store version's offer: the yearly subscription with its free weeks, and the one-time purchase next to it.
/// Before anything is bought it states
/// what App Review asks for subscriptions (Guideline 3.1.2): name, length and price per period, the trial and what
/// follows it, automatic renewal and how to cancel, plus links to the terms of use and the privacy policy.
struct MobilePaywall: View {
    @EnvironmentObject private var purchases: Purchases
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var textSize
    private func dismiss() { model.showsPaywall = false }
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var managingSubscription = false

    private var offersPurchase: Bool { !purchases.access.isActive && purchases.access != .unlocked }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 18) {
                        // On a low screen (a folded iPhone Duo, an iPhone SE) the buttons matter more.
                        if proxy.size.height > 700 {
                            MobileAppMark(size: sizeClass == .regular ? 132 : 84)
                                .padding(.bottom, 4)
                        }
                        Text(title)
                            .font(.largeTitle.bold())
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        // The whole offer has to be readable before subscribing: never truncated.
                        Text(offersPurchase ? purchases.offerSummary : explanation)
                            .font(offersPurchase ? .headline : .body)
                            .foregroundStyle(offersPurchase ? .primary : .secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if offersPurchase {
                            PaywallBenefits()
                                .padding(.top, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    actions.padding(.top, 26)
                    footer.padding(.top, 28)
                }
                .frame(maxWidth: 480)
                .padding(.horizontal, 24)
                .padding(.top, sizeClass == .regular ? 48 : 20)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(AccountBackground())
        // What went wrong last time is no news any more.
        .onAppear { purchases.message = nil }
        .onChange(of: purchases.access) { _, access in
            // Bought (trial included): straight back to where the viewer was – unless a subscription still has to be
            // cancelled, which this page says.
            if access.isActive, !purchases.subscriptionRenews { dismiss() }
        }
        .sensoryFeedback(.success, trigger: purchases.access.isActive) { _, active in active }
        .manageSubscriptionsSheet(isPresented: $managingSubscription)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if offersPurchase {
                Button { Task { await purchases.subscribe() } } label: {
                    offerLabel(purchases.trialAvailable ? "gift.fill" : "star.fill",
                               purchases.trialAvailable ? String(localized: "Kostenlos testen") : String(localized: "Jahresabo abschließen"),
                               purchases.trialAvailable ? subscribeTitle : String(localized: "\(purchases.price) pro Jahr"))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            // Subscribers and trial users may switch to the one-time purchase too.
            if purchases.canBuyLifetime {
                Button { Task { await purchases.buyLifetime() } } label: {
                    offerLabel("infinity", String(localized: "Einmal kaufen"), String(localized: "\(purchases.lifetimePrice), für immer"))
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            if !offersPurchase, purchases.access.isSubscription || purchases.subscriptionRenews {
                Button { managingSubscription = true } label: {
                    Label("Abo verwalten", systemImage: "creditcard").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            if offersPurchase {
                Button(action: { dismiss() }, label: closeLabel).buttonStyle(.borderless).controlSize(.large)
            } else {
                Button(action: { dismiss() }, label: closeLabel).buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .disabled(purchases.busy)
    }

    /// A purchase button: its symbol, and next to it what the button does with, smaller below, what it costs. Two lines
    /// by design, the symbol centred on both, so a long price line never wraps around the symbol.
    private func offerLabel(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.footnote).opacity(0.85)
            }
            .lineLimit(textSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.75)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
        }
        // Both purchase buttons start at the same edge, so their symbols and texts line up under each other.
        .padding(.leading, 10)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
    }

    private func closeLabel() -> some View {
        Text(purchases.access.canPlay ? "Fertig" : "Später").frame(maxWidth: .infinity)
    }

    /// Where to cancel differs: the iPhone and iPad have it in Settings, the Mac in System Settings under Media & Purchases.
    private var subscriptionTerms: Text {
        #if os(macOS)
        Text("Jelly Jahresabo · 1 Jahr · \(purchases.price) pro Jahr. Bezahlt wird über deinen Apple Account; das Abo gilt auf iPhone, iPad, Mac und Apple TV mit diesem Apple Account. Kündigen: Systemeinstellungen › dein Name › Medien & Käufe › Abonnements.")
        #else
        Text("Jelly Jahresabo · 1 Jahr · \(purchases.price) pro Jahr. Bezahlt wird über deinen Apple Account; das Abo gilt auf iPhone, iPad, Mac und Apple TV mit diesem Apple Account. Kündigen: Einstellungen › dein Name › Abonnements.")
        #endif
    }

    private var footer: some View {
        VStack(spacing: 14) {
            Group {
                if purchases.busy {
                    ProgressView()
                } else if let message = purchases.message {
                    Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                } else {
                    (subscriptionTerms
                        + Text(offersPurchase ? " " + purchases.renewalTerms : "")
                        + Text(purchases.offersLifetime ? " " + purchases.lifetimeTerms : ""))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            // Restoring sits with the small print, as on Apple TV: so "Später" is in view without scrolling.
            if offersPurchase {
                Button("Käufe wiederherstellen") { Task { await purchases.restore() } }
                    .font(.footnote.weight(.semibold)).disabled(purchases.busy)
            }
            HStack(spacing: 24) {
                if let terms = URL(string: AppInfo.termsURL) { Link("Nutzungsbedingungen", destination: terms) }
                if let privacy = URL(string: AppInfo.localizedPrivacyURL) { Link("Datenschutz", destination: privacy) }
            }
            .font(.footnote.weight(.semibold))
        }
    }

    private var subscribeTitle: String {
        String(localized: "\(Access.trialDays / 7) Wochen gratis, dann \(purchases.price) pro Jahr")
    }

    private var title: String {
        switch purchases.access {
        case .notSubscribed, .checking:
            return purchases.trialAvailable ? String(localized: "Jelly \(Access.trialDays / 7) Wochen kostenlos testen")
                                            : String(localized: "Jelly Jahresabo", comment: "Name of the yearly subscription")
        case .trial(let days): return days == 1 ? String(localized: "Noch 1 Tag kostenlos") : String(localized: "Noch \(days) Tage kostenlos")
        case .subscribed: return String(localized: "Dein Jahresabo ist aktiv")
        case .expired: return String(localized: "Dein Abo ist abgelaufen")
        case .lifetime: return String(localized: "Jelly gehört dir für immer")
        case .unlocked: return String(localized: "Jelly ist freigeschaltet")
        }
    }

    private var explanation: String {
        let renewal = String(localized: "Das Abo verlängert sich automatisch um ein Jahr für \(purchases.price), wenn du es nicht spätestens 24 Stunden vor Ablauf kündigst.")
        switch purchases.access {
        case .notSubscribed, .checking, .expired:
            let start = purchases.trialAvailable
                ? String(localized: "Probier alle Funktionen \(Access.trialDays / 7) Wochen lang kostenlos aus. Danach kostet das Jelly Jahresabo \(purchases.price) pro Jahr.")
                : String(localized: "Mit dem Jelly Jahresabo für \(purchases.price) pro Jahr spielst du deine Filme und Serien ab.")
            return [start, renewal, String(localized: "Ohne Abo spielt Jelly nichts ab; deine Bibliothek und die Einstellungen bleiben erreichbar.")]
                .joined(separator: " ")
        case .trial:
            let start = String(localized: "Bis zum Ende des Probezeitraums ist alles kostenlos. Danach kostet das Jelly Jahresabo \(purchases.price) pro Jahr.")
            return [start, renewal].joined(separator: " ")
        case .subscribed:
            return renewal
        case .lifetime:
            guard purchases.subscriptionRenews else { return purchases.lifetimeExplanation }
            return purchases.lifetimeExplanation + " " + String(localized: "Dein Jahresabo läuft noch und würde sich verlängern. Kündige es über „Abo verwalten“, damit du nicht doppelt zahlst.")
        case .unlocked:
            return String(localized: "Viel Spaß mit deinen Filmen und Serien.")
        }
    }
}
