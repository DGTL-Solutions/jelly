import CoreGraphics

/// Where subtitle lines at the top of the picture find room.
enum SubtitleLane {
    static let gap: CGFloat = 12

    /// Top edge for lines `height` high: from the margin down, below what covers the screen's top and what is drawn on
    /// the picture already, and above `end`, where the lower lines begin. Wide bars above the picture hold them best.
    static func y(height: CGFloat, picture: CGRect, covered: CGFloat, end: CGFloat, taken: [ClosedRange<CGFloat>]) -> CGFloat {
        let start = max(60, covered, picture.minY - gap - height)
        var y = start
        for band in merged(taken) where band.upperBound + gap > y {
            if band.lowerBound - gap >= y + height { break }
            y = band.upperBound + gap
        }
        // A sign over the whole picture: the usual place, still clear of the lower lines.
        return y + height + gap <= end ? y : max(0, min(start, end - gap - height))
    }

    static func merged(_ bands: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        bands.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { all, band in
            if let last = all.last, band.lowerBound <= last.upperBound {
                all[all.count - 1] = last.lowerBound...max(last.upperBound, band.upperBound)
            } else {
                all.append(band)
            }
        }
    }

    /// The picture as it is shown: fitted into the screen, or filling it.
    static func picture(aspect: CGFloat, in size: CGSize, fills: Bool) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        let wider = aspect > size.width / size.height
        let fitted = wider != fills ? CGSize(width: size.width, height: size.width / aspect)
                                    : CGSize(width: size.height * aspect, height: size.height)
        return CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }
}
