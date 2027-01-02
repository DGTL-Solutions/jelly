import XCTest

/// The most important ways through the iPhone app, clicked against the server from Scripts/test-server.py.
final class ClickTests: JellyUITestCase {
    // MARK: Signing in

    func testWrongAndRightPassword() {
        launch(signedIn: false)
        let address = expect(app.textFields.firstMatch, "Feld für die Server-Adresse")
        address.tap()
        address.typeText(TestServer.address + "\n")
        let name = app.textFields["Benutzername"]
        if !name.waitForExistence(timeout: 20) { expect(app.buttons["Anderer Benutzer"], "Anderer Benutzer").tap() }
        expect(name, "Benutzername").tap()
        name.typeText("demo\n")
        let password = app.secureTextFields.firstMatch
        password.typeText("falsch\n")
        expect("Passwort", within: 15)
        XCTAssertFalse(app.tabBars.firstMatch.exists, "Mit falschem Passwort angemeldet")
        password.tap()
        password.typeText("demo\n")
        openedHome()
    }

    func testUnreachableServerSaysSo() {
        launch(signedIn: false)
        let address = expect(app.textFields.firstMatch, "Feld für die Server-Adresse")
        address.tap()
        address.typeText("http://127.0.0.1:18090\n")
        expect(app.buttons["Verbinden"], "Verbinden nach dem Fehler", within: 60)
        XCTAssertFalse(app.textFields["Benutzername"].exists)
    }

    // MARK: Finding

    func testEveryTabOpens() {
        launch()
        openedHome()
        tab("Filme")
        expect("Nordlicht"); expect("Sturmnacht")
        tab("Serien")
        expect("Leuchtturm")
        tab("Erkunden")
        expect("Jellyseerr")
        tab("Suche")
        expect(app.searchFields.firstMatch, "Suchfeld")
        tab("Start")
        expect("Neu in")
    }

    func testSearchFindsFilmAndSeries() {
        launch(["JELLY_TAB": "search"])
        let field = expect(app.searchFields.firstMatch, "Suchfeld")
        field.tap()
        field.typeText("Sturm")
        expect(element("Sturmnacht", .button), "Sturmnacht in der Suche").tap()
        expect(app.buttons["Abspielen"], "Seite des Films")
    }

    func testContinueWatchingOnHome() throws {
        try TestServer.begin("Nordlicht", at: 200)
        launch()
        openedHome()
        expect("Weiterschauen")
        open("Nordlicht")
        expect(app.buttons["Fortsetzen"], "Fortsetzen")
        expect(app.buttons["Von vorn"], "Von vorn")
    }

    // MARK: Page of a title

    func testWatchedFavoriteAndMyList() throws {
        launch()
        openedHome()
        open("Nordlicht")
        expect(app.buttons["Als gesehen markieren"], "Als gesehen markieren").tap()
        expect(app.buttons["Als ungesehen markieren"], "Als ungesehen markieren")
        try eventually("gesehen auf dem Server") { try TestServer.isWatched("Nordlicht") }
        app.buttons["Zu Favoriten"].tap()
        try eventually("Favorit auf dem Server") { try TestServer.isFavorite("Nordlicht") }
        app.buttons["Merken"].tap()
        expect(app.buttons["Aus meiner Liste entfernen"], "Aus meiner Liste entfernen").tap()
        expect(app.buttons["Merken"], "Merken")
    }

    // MARK: Player

    func testPlayPauseSkipAndResume() throws {
        launch()
        openedHome()
        open("Nordlicht")
        expect(app.buttons["Abspielen"], "Abspielen").tap()
        plays()
        control("Pause").tap()
        let before = position
        expect(app.buttons["10 Sekunden vor"], "10 Sekunden vor").tap()
        app.buttons["10 Sekunden vor"].tap()
        eventually("20 Sekunden weiter") { (15...30).contains(position - before) }
        control("Abspielen").tap()
        let resumed = position
        eventually("läuft weiter") { position > resumed + 1 }
        Thread.sleep(forTimeInterval: 15)
        control("Schließen").tap()
        try eventually("Stelle auf dem Server") { try TestServer.position("Nordlicht") > 20 }
        expect(app.buttons["Fortsetzen"], "Fortsetzen")
    }

    func testSubtitlesAudioAndSpeed() throws {
        launch(["JELLY_PLAY": try TestServer.id("Nordlicht")])
        plays()
        control("Untertitel").tap()
        expect(element("Englisch", .button), "englische Untertitel").tap()
        expect(app.buttons["Audio"], "Audio").tap()
        expect(element("Englisch", .button), "englischer Ton").tap()
        app.buttons["Schließen"].firstMatch.tap()
        control("Geschwindigkeit").tap()
        expect(element("1,5", .button), "1,5-fach").tap()
        closePanel()
        let start = position, clock = Date()
        Thread.sleep(forTimeInterval: 10)
        let pace = (position - start) / Date().timeIntervalSince(clock)
        XCTAssertGreaterThan(pace, 1.1, "Läuft nicht schneller")
    }

    func testNextEpisode() throws {
        launch(["JELLY_PLAY": try TestServer.id("Ankunft")])
        plays()
        control("Nächste Folge").tap()
        expect("Nebel")
        plays()
        control("Vorherige Folge").tap()
        expect("Ankunft")
    }

    /// A film to its end: the player closes and the server knows it was watched.
    func testFilmRunsToItsEnd() throws {
        launch(["JELLY_PLAY": try TestServer.id("Kurzfilm"), "JELLY_FROM_END": "12"])
        try eventually("gesehen auf dem Server", within: 90) { try TestServer.isWatched("Kurzfilm") }
        openedHome()
    }

    // MARK: Downloads

    func testDownloadPlaysAndIsRemoved() {
        launch()
        openedHome()
        open("Kurzfilm")
        expect(app.buttons["Herunterladen"], "Herunterladen").tap()
        expect(element("Original", .button), "Original").tap()
        expect(app.buttons["Heruntergeladen"], "Heruntergeladen", within: 90)
        app.navigationBars.buttons.firstMatch.tap()
        expect(app.buttons["Downloads"].firstMatch, "Downloads").tap()
        let row = expect(element("Kurzfilm", .button), "Kurzfilm in den Downloads")
        row.swipeLeft()
        expect(app.buttons["Löschen"], "Löschen").tap()
        expect("Noch keine Downloads")
    }

    // MARK: Settings and the kids profile

    func testEverySettingsPageOpens() {
        launch(["JELLY_TAB": "settings"])
        for page in ["Wiedergabe", "Untertitel", "Bibliothek", "Downloads", "Mitteilungen", "Jellyseerr", "Jahresabo", "Info"] {
            let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", page)).firstMatch
            if !row.waitForExistence(timeout: 10) { app.swipeUp() }
            expect(row, page).tap()
            expect(app.navigationBars["Einstellungen"].buttons.firstMatch.exists ? app.navigationBars.firstMatch : app.navigationBars[page], "Seite \(page)")
            app.navigationBars.buttons.firstMatch.tap()
            expect(app.navigationBars["Einstellungen"], "zurück in den Einstellungen")
        }
    }

    func testKidsProfileHidesAndLocks() {
        launch(["JELLY_KIDS": "FSK-6:1234"])
        openedHome()
        tab("Filme")
        expect("Nordlicht")
        XCTAssertFalse(element("Sturmnacht").waitForExistence(timeout: 3), "Film ab 16 im Kinderprofil")
        XCTAssertFalse(app.tabBars.buttons["Erkunden"].exists, "Erkunden im Kinderprofil")
        tab("Start")
        expect(app.buttons["Einstellungen"].firstMatch, "Einstellungen").tap()
        expect("PIN der Eltern")
        "1234".forEach { app.buttons[String($0)].firstMatch.tap() }
        expect("Wiedergabe")
    }

    // MARK: Helpers

    private func openedHome() { expect(app.tabBars.buttons["Filme"], "Startseite", within: 60) }
    private func tab(_ name: String) { expect(app.tabBars.buttons[name], name).tap() }

    private func open(_ film: String) {
        tab("Filme")
        expect(element(film, .button), film).tap()
        expect(app.buttons["Herunterladen"].firstMatch, "Seite von \(film)")
    }

    /// Seconds into the film, as the time bar says it.
    private var position: Double {
        showControls()
        let bar = app.descendants(matching: .any)["Wiedergabeposition"].firstMatch
        let clock = (bar.value as? String)?.components(separatedBy: " / ").first ?? ""
        return clock.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    private func plays() {
        expect(app.descendants(matching: .any)["Wiedergabeposition"].firstMatch, "Player", within: 60)
        let start = position
        eventually("Film läuft", within: 40) { position > start + 1 }
    }

    /// The controls hide after a few seconds; a tap beside the buttons brings them back.
    private func showControls() {
        guard !app.buttons["Schließen"].exists else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        _ = app.buttons["Schließen"].waitForExistence(timeout: 3)
    }

    private func control(_ name: String) -> XCUIElement {
        showControls()
        return expect(app.buttons[name].firstMatch, name, within: 10)
    }

    private func closePanel() {
        app.buttons["Schließen"].firstMatch.tap()
    }
}
