import SwiftUI

/// A four-digit PIN pad that works with touch and with the Apple TV remote.
struct PINPad: View {
    let title: String
    var subtitle: String?
    /// Returns whether the PIN was accepted; a refusal shakes the dots and starts over.
    let onComplete: (String) -> Bool
    var onCancel: (() -> Void)?
    @State private var digits = ""
    @State private var shake = 0

    var body: some View {
        #if os(tvOS)
        pad(key: 110, spacing: 24)
        #else
        // A phone held sideways has room for the small keys only.
        ViewThatFits(in: .vertical) {
            pad(key: 78, spacing: 16)
            pad(key: 52, spacing: 8, tight: true)
        }
        #endif
    }

    private func pad(key keySize: CGFloat, spacing: CGFloat, tight: Bool = false) -> some View {
        VStack(spacing: tight ? 10 : 28) {
            Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            HStack(spacing: 18) {
                ForEach(0..<4, id: \.self) { index in
                    Circle().fill(index < digits.count ? Color.primary : Color.primary.opacity(0.2)).frame(width: 22, height: 22)
                }
            }
            .modifier(Shake(amount: CGFloat(shake)))
            VStack(spacing: spacing) {
                ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                    HStack(spacing: spacing) { ForEach(row, id: \.self) { key(String($0), keySize) } }
                }
                HStack(spacing: spacing) {
                    if let onCancel {
                        Button(action: onCancel) { label("xmark", keySize) }.accessibilityLabel(Text("Abbrechen"))
                    } else {
                        // As wide as the other keys with everything the system adds around a button.
                        Button {} label: { label("xmark", keySize) }.hidden().disabled(true)
                    }
                    key("0", keySize)
                    Button { digits = String(digits.dropLast()) } label: { label("delete.left", keySize) }
                        .accessibilityLabel(Text("Löschen"))
                }
            }
            #if !os(tvOS)
            .buttonStyle(.plain)
            #endif
        }
        .padding(tight ? 10 : 30)
    }

    private func label(_ symbol: String, _ keySize: CGFloat) -> some View {
        Image(systemName: symbol).font(.title2).frame(width: keySize, height: keySize)
            .background(.white.opacity(0.08), in: Circle())
    }

    private func key(_ digit: String, _ keySize: CGFloat) -> some View {
        Button { press(digit) } label: {
            Text(digit).font(.system(size: keySize * 0.4, weight: .medium, design: .rounded))
                .frame(width: keySize, height: keySize).background(.white.opacity(0.08), in: Circle())
        }
    }

    private func press(_ digit: String) {
        guard digits.count < 4 else { return }
        digits += digit
        guard digits.count == 4 else { return }
        let entered = digits
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            if !onComplete(entered) {
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
                digits = ""
            }
        }
    }
}

private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 12 * sin(amount * .pi * 4), y: 0))
    }
}

/// Asks for the PIN whenever something on a kids profile needs a parent.
struct ParentGate: ViewModifier {
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding(get: { model.parentAction != nil }, set: { if !$0 { model.parentCancelled() } })) {
            ZStack {
                Theme.background.ignoresSafeArea()
                PINPad(title: String(localized: "PIN der Eltern"), subtitle: String(localized: "Für diese Aktion braucht es den PIN."),
                       onComplete: { pin in
                    guard KidsPIN.matches(pin) else { return false }
                    model.parentApproved()
                    return true
                }, onCancel: { model.parentCancelled() })
            }
        }
    }
}

extension View {
    func parentGate() -> some View { modifier(ParentGate()) }
}

/// The server ended the sign-in of a kids profile. The PIN leads to the other profiles; signing in to this one again needs none.
struct KidsSignInEnded<SignIn: View>: View {
    let profile: Session
    @ViewBuilder let signIn: SignIn
    @EnvironmentObject private var model: AppModel
    @State private var signsIn = false

    var body: some View {
        Group {
            if signsIn {
                signIn
                    #if os(tvOS)
                    .onExitCommand { signsIn = false }
                    #else
                    .overlay(alignment: .topTrailing) {
                        Button("Abbrechen") { signsIn = false }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).padding()
                    }
                    #endif
            } else {
                // An iPhone held sideways is too low for the pad.
                ViewThatFits(in: .vertical) {
                    lock
                    ScrollView { lock.frame(maxWidth: .infinity) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }

    private var lock: some View {
        VStack(spacing: 0) {
            PINPad(title: String(localized: "PIN der Eltern"),
                   subtitle: String(localized: "Die Anmeldung von \(profile.name) ist abgelaufen. Mit dem PIN kommst du zu den anderen Profilen.",
                                    comment: "On a kids profile whose sign-in the server ended; the name of the profile"),
                   onComplete: { pin in
                guard KidsPIN.matches(pin) else { return false }
                model.leaveEndedKids()
                return true
            })
            Button { signsIn = true } label: {
                Text("\(profile.name) neu anmelden", comment: "Button: sign in again to this profile, e.g. Mia neu anmelden")
            }
            #if !os(tvOS)
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            #endif
            .padding(.bottom, 30)
        }
    }
}

/// Setting up a kids profile: the age limit from the server's own rating list, then the parents' PIN (twice).
struct KidsSetupView: View {
    let onClose: () -> Void
    @EnvironmentObject private var model: AppModel
    @State private var ratings: [ParentalRating] = []
    @State private var rating: String?
    @State private var firstPIN: String?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Group {
                if let rating {
                    if KidsPIN.isSet {
                        // A PIN from another kids profile is reused after one confirmation.
                        PINPad(title: String(localized: "Bestehenden PIN eingeben"), subtitle: String(localized: "Derselbe PIN gilt für alle Kinderprofile auf diesem Gerät."),
                               onComplete: { pin in
                            guard KidsPIN.matches(pin) else { return false }
                            finish(rating, pin)
                            return true
                        }, onCancel: { self.rating = nil })
                    } else if let firstPIN {
                        PINPad(title: String(localized: "PIN wiederholen"), onComplete: { pin in
                            guard pin == firstPIN else { self.firstPIN = nil; return false }
                            finish(rating, pin)
                            return true
                        }, onCancel: { self.firstPIN = nil })
                    } else {
                        PINPad(title: String(localized: "PIN für Eltern wählen"), subtitle: String(localized: "Mit diesem PIN lassen sich Einstellungen, andere Profile und Erkunden öffnen."),
                               onComplete: { pin in firstPIN = pin; return true }, onCancel: { self.rating = nil })
                    }
                } else if !loaded {
                    ProgressView()
                } else {
                    List {
                        Section {
                            ForEach(levels) { item in
                                Button { rating = item.name } label: {
                                    Text("Freigaben bis \(item.value ?? 0)", comment: "Kids profile: titles with age ratings up to this age")
                                }
                            }
                        } header: { Text("Höchste Altersfreigabe") } footer: {
                            Text("Das Kinderprofil zeigt nur Filme und Serien bis zu dieser Freigabe.")
                        }
                    }
                    #if os(tvOS)
                    .frame(maxWidth: 1000)
                    #endif
                }
            }
            #if os(tvOS)
            // A cover on Apple TV is see-through; without this the settings behind shine through the list.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
            #endif
            .navigationTitle("Kinderprofil")
            // On Apple TV the Menu button closes the page; a button up there would sit on the list's heading.
            #if !os(tvOS)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen", action: onClose) } }
            #endif
        }
        .task {
            ratings = (try? await model.client?.parentalRatings()) ?? []
            loaded = true
        }
    }

    /// One entry per age, from the lowest up – the server lists the ratings of many countries.
    private var levels: [ParentalRating] {
        var seen = Set<Int>()
        return ratings.filter { (0...18).contains($0.value ?? -1) }.sorted { ($0.value ?? 0, $0.name) < ($1.value ?? 0, $1.name) }
            .filter { seen.insert($0.value ?? 0).inserted }
    }

    private func finish(_ rating: String, _ pin: String) {
        model.enableKids(rating: rating, pin: pin, ratings: ratings)
        onClose()
    }
}

/// On a kids profile, content that needs a parent: the PIN pad stands in its place until the PIN was entered, and
/// it locks again when the page is left.
struct ParentLocked<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var unlocked = false
    @ViewBuilder let content: Content

    var body: some View {
        if !model.isKids || unlocked {
            content.onDisappear { unlocked = false }
        } else {
            PINPad(title: String(localized: "Nur für Eltern"), subtitle: String(localized: "Für diese Aktion braucht es den PIN."),
                   onComplete: { pin in
                guard KidsPIN.matches(pin) else { return false }
                // What follows in here (another profile, ending the kids profile) doesn't ask again right away.
                model.parentUnlockedUntil = Date().addingTimeInterval(300)
                unlocked = true
                return true
            }, onCancel: isPresented ? { dismiss() } : nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
        }
    }
}
