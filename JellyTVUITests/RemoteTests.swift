import XCTest

/// The most important ways through the Apple TV app with the remote, against the server from Scripts/test-server.py.
final class RemoteTests: JellyUITestCase {
    private let remote = XCUIRemote.shared

    func testEveryTabOpens() {
        launch()
        for (name, content) in [("Filme", "Nordlicht"), ("Serien", "Leuchtturm"), ("Erkunden", "Jellyseerr"), ("Suche", "Suche"), ("Einstellungen", "Wiedergabe")] {
            tab(name)
            expect(content)
            XCTAssertTrue(hasFocus, "\(name): nichts im Fokus")
        }
    }

    func testOpenFilmPlayPauseSkipAndBack() throws {
        launch()
        tab("Filme")
        expect("Nordlicht")
        remote.press(.down)
        focus("Nordlicht")
        remote.press(.select)
        expect(app.buttons["Abspielen"], "Abspielen")
        focus("Abspielen")
        remote.press(.select)
        Thread.sleep(forTimeInterval: 15)
        remote.press(.right); remote.press(.right); remote.press(.right)
        Thread.sleep(forTimeInterval: 4)
        remote.press(.playPause)
        expect("Endet um")
        let paused = clock
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(clock, paused, "Läuft trotz Pause weiter")
        remote.press(.menu)
        expect(app.buttons["Fortsetzen"], "Fortsetzen")
        XCTAssertTrue(hasFocus, "Nach dem Film nichts im Fokus")
        try eventually("Stelle auf dem Server") { try TestServer.position("Nordlicht") > 30 }
    }

    func testPlayerPanelOpensAndCloses() throws {
        launch(["JELLY_PLAY": try TestServer.id("Nordlicht")])
        Thread.sleep(forTimeInterval: 20)
        remote.press(.down)
        expect("Englisch")
        XCTAssertTrue(hasFocus, "Im Menü des Players nichts im Fokus")
        remote.press(.menu)
        remote.press(.playPause)
        expect("Endet um")
    }

    /// The end of an episode leads to the next one by itself.
    func testNextEpisodeFollows() throws {
        launch(["JELLY_PLAY": try TestServer.id("Ankunft"), "JELLY_FROM_END": "15"])
        try eventually("erste Folge gesehen", within: 90) { try TestServer.isWatched("Ankunft") }
        try eventually("zweite Folge läuft", within: 60) {
            Thread.sleep(forTimeInterval: 8)
            remote.press(.playPause)
            return element("Nebel").exists
        }
    }

    func testSettingsPageAndBack() {
        launch(["JELLY_TAB": "4"])
        expect("Wiedergabe")
        focus("Wiedergabe")
        remote.press(.select)
        expect("Nächste Folge automatisch abspielen")
        remote.press(.menu)
        expect("Bibliothek")
        XCTAssertTrue(hasFocus, "Nach dem Zurück nichts im Fokus")
    }

    func testKidsProfileHidesAndLocks() {
        launch(["JELLY_KIDS": "FSK-6:1234", "JELLY_TAB": "1"])
        expect("Nordlicht")
        XCTAssertFalse(element("Sturmnacht").waitForExistence(timeout: 3), "Film ab 16 im Kinderprofil")
        tab("Einstellungen")
        expect("PIN der Eltern")
    }

    // MARK: Helpers

    private var focused: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch }
    private var hasFocus: Bool { focused.waitForExistence(timeout: 5) }

    /// The time the player shows, e.g. 0:42.
    private var clock: String {
        app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+:[0-9:]+")).firstMatch.label
    }

    /// Goes up to the tab bar and along it.
    private func tab(_ name: String) {
        let target = expect(app.tabBars.buttons[name], name, within: 60)
        for _ in 0..<8 where !app.tabBars.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists { remote.press(.up) }
        move(to: target, name)
    }

    private func focus(_ text: String) { move(to: expect(element(text, .button), text), text) }

    /// Steps towards the element until it has the focus.
    private func move(to target: XCUIElement, _ name: String) {
        for _ in 0..<15 {
            if target.hasFocus { return }
            let from = focused.frame, to = target.frame
            if to.minY >= from.maxY { remote.press(.down) } else if to.maxY <= from.minY { remote.press(.up) }
            else { remote.press(to.midX > from.midX ? .right : .left) }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("\(name) ist mit der Fernbedienung nicht zu erreichen")
    }
}
