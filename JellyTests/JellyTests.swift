import XCTest
@testable import Jelly
import struct AetherEngine.SubtitleImage
import CoreGraphics

final class JellyTests: XCTestCase {
    func testAddressCandidatesForLocalAndRemoteHosts() throws {
        XCTAssertEqual(try ServerLocator.candidates(for: "192.168.1.20").first?.absoluteString, "http://192.168.1.20:8096")
        XCTAssertEqual(try ServerLocator.candidates(for: "jellyfin.example.com").first?.absoluteString, "https://jellyfin.example.com")
        XCTAssertEqual(try ServerLocator.candidates(for: "nas:8920").first?.absoluteString, "https://nas:8920")
        XCTAssertEqual(try ServerLocator.candidates(for: "https://media.example.com/jellyfin/web/index.html#/home.html"),
                       [URL(string: "https://media.example.com/jellyfin")!])
        for invalid in ["", "two words", "https://user:pw@example.com"] {
            XCTAssertThrowsError(try ServerLocator.candidates(for: invalid))
        }
    }

    func testSubpathQueryEncodingAndTokenStaysInHeader() throws {
        let client = JellyfinClient(server: URL(string: "https://example.com/jellyfin")!, token: "secret", deviceID: "tv")
        let url = client.url("Items", query: ["SearchTerm": "A & B / C"])
        XCTAssertEqual(url.path, "/jellyfin/Items")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "A & B / C")
        XCTAssertTrue(client.authorization.contains(#"Token="secret""#))
        let source = MediaSource(id: "src", container: "mkv")
        XCTAssertFalse(client.streamURL(itemID: "1", source: source, playSessionID: nil).absoluteString.contains("secret"))
    }

    func testPascalCaseDecodingAndProgress() throws {
        let json = #"{"Id":"2","Name":"Film","Type":"Movie","RunTimeTicks":100,"UserData":{"PlaybackPositionTicks":150,"Played":false},"ImageTags":{"Primary":"abc"}}"#
        let item = try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.id, "2")
        XCTAssertTrue(item.isMovie)
        XCTAssertEqual(item.progress, 1)
        XCTAssertEqual(item.imageTags?["Primary"], "abc")
        let sparse = try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(#"{"Id":"1","Name":"X"}"#.utf8))
        XCTAssertEqual(sparse.progress, 0)
        XCTAssertEqual(sparse.metadataLine, "")
    }

    /// Every file plays from the original; the plan's reason names what the Apple TV gets out of it.
    func testPlaybackPlans() {
        let appleTV = DeviceCapabilities(dolbyVision: true, dolbyVisionProfile7: false, av1Hardware: false)
        func file(_ range: String, codec: String = "hevc", audio: String, profile: String? = nil, dvProfile: Int? = nil) -> MediaSource {
            MediaSource(id: "s", container: "mkv", bitrate: 40_000_000, mediaStreams: [
                MediaStream(type: "Video", index: 0, codec: codec, bitRate: 36_000_000, videoRangeType: range, dvProfile: dvProfile),
                MediaStream(type: "Audio", index: 1, codec: audio, profile: profile, bitRate: 1_000_000)
            ])
        }
        func plan(_ source: MediaSource, device: DeviceCapabilities = appleTV) -> PlaybackPlan {
            PlaybackPlan.make(for: source, audio: source.audioStreams.first, device: device)
        }
        XCTAssertEqual(plan(file("DOVI", audio: "eac3")).engine, .direct)
        XCTAssertEqual(plan(file("DOVI", audio: "eac3")).reason, "Dolby Vision")
        XCTAssertEqual(plan(file("DOVIWithEL", audio: "truehd", dvProfile: 7)).reason, "Dolby Vision Profil 7 als 8.1")
        XCTAssertEqual(plan(file("DOVI", audio: "eac3"), device: DeviceCapabilities(dolbyVision: false, dolbyVisionProfile7: false, av1Hardware: false)).reason,
                       "Dolby Vision als HDR10")
        XCTAssertEqual(plan(file("SDR", codec: "h264", audio: "eac3", profile: "Dolby Digital Plus + Dolby Atmos")).reason, "Dolby Atmos")
        // A slow line: first the lossless compact stream, only then a conversion at about 70 % of the line.
        let source = file("HDR10", audio: "truehd")
        let base = plan(source)
        XCTAssertEqual(base.fitting(source: source, audio: source.audioStreams.first, throughput: 60_000_000), base)
        XCTAssertEqual(base.fitting(source: source, audio: source.audioStreams.first, throughput: 44_000_000).remuxAudio, "flac,eac3,ac3,aac")
        XCTAssertEqual(base.fitting(source: source, audio: source.audioStreams.first, throughput: 20_000_000).maxBitrate, 14_000_000)
    }

    func testIntroAndCreditsChapters() {
        XCTAssertTrue(Chapter(startPositionTicks: 0, name: "Intro").isIntro)
        XCTAssertTrue(Chapter(startPositionTicks: 0, name: "End Credits").isCredits)
        XCTAssertFalse(Chapter(startPositionTicks: 0, name: "Chapter 1").isIntro)
    }

    /// The same kind of track again in another episode, whatever its number.
    func testSeriesRuleFindsTheSameTracks() throws {
        let first = MediaSource(id: "s", mediaStreams: [
            MediaStream(type: "Audio", index: 1, codec: "eac3", language: "eng"), MediaStream(type: "Audio", index: 2, codec: "eac3", language: "ger"),
            MediaStream(type: "Subtitle", index: 3, codec: "subrip", language: "ger", isForced: true),
            MediaStream(type: "Subtitle", index: 4, codec: "subrip", language: "ger", isForced: false)
        ])
        let rule = SeriesRule(audio: first.choice(audio: 2), subtitle: first.choice(subtitle: 4))
        let next = MediaSource(id: "t", mediaStreams: [
            MediaStream(type: "Subtitle", index: 0, codec: "subrip", language: "fra", isExternal: true),
            MediaStream(type: "Audio", index: 2, codec: "eac3", language: "ger"), MediaStream(type: "Audio", index: 3, codec: "eac3", language: "eng"),
            MediaStream(type: "Subtitle", index: 4, codec: "subrip", language: "ger", isForced: true),
            MediaStream(type: "Subtitle", index: 5, codec: "subrip", language: "ger")
        ], defaultAudioStreamIndex: 3)
        XCTAssertEqual(TrackSelection(rule, in: next, userLanguage: "eng"), TrackSelection(audio: 2, subtitle: 5))
        XCTAssertEqual(TrackSelection(SeriesRule(subtitle: .off), in: next, userLanguage: "eng"), TrackSelection(audio: 3, subtitle: -1))
    }

    /// The system's language table has to know what Jelly's own table knew, on the oldest system too.
    func testLanguageCodes() {
        for (code, short) in ["ger": "de", "deu": "de", "eng": "en", "fre": "fr", "fra": "fr", "spa": "es", "ita": "it", "dut": "nl", "nld": "nl", "por": "pt",
                              "pol": "pl", "tur": "tr", "rus": "ru", "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh", "dan": "da", "swe": "sv",
                              "nor": "nb", "nob": "nb", "cze": "cs", "ces": "cs", "hun": "hu", "ukr": "uk", "fin": "fi", "pob": "pt"] {
            XCTAssertEqual(MediaStream.languageCode(of: code), short, code)
        }
    }

    func testAudioFollowsDeviceLanguageWithoutProfilePreference() {
        let source = MediaSource(id: "s", container: "mkv", mediaStreams: [
            MediaStream(type: "Audio", index: 1, codec: "dts", language: "eng", channels: 8),
            MediaStream(type: "Audio", index: 2, codec: "dts", language: "ger", channels: 6),
            MediaStream(type: "Audio", index: 3, codec: "ac3", language: "ger", channels: 2)
        ], defaultAudioStreamIndex: 1)
        XCTAssertEqual(TrackPreference.audioIndex(for: source, userLanguage: nil, deviceLanguage: "de"), 2)
        XCTAssertEqual(TrackPreference.audioIndex(for: source, userLanguage: "eng", deviceLanguage: "de"), 1, "Profile setting wins")
        XCTAssertEqual(TrackPreference.audioIndex(for: source, userLanguage: nil, deviceLanguage: "fr"), 1)
    }

    func testTechBadges() {
        let source = MediaSource(id: "s", container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", width: 3840, height: 2160, videoRange: "HDR", videoRangeType: "DOVIWithHDR10"),
            MediaStream(type: "Audio", index: 1, codec: "truehd", profile: "Dolby TrueHD + Dolby Atmos", channels: 8),
            MediaStream(type: "Subtitle", index: 2, codec: "pgssub")
        ])
        XCTAssertEqual(TechInfo.badges(source), ["4K", "Dolby Vision", "Dolby Atmos", "7.1", "UT"])
        XCTAssertEqual(JellyfinClient.fileExtension(container: "matroska,webm"), "mkv")
    }

    /// Converted downloads only appear when they save at least half; "Besser" is recommended while it fits.
    func testDownloadOptions() {
        let film = MediaSource(id: "d", container: "mkv", size: 40_000_000_000, bitrate: 60_000_000, mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", width: 3840, height: 2160, bitRate: 58_000_000),
            MediaStream(type: "Audio", index: 1, codec: "eac3", bitRate: 768_000, channels: 6)
        ])
        let options = DownloadPlanner.options(source: film, runtime: 7200, audio: film.audioStreams.first)
        XCTAssertEqual(options.map(\.quality), [.original, .better, .good])
        XCTAssertEqual(options[1].bytes, Int64(Double(8_000_000 + 768_000) * 7200 / 8), "Dolby Digital+ is kept as it is")
        XCTAssertEqual(DownloadPlanner.recommended(options, free: 100_000_000_000), .better)
        XCTAssertEqual(DownloadPlanner.recommended(options, free: 4_000_000_000), .good)
        XCTAssertNil(DownloadPlanner.recommended(options, free: 1_000_000_000))
    }

    /// Fallout S01E03, PGS at 7:25: the engine reports the picture's place as a share of its 1920×1080 canvas.
    func testPictureSubtitlePlacement() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 274, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = SubtitleImage(cgImage: try XCTUnwrap(context.makeImage()),
                                  position: CGRect(x: 0.428125, y: 0.9203703703703704, width: 0.14270833333333333, height: 0.05925925925925926),
                                  canvasSize: CGSize(width: 1920, height: 1080))
        let tv = SubtitleOverlay.place(image, in: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(tv.minX, 822, accuracy: 0.5)
        XCTAssertEqual(tv.minY, 994, accuracy: 0.5)
        XCTAssertEqual(tv.width, 274, accuracy: 0.5)
        XCTAssertEqual(tv.height, 64, accuracy: 0.5)
        // A 4:3 screen letterboxes the 16:9 canvas: half the size, centred vertically.
        let boxed = SubtitleOverlay.place(image, in: CGSize(width: 960, height: 720))
        XCTAssertEqual(boxed.width, 137, accuracy: 0.5)
        XCTAssertEqual(boxed.minY, 90 + 497, accuracy: 0.5)
    }

    func testSignInLinkRoundTrip() throws {
        let link = SignInLink(server: URL(string: "http://192.168.1.10:8096")!, serverID: "abc", code: "123456")
        let parsed = try XCTUnwrap(SignInLink(link.url))
        XCTAssertEqual(parsed.server.absoluteString, "http://192.168.1.10:8096")
        XCTAssertEqual(parsed.serverID, "abc")
        XCTAssertEqual(parsed.code, "123456")
        XCTAssertNil(SignInLink(URL(string: "jelly://signin?server=http://x&code=12ab")!))
        XCTAssertNil(SignInLink(URL(string: "jelly://play/1")!))
    }

    func testKidsPINAndRatingFilter() {
        KidsPIN.set("1234")
        XCTAssertTrue(KidsPIN.matches("1234"))
        XCTAssertFalse(KidsPIN.matches("1235"))
        KidsPIN.clear()
        XCTAssertFalse(KidsPIN.isSet)
        var client = JellyfinClient(server: URL(string: "http://x")!, token: "t", deviceID: "d")
        client.maxRating = "FSK-12"
        XCTAssertEqual(client.listQueryForTesting("u")["MaxOfficialRating"], "FSK-12")
        // Lists the server doesn't filter are filtered here, by the server's own rating table.
        KidsPIN.saveTable([ParentalRating(name: "FSK-6", value: 6), ParentalRating(name: "FSK-12", value: 12), ParentalRating(name: "FSK-16", value: 16)])
        XCTAssertTrue(KidsPIN.allows("FSK-6", max: "FSK-12"))
        XCTAssertTrue(KidsPIN.allows("FSK-12", max: "FSK-12"))
        XCTAssertFalse(KidsPIN.allows("FSK-16", max: "FSK-12"))
        XCTAssertTrue(KidsPIN.allows(nil, max: "FSK-12"))
        SecureStore.setData(nil, for: "kids-table")
    }

    func testSyncPlayDatesAndFilters() throws {
        let date = try XCTUnwrap(JellyDate.parse("2026-11-10T13:10:10.3671970Z"))
        XCTAssertEqual(date.timeIntervalSince1970, 1794316210.367197, accuracy: 0.0001)
        XCTAssertNotNil(JellyDate.parse("2026-11-10T13:10:10Z"))
        XCTAssertEqual(JellyDate.parse(JellyDate.string(date))!.timeIntervalSince1970, date.timeIntervalSince1970, accuracy: 0.002)
        var filters = LibraryFilters()
        XCTAssertTrue(filters.isEmpty)
        filters.unwatched = true; filters.genres = ["Komödie", "Action"]; filters.decade = 1990; filters.minRating = 7
        var query = JellyfinClient.ItemQuery()
        filters.apply(to: &query)
        XCTAssertEqual(query.filters, ["IsUnplayed"])
        XCTAssertEqual(query.genres, ["Action", "Komödie"])
        XCTAssertEqual(query.years.first, 1990); XCTAssertEqual(query.years.count, 10)
        XCTAssertEqual(filters.count, 5)
    }

    private func title(_ id: String, _ name: String, year: Int? = nil, type: String = "Movie", ids: [String: String] = [:], origin: String? = nil) -> BaseItem {
        var item = BaseItem(id: id, name: name, type: type)
        item.productionYear = year
        item.providerIds = ids
        item.origin = origin
        return item
    }

    /// "Alle Server anzeigen": every title once, the active server's copy first.
    func testMergingServers() {
        let mine = [title("a", "Der Herr der Ringe", year: 2001, ids: ["Tmdb": "120"]),
                    title("b", "Dune", year: 2021, ids: ["Tmdb": "438631"]), title("c", "Dune", year: 2021, ids: ["Tmdb": "438631"]),
                    title("d", "Heimvideo", year: 2020)]
        let friend = [title("x", "The Lord of the Rings", year: 2001, ids: ["Tmdb": "120", "Imdb": "tt0120737"], origin: "f"),
                      title("y", "Dune", year: 2021, ids: ["Tmdb": "999"], origin: "f"),
                      title("z", "HEIMVIDEO", year: 2020, ids: ["Imdb": "tt1"], origin: "f"),
                      title("s", "Dune", year: 2021, type: "Series", ids: ["Tmdb": "438631"], origin: "f")]
        let third = [title("q", "LOTR", ids: ["Imdb": "tt0120737"], origin: "t"), title("n", "Neu", year: 2024, origin: "t")]
        let merged = ServerMerge.merge([mine, friend, third])
        // Both own copies of Dune stay; a film of the same name with another number and the series are titles of their own.
        XCTAssertEqual(merged.map(\.id), ["a", "b", "c", "d", "y", "s", "n"])
        XCTAssertEqual(merged[0].copies, [ItemCopy(origin: "f", id: "x"), ItemCopy(origin: "t", id: "q")])
        XCTAssertNil(merged[0].origin)
        XCTAssertEqual(merged[3].copies?.first?.id, "z")
        XCTAssertEqual(merged[4].origin, "f")
    }

    func testSortingMergedTitles() {
        var old = title("1", "Zebra"), new = title("2", "affe"), none = title("3", "Bär")
        old.dateCreated = "2020-01-01T00:00:00Z"; new.dateCreated = "2024-01-01T00:00:00Z"
        old.communityRating = 9; new.communityRating = 5
        none.sortName = "aa"
        XCTAssertEqual(ServerMerge.sort([old, new, none], by: .name).map(\.id), ["3", "2", "1"])
        XCTAssertEqual(ServerMerge.sort([none, old, new], by: .added).map(\.id), ["2", "1", "3"])
        XCTAssertEqual(ServerMerge.sort([none, new, old], by: .rating).map(\.id), ["1", "2", "3"])
    }

    /// Answers of another server carry its account, down to the people of a title; the active server's stay unmarked.
    func testFilmSeriesAcrossServersKeepsOrigins() {
        var grid = FilmSeriesGrid()
        grid.replace(with: [title("2", "Alien 2", year: 1986, ids: ["TmdbCollection": "8091"]),
                            title("1", "Alien", year: 1979, ids: ["TmdbCollection": "8091"], origin: "f")], grouping: true)
        XCTAssertEqual(grid.items.count, 1)
        XCTAssertEqual(grid.items[0].origin, "f")
        XCTAssertEqual(grid.items[0].filmSeries?.members, [ItemCopy(origin: "f", id: "1"), ItemCopy(origin: nil, id: "2")])
        var film = title("9", "Film")
        film.people = [Person(id: "p", name: "Person")]
        let marked = ItemsResponse(items: [film], totalRecordCount: 1).from("f")
        XCTAssertEqual(marked.items[0].origin, "f")
        XCTAssertEqual(marked.items[0].people?.first?.origin, "f")
    }
}
