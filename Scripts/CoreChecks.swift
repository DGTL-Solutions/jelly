import Foundation

/// Runs the platform-independent core logic without a tvOS runtime. See README for the command.
@main
struct CoreChecks {
    static func main() async throws {
        let expectations = [
            "192.168.1.20": "http://192.168.1.20:8096",
            "jellyfin.example.com": "https://jellyfin.example.com",
            "https://media.example.com/jellyfin/web/index.html#/home": "https://media.example.com/jellyfin"
        ]
        for (input, expected) in expectations {
            let first = try ServerLocator.candidates(for: input).first?.absoluteString
            precondition(first == expected, "\(input) → \(first ?? "nil")")
        }
        for invalid in ["", "two words", "https://u:p@example.com"] {
            do { _ = try ServerLocator.candidates(for: invalid); fatalError("Invalid address accepted: \(invalid)") } catch {}
        }

        let client = JellyfinClient(server: URL(string: "https://example.com/jellyfin")!, token: "secret", deviceID: "test")
        let url = client.url("Items", query: ["SearchTerm": "A & B / C"])
        precondition(url.path == "/jellyfin/Items")
        precondition(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "A & B / C")
        precondition(client.authorization.contains("Token=\"secret\""))
        precondition(!client.streamURL(itemID: "1", source: MediaSource(id: "s", container: "mkv"), playSessionID: nil).absoluteString.contains("secret"))

        // Subtitle search: exact matches first, machine translations last; the file the server added is recognised by its path.
        let found = try JSONDecoder.jellyfin.decode([RemoteSubtitle].self, from: Data(#"[{"Id":"a","MachineTranslated":true,"DownloadCount":900},{"Id":"b","DownloadCount":5},{"Id":"c","DownloadCount":50},{"Id":"d","IsHashMatch":true}]"#.utf8))
        precondition(RemoteSubtitle.ranked(found).map(\.id) == ["d", "c", "b", "a"])
        precondition(["de-DE", "ger", "deu", "de"].allSatisfy { SubtitleLanguage.code(for: $0) == "deu" })
        precondition(SubtitleLanguage.code(for: "pt-BR") == "pob" && SubtitleLanguage.code(for: "pt-PT") == "por" && SubtitleLanguage.code(for: "no") == "nor")
        precondition(SubtitleLanguage.all(preferred: "dut", device: ["de-DE", "nl-NL"]).prefix(2).map(\.code) == ["nld", "deu"])
        let one = MediaStream(type: "Subtitle", index: 2, isExternal: true, path: "/film.en.srt")
        let two = MediaStream(type: "Subtitle", index: 3, isExternal: true, path: "/film.de.srt")
        var moved = one
        moved.index = 4
        let before = MediaSource(id: "s", mediaStreams: [MediaStream(type: "Subtitle", index: 1), one])
        precondition(MediaSource(id: "s", mediaStreams: [MediaStream(type: "Subtitle", index: 1), two, moved]).addedSubtitle(since: before)?.index == 3)
        precondition(before.addedSubtitle(since: before) == nil)
        // Tracks in use are found again behind the new file.
        let after = MediaSource(id: "s", mediaStreams: [two, moved, MediaStream(type: "Subtitle", index: 5)])
        let inside = MediaSource(id: "s", mediaStreams: [one, MediaStream(type: "Subtitle", index: 3)])
        precondition(after.index(of: 2, in: inside) == 4 && after.index(of: 3, in: inside) == nil && after.index(of: nil, in: inside) == nil)
        precondition(MediaSource(id: "s", mediaStreams: [two, moved, MediaStream(type: "Subtitle", index: 6)]).index(of: 3, in: inside) == nil)
        // Two subtitle files push the tracks in the film back by two.
        let shifted = MediaSource(id: "s", mediaStreams: [
            MediaStream(type: "Subtitle", index: 0, isExternal: true), MediaStream(type: "Subtitle", index: 1, isExternal: true),
            MediaStream(type: "Video", index: 2), MediaStream(type: "Audio", index: 3), MediaStream(type: "Subtitle", index: 4)
        ])
        precondition(shifted.streams.map(shifted.fileIndex(of:)) == [nil, nil, 0, 1, 2])

        let item = try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(#"{"Id":"2","Name":"Film","Type":"Movie","RunTimeTicks":100,"UserData":{"PlaybackPositionTicks":150}}"#.utf8))
        precondition(item.isMovie && item.progress == 1)

        let mp4 = MediaSource(id: "a", container: "mov,mp4,m4a", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", codecTag: "hvc1"), MediaStream(type: "Audio", index: 1, codec: "eac3")
        ])
        let mkv = MediaSource(id: "b", container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", width: 3840, height: 2160, videoRangeType: "DOVIWithHDR10"),
            MediaStream(type: "Audio", index: 1, codec: "truehd", profile: "Dolby TrueHD + Dolby Atmos", channels: 8)
        ])
        // Every file plays from the original on the Apple TV; the reason names what the device gets out of it.
        precondition(PlaybackPlan.make(for: mp4, audio: nil).engine == .direct)
        let profile5 = MediaSource(id: "c", container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", videoRangeType: "DOVI"), MediaStream(type: "Audio", index: 1, codec: "eac3")
        ])
        let appleTV = DeviceCapabilities(dolbyVision: true, dolbyVisionProfile7: false, av1Hardware: false)
        let simulator = DeviceCapabilities(dolbyVision: false, dolbyVisionProfile7: false, av1Hardware: false)
        precondition(PlaybackPlan.make(for: profile5, audio: nil, device: appleTV).reason == "Dolby Vision")
        precondition(PlaybackPlan.make(for: profile5, audio: nil, device: simulator).reason == "Dolby Vision als HDR10")
        let dvTrueHD = MediaSource(id: "e", container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", videoRangeType: "DOVIWithHDR10"), MediaStream(type: "Audio", index: 1, codec: "truehd")
        ])
        precondition(PlaybackPlan.make(for: dvTrueHD, audio: nil, device: appleTV).engine == .direct)
        // Saving bandwidth, the server keeps only the chosen track: copied when Apple's player takes it, else lossless FLAC.
        precondition(PlaybackPlan.compact(audio: dvTrueHD.audioStreams.first).remuxAudio.hasPrefix("flac"))
        precondition(PlaybackPlan.compact(audio: profile5.audioStreams.first).remuxAudio.hasPrefix("eac3"))
        precondition(PlaybackPlan.limited(9_000_000).engine == .server && PlaybackPlan.limited(9_000_000).playMethod == "Transcode")
        let atmos = MediaSource(id: "f", container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", videoRangeType: "SDR"),
            MediaStream(type: "Audio", index: 1, codec: "eac3", profile: "Dolby Digital Plus + Dolby Atmos")
        ])
        precondition(PlaybackPlan.make(for: atmos, audio: nil, device: appleTV).reason == "Dolby Atmos")
        let profile7 = MediaSource(id: "g", container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", videoRangeType: "DOVIWithEL"), MediaStream(type: "Audio", index: 1, codec: "truehd")
        ])
        precondition(PlaybackPlan.make(for: profile7, audio: nil, device: appleTV).reason == "Dolby Vision Profil 7 als 8.1")
        precondition(PlaybackPlan.make(for: mkv, audio: nil, device: simulator).engine == .direct)
        precondition(TechInfo.badges(mkv) == ["4K", "Dolby Vision", "Dolby Atmos", "7.1"])
        let languages = MediaSource(id: "d", container: "mkv", mediaStreams: [
            MediaStream(type: "Audio", index: 1, codec: "dts", language: "eng", channels: 8),
            MediaStream(type: "Audio", index: 4, codec: "dts", language: "deu", channels: 6)
        ], defaultAudioStreamIndex: 1)
        precondition(TrackPreference.audioIndex(for: languages, userLanguage: nil, deviceLanguage: "de") == 4)
        precondition(TrackPreference.audioIndex(for: languages, userLanguage: "eng", deviceLanguage: "de") == 1)
        let tsv = Data("tconst\taverageRating\tnumVotes\ntt0000001\t5.7\t2105\ntt2024544\t8.1\t796889\n".utf8)
        let (ids, values) = IMDbRatings.parse(tsv)
        precondition(ids == [1, 2024544] && values[1] >> 24 == 81 && values[1] & 0xFFFFFF == 796889)
        precondition(IMDbRatings.number("tt2024544").flatMap { IMDbRatings.search(ids, $0) } == 1)
        // Intro detection: the same 30 s theme at 0:40 in one episode and at 1:35 in the other, everything else differs.
        var seed: UInt64 = 1
        func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24) * 2 - 1
        }
        func melody(_ seconds: Double) -> [Float] {
            var samples: [Float] = []
            var phase: Float = 0
            for _ in 0..<Int(seconds * 4) {
                let frequency = 1100 + noise() * 900
                for _ in 0..<Int(IntroDetector.sampleRate / 4) {
                    phase += 2 * .pi * frequency / Float(IntroDetector.sampleRate)
                    samples.append(sin(phase) * 0.5 + noise() * 0.05)
                }
            }
            return samples
        }
        let theme = melody(30)
        let intro = IntroDetector.match(IntroDetector.fingerprint(melody(40) + theme + melody(50)),
                                        IntroDetector.fingerprint(melody(95) + theme + melody(20)))
        precondition(intro.map { abs($0.first.lowerBound - 40) < 1.5 && abs($0.first.upperBound - 70) < 1.5
            && abs($0.second.lowerBound - 95) < 1.5 && abs($0.second.upperBound - 125) < 1.5 } == true, "intro \(String(describing: intro))")
        precondition(IntroDetector.match(IntroDetector.fingerprint(melody(120)), IntroDetector.fingerprint(melody(120))) == nil)
        // Jellyseerr next to Jellyfin: subdomain guesses first, then the default port on the same host.
        let seerr = SeerrClient.candidates(near: [URL(string: "https://jellyfin.example.com")!])
        precondition(seerr.first?.absoluteString == "https://jellyseerr.example.com", "\(seerr)")
        precondition(seerr.contains(URL(string: "https://jellyfin.example.com:5055")!))
        precondition(SeerrClient.candidates(near: [URL(string: "http://192.168.1.20:8096")!]) == [URL(string: "http://192.168.1.20:5055")!])
        precondition(SeerrClient.address(from: "requests.example.com/").first?.absoluteString == "https://requests.example.com")
        // Automatic sign-in only where the Jellyseerr provably belongs to this Jellyfin.
        let lan = [URL(string: "http://192.168.1.10:8096")!]
        let jellyfinSettings = SeerrClient.PublicSettings(mediaServerLogin: true, mediaServerType: 2)
        precondition(SeerrClient.belongs(URL(string: "http://192.168.1.10:5055")!, settings: jellyfinSettings, to: lan))
        precondition(!SeerrClient.belongs(URL(string: "http://192.168.1.11:5055")!, settings: jellyfinSettings, to: lan))
        precondition(!SeerrClient.belongs(URL(string: "http://192.168.1.10:5055")!, settings: .init(mediaServerType: 1), to: lan))
        precondition(!SeerrClient.belongs(URL(string: "http://192.168.1.10:5055")!, settings: .init(mediaServerLogin: false, mediaServerType: 2), to: lan))
        let ddns = [URL(string: "https://name.synology.me")!]
        precondition(!SeerrClient.belongs(URL(string: "https://jellyseerr.synology.me")!, settings: jellyfinSettings, to: ddns))
        precondition(!SeerrClient.belongs(URL(string: "https://jellyseerr.synology.me")!,
                                          settings: .init(mediaServerType: 2, jellyfinExternalHost: "https://other.synology.me"), to: ddns))
        precondition(SeerrClient.belongs(URL(string: "https://jellyseerr.example.com")!,
                                         settings: .init(mediaServerType: 2, jellyfinExternalHost: "https://jellyfin.example.com/"),
                                         to: [URL(string: "https://jellyfin.example.com")!]))
        precondition(SeerrClient.belongs(URL(string: "https://requests.example.com")!,
                                         settings: .init(mediaServerType: 2, jellyfinExternalHost: "jellyfin.example.com"),
                                         to: [URL(string: "https://jellyfin.example.com")!]))
        // An expired session is only renewed for the profile's own account; sign-ins saved before 2.5 carry no Jellyfin name.
        let saved = try JSONDecoder().decode(SeerrAccount.self, from: Data(#"{"server":"http://192.168.1.10:5055","cookie":"c","userID":1,"name":"Mia"}"#.utf8))
        precondition(saved.belongs(toJellyfinUser: "mia") && !saved.belongs(toJellyfinUser: "Tom"))
        let nicknamed = SeerrAccount(server: saved.server, cookie: "c", user: try JSONDecoder().decode(SeerrClient.User.self, from: Data(#"{"id":1,"displayName":"Tom","jellyfinUsername":"Mia"}"#.utf8)))
        precondition(nicknamed.belongs(toJellyfinUser: "Mia") && !nicknamed.belongs(toJellyfinUser: "Tom"))
        let wished = try JSONDecoder().decode(SeerrClient.Title.self, from: Data(#"{"id":603,"mediaType":"movie","title":"Matrix","releaseDate":"1999-03-31","posterPath":"/p.jpg","mediaInfo":{"status":5,"jellyfinMediaId":"abc"}}"#.utf8))
        precondition(wished.status == .available && wished.year == "1999" && wished.id == "movie-603")
        precondition(wished.download == nil && !(wished.mediaInfo?.isLoading ?? true))
        // Suggestions next to the library's own: only what can still be wished for or is on its way, each title once.
        let suggested = try JSONDecoder().decode([SeerrClient.Title].self, from: Data(#"""
        [{"id":1,"title":"Neu","posterPath":"/a.jpg"},
         {"id":2,"title":"Da","posterPath":"/b.jpg","mediaInfo":{"status":5,"jellyfinMediaId":"abc"}},
         {"id":3,"title":"Gewünscht","posterPath":"/c.jpg","mediaInfo":{"status":2}},
         {"id":4,"title":"Ohne Bild"},
         {"id":1,"title":"Neu","posterPath":"/a.jpg"},
         {"id":5,"mediaType":"person","name":"Jemand","posterPath":"/d.jpg"},
         {"id":6,"title":"Teilweise","posterPath":"/e.jpg","mediaInfo":{"status":4}}]
        """#.utf8))
        let open = SeerrClient.missing(suggested, kind: "movie", limit: 12)
        precondition(open.map(\.id) == ["movie-1", "movie-3"], "\(open.map(\.id))")
        precondition(SeerrClient.missing(suggested, kind: "movie", limit: 1).count == 1)
        let withNumber = try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(#"{"Id":"x","Name":"Sintel","Type":"Movie","ProviderIds":{"Tmdb":"45745","Imdb":"tt1727587"}}"#.utf8))
        precondition(withNumber.tmdbID == 45745)

        // A person's filmography: best known first, guest appearances in talk shows and crew jobs other than directing left out.
        let credits = try JSONDecoder().decode([SeerrClient.Credit].self, from: Data(#"""
        [{"id":1,"mediaType":"movie","title":"Klein","posterPath":"/a.jpg","voteCount":10,"character":"Anna"},
         {"id":2,"mediaType":"tv","name":"Talkshow","posterPath":"/b.jpg","voteCount":900,"genreIds":[10767]},
         {"id":3,"mediaType":"movie","title":"Groß","posterPath":"/c.jpg","voteCount":500,"genreIds":[18]},
         {"id":4,"mediaType":"movie","title":"Regie","posterPath":"/d.jpg","voteCount":50,"job":"Director"},
         {"id":5,"mediaType":"movie","title":"Schnitt","posterPath":"/e.jpg","voteCount":800,"job":"Editor"}]
        """#.utf8))
        let known = SeerrClient.known(cast: Array(credits.prefix(3)), crew: Array(credits.suffix(2)))
        precondition(known.map(\.tmdbID) == [3, 4, 1], "\(known.map(\.tmdbID))")

        // New episodes: only what stands before the first known one, unwatched, of series in progress.
        func episode(_ id: String, _ series: String, _ number: Int, played: Bool = false) throws -> BaseItem {
            try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(#"{"Id":"\#(id)","Name":"F\#(number)","Type":"Episode","SeriesId":"\#(series)","SeriesName":"Serie \#(series)","ParentIndexNumber":1,"IndexNumber":\#(number),"UserData":{"Played":\#(played)}}"#.utf8))
        }
        let latest = [try episode("e6", "a", 6), try episode("e5", "a", 5), try episode("x1", "b", 1), try episode("w1", "a", 4, played: true),
                      try episode("old", "a", 3), try episode("older", "c", 1)]
        let fresh = EpisodeWatcher.fresh(latest, known: ["old", "older"])
        precondition(fresh.map(\.id) == ["e6", "e5", "x1", "w1"])
        let news = EpisodeWatcher.news(fresh, watching: ["a", "c"])
        precondition(news.count == 1 && news[0].series == "Serie a" && news[0].episodes.map(\.id) == ["e5", "e6"], "\(news)")
        precondition(EpisodeWatcher.fresh(latest, known: ["e6"]).isEmpty)

        // Download progress from Jellyseerr's tracker: a season pack counts once, the slowest running download sets the time.
        let loading = try JSONDecoder().decode(SeerrClient.Title.self, from: Data(#"""
            {"id":1399,"mediaType":"tv","name":"Game of Thrones","mediaInfo":{"status":3,"downloadStatus":[
             {"size":4000,"sizeLeft":1000,"status":"downloading","timeLeft":"00:10:00","estimatedCompletionTime":"2027-01-15T08:10:00.000Z","downloadId":"A","episode":{"seasonNumber":1,"episodeNumber":2}},
             {"size":4000,"sizeLeft":1000,"status":"downloading","timeLeft":"00:10:00","estimatedCompletionTime":"2027-01-15T08:10:00.000Z","downloadId":"A","episode":{"seasonNumber":1,"episodeNumber":1}},
             {"size":2000,"sizeLeft":2000,"status":"queued","timeLeft":null,"estimatedCompletionTime":null,"downloadId":"B","episode":{"seasonNumber":2,"episodeNumber":1}}],
             "downloadStatus4k":[]}}
            """#.utf8))
        let clock = try Date.ISO8601FormatStyle().parse("2027-01-15T08:00:00Z")
        let progress = DownloadProgress(loading.mediaInfo!.downloads, now: clock)!
        precondition(loading.mediaInfo!.isLoading && progress.phase == .downloading && progress.percent == "50 %", "\(progress)")
        precondition(progress.remaining == 600 && progress.cardText == "50 % · noch 10 Min.", "\(progress)")
        precondition(progress.parts.map(\.label) == ["S1 E1", "S1 E2", "S2 E1"] && progress.parts[0].fraction == 0.75 && progress.parts[2].phase == .queued)
        precondition(DownloadProgress([.init(size: 100, sizeLeft: 0, status: "completed")])?.summary == "Wird importiert")
        precondition(DownloadProgress([.init(size: 100, sizeLeft: 60, status: "paused")])?.cardText == "Pausiert · 40 %")
        precondition(DownloadProgress([.init(size: 100, sizeLeft: 60, status: "warning")])?.phase == .stalled)
        precondition(DownloadProgress([.init(size: 100, sizeLeft: 60, status: "downloading", timeLeft: "1.02:00:00")])?.remaining == 93_600)
        precondition(DownloadProgress.seconds("00:12:34.5") == 754.5 && DownloadProgress.seconds("00:00:00") == nil && DownloadProgress([]) == nil)
        // Options for a wish: nothing extra by default, `is4k` always along with a choice.
        precondition(WishOptions().body.isEmpty)
        precondition(WishOptions(profileID: 5).body["is4k"] as? Bool == false && WishOptions(profileID: 5).body["profileId"] as? Int == 5)
        precondition(SeerrPermissions(rawValue: 2).canChooseOptions && SeerrPermissions(rawValue: 8192).canChooseOptions)
        precondition(!SeerrPermissions(rawValue: 32).canChooseOptions && !SeerrPermissions(rawValue: 32).canRequest4K(series: false))
        precondition(SeerrPermissions(rawValue: 4096).canRequest4K(series: true) && !SeerrPermissions(rawValue: 4096).canRequest4K(series: false))
        // Saving a server's entry: without id and empty values, with everything Jelly doesn't know.
        let entry = try JSONSerialization.jsonObject(with: Data(#"{"id":0,"name":"Radarr","hostname":"radarr","port":7878,"useSsl":false,"baseUrl":"/radarr","apiKey":"k","activeProfileId":4,"activeAnimeProfileId":null,"overrideRule":[3]}"#.utf8)) as! [String: Any]
        var service = SeerrClient.ServiceSettings(entry, series: false)!
        service.setProfile(.init(id: 5, name: "Ultra-HD"))
        precondition(service.body["id"] == nil && service.body["activeAnimeProfileId"] == nil && service.body["overrideRule"] as? [Int] == [3])
        precondition(service.body["activeProfileId"] as? Int == 5 && service.body["activeProfileName"] as? String == "Ultra-HD")
        // The API key only goes to addresses at home or over https.
        precondition(service.addresses(near: ["192.168.1.5", "seerr.example.com"]).map(\.absoluteString) == ["http://192.168.1.5:7878/radarr"])
        let remote = SeerrClient.ServiceSettings(entry.merging(["hostname": "radarr.example.com", "useSsl": true, "port": 443, "baseUrl": ""]) { $1 }, series: false)!
        precondition(remote.addresses(near: ["192.168.1.5"]).map(\.absoluteString) == ["https://radarr.example.com:443"])
        precondition(Version.isOlder("12.4.0", than: "v12.10") && !Version.isOlder("12.4.0", than: "12.4") && !Version.isOlder("develop-1", than: "9"))
        precondition(!Version.isOlder("", than: "1") && ServarrClient.Status(version: "1", isDocker: true).updatesItself == false)
        let plugins = JellyfinClient.updates(plugins: [("AB-1", "1.0.0.0"), ("ab1", "2.0.0.0"), ("c", "1.0")],
                                             packages: [("ab1", "Done", ["2.0.0.0", "1.0.0.0"]), ("C", "Open", ["1.9", "1.10"]), ("d", "Missing", ["1.0"])])
        precondition(plugins.map(\.name) == ["Open"] && plugins.first?.newest == "1.10", "\(plugins)")
        let request = try JSONDecoder().decode(SeerrClient.Request.self, from: Data(#"{"id":7,"status":2,"media":{"tmdbId":603,"mediaType":"movie","status":3,"downloadStatus":[{"size":10,"sizeLeft":5,"status":"downloading"}]}}"#.utf8))
        precondition(request.media?.key == "movie-603" && request.media?.info.download?.percent == "50 %")
        // App Store version: yearly subscription with two free weeks; without an active subscription playback stops.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        precondition(Access.state(entitled: false, trialEnds: nil, everSubscribed: false, now: now) == .notSubscribed)
        precondition(Access.state(entitled: true, trialEnds: now.addingTimeInterval(14 * 86_400), everSubscribed: true, now: now) == .trial(daysLeft: 14))
        precondition(Access.state(entitled: true, trialEnds: now.addingTimeInterval(0.4 * 86_400), everSubscribed: true, now: now) == .trial(daysLeft: 1))
        precondition(Access.state(entitled: true, trialEnds: now.addingTimeInterval(-60), everSubscribed: true, now: now) == .subscribed)
        precondition(Access.state(entitled: true, trialEnds: nil, everSubscribed: true, now: now) == .subscribed)
        precondition(Access.state(entitled: false, trialEnds: nil, everSubscribed: true, now: now) == .expired)
        precondition(!Access.expired.canPlay && !Access.notSubscribed.canPlay && Access.trial(daysLeft: 3).canPlay && Access.subscribed.canPlay && Access.checking.canPlay)
        // The one-time purchase outranks the subscription's state: expired, running trial or never subscribed.
        precondition(Access.state(entitled: false, trialEnds: nil, everSubscribed: true, lifetime: true, now: now) == .lifetime)
        precondition(Access.state(entitled: true, trialEnds: now.addingTimeInterval(86_400), everSubscribed: true, lifetime: true, now: now) == .lifetime)
        precondition(Access.state(entitled: false, trialEnds: nil, everSubscribed: false, lifetime: true, now: now) == .lifetime)
        precondition(Access.lifetime.canPlay && Access.lifetime.isActive && !Access.lifetime.isSubscription)
        precondition(Access.trial(daysLeft: 3).isSubscription && Access.subscribed.isSubscription && !Access.expired.isSubscription && !Access.expired.isActive)
        // The remote's clock runs on between two reports, holds a jump until the device confirms it and ignores old reports.
        var timeline = RemoteTimeline()
        func at(_ seconds: Double) -> Double { timeline.position(at: now.addingTimeInterval(seconds), duration: 1000) }
        precondition(at(0) == 0)
        timeline.report(itemID: "a", position: 100, paused: false, at: now)
        timeline.report(itemID: "a", position: 100, paused: false, at: now.addingTimeInterval(5))
        precondition(at(8) == 108)
        timeline.report(itemID: "a", position: 109, paused: false, at: now.addingTimeInterval(10))
        precondition(at(10) == 110, "\(at(10))")
        timeline.seek(to: 500, at: now.addingTimeInterval(10))
        timeline.report(itemID: "a", position: 112, paused: false, at: now.addingTimeInterval(11))
        precondition(at(12) == 502)
        timeline.report(itemID: "a", position: 501, paused: false, at: now.addingTimeInterval(13))
        timeline.setPaused(true, at: now.addingTimeInterval(14))
        timeline.report(itemID: "a", position: 503.5, paused: false, at: now.addingTimeInterval(15))
        precondition(timeline.paused && at(60) == 502, "\(at(60))")
        timeline.report(itemID: "a", position: 503, paused: true, at: now.addingTimeInterval(16))
        timeline.report(itemID: "a", position: 700, paused: true, at: now.addingTimeInterval(30))
        precondition(at(90) == 700, "\(at(90))")
        timeline.report(itemID: "b", position: 3, paused: false, at: now.addingTimeInterval(31))
        precondition(!timeline.paused && at(33) == 5 && at(5000) == 1000)
        // Downloads: a converted copy only appears when it saves at least half; "Besser" is recommended when it fits.
        let film = MediaSource(id: "d", container: "mkv", size: 40_000_000_000, bitrate: 60_000_000, mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", width: 3840, height: 2160, bitRate: 58_000_000),
            MediaStream(type: "Audio", index: 1, codec: "truehd", channels: 8)
        ])
        let filmOptions = DownloadPlanner.options(source: film, runtime: 7200, audio: film.audioStreams.first)
        precondition(filmOptions.map(\.quality) == [.original, .better, .good], "\(filmOptions)")
        precondition(filmOptions[1].bytes == Int64(Double(8_000_000 + 640_000) * 7200 / 8) && filmOptions[1].resolution == "1080p")
        precondition(filmOptions[2].resolution == "720p" && filmOptions[2].bytes < filmOptions[1].bytes / 2)
        precondition(DownloadPlanner.recommended(filmOptions, free: 64_000_000_000) == .better)
        precondition(DownloadPlanner.recommended(filmOptions, free: 5_000_000_000) == .good)
        precondition(DownloadPlanner.recommended(filmOptions, free: 1_500_000_000) == nil)
        precondition(DownloadPlanner.options(source: film, runtime: 7200, audio: nil, canConvert: false).count == 1)
        // A small 1080p file: "Besser" would hardly be smaller, so only "Original" and maybe "Gut".
        let small = MediaSource(id: "e", container: "mp4", size: 2_700_000_000, bitrate: 9_000_000, mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "h264", width: 1920, height: 1080, bitRate: 8_600_000),
            MediaStream(type: "Audio", index: 1, codec: "ac3", bitRate: 384_000, channels: 6)
        ])
        let smallOptions = DownloadPlanner.options(source: small, runtime: 2400, audio: small.audioStreams.first)
        precondition(smallOptions.map(\.quality) == [.original, .good], "\(smallOptions)")
        precondition(DownloadPlanner.recommended(smallOptions, free: 64_000_000_000) == .original)
        // A whole season: each episode adds its own size, or its next larger one where it has no smaller copy.
        let season = DownloadPlanner.combined([filmOptions, smallOptions])
        precondition(season.map(\.quality) == [.original, .better, .good])
        precondition(season[1].bytes == filmOptions[1].bytes + smallOptions[0].bytes)
        let converted = JellyfinClient(server: URL(string: "https://example.com")!, token: "t", deviceID: "dev")
            .downloadURL(itemID: "9", source: film, quality: .better, audioIndex: 1).absoluteString
        precondition(converted.contains("Videos/9/stream.mp4") && converted.contains("MaxHeight=1080") && converted.contains("AudioStreamIndex=1")
            && converted.contains("SubtitleMethod=Drop") && !converted.contains("Static=true"))
        precondition(JellyfinClient(server: URL(string: "https://example.com")!, deviceID: "d")
            .downloadURL(itemID: "9", source: film, quality: .original, audioIndex: nil).path == "/Items/9/Download")
        // Connection failures name the server and what happened instead of the system's bare "request timed out".
        precondition(JellyError.connection(code: URLError.timedOut.rawValue, host: "192.168.1.10:8096", seconds: 20).errorDescription
            == "Der Server 192.168.1.10:8096 hat 20 Sekunden lang nicht geantwortet.")
        precondition(JellyError.connection(code: URLError.cannotFindHost.rawValue, host: "jf.example.com", seconds: 0).errorDescription?
            .contains("jf.example.com") == true)
        precondition(JellyError.connection(code: -9999, host: "h", seconds: 1).errorDescription == "Keine Verbindung zum Server h (Fehler -9999).")
        // "Alle Server anzeigen": every title once, the active server's copy first; both own copies of a film stay, a film
        // of the same name with another number and a series are titles of their own.
        func title(_ id: String, _ name: String, _ year: Int?, _ ids: [String: String] = [:], type: String = "Movie", origin: String? = nil) -> BaseItem {
            var item = BaseItem(id: id, name: name, type: type)
            (item.productionYear, item.providerIds, item.origin) = (year, ids, origin)
            return item
        }
        let merged = ServerMerge.merge([
            [title("a", "Der Herr der Ringe", 2001, ["Tmdb": "120"]), title("b", "Dune", 2021, ["Tmdb": "438631"]),
             title("c", "Dune", 2021, ["Tmdb": "438631"]), title("d", "Heimvideo", 2020)],
            [title("x", "The Lord of the Rings", 2001, ["Tmdb": "120", "Imdb": "tt0120737"], origin: "f"), title("y", "Dune", 2021, ["Tmdb": "999"], origin: "f"),
             title("z", "HEIMVIDEO", 2020, ["Imdb": "tt1"], origin: "f"), title("s", "Dune", 2021, ["Tmdb": "438631"], type: "Series", origin: "f")],
            [title("q", "LOTR", nil, ["Imdb": "tt0120737"], origin: "t"), title("n", "Neu", 2024, origin: "t")]
        ])
        precondition(merged.map(\.id) == ["a", "b", "c", "d", "y", "s", "n"], "\(merged.map(\.id))")
        precondition(merged[0].copies == [ItemCopy(origin: "f", id: "x"), ItemCopy(origin: "t", id: "q")] && merged[0].origin == nil)
        precondition(merged[3].copies?.first?.id == "z" && merged[4].origin == "f")
        var old = title("1", "Zebra", nil), new = title("2", "affe", nil), bear = title("3", "Bär", nil)
        (old.dateCreated, new.dateCreated) = ("2020-01-01T00:00:00Z", "2024-01-01T00:00:00Z")
        (old.communityRating, new.communityRating, bear.sortName) = (9, 5, "aa")
        precondition(ServerMerge.sort([old, new, bear], by: .name).map(\.id) == ["3", "2", "1"])
        precondition(ServerMerge.sort([bear, old, new], by: .added).map(\.id) == ["2", "1", "3"])
        precondition(ServerMerge.sort([bear, new, old], by: .rating).map(\.id) == ["1", "2", "3"])
        var mixed = FilmSeriesGrid()
        mixed.replace(with: [title("2", "Alien 2", 1986, ["TmdbCollection": "8091"]), title("1", "Alien", 1979, ["TmdbCollection": "8091"], origin: "f")], grouping: true)
        precondition(mixed.items.count == 1 && mixed.items[0].origin == "f")
        precondition(mixed.items[0].filmSeries?.members == [ItemCopy(origin: "f", id: "1"), ItemCopy(origin: nil, id: "2")])
        precondition(ItemsResponse(items: [old], totalRecordCount: 1).from("f").items[0].origin == "f")

        // Film series: films of one TMDB collection become one entry, across pages, in the server's order.
        func movie(_ id: String, _ name: String, _ year: Int, _ collection: String?) throws -> BaseItem {
            let ids = collection.map { #"{"Tmdb":"1","TmdbCollection":"\#($0)"}"# } ?? #"{"Tmdb":"1"}"#
            return try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(#"{"Id":"\#(id)","Name":"\#(name)","Type":"Movie","ProductionYear":\#(year),"ImageTags":{"Primary":"t\#(id)"},"ProviderIds":\#(ids)}"#.utf8))
        }
        var films = FilmSeriesGrid()
        films.replace(with: [try movie("hp4", "Harry Potter und der Feuerkelch", 2005, "1241"), try movie("heat", "Heat", 1995, nil),
                             try movie("hp2", "Harry Potter und die Kammer des Schreckens", 2002, "1241"),
                             try movie("hog", "Rückkehr nach Hogwarts", 2022, nil)], grouping: true)
        films.append([try movie("z2", "Zoomania 2", 2025, "1084247"), try movie("z1", "Zoomania", 2016, "1084247"),
                      try movie("hp4", "Harry Potter und der Feuerkelch", 2005, "1241"), try movie("solo", "Solo", 2018, "999")], grouping: true)
        precondition(films.items.map(\.name) == ["Harry Potter", "Heat", "Rückkehr nach Hogwarts", "Zoomania", "Solo"], "\(films.items.map(\.name))")
        precondition(films.loaded == 8 && films.merged == 2)
        let potter = films.items[0]
        precondition(potter.isFolder && potter.filmSeries?.memberIDs == ["hp2", "hp4"] && potter.filmSeries?.artworkID == "hp2")
        precondition(JellyfinClient(server: URL(string: "https://example.com")!, token: "t", deviceID: "d")
            .artworkURL(potter, .poster, width: 300)?.path == "/Items/hp2/Images/Primary")
        var plain = FilmSeriesGrid()
        let zoo = [try movie("z1", "Zoomania", 2016, "1084247"), try movie("z2", "Zoomania 2", 2025, "1084247")]
        plain.replace(with: zoo, grouping: false)
        precondition(plain.items.count == 2 && plain.merged == 0)
        let rings = [try movie("a", "Der Herr der Ringe: Die Gefährten", 2001, "1"), try movie("b", "Der Herr der Ringe: Die zwei Türme", 2002, "1")]
        precondition(FilmSeriesGrid.name(of: rings) == "Der Herr der Ringe", FilmSeriesGrid.name(of: rings))
        let aliens = [try movie("a", "Alien", 1979, "1"), try movie("b", "Aliens", 1986, "1")]
        precondition(FilmSeriesGrid.name(of: aliens) == "Alien", FilmSeriesGrid.name(of: aliens))
        let avatar = [try movie("a", "Avatar - Aufbruch nach Pandora", 2009, "1"), try movie("b", "Avatar: Fire and Ash", 2025, "1")]
        precondition(FilmSeriesGrid.name(of: avatar) == "Avatar", FilmSeriesGrid.name(of: avatar))
        let knight = [try movie("a", "Batman Begins", 2005, "1"), try movie("b", "The Dark Knight", 2008, "1"), try movie("c", "The Dark Knight Rises", 2012, "1")]
        precondition(FilmSeriesGrid.name(of: knight) == "The Dark Knight", FilmSeriesGrid.name(of: knight))
        let guardians = [try movie("a", "Guardians of the Galaxy", 2014, "1"), try movie("b", "Guardians of the Galaxy Vol. 3", 2023, "1")]
        precondition(FilmSeriesGrid.name(of: guardians) == "Guardians of the Galaxy", FilmSeriesGrid.name(of: guardians))
        try lists()
        try await hiddenTitles()
        print("Core checks passed: address detection, URL building, token handling, decoding, engine selection, Dolby Vision routing, HDR badges, audio language, IMDb dataset, intro detection, Jellyseerr, download progress, subscription and trial, offline downloads, film series, lists on the server, hidden titles.")
    }
}

extension CoreChecks {
    /// The lists that are the same on every device: hidden titles, "Meine Liste", track rules.
    @MainActor static func lists() throws {
        // The lists Jelly keeps on the server: of two copies the newer entry wins, whoever compares first.
        let day = Date(timeIntervalSince1970: 1_798_800_000)
        func moment(_ seconds: Double) -> Date { day.addingTimeInterval(seconds) }
        var tv = SyncDocument(), phone = SyncDocument()
        tv.set(HiddenTitles.single, for: "a", at: moment(0))
        phone.set(HiddenTitles.series, for: "b", at: moment(1))
        let both = tv.merged(with: phone)
        precondition(both == phone.merged(with: tv) && both.keys == ["b", "a"] && both.merged(with: both) == both)
        precondition(both.merged(with: SyncDocument()) == both, "nothing on the server deletes nothing here")
        // A deletion wins over the older copy, also when its device's clock is an hour slow; adding it again wins over the deletion.
        tv = both
        tv.remove("a", at: moment(-3600))
        precondition(tv.merged(with: both)["a"] == nil && both.merged(with: tv)["a"] == nil && tv.changed("a") == nil && tv.count == 1)
        phone = tv
        phone.set(HiddenTitles.single, for: "a", at: moment(-7200))
        precondition(phone.merged(with: tv)["a"] != nil && tv.merged(with: phone)["a"] != nil)
        // An entry from the future can still be changed, and two changes in the same millisecond end the same on every device.
        phone.set(.number(1), for: "b", at: moment(40_000_000))
        tv = phone
        tv.remove("b", at: moment(5))
        precondition(phone.merged(with: tv)["b"] == nil)
        var one = SyncDocument(), two = SyncDocument()
        one.set(.number(1), for: "k", at: moment(3))
        two.set(.number(2), for: "k", at: moment(3))
        precondition(one.merged(with: two) == two.merged(with: one))
        // What other versions write into an entry survives; what nobody can read counts as nothing; a later version's list is left alone.
        struct Rule: Codable, Equatable { var audio: String?; var rate: Double?; var year: Int? }
        let later = SyncDocument.read(#"{"v":1,"e":{"a":{"d":5,"v":{"audio":"ja","rate":1.25,"year":1999,"later":[true,null]}},"b":{"d":6,"v":2},"c":{"d":7}}}"#)!
        precondition(later.values(as: Rule.self) == ["a": Rule(audio: "ja", rate: 1.25, year: 1999)] && later.values(as: Double.self) == ["b": 2])
        precondition(later["a"]?.read(as: Rule.self)?.audio == "ja" && SyncDocument.read(later.text) == later && later.text.contains(#""later":[true,null]"#))
        precondition(JSONValue(Rule(audio: "de")) == .object(["audio": .text("de")]))
        for broken in [nil, "", "null", "{", "<html>", #"{"v":1}"#, #"{"v":1,"e":{"a":{"d":"x"}}}"#] { precondition(SyncDocument.read(broken) == SyncDocument()) }
        precondition(SyncDocument.read(#"{"v":2,"e":{}}"#) == nil)
        // Deletions are remembered for three months, and the oldest entries make room; every device comes to the same list.
        var full = SyncDocument()
        for number in 0..<12 { full.set(HiddenTitles.single, for: "\(number)", at: moment(Double(number))) }
        let trimmed = full.trimmed(to: 10, at: moment(20))
        precondition(trimmed.count == 10 && trimmed["1"] == nil && trimmed["2"] != nil && full.merged(with: trimmed).trimmed(to: 10, at: moment(20)) == trimmed)
        full.remove("5", at: moment(30))
        precondition(full.trimmed(to: 50, at: moment(89 * 86_400)).entries["5"] != nil && full.trimmed(to: 50, at: moment(91 * 86_400)).entries["5"] == nil)
        // The server's page: its own values, some of them null, go back with the list; anything else isn't taken for a page.
        var page = try SyncPage(Data(#"{"Id":"x","CustomPrefs":{"tvhome":null,"skipBackLength":"10000"},"Client":"Jelly"}"#.utf8))
        precondition(page.document == SyncDocument())
        page.hold(both)
        let sent = try JSONSerialization.data(withJSONObject: page.body)
        let returned = try SyncPage(sent)
        precondition(returned.document == both && String(decoding: sent, as: UTF8.self).contains(#""tvhome":null"#))
        for answer in ["<html>", "[]", "{}", #"{"CustomPrefs":null}"#] { precondition((try? SyncPage(Data(answer.utf8))) == nil) }
        // On this device: one copy per profile; signed-out profiles are cleared away, but never all of them because the keychain was silent.
        let suite = "jelly-core-checks.lists", settings = UserDefaults(suiteName: suite)!
        SyncStorage.save(both, .hidden, of: "server/mia", in: settings)
        SyncStorage.save(tv, .tracks, of: "server/tom", in: settings)
        SyncStorage.keep(only: [], in: settings)
        precondition(SyncStorage.load(.hidden, of: "server/mia", in: settings) == both && SyncStorage.load(.hidden, of: "server/tom", in: settings).isEmpty)
        SyncStorage.keep(only: ["server/tom"], in: settings)
        precondition(SyncStorage.load(.hidden, of: "server/mia", in: settings).isEmpty && SyncStorage.load(.tracks, of: "server/tom", in: settings) == tv)
        // A change is on this device at once; after signing out nothing of the profile is left and nothing comes back.
        let center = SyncCenter(defaults: settings)
        var isSignedIn = true
        center.account = { profile in
            guard isSignedIn else { return nil }
            let server = URL(string: "http://nobody.invalid")!
            return (JellyfinClient(server: server, deviceID: "test"), Session(server: server, token: "", userID: profile, name: "Mia"))
        }
        var changes: [SyncCenter.Change] = []
        let listening = center.changed.sink { changes.append($0) }
        center.set(["a": 1.5 as Double?, "b": 2], in: .tracks, of: "mia")
        center.set(["b": Double?.none, "c": nil], in: .tracks, of: "mia")
        precondition(center.entries(.tracks, of: "mia", as: Double.self) == ["a": 1.5] && changes.count == 2 && !changes[0].isFromServer)
        precondition(center.entry("a", in: .tracks, of: "mia", as: Double.self) == 1.5 && center.entry("a", in: .tracks, of: "mia", as: String.self) == nil)
        precondition(SyncStorage.load(.tracks, of: "mia", in: settings) == center.document(.tracks, of: "mia"))
        isSignedIn = false
        let unsent = center.forget("mia")
        precondition(unsent.keys.sorted { $0.rawValue < $1.rawValue } == [.tracks] && unsent[.tracks]?.entries["b"]?.value == nil)
        center.set(["a": 1.5 as Double?], in: .tracks, of: "mia")
        precondition(center.document(.tracks, of: "mia").isEmpty && SyncStorage.load(.tracks, of: "mia", in: settings).isEmpty && changes.count == 2)
        listening.cancel()
        settings.removePersistentDomain(forName: suite)
        // The server's clock from the Date line of its answers.
        let clockServer = URL(string: "http://clock:8096")!, here = JellyDate.parse("2027-01-01T18:11:17Z")!
        ServerClock.note("Fri, 01 Jan 2027 19:11:17 GMT", from: clockServer, at: here)
        ServerClock.note("yesterday", from: clockServer, at: here)
        precondition(abs(ServerClock.now(at: clockServer, here).timeIntervalSince(here) - 3600) < 1)
        precondition(ServerClock.now(at: URL(string: "http://other")!, here) == here)
    }

    static func hiddenTitles() async throws {
        // "Aus Weiterschauen entfernen" and "Serie pausieren": gone from the rows until it is watched again, whichever device plays it.
        func tile(_ id: String, series: String? = nil, played: String? = nil) -> BaseItem {
            var item = BaseItem(id: id, name: id, type: series == nil ? "Movie" : "Episode")
            item.seriesId = series
            item.userData = played.map { UserItemData(lastPlayedDate: $0) }
            return item
        }
        let dated = try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(#"{"Id":"1","Name":"Film","UserData":{"LastPlayedDate":"2027-01-01T18:12:45.404761Z"}}"#.utf8))
        precondition(dated.lastPlayed.map { abs($0.timeIntervalSince1970 - 1_798_827_165.404761) < 0.001 } == true, "\(String(describing: dated.lastPlayed))")
        var removed = SyncDocument()
        removed.set(HiddenTitles.single, for: "film", at: JellyDate.parse("2027-01-01T20:00:00Z")!)
        removed.set(HiddenTitles.series, for: "show", at: JellyDate.parse("2027-01-01T20:00:00Z")!)
        let hidden = HiddenTitles(removed)
        precondition(hidden.hides(tile("film")) && hidden.hides(tile("s1e4", series: "show")) && !hidden.hides(tile("other", series: "else")))
        precondition(hidden.pausesSeries && hidden.playedAgain([tile("film")]).isEmpty)
        // The player that was just closed reports once more, and the server closes one that was left open by itself; that doesn't count.
        precondition(hidden.playedAgain([tile("film", played: "2027-01-01T20:00:12.1234567Z"), tile("s1e3", series: "show", played: "2027-01-01T20:09:40Z")]).isEmpty)
        let back = hidden.playedAgain([tile("film", played: "2027-01-01T20:20:00.5Z"), tile("s2e1", series: "show", played: "2027-01-02T09:00:00Z")])
        precondition(back == ["film", "show"] && !hidden.hides(tile("s1e4", series: "show"), except: back))
        // First leave out, then count: with the first page hidden the next one fills the row; four pages are enough.
        let many = (0..<100).map { tile("m\($0)") }
        func part(_ start: Int, _ size: Int) -> JellyfinClient.Page { .init(items: Array(many.dropFirst(start).prefix(size)), isLast: start + size > many.count) }
        var asked: [Int] = []
        let row = await ContinueRows.filled(16, size: 20, from: part(0, 20), shows: { Int($0.id.dropFirst())! >= 30 }) { asked.append($0); return part($0, 20) }
        precondition(row.first?.id == "m30" && row.count == 16 && asked == [20, 40], "\(asked)")
        asked = []
        let nothing = await ContinueRows.filled(16, size: 20, from: part(0, 20), shows: { _ in false }) { asked.append($0); return part($0, 20) }
        precondition(nothing.isEmpty && asked == [20, 40, 60])
        // A page that comes back short, a title that moved to the next page, no answer at all.
        let moved = await ContinueRows.filled(3, size: 2, from: .init(items: [many[0], many[1]], isLast: false), shows: { _ in true }) { _ in .init(items: [many[1], many[2]], isLast: true) }
        precondition(moved.map(\.id) == ["m0", "m1", "m2"])
        let none = await ContinueRows.filled(3, size: 2, from: nil, shows: { _ in true }) { _ in throw JellyError.server(500) }
        precondition(none.isEmpty)
        precondition(ContinueRows.size(for: 16, hidden: HiddenTitles()) == 16 && ContinueRows.size(for: 16, hidden: hidden) == 18)
    }
}
