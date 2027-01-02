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
        precondition(progress.parts.map(\.label) == ["S1 · F1", "S1 · F2", "S2 · F1"] && progress.parts[0].fraction == 0.75 && progress.parts[2].phase == .queued)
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
        // In the night of 2 January a trial until the afternoon of the 4th has two days left, on its last day one.
        func january(_ day: Int, _ hour: Int) -> Date { Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))! }
        precondition(Access.state(entitled: true, trialEnds: january(4, 16), everSubscribed: true, now: january(2, 4)) == .trial(daysLeft: 2))
        precondition(Access.state(entitled: true, trialEnds: january(4, 16), everSubscribed: true, now: january(4, 9)) == .trial(daysLeft: 1))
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
        // Devices of the same name: the profile where it differs, otherwise a number, whatever order the server lists them in.
        func device(_ id: String, _ name: String, _ profile: String?) -> DeviceNames.Device { .init(id: id, name: name, profile: profile, order: id) }
        precondition(DeviceNames.distinct([device("2", "Apple TV", "Mia"), device("1", "Apple TV", "Mia"), device("3", "iPhone", "Tom")])
            == ["1": "Apple TV 1", "2": "Apple TV 2", "3": "iPhone"])
        precondition(DeviceNames.distinct([device("1", "iPad", "Mia"), device("2", "iPad", "Tom"), device("4", "iPad", "Tom"), device("3", "iPad", nil)])
            == ["1": "iPad (Mia)", "2": "iPad (Tom) 1", "4": "iPad (Tom) 2", "3": "iPad"])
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
            .downloadURL(itemID: "9", source: film, quality: .original, audioIndex: nil).path == "/Items/\(film.id)/Download", "The chosen version, not the title's main one")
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
        try checkSync()
        try await checkContinue()
        try checkTracks()
        checkSubtitles()
        try checkList()
        try checkOffline()
        try checkExtras(client)
        checkSpeed()
        // A kids profile sees a download only when its rating is known and within the limit.
        KidsPIN.saveTable([ParentalRating(name: "FSK-6", value: 6), ParentalRating(name: "FSK-12", value: 12)])
        defer { SecureStore.setData(nil, for: "kids-table") }
        var copy = DownloadRecord(id: "1", profileKey: "p", itemID: "i", name: "n", runtime: 60, quality: .original, state: .finished, expectedBytes: 1, sourceID: "s")
        precondition(copy.isAllowed(max: nil) && !copy.isAllowed(max: "FSK-6"), "A download from before without a known rating stays out of a kids profile")
        copy.rating = "FSK-12"
        precondition(!copy.isAllowed(max: "FSK-6") && copy.isAllowed(max: "FSK-12"), "The age limit counts for downloads")
        print("Core checks passed: address detection, URL building, token handling, decoding, engine selection, Dolby Vision routing, HDR badges, audio language, IMDb dataset, intro detection, Jellyseerr, download progress, subscription and trial, offline downloads, film series, lists on the server, hidden titles, tracks per series, the latest viewing, extras, the viewer's own list, playback speed.")
    }
}

extension CoreChecks {
    /// The lists that are the same on every device: hidden titles, "Meine Liste", track rules.
    @MainActor static func checkSync() throws {
        // Of two copies the newer entry wins, whoever compares first.
        let day = Date(timeIntervalSince1970: 1_798_800_000)
        func moment(_ seconds: Double) -> Date { day.addingTimeInterval(seconds) }
        let mark = JSONValue.object([:])
        var tv = SyncDocument(), phone = SyncDocument()
        tv.set(mark, for: "a", at: moment(0))
        phone.set(HiddenTitles.series, for: "b", at: moment(1))
        let both = tv.merged(with: phone)
        precondition(both == phone.merged(with: tv) && both.keys == ["b", "a"] && both.merged(with: both) == both)
        precondition(both.merged(with: SyncDocument()) == both, "nothing on the server deletes nothing here")
        // A deletion wins over the older copy, also when its device's clock is an hour slow; adding it again wins over the deletion.
        tv = both
        tv.remove("a", at: moment(-3600))
        precondition(tv.merged(with: both)["a"] == nil && both.merged(with: tv)["a"] == nil && tv.changed("a") == nil && tv.count == 1)
        phone = tv
        phone.set(mark, for: "a", at: moment(-7200))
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
        precondition(JSONValue(Rule(audio: "de")) == .object(["audio": .text("de")]) && later["a"]?["audio"] == .text("ja") && later["b"]?["audio"] == nil)
        for broken in [nil, "", "null", "{", "<html>", #"{"v":1}"#, #"{"v":1,"e":[]}"#, #"{"v":1,"e":{"a":{"d":"x"}}}"#] { precondition(SyncDocument.read(broken) == SyncDocument()) }
        precondition(SyncDocument.read(#"{"v":2,"e":{}}"#) == nil)
        // One broken entry is left out alone: the others stay, deletions too.
        let damaged = SyncDocument.read(#"{"v":1,"e":{"a":{"d":5,"v":{"audio":"ja"}},"b":{"d":"x","v":{}},"c":7,"d":null,"e":{"v":{}},"f":{"d":1e40},"g":{"d":6}}}"#)!
        precondition(damaged.keys == ["a"] && damaged.entries.keys.sorted() == ["a", "g"] && later.merged(with: damaged).count == 2, "\(damaged.entries)")
        precondition(later.without("a").keys == ["b"] && later.without("nobody") == later)
        // Deletions are remembered for three months, and the oldest entries make room; every device comes to the same list.
        var full = SyncDocument()
        for number in 0..<12 { full.set(mark, for: "\(number)", at: moment(Double(number))) }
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
        settings.removePersistentDomain(forName: suite)
        func copy(_ kind: SyncKind, _ profile: String) -> SyncDocument { SyncStorage.load(kind, of: profile, in: settings) }
        SyncStorage.save(both, .hidden, of: "server/mia", in: settings)
        SyncStorage.save(tv, .tracks, of: "server/tom", in: settings)
        SyncStorage.keep(only: [], in: settings)
        precondition(copy(.hidden, "server/mia") == both && copy(.hidden, "server/tom").isEmpty)
        SyncStorage.keep(only: ["server/tom"], in: settings)
        precondition(copy(.hidden, "server/mia").isEmpty && copy(.tracks, "server/tom") == tv)
        // Where the server ended the sign-in they stay for a month, with other profiles on the device or without; signing in again ends the wait.
        for others in [["server/tom"], []] {
            SyncStorage.save(both, .hidden, of: "server/mia", in: settings)
            SyncStorage.noteEnded("server/mia", at: moment(0), in: settings)
            SyncStorage.keep(only: others, at: moment(29 * 86_400), in: settings)
            precondition(copy(.hidden, "server/mia") == both)
            SyncStorage.keep(only: others, at: moment(31 * 86_400), in: settings)
            precondition(copy(.hidden, "server/mia").isEmpty && copy(.tracks, "server/tom") == tv)
        }
        SyncStorage.save(both, .hidden, of: "server/mia", in: settings)
        SyncStorage.noteEnded("server/mia", at: moment(0), in: settings)
        SyncStorage.keep(only: ["server/mia", "server/tom"], at: moment(31 * 86_400), in: settings)
        precondition(copy(.hidden, "server/mia") == both)
        SyncStorage.keep(only: ["server/tom"], at: moment(31 * 86_400), in: settings)
        precondition(copy(.hidden, "server/mia").isEmpty, "the note is gone once the profile is back")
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
        precondition(copy(.tracks, "mia") == center.document(.tracks, of: "mia"))
        // The server ended the sign-in: the copy stays and can't be changed until the profile is back, then it still knows what wasn't sent.
        isSignedIn = false
        center.signInEnded("mia")
        center.set(["a": 3 as Double?], in: .tracks, of: "mia")
        SyncStorage.keep(only: ["server/tom"], in: settings)
        precondition(center.entry("a", in: .tracks, of: "mia", as: Double.self) == 1.5 && copy(.tracks, "mia")["a"] == .number(1.5) && changes.count == 2)
        let unsent = center.forget("mia")
        precondition(unsent.keys.sorted { $0.rawValue < $1.rawValue } == [.tracks] && unsent[.tracks]?.entries["b"]?.value == nil)
        center.set(["a": 1.5 as Double?], in: .tracks, of: "mia")
        precondition(center.document(.tracks, of: "mia").isEmpty && copy(.tracks, "mia").isEmpty && changes.count == 2)
        listening.cancel()
        settings.removePersistentDomain(forName: suite)
        // The server's clock from the Date line of its answers.
        let clockServer = URL(string: "http://clock:8096")!, here = JellyDate.parse("2027-01-01T18:11:17Z")!
        ServerClock.note("Fri, 01 Jan 2027 19:11:17 GMT", from: clockServer, at: here)
        ServerClock.note("yesterday", from: clockServer, at: here)
        precondition(abs(ServerClock.now(at: clockServer, here).timeIntervalSince(here) - 3600) < 1)
        precondition(ServerClock.now(at: URL(string: "http://other")!, here) == here)
    }

    static func checkExtras(_ client: JellyfinClient) throws {
        // Extras: each once, trailers first, no samples and no theme music; names that only repeat the film or the kind are replaced.
        let bonus = try JSONDecoder.jellyfin.decode([BaseItem].self, from: Data(#"""
        [{"Id":"6","Name":"Entfallen","Type":"Video","ExtraType":"DeletedScene","RunTimeTicks":754000000},
         {"Id":"1","Name":"Sintel","Type":"Trailer","ExtraType":"Trailer","RunTimeTicks":1340000000},
         {"Id":"2","Name":"Teaser","Type":"Trailer","ExtraType":"Trailer","RunTimeTicks":300000000},
         {"Id":"3","Name":"Behind The Scenes 2","Type":"Video","ExtraType":"BehindTheScenes","RunTimeTicks":37530000000},
         {"Id":"4","Name":"probe","Type":"Video","ExtraType":"Sample"},
         {"Id":"5","Name":"Fotos","Type":"Video","ExtraType":"Unknown"},
         {"Id":"7","Name":"Neues","Type":"Video","ExtraType":"Hologram"},
         {"Id":"1","Name":"Sintel","Type":"Trailer","ExtraType":"Trailer"}]
        """#.utf8))
        let sintel = BaseItem(id: "f", name: "Sintel (2010)", type: "Movie")
        let row = Extras.sorted(bonus)
        precondition(row.map(\.id) == ["1", "2", "3", "6", "5", "7"], "\(row.map(\.id))")
        precondition(row.map { Extras.title($0, of: sintel) } == ["Trailer", "Teaser", "Hinter den Kulissen 2", "Entfallen", "Fotos", "Neues"],
                     "\(row.map { Extras.title($0, of: sintel) })")
        precondition(row.map { Extras.caption($0, of: sintel) } == ["2:14", "Trailer · 0:30", "1:02:33", "Entfernte Szene · 1:15", "", ""],
                     "\(row.map { Extras.caption($0, of: sintel) })")
        let sequel = BaseItem(id: "t", name: "Toy Story 2", type: "Movie")
        var clip = BaseItem(id: "x", name: "Toy Story 2", type: "Trailer"); clip.extraType = "Trailer"
        precondition(Extras.title(clip, of: sequel) == "Trailer" && Extras.title(clip, of: nil) == "Toy Story 2")
        precondition(row.allSatisfy(\.isExtra) && !sintel.isExtra)
        // No rule of a series counts for an extra, even if a server should name one.
        var episodic = BaseItem(id: "y", name: "Clip", type: "Episode", seriesId: "s"); precondition(episodic.ruledSeries == "s")
        episodic.extraType = "Clip"; precondition(episodic.ruledSeries == nil)
        // The tile of an extra shows its own picture, not the film's that the server hands down.
        let still = try JSONDecoder.jellyfin.decode(BaseItem.self, from: Data(#"{"Id":"e","Name":"Teaser","Type":"Trailer","ExtraType":"Trailer","ImageTags":{"Primary":"own"},"ParentBackdropItemId":"f","ParentBackdropImageTags":["film"]}"#.utf8))
        precondition(client.artworkURL(still, .landscape, width: 300)?.path.hasSuffix("Items/e/Images/Primary") == true)
        precondition(client.artworkURL(still, .backdrop, width: 300)?.path.hasSuffix("Items/f/Images/Backdrop/0") == true)
    }

    static func checkOffline() throws {
        // Downloads saved by 2.5.1 stay readable, and what waited there becomes a viewing without a date.
        let list25 = Data(#"[{"id":"A","profileKey":"s/u","itemID":"1","name":"Film","runtime":7200,"quality":"better","state":"finished","expectedBytes":10,"receivedBytes":10,"sourceID":"1","subtitleFiles":{},"fontFiles":[],"hasImage":true,"position":3000,"played":false,"needsSync":true,"added":700000000}]"#.utf8)
        let saved25 = try JSONDecoder().decode([DownloadRecord].self, from: list25)
        precondition(saved25[0].server == nil && saved25[0].needsSync && saved25[0].position == 3000)
        let back = try JSONDecoder().decode([DownloadRecord].self, from: JSONEncoder().encode(saved25))
        precondition(back == saved25)
        precondition(OfflineViewing(waiting: saved25[0]).position == 3000 && OfflineViewing(waiting: saved25[0]).date == nil && !OfflineViewing(waiting: saved25[0]).finished)
        var moved = saved25[0]
        moved.take(WatchState(position: 5000, played: false, date: nil))
        precondition(moved.position == 5000 && moved.server?.position == 5000)
        // Every way a server writes a date.
        for text in ["2026-12-28T10:00:00.0000000Z", "2026-12-28T10:00:00Z", "2026-12-28T11:00:00.000+01:00", "2026-12-28T10:00:00.000"] {
            precondition(JellyDate.parse(text) == Date(timeIntervalSince1970: 1_798_452_000), text)
        }
        let answer = try JSONDecoder.jellyfin.decode(UserItemData.self, from: Data(#"{"PlaybackPositionTicks":30000000000,"Played":true,"LastPlayedDate":"2026-12-28T10:00:00.0000000Z"}"#.utf8))
        precondition(WatchState(answer) == WatchState(position: 3000, played: true, date: Date(timeIntervalSince1970: 1_798_452_000)) && WatchState(nil) == WatchState())

        // Watched offline: the later viewing wins, never the further one.
        let day = Date(timeIntervalSince1970: 1_800_000_000), hour = 3600.0
        func at(_ hours: Double) -> Date { day + hours * hour }
        let today = at(100)
        /// Two hours long, downloaded at hour 0 while the server stood at 20 minutes, last watched an hour before.
        let base = WatchState(position: 1200, played: false, date: at(-1))
        func viewing(_ seconds: Double, _ hours: Double, ended: Bool = false, known: WatchState? = base, runtime: Double = 7200) -> OfflineViewing {
            var v = OfflineViewing(profileKey: "p", itemID: "i", runtime: runtime, known: known, added: at(0))
            v.note(seconds, ended: ended, at: at(hours)); return v
        }
        func state(_ seconds: Double, _ hours: Double?, played: Bool = false) -> WatchState { WatchState(position: seconds, played: played, date: hours.map(at)) }
        func outcome(_ v: OfflineViewing, _ s: WatchState, clock: Double = 0) -> OfflineViewing.Outcome { v.outcome(server: s, clock: clock, now: today) }

        // nobody else watched: ours, even with a clock that is years off
        precondition(outcome(viewing(3000, 5), base) == .init(position: 3000, date: at(5), state: state(3000, 5)))
        precondition(outcome(viewing(3000, -50_000), base) == .init(position: 3000, state: state(3000, -1)))
        precondition(outcome(viewing(3000, -50_000), state(5000, 9)).tellsNothing)
        // both watched: the later one, never the further one
        precondition(outcome(viewing(3000, 5), state(5000, 9)) == .init(state: state(5000, 9)))
        precondition(outcome(viewing(1900, 9), state(5000, 5)).position == 1900)
        // starting over offline, later than the television
        precondition(outcome(viewing(600, 9), state(5000, 5)) == .init(position: 600, date: at(9), state: state(600, 9)))
        // opened for a moment there: ours stays, though the television is later
        precondition(outcome(viewing(3000, 5), state(1230, 9)).position == 3000)
        // opened for a moment here: theirs stays, though this is later
        precondition(outcome(viewing(1230, 9), state(5000, 5)) == .init(state: state(5000, 5)))
        // own session closed by the server itself, with a later date and the last reported position
        var echo = viewing(3000, 5); echo.note(3000, ended: false, at: at(5), known: base.reported(2900, of: 7200, at: at(4.9)))
        precondition(outcome(echo, state(2900, 5.2)).position == 3000)
        // finished
        precondition(outcome(viewing(7190, 5, ended: true), base) == .init(position: 0, watched: true, date: at(5), state: state(0, 5, played: true)))
        precondition(outcome(viewing(6600, 5), base).watched)
        // finished here, later watched from the start there: their position, but seen
        precondition(outcome(viewing(7190, 5, ended: true), state(900, 9)) == .init(watched: true, state: state(900, 9, played: true)))
        // finished and started again
        var again = viewing(7190, 5, ended: true); again.note(900, ended: false, at: at(6))
        precondition(outcome(again, base) == .init(position: 900, watched: true, date: at(6), state: state(900, 6, played: true)))
        // watched before, watched again offline: the flag is left alone
        let seen = state(0, -1, played: true)
        precondition(outcome(viewing(900, 5, known: seen), seen) == .init(position: 900, date: at(5), state: state(900, 5, played: true)))
        // seen again to the end on both sides
        precondition(outcome(viewing(7190, 5, ended: true, known: seen), state(0, 9, played: true)).tellsNothing)
        precondition(outcome(viewing(7190, 9, ended: true, known: seen), state(0, 5, played: true)) == .init(position: 0, watched: true, date: at(9), state: state(0, 9, played: true)))
        // an accidental look at a title seen before never resets a viewing elsewhere
        precondition(outcome(viewing(40, 9, known: seen), state(3000, 5, played: true)) == .init(state: state(3000, 5, played: true)))
        // ticked off by hand on the server, which keeps the old date: that stays, an unfinished position isn't sent
        precondition(outcome(viewing(3000, 5), state(0, -1, played: true)) == .init(state: state(0, -1, played: true)))
        precondition(outcome(viewing(7190, 5, ended: true), state(0, -1, played: true)) == .init(position: 0, watched: true, date: at(5), state: state(0, 5, played: true)))
        // started over there by mistake and closed again, later than here: not begun, ours stays; but not for a mere look here
        precondition(outcome(viewing(3000, 5), state(0, 9)).position == 3000)
        precondition(outcome(viewing(1230, 5), state(0, 9)) == .init(state: state(0, 9)))
        // marked as unwatched there: a mark is no viewing
        precondition(outcome(viewing(3000, 5), state(0, nil)).position == 3000)
        // the first five percent
        precondition(outcome(viewing(100, 5, known: WatchState()), WatchState()).tellsNothing)
        precondition(outcome(viewing(100, 5), base).position == 0)
        // … which this device keeps: with nothing new on the server the title goes on there
        precondition(viewing(100, 5, known: WatchState()).position(after: WatchState(), now: today) == 100)
        precondition(viewing(100, 5).position(after: state(5000, 9), now: today) == 5000)
        var media = OfflineMedia(file: URL(fileURLWithPath: "/f"), source: MediaSource(id: "i"), state: WatchState(position: 100), agreed: state(0, 5))
        precondition(media.latest(state(0, 5.0001)).position == 100 && media.latest(state(5000, 9)).position == 5000 && media.latest(nil).position == 100)
        media.viewing = viewing(100, 5)
        precondition(media.latest(base).position == 100)
        media.viewing = viewing(1230, 5)
        precondition(media.latest(state(5000, 9)).position == 5000)
        // watched to the end with the server in reach; before 12 it dates the beginning: nothing to tell a second time
        var live = viewing(7190, 5, ended: true); live.note(7190, ended: true, at: at(5), known: base.reported(6000, of: 7200, at: at(4.999)))
        precondition(outcome(live, state(0, 3, played: true)).tellsNothing && !outcome(viewing(7190, 5, ended: true), state(0, 3, played: true)).tellsNothing)
        // paused: another position or a tick from elsewhere is noticed, a few seconds are not
        precondition(base.movedOn(to: state(5000, 1)) && base.movedOn(to: state(1200, 1, played: true)) && !base.movedOn(to: state(1230, 1)))
        // two files of a film: 12 dates the film along with the file, earlier servers date only the film
        precondition(WatchState.usesVersion(state(300, 5), film: state(0, 5)) && !WatchState.usesVersion(state(0, nil), film: state(300, 5)))
        precondition(!WatchState.usesVersion(state(300, 5), film: state(600, 6)) && WatchState.usesVersion(state(300, 6), film: state(600, 5)))
        precondition(!WatchState.usesVersion(state(0, 6), film: state(600, 6)) && !WatchState.usesVersion(WatchState(), film: WatchState()))
        // nothing new to tell
        precondition(outcome(viewing(1200, 5), base).tellsNothing)
        // clocks: this device runs 3 hours ahead, the television watched one hour later
        precondition(outcome(viewing(3000, 5 + 3), state(5000, 6)).position == 3000)
        precondition(outcome(viewing(3000, 5 + 3), state(5000, 6), clock: -3 * hour).tellsNothing)
        precondition(outcome(viewing(3000, 500), base).date == today)
        precondition(outcome(viewing(3000, 5), state(5000, 100 + 24)).position == 3000)
        // from before 2.6: no date, no known state
        var old = OfflineViewing(profileKey: "p", itemID: "i", runtime: 7200, position: 3000, added: at(0))
        precondition(outcome(old, base) == .init(position: 3000, state: state(3000, -1)))
        precondition(outcome(old, state(5000, 3)) == .init(state: state(5000, 3)))
        old.finished = true; old.position = 0
        precondition(outcome(old, base).watched && outcome(old, state(5000, 3)).tellsNothing)
        // download from before 2.6, watched with 2.6
        precondition(outcome(viewing(3000, 5, known: nil), state(5000, 9)).tellsNothing && outcome(viewing(3000, 9, known: nil), state(5000, 5)).position == 3000)
        // two devices offline at once: the order in which they come back doesn't matter
        func both(_ first: OfflineViewing, _ second: OfflineViewing) -> WatchState {
            let one = outcome(first, base).state; return outcome(second, one).state
        }
        for (a, b) in [(viewing(3000, 5), viewing(2000, 7)), (viewing(7190, 5, ended: true), viewing(2000, 7)), (viewing(7190, 7, ended: true), viewing(2000, 5)),
                       (viewing(1210, 7), viewing(4000, 5)), (viewing(600, 7), viewing(4000, 5)), (viewing(7190, 7, ended: true), viewing(7190, 5, ended: true))] {
            let x = both(a, b), y = both(b, a)
            precondition(x.position == y.position && x.played == y.played, "\(x) \(y)")
        }
        // telling it twice changes nothing
        let once = outcome(viewing(3000, 5), base).state
        precondition(outcome(viewing(3000, 5), once).tellsNothing)
        let ended = outcome(viewing(7190, 5, ended: true), base).state
        precondition(outcome(viewing(7190, 5, ended: true), ended).tellsNothing)
        // storage
        var list = OfflineViewings()
        let other = OfflineViewing(profileKey: "q", itemID: "i", runtime: 7200, position: 100, added: at(0))
        for one in [viewing(3000, 5), other, viewing(4000, 6)] { list.keep(one) }
        let copy = try JSONDecoder().decode(OfflineViewings.self, from: JSONEncoder().encode(list))
        precondition(copy == list && copy.of("p").map(\.position) == [4000] && copy["x", "p"] == nil)
        list.settle(viewing(4000, 6))
        precondition(list.of("p").isEmpty && list.of("q").count == 1)
        // the player that is still open says it again when it closes; only watching on is something new
        precondition(list.isSettled("i", "p", at: at(6)) && !list.isSettled("i", "p", at: at(6.1)) && !list.isSettled("i", "q", at: at(1)))
        let relaunched = try JSONDecoder().decode(OfflineViewings.self, from: JSONEncoder().encode(list))
        precondition(!relaunched.isSettled("i", "p", at: at(6)) && relaunched.of("q").count == 1)
    }

    /// "Was wurde gesagt?" and the place of the upper subtitles.
    static func checkSubtitles() {
        // "Was wurde gesagt?": back to the last sentence that began 8 to 15 seconds ago, else to the last line, else ten seconds.
        func line(_ id: Int, _ start: Double, _ end: Double, _ text: String?) -> SpokenLine { SpokenLine(id: id, start: start, end: end, text: text) }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        let talk = [line(1, 100, 103, "Ich suche jemanden."), line(2, 104, 107, "Ein teurer Freund?"),
                    line(3, 107.5, 110, "...oder eine"), line(4, 110.2, 112, "verwandte Seele?")]
        precondition(near(SpokenLine.jumpBack(from: 118, in: talk), 103.6))
        precondition(near(SpokenLine.jumpBack(from: 118, in: talk, lead: -0.1), 104.1))
        precondition(near(SpokenLine.jumpBack(from: 121, in: talk), 109.8))
        precondition(near(SpokenLine.jumpBack(from: 130, in: talk), 120) && near(SpokenLine.jumpBack(from: 130, in: []), 120))
        precondition(SpokenLine.jumpBack(from: 5, in: talk) == 0)
        precondition(near(SpokenLine.jumpBack(from: 118, in: talk.map { line($0.id, $0.start, $0.end, nil) }), 107.1))
        // The last lines: never one still to come, nothing older than fifteen seconds, doubled layers once.
        precondition(SpokenLine.recent(before: 109, in: talk).map(\.id) == [1, 2, 3])
        precondition(SpokenLine.recent(before: 99, in: talk).isEmpty && SpokenLine.recent(before: 126, in: talk).map(\.id) == [4])
        precondition(SpokenLine.recent(before: 109, in: talk + [line(9, 104, 107, "Ein teurer Freund?")]).map(\.id) == [1, 2, 3])
        precondition(SpokenLine.readingTime(Array(talk.prefix(1))) == 5 && SpokenLine.readingTime([line(1, 0, 1, String(repeating: "a", count: 400))]) == 12)
        precondition(!SpokenLine.isSpoken("m 0 0 l 100 0", placed: false) && !SpokenLine.isSpoken("SCHILD", placed: true) && SpokenLine.isSpoken("Mach auf", placed: false))
        // It shows from the landing until the mark, finishes the line spoken there and ends when the viewer goes elsewhere.
        var replay = Replay(mark: 200)
        precondition(!replay.follow(200.1) { [] } && !replay.landed)
        precondition(!replay.follow(190) { [] } && replay.landed && !replay.follow(199.9) { [] })
        let spoken = [line(9, 198, 203, "Der Zug")]
        precondition(!replay.follow(200) { spoken } && !replay.follow(202.9) { spoken } && replay.follow(203) { spoken })
        precondition(replay.follow(200) { [] } && replay.follow(204) { [line(9, 198, 230, "Lied")] } && replay.follow(60) { [] })
        var missed = Replay(mark: 200)
        precondition(!missed.follow(219.9) { [] } && missed.follow(220.1) { [] })
        // The track to read along with: spoken language, the viewer's, any; never forced or signs; text before pictures.
        func sub(_ index: Int, _ language: String?, _ codec: String = "subrip", forced: Bool = false, title: String? = nil) -> MediaStream {
            MediaStream(type: "Subtitle", index: index, codec: codec, language: language, title: title, isForced: forced)
        }
        let tracks = [sub(2, "ger", forced: true), sub(3, "eng", title: "Signs & Songs"), sub(4, "jpn", "pgssub"), sub(5, "eng"), sub(6, "jpn", "ass"), sub(7, "ger")]
        precondition(MediaStream.toReadAlong(tracks, spoken: "ja", preferred: ["de"])?.index == 6)
        precondition(MediaStream.toReadAlong(tracks, spoken: "fr", preferred: ["de"])?.index == 7)
        precondition(MediaStream.toReadAlong(tracks, spoken: "fr", preferred: ["it"])?.index == 5)
        precondition(MediaStream.toReadAlong(Array(tracks.prefix(2)), spoken: "de", preferred: ["de"]) == nil)
        // The upper lines: below a sign, in a gap that holds them, in the bar above an upright phone's picture, clear of the lower lines.
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        func lane(_ height: CGFloat, covered: CGFloat = 0, end: CGFloat = 1000, picture: CGRect? = nil, _ taken: [ClosedRange<CGFloat>] = []) -> CGFloat {
            SubtitleLane.y(height: height, picture: picture ?? screen, covered: covered, end: end, taken: taken)
        }
        precondition(lane(80) == 60 && lane(80, covered: 131) == 131 && lane(80, [50...130]) == 142)
        precondition(lane(80, [200...300, 50...130]) == 312 && lane(80, [0...1080]) == 60 && lane(164, covered: 700, end: 846) == 670)
        precondition(lane(134, end: 2500, picture: CGRect(x: 0, y: 1052, width: 1310, height: 737)) == 906)
        precondition(SubtitleLane.merged([15...40, 10...20, 60...70]) == [10...40, 60...70])
        let scope = SubtitleLane.picture(aspect: 2.4, in: screen.size, fills: false), filled = SubtitleLane.picture(aspect: 2.4, in: screen.size, fills: true)
        precondition(abs(scope.minY - 140) < 0.01 && abs(scope.width - 1920) < 0.01 && abs(filled.height - 1080) < 0.01 && filled.minX < -300)
    }

    /// "Aus Weiterschauen entfernen" and "Serie pausieren": gone from the rows until it is watched again, whichever device plays it.
    /// Sound and subtitles per series and profile, and the prepared next episode.
    static func checkTracks() throws {
        // A language has one name, however the file writes it; also those the old table didn't know.
        func tag(_ language: String) -> String? { MediaStream(type: "Audio", index: 0, language: language).languageTag }
        let codes = ["ger": "de", "deu": "de", "eng": "en", "fre": "fr", "fra": "fr", "spa": "es", "ita": "it", "dut": "nl", "nld": "nl", "por": "pt",
                     "pol": "pl", "tur": "tr", "rus": "ru", "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh", "dan": "da", "swe": "sv", "nor": "nb",
                     "nob": "nb", "cze": "cs", "ces": "cs", "hun": "hu", "ukr": "uk", "fin": "fi", "vie": "vi", "gre": "el", "ell": "el", "ara": "ar"]
        for (code, short) in codes { precondition(tag(code) == short, "\(code) → \(tag(code) ?? "nil")") }
        precondition(["de-DE": "de", "pt-BR": "pt", "zh-Hans-DE": "zh", "nb-NO": "nb", "fil-PH": "fil"].allSatisfy { MediaStream.languageCode(of: $0.key) == $0.value })
        // Names that move between versions of the system; what one device wrote down the other still finds.
        precondition(["no": "nb", "iw": "he", "heb": "he", "in": "id", "tgl": "fil", "scr": "hr", "cmn": "zh"].allSatisfy { tag($0.key) == $0.value })
        precondition(TrackChoice(language: "no").speaks(MediaStream(type: "Audio", index: 0, language: "nor")))
        precondition(tag("pob") == "pt-BR" && MediaStream(type: "Audio", index: 0, language: "pob").languageCode == "pt" && tag("und") == nil)
        // What a title says about a track.
        for (title, sound, role) in [("Signs & Songs", false, TrackRole.signs), ("Full Subtitles (Signs & Dialogue)", false, .full), ("English SDH", false, .sdh),
                                     ("Deutsch (Forced)", false, .forced), ("Forced Dialogue", false, .forced), ("Regiekommentar", true, .commentary), ("Audiodeskription", true, .described)] {
            precondition(TrackRole.hint(title, sound: sound) == role, title)
        }
        precondition(["English (non-SDH)", "Design", "Stil", ""].allSatisfy { TrackRole.hint($0, sound: false) == nil } && TrackRole.hint("Adventure", sound: true) == nil)
        // Series rules: the same track again, whatever its number and its neighbours.
        func sound(_ index: Int, _ language: String?, _ title: String? = nil, _ codec: String = "aac", _ channels: Int = 2, standard: Bool = false) -> MediaStream {
            MediaStream(type: "Audio", index: index, codec: codec, language: language, title: title, isDefault: standard, channels: channels)
        }
        func text(_ index: Int, _ language: String?, _ title: String? = nil, _ codec: String = "subrip", forced: Bool = false, sdh: Bool = false, file: Bool = false) -> MediaStream {
            MediaStream(type: "Subtitle", index: index, codec: codec, language: language, title: title, isForced: forced, isHearingImpaired: sdh, isExternal: file)
        }
        func source(_ streams: [MediaStream], sound: Int? = nil, text: Int? = nil) -> MediaSource {
            MediaSource(id: "s", mediaStreams: streams, defaultAudioStreamIndex: sound, defaultSubtitleStreamIndex: text)
        }
        func start(_ rule: SeriesRule?, _ source: MediaSource) -> TrackSelection { TrackSelection(rule, in: source, userLanguage: nil, deviceLanguage: "de") }
        func german(_ role: TrackRole = .full) -> TrackChoice { TrackChoice(language: "de", role: role) }
        let anime = source([sound(1, "ger", standard: true), sound(2, "jpn"), text(3, "ger", "Vollständig", "ass"), text(4, "ger", "Signs & Songs", "ass", forced: true)], sound: 1)
        let picked = SeriesRule(audio: anime.choice(audio: 2), subtitle: anime.choice(subtitle: 3))
        let reordered = source([text(0, "eng", nil, "srt", file: true), sound(2, "jpn"), sound(3, "ger", standard: true), text(4, "ger", "Signs & Songs", "ass", forced: true),
                                text(5, "ger", "Vollständig", "ass")], sound: 3)
        precondition(start(picked, reordered) == TrackSelection(audio: 2, subtitle: 5), "\(start(picked, reordered))")
        // No rule, "Automatisch", off and a language that isn't there are four different things.
        let plainFile = source([sound(1, "ger"), text(2, "ger"), text(3, "eng")], sound: 1, text: 3)
        precondition(start(nil, plainFile).subtitle == 3 && start(SeriesRule(), plainFile).subtitle == 3 && start(SeriesRule(subtitle: .off), plainFile).subtitle == -1)
        precondition(start(SeriesRule(subtitle: TrackChoice(language: "fr")), plainFile) == TrackSelection(audio: 1, subtitle: 3, missingSubtitle: "fr"))
        precondition(start(SeriesRule(audio: TrackChoice(language: "ja")), plainFile) == TrackSelection(audio: 1, subtitle: 3, missingAudio: "ja"))
        // Signs before the full track; only signs: the normal logic. No forced track: nothing instead of everything.
        precondition(start(SeriesRule(subtitle: TrackChoice(language: "en")), source([text(2, "eng", "Signs"), text(3, "eng", "Full")])).subtitle == 3)
        precondition(start(SeriesRule(subtitle: TrackChoice(language: "en")), source([text(2, "eng", "Signs")])).subtitle == -1)
        precondition(start(SeriesRule(audio: german(), subtitle: german(.forced)), source([sound(1, "ger"), text(2, "ger")], sound: 1, text: 2)).subtitle == -1)
        precondition(start(SeriesRule(audio: german(), subtitle: german(.forced)), source([sound(1, "eng"), text(2, "ger")], sound: 1, text: 2)).subtitle == 2)
        precondition(start(SeriesRule(audio: TrackChoice(language: "en")), source([sound(1, "ger"), sound(2, "eng", "Commentary")], sound: 1)).audio == 1)
        // Forced subtitles picked and the sound is foreign: now everything needs translating, whether or not the sound was picked too.
        let foreign = source([sound(1, "eng", standard: true), text(2, "ger"), text(3, "eng")], sound: 1)
        for rule in [SeriesRule(subtitle: german(.forced)), SeriesRule(audio: german(), subtitle: german(.forced)), SeriesRule(subtitle: german(.signs))] {
            precondition(start(rule, foreign).subtitle == 2, "\(start(rule, foreign))")
        }
        precondition(start(SeriesRule(audio: TrackChoice(language: "en"), subtitle: german(.forced)), foreign) == TrackSelection(audio: 1, subtitle: -1))
        // Two tracks that nothing tells apart: the server's default decides, wherever it is asked.
        let twins = [text(2, "ger"), text(3, "ger")]
        precondition(german().match(in: twins)?.index == 2 && german().match(in: twins, preferred: 3)?.index == 3)
        precondition(start(SeriesRule(subtitle: german()), source(twins, text: 3)).subtitle == 3)
        // The marks in the file beat the title; the same title helps where nothing else fits.
        let english = SeriesRule(subtitle: TrackChoice(language: "en", title: "English"))
        precondition(start(english, source([text(2, "eng", "English", forced: true), text(3, "eng", "English SDH", sdh: true)])).subtitle == 3)
        precondition(start(english, source([text(2, "eng", "English", forced: true)])).subtitle == 2)
        // Two German tracks: the same title, then the same channels and codec. A single one leaves the next episode its best track.
        let pair = source([sound(1, "ger", "Surround", "dts", 6, standard: true), sound(2, "ger", "Stereo", "ac3")], sound: 1)
        precondition(start(SeriesRule(audio: pair.choice(audio: 2)), source([sound(1, "ger", "stereo", "ac3"), sound(2, "ger", "Surround", "dts", 6, standard: true)], sound: 2)).audio == 1)
        precondition(start(SeriesRule(audio: pair.choice(audio: 2)), source([sound(1, "ger", nil, "dts", 6, standard: true), sound(2, "ger", nil, "ac3")], sound: 1)).audio == 2)
        precondition(source([sound(1, "ger", nil, "ac3")]).choice(audio: 1) == german())
        // Languages that 2.5.1 took for "off", tracks without a language, Brazilian Portuguese, the second subtitles.
        let rare = source([sound(1, nil, "English"), sound(2, nil, "Japanese"), text(3, "vie"), text(4, nil)], sound: 1)
        precondition(start(SeriesRule(audio: rare.choice(audio: 2), subtitle: rare.choice(subtitle: 3)), rare) == TrackSelection(audio: 2, subtitle: 3))
        precondition(start(SeriesRule(subtitle: rare.choice(subtitle: 4)), rare).subtitle == 4 && rare.choice(subtitle: 9) == nil && rare.choice(audio: 3) == nil)
        precondition(rare.choice(subtitle: -1) == .off && rare.choice(subtitle: -3) == nil && rare.choice(audio: -1) == nil)
        precondition(start(SeriesRule(subtitle: TrackChoice(language: "pt-BR")), source([text(2, "por"), text(3, "pob", file: true)])).subtitle == 3)
        let both = SeriesRule(subtitle: TrackChoice(language: "ja"), secondSubtitle: german())
        precondition(both.secondIndex(in: source([text(2, "ger", nil, "pgssub"), text(3, "jpn"), text(4, "ger")]), besides: 3) == 4)
        precondition(both.secondIndex(in: source([text(2, "ger")]), besides: 2) == nil && picked.secondIndex(in: reordered, besides: nil) == nil)
        // The second one joins the first, and takes its place where that is missing.
        let pairRule = SeriesRule(subtitle: TrackChoice(language: "fr"), secondSubtitle: TrackChoice(language: "en"))
        precondition(start(pairRule, source([text(2, "fra"), text(3, "eng")])) == TrackSelection(subtitle: 2, second: 3))
        precondition(start(pairRule, plainFile) == TrackSelection(audio: 1, subtitle: 3, missingSubtitle: "fr"))
        precondition(start(SeriesRule(subtitle: german(.forced), secondSubtitle: german()), source([sound(1, "ger"), text(2, "ger")], sound: 1)).subtitle == 2)
        precondition(start(SeriesRule(subtitle: .off, secondSubtitle: german()), plainFile) == TrackSelection(audio: 1, subtitle: -1))
        // Stored form: "Automatisch" is an empty entry and ends the old shared rule; later versions may add roles and fields.
        let ruleJSON = #"{"audio":{"language":"ja","role":"full"},"speed":1.25,"subtitle":{"role":"off"}}"#
        let stored = SeriesRule(audio: TrackChoice(language: "ja"), subtitle: .off, speed: 1.25)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let written = try [stored, SeriesRule()].map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        precondition(written == [ruleJSON, "{}"], "\(written)")
        let later = try JSONDecoder().decode(SeriesRule.self, from: Data(#"{"audio":{"language":"de","role":"new","x":1},"subtitle":[1],"speed":"fast","y":{}}"#.utf8))
        precondition(later == SeriesRule(audio: german()))
        let memory = UserDefaults(suiteName: "jelly-core-checks")!
        defer { memory.removePersistentDomain(forName: "jelly-core-checks") }
        memory.set(Data(#"{"audioLanguage":"ja","subtitleLanguage":"de","subtitleForced":true}"#.utf8), forKey: "trackMemory.a")
        memory.set(Data(#"{"audioLanguage":"de","subtitleForced":false}"#.utf8), forKey: "trackMemory.b")
        let earlier = SeriesRule.shared(series: "a", account: "s/mia", defaults: memory)
        precondition(earlier == SeriesRule(audio: TrackChoice(language: "ja"), subtitle: german(.forced)) && SeriesRule.shared(series: "c", account: "s/mia", defaults: memory) == nil)
        precondition(SeriesRule.shared(series: "b", account: "s/mia", defaults: memory) == SeriesRule(audio: german(), subtitle: .off))
        memory.set(["s/mia"], forKey: SeriesRule.heirsKey)
        precondition(SeriesRule.shared(series: "a", account: "s/mia", defaults: memory) != nil && SeriesRule.shared(series: "a", account: "s/new", defaults: memory) == nil)
        // The prepared next episode: only for the same profile, server and version, for ten minutes, while its position is the same.
        func ahead(_ seconds: Double) -> BaseItem {
            var item = BaseItem(id: "e2", name: "Folge 2", type: "Episode")
            item.userData = UserItemData(playbackPositionTicks: Ticks.from(seconds: seconds))
            return item
        }
        let fetched = Date(timeIntervalSince1970: 1_800_000_000)
        let next = PreparedEpisode(key: .init(account: "s/mia", itemID: "e2"), item: ahead(0), info: .init(mediaSources: []), date: fetched)
        precondition(next.fits(.init(account: "s/mia", itemID: "e2"), shown: ahead(0), now: fetched.addingTimeInterval(60)))
        precondition(!next.fits(.init(account: "s/tom", itemID: "e2"), shown: ahead(0), now: fetched) && !next.fits(.init(account: "t/mia", itemID: "e2"), shown: ahead(0), now: fetched))
        precondition(!next.fits(.init(account: "s/mia", itemID: "e2", sourceID: "4k"), shown: ahead(0), now: fetched) && !next.fits(.init(account: "s/mia", itemID: "e3"), shown: ahead(0), now: fetched))
        precondition(!next.fits(.init(account: "s/mia", itemID: "e2"), shown: ahead(0), now: fetched.addingTimeInterval(601)) && !next.fits(.init(account: "s/mia", itemID: "e2"), shown: ahead(240), now: fetched))
    }

    static func checkContinue() async throws {
        func tile(_ id: String, _ type: String = "Movie", series: String? = nil, tmdb: Int? = nil, versions: [String] = [], played: String? = nil) -> BaseItem {
            var fields: [String: Any] = ["Id": id, "Name": id, "Type": series == nil ? type : "Episode", "MediaSources": versions.map { ["Id": $0] }]
            fields["SeriesId"] = series
            fields["ProviderIds"] = tmdb.map { ["Tmdb": "\($0)"] }
            fields["UserData"] = played.map { ["LastPlayedDate": $0] }
            return try! JSONDecoder.jellyfin.decode(BaseItem.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let film = tile("film", played: "2027-01-01T18:12:45.404761Z")
        precondition(film.lastPlayed.map { abs($0.timeIntervalSince1970 - 1_798_827_165.404761) < 0.001 } == true, "\(String(describing: film.lastPlayed))")
        let evening = JellyDate.parse("2027-01-01T20:00:00Z")!
        var removed = SyncDocument()
        removed.set(HiddenTitles.single(film), for: "film", at: evening)
        removed.set(HiddenTitles.series, for: "show", at: evening)
        let hidden = HiddenTitles(removed)
        let others = [tile("other", series: "else"), tile("another", tmdb: 603)]
        precondition(hidden.hides(film) && hidden.hides(tile("s1e4", series: "show")) && hidden.hides(tile("show", "Series")) && !others.contains { hidden.hides($0) })
        precondition(hidden.pausesSeries && hidden.isSeries("show") && !hidden.isSeries("film") && hidden.playedAgain([film]).isEmpty)
        // The player that was just closed reports once more, and the server closes one that was left open by itself; that doesn't count.
        precondition(hidden.playedAgain([tile("film", played: "2027-01-01T20:00:12.1234567Z"), tile("s1e3", series: "show", played: "2027-01-01T20:09:40Z")]).isEmpty)
        let back = hidden.playedAgain([tile("film", played: "2027-01-01T20:20:00.5Z"), tile("s2e1", series: "show", played: "2027-01-02T09:00:00Z")])
        precondition(back == ["film", "show"] && !hidden.hides(tile("s1e4", series: "show"), except: back))
        // A tile that can still be taken back is loaded as if nothing had happened to it.
        precondition(!hidden.without("film").hides(film) && hidden.without("film").pausesSeries && hidden.without("show").document.keys == ["film"])

        // A film with two versions. Jellyfin 12 shows the one played last, under its own id; the page has the film's, and both have its number.
        let version = tile("v2", tmdb: 603, played: "2027-01-01T19:00:00Z"), page = tile("v1", tmdb: 603, versions: ["v1", "v2"])
        var films = SyncDocument()
        films.set(HiddenTitles.single(version), for: version.id, at: evening)
        precondition(films["v2"] == .object(["tmdb": .number(603)]) && films.text.contains(#"{"tmdb":603}"#) && SyncDocument.read(films.text) == films)
        precondition(HiddenTitles(films).hides(page) && HiddenTitles(films).hides(tile("v1", tmdb: 603)) && !HiddenTitles(films).hides(tile("v3", tmdb: 604)))
        // The numbers of series and episodes are others, even where they are the same.
        precondition(!HiddenTitles(films).hides(tile("x", "Series", tmdb: 603)) && !HiddenTitles(films).hides(tile("y", series: "z", tmdb: 603)))
        precondition(HiddenTitles.single(tile("y", series: "z", tmdb: 603)) == .object([:]) && HiddenTitles.single(film) == .object([:]))
        precondition(HiddenTitles(films).playedAgain([tile("v1", tmdb: 603, played: "2027-01-01T20:30:00Z")]) == ["v2"], "the entry, not the version that was played")
        var played = films
        played.bringBack(page, at: evening)
        precondition(played.isEmpty && played.entries["v2"] != nil)
        // Without a number the page still knows the ids of its versions.
        films = SyncDocument()
        films.set(HiddenTitles.single(tile("v2")), for: "v2", at: evening)
        films.bringBack(tile("v1", versions: ["v1", "v2"]), at: evening)
        precondition(films.isEmpty)

        // Played: the episode is back, and its series with it. In the list each has a line of its own.
        let episode = tile("s1e4", series: "show")
        var list = removed
        list.set(HiddenTitles.single(episode), for: episode.id, at: evening)
        var shown = list
        shown.show(episode, at: evening)
        precondition(shown.keys.sorted() == ["film", "show"] && HiddenTitles(shown).hides(episode))
        shown.show(tile("show", "Series"), at: evening)
        precondition(shown.keys == ["film"])
        played = list
        played.bringBack(episode, at: evening)
        precondition(played.keys == ["film"])
        // Marked as watched: a film or an episode is done with, a series stays on pause, whether an episode, a season or all of it was marked. The
        // server dates that like playing, so the pause gets a new date.
        let night = evening.addingTimeInterval(7200)
        var season = tile("s1", "Season")
        season.seriesId = "show"
        for marked in [episode, tile("show", "Series"), season] {
            var watched = list
            watched.noteWatched(marked, at: night)
            precondition(watched["show"] == HiddenTitles.series && watched.changed("show") == night && (watched["s1e4"] == nil) == marked.isEpisode && watched["film"] != nil)
            precondition(HiddenTitles(watched).playedAgain([tile("s1e5", series: "show", played: "2027-01-01T22:00:01Z")]).isEmpty)
        }
        played = list
        played.noteWatched(film, at: night)
        precondition(played["film"] == nil && played.changed("show") == evening)

        // Two sizes, whatever the number of hidden titles; with nothing hidden, or no longer, the request is the one it always was.
        for count in [1, 2, 40, 400] {
            var some = SyncDocument()
            for number in 0..<count { some.set(.object([:]), for: "\(number)", at: evening) }
            precondition(ContinueRows.size(for: 16, hidden: HiddenTitles(some)) == 48 && ContinueRows.size(for: 1, hidden: HiddenTitles(some)) == 48)
            for number in 0..<count { some.remove("\(number)", at: evening) }
            precondition(ContinueRows.size(for: 16, hidden: HiddenTitles(some)) == 16 && ContinueRows.size(for: 6, hidden: HiddenTitles(some)) == 6)
        }
        // Both lie on disk under the same name, so the first picture of the next start doesn't depend on it. The second page has its own.
        func name(_ limit: Int, start: Int? = nil) -> String {
            let client = JellyfinClient(server: URL(string: "http://server:8096")!, deviceID: "test")
            var query = client.listQueryForTesting("mia").merging(["Limit": "\(limit)", "MediaTypes": "Video"]) { $1 }
            query["StartIndex"] = start.map(String.init)
            return ResponseCache.name(client.url("UserItems/Resume", query: query))
        }
        precondition(name(48) == name(16) && name(16).contains("&Limit=16&") && name(30) != name(16) && name(48, start: 48) != name(48))

        // First leave out, then count. Where the first page isn't enough there is one more, not two.
        let many = (0..<100).map { tile("m\($0)") }
        func part(_ start: Int, _ size: Int) -> JellyfinClient.Page { .init(items: Array(many.dropFirst(start).prefix(size)), isLast: start + size > many.count) }
        var asked: [Int] = []
        func row(from first: Int) async -> [BaseItem] {
            asked = []
            return await ContinueRows.filled(16, size: 48, from: part(0, 48), shows: { Int($0.id.dropFirst())! >= first }) { asked.append($0); return part($0, 48) }
        }
        var found = await row(from: 20)
        precondition(found.map(\.id) == (20..<36).map { "m\($0)" } && asked.isEmpty)
        found = await row(from: 40)
        precondition(found.map(\.id) == (40..<56).map { "m\($0)" } && asked == [48])
        found = await row(from: 90)
        precondition(found.map(\.id) == (90..<96).map { "m\($0)" } && asked == [48], "\(asked)")
        // A page that comes back short, a title that moved to the next page, no second page, no answer at all.
        let short = await ContinueRows.filled(16, size: 48, from: .init(items: [many[0]], isLast: true), shows: { _ in true }) { _ in fatalError("nothing behind it") }
        precondition(short.count == 1)
        let moved = await ContinueRows.filled(3, size: 2, from: .init(items: [many[0], many[1]], isLast: false), shows: { _ in true }) { _ in .init(items: [many[1], many[2]], isLast: true) }
        precondition(moved.map(\.id) == ["m0", "m1", "m2"])
        let alone = await ContinueRows.filled(3, size: 2, from: .init(items: [many[0], many[1]], isLast: false), shows: { _ in true }) { _ in throw JellyError.server(500) }
        precondition(alone.map(\.id) == ["m0", "m1"])
        let none = await ContinueRows.filled(3, size: 2, from: nil, shows: { _ in true }) { _ in throw JellyError.server(500) }
        precondition(none.isEmpty)
    }

    static func checkList() throws {
        func title(_ id: String, _ name: String, _ year: Int?, _ ids: [String: String] = [:], type: String = "Movie", origin: String? = nil) -> BaseItem {
            var item = BaseItem(id: id, name: name, type: type)
            (item.productionYear, item.providerIds, item.origin) = (year, ids, origin)
            return item
        }
        let wished = try JSONDecoder().decode(SeerrClient.Title.self, from: Data(#"{"id":603,"mediaType":"movie","title":"Matrix","releaseDate":"1999-03-31","posterPath":"/p.jpg","mediaInfo":{"status":5,"jellyfinMediaId":"abc"}}"#.utf8))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // "Meine Liste": one key from the library and from Jellyseerr; home videos go by their own number, episodes can't be kept.
        func id(_ number: Int) -> String { String(format: "%032x", number) }
        precondition(BookmarkKey.make(title(id(1), "Matrix", 1999, ["Tmdb": "603"])) == "movie-603" && BookmarkKey.make(wished) == "movie-603")
        precondition(BookmarkKey.make(title(id(2), "Serie", 2011, ["Tmdb": "603"], type: "Series")) == "tv-603")
        precondition(BookmarkKey.make(title(id(3), "Urlaub", 2020, type: "Video")) == "item-" + id(3))
        precondition(BookmarkKey.make(title(id(3), "Ohne Nummer", 2020, ["Tmdb": "0"])) == "item-" + id(3))
        for type in ["Episode", "Season", "BoxSet", "Playlist", "Trailer"] { precondition(BookmarkKey.make(title(id(4), "X", nil, type: type)) == nil, type) }
        // What Jellyseerr names has to fit in kind and number; a library without TMDB numbers is taken at its word.
        precondition(BookmarkKey.fits("movie-603", title(id(1), "Matrix", 1999, ["Tmdb": "603"])) && BookmarkKey.fits("tv-5", title(id(1), "S", nil, ["Tvdb": "9"], type: "Series")))
        precondition(!BookmarkKey.fits("movie-603", title(id(1), "Dune", 2021, ["Tmdb": "5"])) && !BookmarkKey.fits("movie-603", title(id(1), "S", nil, ["Tmdb": "603"], type: "Series")))
        // Unreadable numbers never reach the server: with nothing else in `Ids` it would answer with the whole library.
        precondition(JellyfinClient.usableIDs(["mock", "", id(1), "5FC439B7-2F0B-8813-3CBC-5C5957456657"]) == [id(1), "5fc439b72f0b88133cbc5c5957456657"])
        // An entry as it lies on the server. Fields of later versions are ignored.
        let kept = Bookmark(added: 1_800_000_000, name: "Matrix", year: 1999, item: id(1))
        let copy = try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(kept))
        precondition(copy == kept)
        let later = try JSONDecoder().decode(Bookmark.self, from: Data(#"{"added":1800000000,"name":"Matrix","later":true}"#.utf8))
        precondition(later.item == nil)
        // Years to look through: one of leeway; what was new or undated when it was kept may come later.
        precondition(kept.years(now: now) == 1998...2000)
        precondition(Bookmark(added: 1_800_000_000, name: "", year: 2027).years(now: now.addingTimeInterval(1096 * 86_400)) == 2026...2031)
        precondition(Bookmark(added: 1_800_000_000, name: "").years(now: now) == 2026...2028)

        // Jellyseerr's answers. 1: asked again after it was declined. 2: declined. 3: failed. 4: an older Jellyseerr, where a request stays
        // approved for good. 5: only in 4K. 6: season 2 is missing. 7: all asked for is there. 8: fetched once, deleted since. 10: complete, a 4K version on
        // its way. 11: a season in the middle of airing. 9: being loaded.
        let asked = try JSONDecoder().decode([SeerrClient.Request].self, from: Data(#"""
        [{"id":12,"status":1,"media":{"tmdbId":1,"mediaType":"movie","status":2}},
         {"id":11,"status":3,"media":{"tmdbId":1,"mediaType":"movie","status":2}},
         {"id":10,"status":3,"media":{"tmdbId":2,"mediaType":"movie","status":1}},
         {"id":9,"status":4,"media":{"tmdbId":3,"mediaType":"movie","status":1}},
         {"id":8,"status":2,"media":{"tmdbId":4,"mediaType":"movie","status":5,"jellyfinMediaId":"mock"}},
         {"id":7,"status":2,"is4k":true,"media":{"tmdbId":5,"mediaType":"movie","status":1,"status4k":3}},
         {"id":6,"status":2,"seasons":[{"seasonNumber":2,"status":2}],"media":{"tmdbId":6,"mediaType":"tv","status":4,"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":3}]}},
         {"id":5,"status":2,"seasons":[{"seasonNumber":1,"status":2}],"media":{"tmdbId":7,"mediaType":"tv","status":4,"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":1}]}},
         {"id":4,"status":5,"media":{"tmdbId":8,"mediaType":"movie","status":7}},
         {"id":3,"status":2,"is4k":true,"seasons":[{"seasonNumber":1,"status":2}],"media":{"tmdbId":10,"mediaType":"tv","status":5,"status4k":3,"seasons":[{"seasonNumber":1,"status":5,"status4k":3}]}},
         {"id":2,"status":2,"seasons":[{"seasonNumber":1,"status":2}],"media":{"tmdbId":11,"mediaType":"tv","status":4,"seasons":[{"seasonNumber":1,"status":4}]}},
         {"id":1,"status":2,"media":{"tmdbId":9,"mediaType":"movie","status":3,"downloadStatus":[{"size":10,"sizeLeft":5,"status":"downloading"}]}},
         {"id":0,"status":2}]
        """#.utf8))
        let wishes = WishState.all(asked)
        func state(_ key: String, _ item: BaseItem? = nil, was: Bool = false) -> String {
            let (state, note) = BookmarkState.of(item, wish: wishes[key], wasThere: was)
            return "\(state) \(note ?? "-")"
        }
        let film = title(id(1), "Film", 2020, ["Tmdb": "1"]), series = title(id(6), "Serie", 2020, ["Tmdb": "6"], type: "Series")
        precondition(state("movie-1") == "requested Wartet auf Freigabe" && state("movie-1", film) == "playable -")
        precondition(state("movie-2") == "noted Wunsch abgelehnt" && state("movie-3") == "noted Wunsch fehlgeschlagen")
        precondition(state("movie-4") == "requested Noch nicht in deiner Mediathek" && state("movie-4", was: true) == "noted Nicht mehr in deiner Mediathek")
        precondition(state("movie-5") == "requested Wartet auf Download")
        precondition(state("tv-6", series) == "partial Fehlt noch: S2" && state("tv-6") == "requested Wartet auf Download", state("tv-6", series))
        precondition(state("tv-7", series) == "playable -" && state("tv-10", series) == "playable -" && state("tv-11", series) == "partial Weitere Folgen kommen noch")
        precondition(state("movie-8") == "noted -" && state("movie-8", was: true) == "noted Nicht mehr in deiner Mediathek")
        precondition(state("movie-9") == "requested Lädt · 50 %" && state("movie-77") == "noted -", state("movie-9"))

        // The page: groups in order, the newest first in each; a title kept twice shows once; what nobody can read stays away.
        func account(_ profile: String, _ origin: String?, _ entries: [String: Bookmark], _ items: [BaseItem], asked: [String]? = nil) -> ListCard.Account {
            ListCard.Account(profile: profile, origin: origin, bookmarks: Bookmarks(entries), items: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }),
                             asked: Set(asked ?? items.map(\.id)), wishes: origin == nil ? wishes : [:])
        }
        let mine = account("me", nil, [
            "movie-1": Bookmark(added: 100, name: "Film", item: id(1)), "item-" + id(1): Bookmark(added: 50, name: "Film", item: id(1)),
            "tv-6": Bookmark(added: 200, name: "Serie", item: id(6)), "movie-9": Bookmark(added: 300, name: "Unterwegs", year: 2027, poster: "/p.jpg"),
            "movie-77": Bookmark(added: 500, name: "Später"), "movie-88": Bookmark(added: 400, name: "Weg", item: id(88)), "???": Bookmark(added: 600, name: "?")
        ], [film, series], asked: [id(1), id(6), id(88)])
        let cards = ListCard.all([mine], onlyLibrary: false)
        precondition(cards.map(\.title) == ["Film", "Serie", "Unterwegs", "Später", "Weg"], "\(cards.map(\.title))")
        precondition(cards.map(\.state) == [.playable, .partial, .requested, .noted, .noted] && cards[0].sources.count == 2 && cards[4].isGone && !cards[3].isGone)
        precondition(Set(cards.map(\.id)).count == cards.count)
        // A kids profile only sees what came through its library.
        precondition(ListCard.all([mine], onlyLibrary: true).map(\.title) == ["Film", "Serie"])
        // Kept on two servers: once, and both bookmarks behind it. A wish whose film lies on the other server is that film.
        let here = account("me", nil, ["movie-1": Bookmark(added: 100, name: "Film", item: id(1)), "movie-55": Bookmark(added: 20, name: "Wunsch")], [film])
        let there = account("f", "f", ["movie-1": Bookmark(added: 900, name: "Film", item: id(11)), "movie-55": Bookmark(added: 10, name: "Nur dort", item: id(15)),
                                       "movie-56": Bookmark(added: 5, name: "Fremder Wunsch")],
                            [title(id(11), "The Film", 2020, ["Tmdb": "1"], origin: "f"), title(id(15), "Nur dort", 2019, ["Tmdb": "55"], origin: "f")])
        let both = ListCard.all([here, there], onlyLibrary: false)
        precondition(both.map(\.title) == ["Film", "Nur dort"], "\(both.map(\.title))")
        precondition(both.allSatisfy { $0.state == .playable && $0.sources.map(\.profile) == ["me", "f"] })
        // Just arrived from another device: shown by its name until the server has answered, but not to a child.
        let unknown = account("me", nil, ["tv-60": Bookmark(added: 1, name: "Serie", year: 2020, item: id(60))], [], asked: [])
        precondition(ListCard.all([unknown], onlyLibrary: false).map(\.state) == [.playable] && ListCard.all([unknown], onlyLibrary: true).isEmpty)
        // A wish that arrived is known by its number in the library from then on, on its page too.
        let arrived = Bookmarks(["movie-9": Bookmark(added: 1, name: "Neu")], found: ["movie-9": id(9), "movie-10": id(10)])
        precondition(arrived.allIDs == [id(9)] && arrived.keys(id: id(9), key: nil) == ["movie-9"] && arrived.found.count == 1)
        // What was watched comes last: within its group on the page, behind everything in the row.
        var seen = film
        seen.userData = UserItemData(played: true)
        let page = ListCard.all([account("me", nil, ["movie-1": Bookmark(added: 9, name: "Film", item: id(1)), "movie-77": Bookmark(added: 1, name: "Später")], [seen])], onlyLibrary: false)
        precondition(page.map(\.title) == ["Film", "Später"] && ListCard.row(page).map(\.title) == ["Später", "Film"])
        // On screen nothing comes, goes or moves while the page is open: a wish that arrives turns into the film in its place, and what was taken off stays.
        let film9 = title(id(9), "Neu", 2027, ["Tmdb": "9"])
        func list(_ entries: [String: Bookmark], _ items: [BaseItem] = [], found: [String: String] = [:]) -> [ListCard] {
            ListCard.all([ListCard.Account(profile: "me", origin: nil, bookmarks: Bookmarks(entries, found: found), items: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }),
                                           asked: Set(items.map(\.id)), wishes: wishes)], onlyLibrary: false)
        }
        let before = list(["movie-9": Bookmark(added: 5, name: "Neu"), "movie-77": Bookmark(added: 9, name: "Später")])
        let after = list(["movie-9": Bookmark(added: 5, name: "Neu"), "movie-78": Bookmark(added: 99, name: "Dazu")], [film9], found: ["movie-9": id(9)])
        let shown = ListCard.updated(before, with: after)
        precondition(shown.map(\.id) == before.map(\.id) && shown.map(\.group) == [.requested, .noted] && shown[0].content == .library(film9))
        precondition(after.map(\.group) == [.playable, .noted] && after.map(\.title) == ["Neu", "Dazu"])
    }

    static func checkSpeed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // What a title begins with, one step up or down, when it is over.
        precondition(PlaybackSpeed.allCases.map(\.rawValue) == [0.75, 1, 1.25, 1.5, 1.75, 2])
        precondition(PlaybackSpeed.normal.stepped(1) == .quick && PlaybackSpeed.double.stepped(1) == .double && PlaybackSpeed.slow.stepped(-1) == .slow)
        precondition(PlaybackSpeed.atStart(together: false, chosen: nil, remembered: nil) == .normal)
        precondition(PlaybackSpeed.atStart(together: false, chosen: nil, remembered: .quicker) == .quicker)
        precondition(PlaybackSpeed.atStart(together: false, chosen: .normal, remembered: .quicker) == .normal, "the latest choice counts")
        precondition(PlaybackSpeed.atStart(together: true, chosen: .double, remembered: .quicker) == .normal, "a group runs at normal speed")
        precondition(PlaybackSpeed.quicker.end(of: 90, from: now) == now.addingTimeInterval(60) && PlaybackSpeed.slow.end(of: -5, from: now) == now)
        // A film that doesn't reach its speed: two stretches of eight seconds decide, one hiccup doesn't.
        func behind(_ speed: PlaybackSpeed, _ pace: (Int) -> Double) -> Int? {
            var watch = PaceGuard(), film = 0.0
            return (0..<60).first { second in
                defer { film += pace(second) }
                return watch.isBehind(position: film, speed: speed, at: now.addingTimeInterval(Double(second)))
            }
        }
        precondition(behind(.double) { _ in 2 } == nil && behind(.quick) { _ in 1.25 } == nil)
        precondition(behind(.double) { _ in 1.4 } == 16 && behind(.quick) { _ in 1 } == 16)
        precondition(behind(.quicker) { (20..<23).contains($0) ? 0 : 1.5 } == nil)
        precondition(PlaybackSpeed(pace: 1.56) == .quicker && PlaybackSpeed(pace: 0.97) == .normal && PlaybackSpeed(pace: 3) == nil && PlaybackSpeed(pace: 0.4) == nil)
        // The remote learns the speed from the player's own reports and ignores what the server counts on by itself.
        var faster = RemoteTimeline()
        func poll(_ second: Double, _ film: Double, checkIn: Double, paused: Bool = false) {
            faster.report(itemID: "a", position: film, paused: paused, checkIn: now.addingTimeInterval(checkIn), at: now.addingTimeInterval(second))
        }
        func shown(_ second: Double) -> Double { faster.position(at: now.addingTimeInterval(second), duration: 5000) }
        for second in 0...40 {
            let last = second / 10 * 10
            poll(Double(second), Double(last) * 1.5 + Double(second - last), checkIn: Double(last))
        }
        precondition(faster.speed == .quicker && abs(shown(47) - 70.5) < 1, "\(shown(47))")
        poll(50, 75, checkIn: 50, paused: true)
        precondition(faster.paused && shown(60) == 75)
        // A command the other device never got is taken back after five seconds, also without a new report.
        faster.setPaused(false, at: now.addingTimeInterval(60))
        poll(61, 75, checkIn: 50, paused: true)
        precondition(!faster.paused)
        poll(66, 75, checkIn: 50, paused: true)
        precondition(faster.paused && shown(70) == 75)
        // A jump that looks like double speed once changes nothing.
        var jumped = RemoteTimeline()
        for (second, film) in [(0.0, 0.0), (10, 10), (20, 30), (30, 40), (40, 50)] {
            jumped.report(itemID: "a", position: film, paused: false, checkIn: now.addingTimeInterval(second), at: now.addingTimeInterval(second + 0.5))
        }
        precondition(jumped.speed == .normal)
    }
}
