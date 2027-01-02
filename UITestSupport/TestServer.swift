import XCTest

/// The Jellyfin from Scripts/test-server.py. The tests put it into a known state and ask it afterwards what the app reported.
enum TestServer {
    static let address = "http://127.0.0.1:18099"
    private static var token = "", user = ""

    @discardableResult
    private static func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) throws -> Any? {
        var request = URLRequest(url: URL(string: address + path)!, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(#"MediaBrowser Client="Tests", Device="Tests", DeviceId="tests", Version="1""# + (token.isEmpty ? "" : #", Token="\#(token)""#),
                         forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        var result: Result<Data, Error> = .failure(URLError(.timedOut))
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            result = (200..<300).contains(status) ? .success(data ?? Data()) : .failure(error ?? URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "\(method) \(path): \(status)"]))
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 25)
        let data = try result.get()
        return data.isEmpty ? nil : try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    /// Nothing watched, nothing begun, no favourites.
    static func reset() throws {
        if token.isEmpty {
            let answer = try call("POST", "/Users/AuthenticateByName", ["Username": "demo", "Pw": "demo"]) as? [String: Any]
            token = try XCTUnwrap(answer?["AccessToken"] as? String)
            user = try XCTUnwrap((answer?["User"] as? [String: Any])?["Id"] as? String)
        }
        for item in try items() {
            let id = try XCTUnwrap(item["Id"] as? String)
            try call("DELETE", "/UserPlayedItems/\(id)?userId=\(user)")
            try call("DELETE", "/UserFavoriteItems/\(id)?userId=\(user)")
        }
    }

    private static func items() throws -> [[String: Any]] {
        let answer = try call("GET", "/Items?userId=\(user)&recursive=true&includeItemTypes=Movie,Episode,Series&enableUserData=true") as? [String: Any]
        return try XCTUnwrap(answer?["Items"] as? [[String: Any]])
    }

    static func id(_ name: String) throws -> String {
        try XCTUnwrap(items().first { $0["Name"] as? String == name }?["Id"] as? String, "\(name) fehlt auf dem Testserver")
    }

    private static func state(_ name: String) throws -> [String: Any] {
        try items().first { $0["Name"] as? String == name }?["UserData"] as? [String: Any] ?? [:]
    }

    static func isWatched(_ name: String) throws -> Bool { try state(name)["Played"] as? Bool ?? false }
    static func isFavorite(_ name: String) throws -> Bool { try state(name)["IsFavorite"] as? Bool ?? false }
    /// Where the title goes on, in seconds.
    static func position(_ name: String) throws -> Double { (try state(name)["PlaybackPositionTicks"] as? Double ?? 0) / 10_000_000 }

    /// Begins a title, as if watched up to here on another device.
    static func begin(_ name: String, at seconds: Int) throws {
        try call("POST", "/UserItems/\(id(name))/UserData?userId=\(user)", ["PlaybackPositionTicks": seconds * 10_000_000, "Played": false])
    }
}

/// What both apps' click tests share: a signed-in app in German and looking for things by the words on screen.
class JellyUITestCase: XCTestCase {
    let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        try TestServer.reset()
    }

    /// The access is fixed, so the offer never comes up; JELLY_REPORT lets the simulator report positions to the server.
    func launch(signedIn: Bool = true, _ extra: [String: String] = [:]) {
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment = ["JELLY_ACCESS": "active", "JELLY_REPORT": "1"]
        if signedIn {
            app.launchEnvironment.merge(["JELLY_SERVER": TestServer.address, "JELLY_USER": "demo", "JELLY_PASSWORD": "demo", "JELLY_KIDS": "off"]) { $1 }
        } else {
            app.launchEnvironment["JELLY_SIGN_OUT"] = "1"
        }
        app.launchEnvironment.merge(extra) { $1 }
        app.launch()
    }

    /// The first element whose label contains the text.
    func element(_ text: String, _ type: XCUIElement.ElementType = .any) -> XCUIElement {
        app.descendants(matching: type).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    @discardableResult
    func expect(_ element: XCUIElement, _ what: String, within seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), "Nicht zu sehen: \(what)", file: file, line: line)
        return element
    }

    @discardableResult
    func expect(_ text: String, within seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        expect(element(text), text, within: seconds, file: file, line: line)
    }

    /// Asks again until it is true: the app reports to the server a moment later.
    func eventually(_ what: String, within seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line, _ check: () throws -> Bool) rethrows {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try check() { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("Nicht eingetreten: \(what)", file: file, line: line)
    }
}
