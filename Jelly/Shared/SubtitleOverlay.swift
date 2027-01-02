import SwiftUI
import AetherEngine

/// What stands on the picture besides the first subtitles.
enum ExtraSubtitles {
    case none
    /// The second subtitles, at the top. `script`: an ASS track, read as plain text.
    case above(delay: Double, script: Bool)
    /// "Was wurde gesagt?": these lines in place of the first subtitles.
    case instead([SubtitleCue])

    var replacesFirst: Bool { if case .instead = self { true } else { false } }
}

/// The engine's subtitle cues – text (SRT, WebVTT, also from server streams) in the viewer's style, picture subtitles
/// (PGS, VobSub, DVB) where the disc placed them. ASS/SSA draws `ASSOverlay` instead.
struct SubtitleOverlay: View {
    @ObservedObject var engine: AetherEngine
    /// Ten ticks a second; cues carry the source time of the frame on screen.
    @ObservedObject var clock: PlaybackClock
    var delay: Double = 0
    let size: CGFloat
    var background = SubtitleBackground.shadow
    var color = Color.white
    let lifted: Bool
    /// Room for the controls: on the television the title, the bar and the times.
    var lift: CGFloat = 350
    /// What lies over the top of the screen: camera, title bar, a message, the open panel.
    var covered: CGFloat = 0
    /// Width to height of the picture, and whether it fills the screen: lines at the top stand in the bar above it if there is one.
    var aspect: CGFloat?
    var fills = false
    var extra = ExtraSubtitles.none
    /// The styled script of the first subtitles. Only asked when an upper line appears, not observed.
    var script: ASSOverlayModel?
    /// What was drawn on the picture when the upper line appeared. It keeps its place until it goes.
    @State private var drawn: [ClosedRange<CGFloat>] = []

    private func lines(at time: Double) -> (below: [SubtitleCue], above: [SubtitleCue]) {
        func active(_ cues: [SubtitleCue], _ delay: Double = 0) -> [SubtitleCue] {
            cues.filter { $0.startTime <= time - delay && time - delay < $0.endTime }
        }
        switch extra {
        case .none: return (active(engine.subtitleCues, delay), [])
        case .above(let second, let script):
            let above = active(engine.secondarySubtitleCues, second)
            return (active(engine.subtitleCues, delay), script ? SubtitleCue.once(above.filter(\.isSpoken)) : above)
        case .instead(let cues): return (SubtitleCue.once(active(cues)), [])
        }
    }

    var body: some View {
        let (cues, above) = lines(at: clock.sourceTime)
        GeometryReader { proxy in
            ZStack {
                let pictures = cues.compactMap { cue -> (id: Int, image: SubtitleImage, rect: CGRect)? in
                    guard case .image(let image) = cue.body else { return nil }
                    return (cue.id, image, Self.place(image, in: proxy.size))
                }
                // Pictures in the lower half make room for the controls too, all by the same way.
                let lowest = pictures.filter { $0.rect.midY > proxy.size.height / 2 }.map(\.rect.maxY).max() ?? 0
                let rise = lifted ? max(0, lowest - (proxy.size.height - lift)) : 0
                ForEach(pictures, id: \.id) { picture in
                    Image(decorative: picture.image.cgImage, scale: 1).resizable()
                        .frame(width: picture.rect.width, height: picture.rect.height)
                        .position(x: picture.rect.midX, y: picture.rect.midY - (picture.rect.midY > proxy.size.height / 2 ? rise : 0))
                }
                let lines = cues.filter { $0.text != nil }
                let top = lines.filter { (7...9).contains($0.placement?.alignment ?? 2) }
                let bottom = lines.filter { !(7...9).contains($0.placement?.alignment ?? 2) }
                let frame = SubtitleLane.picture(aspect: aspect ?? 16 / 9, in: proxy.size, fills: fills)
                SubtitleColumns(picture: frame, covered: covered, bottom: lifted ? lift : 70, taken: above.isEmpty ? [] : drawn) {
                    VStack {
                        ForEach(above) { styled(text(for: $0)) }
                        ForEach(top) { styled(text(for: $0)) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 140)
                    VStack {
                        ForEach(bottom) { styled(text(for: $0)) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 140)
                }
                .task(id: above.map(\.id)) {
                    guard !above.isEmpty else { return }
                    @MainActor func look() -> [ClosedRange<CGFloat>] {
                        (script?.rows ?? []).map { frame.minY + $0.lowerBound * frame.height...frame.minY + $0.upperBound * frame.height }
                            + pictures.map { $0.rect.minY...$0.rect.maxY }
                    }
                    drawn = look()
                    // A sign that comes at the same instant may be drawn a moment later.
                    try? await Task.sleep(for: .milliseconds(120))
                    if !Task.isCancelled { drawn += look() }
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: lifted)
        .animation(.easeOut(duration: 0.25), value: covered)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// Bold and italic from the file; size, colour and background follow the viewer's settings.
    private func text(for cue: SubtitleCue) -> Text {
        guard case .richText(let runs) = cue.body else { return Text(cue.text ?? "") }
        return runs.reduce(Text("")) { result, run in
            var piece = Text(run.text)
            if run.isBold { piece = piece.bold() }
            if run.isItalic { piece = piece.italic() }
            if run.isUnderlined { piece = piece.underline() }
            return result + piece
        }
    }

    /// The picture's canvas (the video frame it was authored for) fitted into the screen like the video itself. The
    /// engine gives the picture's place as a share of that canvas (0...1), not in pixels.
    static func place(_ image: SubtitleImage, in screen: CGSize) -> CGRect {
        let canvas = image.canvasSize.width > 0 && image.canvasSize.height > 0 ? image.canvasSize : screen
        let scale = min(screen.width / canvas.width, screen.height / canvas.height)
        let fitted = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        let origin = CGPoint(x: (screen.width - fitted.width) / 2, y: (screen.height - fitted.height) / 2)
        return CGRect(x: origin.x + image.position.minX * fitted.width, y: origin.y + image.position.minY * fitted.height,
                      width: image.position.width * fitted.width, height: image.position.height * fitted.height)
    }

    @ViewBuilder private func styled(_ text: Text) -> some View {
        let base = text
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
        switch background {
        case .shadow:
            base.shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1).shadow(color: .black.opacity(0.7), radius: 8)
        case .box:
            base.padding(.horizontal, 18).padding(.vertical, 6)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

extension SubtitleCue {
    /// In a styled script read as plain text: speech, not a sign put somewhere on the picture by its author, not a drawing.
    var isSpoken: Bool {
        guard let text else { return true }
        return SpokenLine.isSpoken(text, placed: placement?.position != nil || (4...6).contains(placement?.alignment ?? 2))
    }

    /// The doubled layers of a script once, and at most four lines.
    static func once(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        var seen = Set<String>()
        return Array(cues.filter { cue in cue.text.map { seen.insert($0).inserted } != false }.prefix(4))
    }
}

/// "Zuletzt gesagt": the last lines to read again while the film goes on.
struct SpokenLinesCard: View {
    let cues: [SubtitleCue]
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.35) {
            Text("Zuletzt gesagt", comment: "Heading above the last subtitle lines, shown to read again")
                .font(.system(size: size * 0.62, weight: .bold)).foregroundStyle(.secondary)
            ForEach(cues) { Text($0.text ?? "").font(.system(size: size, weight: .semibold)) }
        }
        .padding(size * 0.8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: size * 0.6, style: .continuous))
        .accessibilityElement(children: .combine)
        .onAppear { AccessibilityNotification.Announcement(cues.compactMap(\.text).joined(separator: " ")).post() }
    }
}

/// The upper and the lower lines. Both heights are known here, so the upper ones find a free place and never touch the lower ones.
private struct SubtitleColumns: Layout {
    let picture: CGRect
    let covered: CGFloat
    let bottom: CGFloat
    /// Rows the first subtitles draw on themselves: signs, pictures.
    var taken: [ClosedRange<CGFloat>] = []

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let end = bounds.height - bottom - subviews[1].sizeThatFits(width).height
        let y = SubtitleLane.y(height: subviews[0].sizeThatFits(width).height, picture: picture, covered: covered, end: end, taken: taken)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), proposal: width)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + end), proposal: width)
    }
}
