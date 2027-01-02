import SwiftUI
import CoreImage.CIFilterBuiltins

/// The App Store version's offer: the yearly subscription with its free weeks, and the one-time purchase next to it.
/// Before anything is bought it states what App Review asks for subscriptions (Guideline 3.1.2): name, length and price
/// per period, the trial and what follows it, automatic renewal and how to cancel, plus the terms of use and the
/// privacy policy.
struct PaywallView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var purchases: Purchases
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Choice?
    @State private var document: LegalDocument?

    private enum Choice: Hashable { case subscribe, lifetime, restore, later, terms, privacy }

    var body: some View {
        VStack(spacing: 22) {
            AppMark(size: 110)
            Text(title).font(.system(size: 50, weight: .bold)).multilineTextAlignment(.center)
            // The whole offer has to be readable before subscribing: never truncated.
            Text(offersPurchase ? purchases.offerSummary : explanation)
                .font(offersPurchase ? .headline : .callout)
                .foregroundStyle(offersPurchase ? .primary : .secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 1250)
            if offersPurchase { PaywallBenefits(font: .callout, iconWidth: 44, spacing: 12) }
            VStack(spacing: 16) {
                if offersPurchase {
                    Button { Task { await purchases.subscribe() } } label: {
                        Label(subscribeTitle, systemImage: purchases.trialAvailable ? "gift" : "star").minimumScaleFactor(0.7).frame(width: 720)
                    }
                    .focused($focused, equals: .subscribe)
                }
                // Subscribers and trial users may switch to the one-time purchase too.
                if purchases.canBuyLifetime {
                    Button { Task { await purchases.buyLifetime() } } label: {
                        Label(purchases.lifetimeTitle, systemImage: "infinity").minimumScaleFactor(0.7).frame(width: 720)
                    }
                    .focused($focused, equals: .lifetime)
                }
                Button { dismiss() } label: {
                    Text(purchases.access.canPlay ? "Fertig" : "Später").frame(width: 720)
                }
                .focused($focused, equals: .later)
            }
            .disabled(purchases.busy)
            Group {
                if purchases.busy {
                    ProgressView()
                } else if let message = purchases.message {
                    Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                } else {
                    (Text("Jelly Jahresabo · 1 Jahr · \(purchases.price) pro Jahr. Bezahlt wird über deinen Apple Account; das Abo gilt auf Apple TV, iPhone, iPad und Mac mit diesem Apple Account. Kündigen: Apple-TV-Einstellungen › Profile und Accounts › dein Profil › Abonnements.")
                        + Text(offersPurchase ? " " + purchases.renewalTerms : "")
                        + Text(purchases.offersLifetime ? " " + purchases.lifetimeTerms : ""))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 1250)
            // Restoring sits with the small print, so the offer with two purchases is no taller than the screen.
            HStack(spacing: 30) {
                if offersPurchase {
                    Button("Käufe wiederherstellen") { Task { await purchases.restore() } }.focused($focused, equals: .restore)
                }
                Button("Nutzungsbedingungen") { document = .terms }.focused($focused, equals: .terms)
                Button("Datenschutz") { document = .privacy }.focused($focused, equals: .privacy)
            }
            .font(.caption)
        }
        .padding(60)
        // The page can't scroll: larger text would push the price out of the buttons and the title off the screen.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Theme.background
                RadialGradient(colors: [Color(red: 0.36, green: 0.22, blue: 0.62).opacity(0.45), .clear], center: .top, startRadius: 20, endRadius: 1200)
            }
            .ignoresSafeArea()
        }
        // What went wrong last time is no news any more.
        .onAppear { purchases.message = nil }
        .onDisappear { model.wantsLifetime = false }
        .defaultFocus($focused, model.wantsLifetime ? .lifetime : purchases.access.isActive || purchases.access == .unlocked ? .later : .subscribe)
        .onChange(of: purchases.access) { _, access in
            // Bought (trial included): straight back to where the viewer was – unless a subscription still has to be
            // cancelled, which this page says.
            if access.isActive, !purchases.subscriptionRenews { dismiss() }
        }
        .sheet(item: $document) { LegalDocumentView(document: $0) }
    }

    private var offersPurchase: Bool { !purchases.access.isActive && purchases.access != .unlocked }

    private var subscribeTitle: String {
        purchases.trialAvailable
            ? String(localized: "\(Access.trialDays / 7) Wochen gratis, dann \(purchases.price) pro Jahr")
            : String(localized: "Jahresabo abschließen für \(purchases.price) pro Jahr")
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
            return purchases.lifetimeExplanation + " " + String(localized: "Dein Jahresabo läuft noch und würde sich verlängern. Kündige es, damit du nicht doppelt zahlst: Apple-TV-Einstellungen › Profile und Accounts › dein Profil › Abonnements.")
        case .unlocked:
            return String(localized: "Viel Spaß mit deinen Filmen und Serien.")
        }
    }
}

/// Terms of use and privacy policy on a TV without a browser: the address, a QR code for the phone, and for the
/// privacy policy the full text right here.
enum LegalDocument: String, Identifiable {
    case terms, privacy
    var id: String { rawValue }
}

struct LegalDocumentView: View {
    let document: LegalDocument

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(document == .terms ? "Nutzungsbedingungen" : "Datenschutz").font(.title2.weight(.bold))
                HStack(alignment: .top, spacing: 40) {
                    QRCode(text: url).frame(width: 260, height: 260)
                    ScrollableText(document == .terms
                        ? String(localized: "Für Jelly und das Jelly Jahresabo gilt die Standard-Lizenzvereinbarung von Apple für Apps aus dem App Store (EULA). Zum Lesen auf dem Handy den Code scannen oder die Adresse öffnen:\n\n\(url)")
                        : String(localized: "Die Datenschutzerklärung zum Lesen auf dem Handy: Code scannen oder die Adresse öffnen:\n\n\(url)\n\nDas Wichtigste steht auch hier darunter."),
                                   font: .callout)
                }
                if document == .privacy { ScrollableText(PrivacyNoticeView.text, font: .callout) }
            }
            .frame(maxWidth: 1400, alignment: .leading)
            .padding(60)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
    }

    private var url: String { document == .terms ? AppInfo.termsURL : AppInfo.privacyURL }
}

/// A sharp QR code for an address, so it can be opened on a phone.
struct QRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(text) {
            Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

private struct FocusableColumn: ViewModifier {
    let isActive: Bool
    func body(content: Content) -> some View {
        if isActive { content.focusable() } else { content }
    }
}

/// "Jelly bewerten": the App Store's review page as a code for the phone. Shown on its own after a finished title,
/// then with a button to close it. It has to win someone over in a few seconds, so it names what they just did with
/// Jelly (their first credits, or how many by now) and lights five stars before it asks.
struct RateAppView: View {
    var onClose: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var litStars = 0
    @State private var floats = false

    private static let gold = LinearGradient(colors: [Color(red: 1.0, green: 0.87, blue: 0.45), Color(red: 1.0, green: 0.66, blue: 0.18)],
                                             startPoint: .top, endPoint: .bottom)
    private static let glow = Color(red: 1.0, green: 0.72, blue: 0.25)

    private var occasion: String {
        switch ReviewPrompt.finishedTitles {
        case 0: String(localized: "Gefällt dir Jelly?")
        case 1: String(localized: "Dein erster Abspann mit Jelly")
        case let count: String(localized: "Abspann Nummer \(count) mit Jelly")
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 110) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 36) {
                    JellyMark(size: 130).offset(y: floats ? -9 : 9)
                    HStack(spacing: 14) { ForEach(0..<5, id: \.self) { star($0) } }
                }
                .accessibilityHidden(true)
                Text(occasion).font(.headline).foregroundStyle(Self.gold).padding(.top, 50)
                Text("Ich würde mich riesig über deine Bewertung freuen.")
                    .font(.system(size: 60, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                Text("Ich baue Jelly allein, als einzelner Entwickler. Jede Bewertung im App Store hilft mir enorm weiter, und ich lese sie alle selbst. Danke dir!")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 22)
                if let onClose {
                    // The page comes once and never again; saying so makes this the moment to do it.
                    HStack(spacing: 30) {
                        Button("Schließen", action: onClose).fixedSize()
                        Text("Diese Meldung zeige ich dir nie wieder. Versprochen.").font(.callout.weight(.medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.top, 46)
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            // Without its button the page has nothing else to focus: the focus went to the tab bar, where Back leaves the app.
            // Only then: switched off on the column, it would keep the focus from the button inside as well.
            .modifier(FocusableColumn(isActive: onClose == nil))
            VStack(spacing: 28) {
                QRCode(text: AppInfo.reviewURL).frame(width: 360, height: 360)
                    .shadow(color: Self.glow.opacity(0.35), radius: 60)
                Text("Code mit der Kamera des iPhone scannen. Bewerten dauert keine Minute.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 420)
            }
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Theme.background
                RadialGradient(colors: [Color(red: 0.36, green: 0.22, blue: 0.62).opacity(0.5), .clear],
                               center: .topLeading, startRadius: 20, endRadius: 1300)
                RadialGradient(colors: [Self.glow.opacity(0.16), .clear], center: .trailing, startRadius: 20, endRadius: 900)
            }
            .ignoresSafeArea()
        }
        .task {
            guard !reduceMotion else { litStars = 5; return }
            withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { floats = true }
            try? await Task.sleep(for: .milliseconds(450))
            for count in 1...5 {
                litStars = count
                try? await Task.sleep(for: .milliseconds(170))
            }
        }
    }

    private func star(_ index: Int) -> some View {
        let lit = index < litStars
        return Image(systemName: "star.fill")
            .font(.system(size: 56))
            .foregroundStyle(Self.gold)
            .shadow(color: Self.glow.opacity(lit ? 0.7 : 0), radius: 22)
            .scaleEffect(lit ? 1 : 0.4)
            .opacity(lit ? 1 : 0.12)
            .animation(.spring(response: 0.42, dampingFraction: 0.48), value: lit)
    }
}
