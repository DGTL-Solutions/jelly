import Foundation

enum ArtworkStyle { case poster, landscape, backdrop }

extension JellyfinClient {
    func artworkURL(_ item: BaseItem, _ style: ArtworkStyle, width: Int) -> URL? {
        let tags = item.imageTags ?? [:]
        // A film series Jelly grouped itself has no images of its own: it shows its first film's.
        let imageID = item.filmSeries?.artworkID ?? item.id
        func image(_ id: String?, _ kind: ImageKind, _ tag: String?) -> URL? {
            guard let id, let tag else { return nil }
            return imageURL(item: id, kind: kind, tag: tag, width: width)
        }
        let backdrop = image(imageID, .backdrop, item.backdropImageTags?.first)
            ?? image(item.parentBackdropItemId, .backdrop, item.parentBackdropImageTags?.first)
        switch style {
        case .poster:
            if item.isEpisode, let series = image(item.seriesId, .primary, item.seriesPrimaryImageTag) { return series }
            return image(imageID, .primary, tags["Primary"])
        case .landscape:
            if item.isEpisode || item.isExtra, let still = image(imageID, .primary, tags["Primary"]) { return still }
            if item.isFolder, let primary = image(imageID, .primary, tags["Primary"]) { return primary }
            return image(imageID, .thumb, tags["Thumb"]) ?? image(item.parentThumbItemId, .thumb, item.parentThumbImageTag)
                ?? backdrop ?? image(imageID, .primary, tags["Primary"])
        case .backdrop:
            return backdrop ?? image(imageID, .thumb, tags["Thumb"]) ?? image(item.parentThumbItemId, .thumb, item.parentThumbImageTag)
        }
    }

    func logoURL(_ item: BaseItem, width: Int = 800) -> URL? {
        if let tag = item.imageTags?["Logo"] { return imageURL(item: item.filmSeries?.artworkID ?? item.id, kind: .logo, tag: tag, width: width) }
        if let id = item.parentLogoItemId, let tag = item.parentLogoImageTag { return imageURL(item: id, kind: .logo, tag: tag, width: width) }
        return nil
    }
}
