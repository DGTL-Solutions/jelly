import Foundation

/// One subtitle line as "Was wurde gesagt?" needs it. Times are seconds on the file's own clock, the track's delay added.
struct SpokenLine: Equatable {
    var id: Int
    var start: Double
    var end: Double
    /// nil when the line is a picture.
    var text: String?
}

extension SpokenLine {
    /// Where to jump back to: the last sentence that began 8 to 15 seconds ago, else the last line that did, else ten
    /// seconds back. `lead` starts a moment earlier, so the first word is heard in full.
    static func jumpBack(from now: Double, in lines: [SpokenLine], lead: Double = 0.4) -> Double {
        let lines = lines.filter { $0.start < now }.sorted { $0.start < $1.start }
        let near = lines.indices.filter { (8...15).contains(now - lines[$0].start) }
        let pick = near.last { lines[$0].beginsSentence(after: $0 > 0 ? lines[$0 - 1] : nil) } ?? near.last
        return max(0, pick.map { lines[$0].start - lead } ?? now - 10)
    }

    /// A line in lower case or with leading dots goes on with the sentence before it, and so does one that follows
    /// closely on a line without an end. A pause always ends a sentence: not every language writes full stops.
    func beginsSentence(after previous: SpokenLine?) -> Bool {
        guard let text = text?.trimmingCharacters(in: Self.opening), let first = text.first else { return false }
        if first.isLowercase || text.hasPrefix("…") || text.hasPrefix("...") { return false }
        guard let previous, start - previous.end < 1.5,
              let before = previous.text?.trimmingCharacters(in: Self.closing) else { return true }
        return !before.hasSuffix("...") && before.last.map { ".!?:。！？؟".contains($0) } == true
    }

    private static let opening = CharacterSet(charactersIn: " \n\"'„“«»‚‘¿¡([♪-–—")
    private static let closing = CharacterSet(charactersIn: " \n\"'“”»«’)]♪")

    /// The lines spoken last, oldest first: at most four, from the last fifteen seconds, never one that is still to come.
    static func recent(before now: Double, in lines: [SpokenLine]) -> [SpokenLine] {
        var seen = Set<String>()
        let heard = lines.filter { $0.start <= now && $0.end > now - 15 }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
            .filter { line in line.text.map { seen.insert($0).inserted } ?? true }
        return Array(heard.suffix(4))
    }

    /// Seconds to read them in peace.
    static func readingTime(_ lines: [SpokenLine]) -> Double {
        min(12, max(5, 2 + Double(lines.reduce(0) { $0 + ($1.text?.count ?? 40) }) / 14))
    }

    /// In a styled script read as plain text: not a sign placed on the picture, not a drawing.
    static func isSpoken(_ text: String, placed: Bool) -> Bool {
        !placed && text.range(of: #"^m\s+-?\d"#, options: .regularExpression) == nil
    }
}

/// "Was wurde gesagt?" after the jump back: subtitles until the place it was asked at is reached again.
struct Replay: Equatable {
    /// Where the viewer asked. Asking again goes further back and keeps it.
    let mark: Double
    /// The new picture stands. Until then the old one does, and no line belongs to it.
    private(set) var landed = false

    init(mark: Double) { self.mark = mark }

    /// The picture shows `time`. True when it is over: the mark is reached and the line spoken there has ended, the
    /// viewer went somewhere else, or the jump never came.
    mutating func follow(_ time: Double, lines: () -> [SpokenLine]) -> Bool {
        guard landed else {
            landed = time < mark - 0.5
            return !landed && time > mark + 20
        }
        if time < mark { return time < mark - 120 }
        let end = lines().filter { $0.start < mark && $0.end > mark }.map(\.end).max() ?? mark
        return time >= min(end, mark + 4)
    }
}

extension MediaStream {
    /// The track to read along with: all of what is said, in the language spoken, else in one of the viewer's, else any;
    /// text before pictures, without sound descriptions if possible.
    static func toReadAlong(_ streams: [MediaStream], spoken: String?, preferred: [String]) -> MediaStream? {
        func rank(_ stream: MediaStream) -> [Int] {
            let language = stream.languageCode.map { code in
                code == spoken ? 0 : preferred.firstIndex(of: code).map { $0 + 1 } ?? 50
            } ?? 90
            return [language, stream.isImageSubtitle ? 1 : 0, stream.role == .sdh ? 1 : 0, stream.isASS ? 1 : 0, stream.isDefault == true ? 0 : 1]
        }
        return streams.filter(\.role.isDialogue).min { rank($0).lexicographicallyPrecedes(rank($1)) }
    }
}
