import XCTest

/// Goes through the app against YouTube Music itself, taking a picture of each screen.
final class AeriUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { continueAfterFailure = true }

    private func picture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func seconds(_ e: XCUIElement) -> Int {
        let p = (e.value as? String ?? "").split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? p[0] * 60 + p[1] : 0
    }

    private func wait(_ limit: Double, until: () -> Bool) -> Bool {
        let end = Date.now.addingTimeInterval(limit)
        while Date.now < end { if until() { return true }; usleep(300_000) }
        return until()
    }

    private func search(_ words: String) throws -> XCUIElement {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(words + "\n")
        let track = app.buttons["track"].firstMatch
        if !track.waitForExistence(timeout: 30) {
            picture("x-search")
            if app.buttons["Try again"].exists { app.buttons["Try again"].tap() }
            try XCTSkipUnless(track.waitForExistence(timeout: 30), "YouTube Music didn't answer this machine")
        }
        return track
    }

    /// Playing, going on to the next song, seeking, pausing, downloading and playing what's
    /// downloaded, with audio from UITests/server.py.
    func testPlayback() throws {
        app.launchEnvironment["AERI_TEST_AUDIO"] = "http://127.0.0.1:8765"
        app.launch()
        app.tabBars.buttons["Search"].tap()
        let track = try search("hozier")
        track.tap()
        let mini = app.buttons["mini-player"]
        XCTAssertTrue(mini.waitForExistence(timeout: 10))
        mini.tap()
        let position = app.descendants(matching: .any)["position"].firstMatch
        let title = app.staticTexts["now-title"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        let first = title.label
        XCTAssertTrue(wait(30) { seconds(position) >= 3 }, "A stream plays")
        picture("p1-playing")
        XCTAssertTrue(wait(40) { title.label != first }, "The next song follows by itself")
        XCTAssertTrue(wait(15) { (2...30).contains(seconds(position)) }, "and plays")
        let second = title.label

        position.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.25)).tap()
        XCTAssertTrue(wait(10) { seconds(position) >= 22 }, "Seeking works")
        app.buttons["play-pause"].firstMatch.tap()
        sleep(1)
        let at = seconds(position)
        sleep(3)
        XCTAssertEqual(seconds(position), at, "Pausing holds it")
        app.buttons["Next"].firstMatch.tap()
        XCTAssertTrue(wait(20) { title.label != second && seconds(position) >= 2 }, "Skipping plays the next")
        picture("p2-skipped")

        app.buttons["close-player"].firstMatch.tap()
        sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'More for'")).firstMatch.tap()
        sleep(1)
        picture("p2b-menu")
        app.buttons["Download"].firstMatch.tap()
        app.tabBars.buttons["Library"].tap()
        app.staticTexts["Downloads"].firstMatch.tap()
        XCTAssertTrue(track.waitForExistence(timeout: 20), "The download is listed")
        let kept = track.label
        picture("p3-downloads")
        app.terminate()

        // A new launch, with no server to stream from: only the file can play.
        app.launchEnvironment["AERI_TEST_AUDIO"] = "http://127.0.0.1:1"
        app.launch()
        app.tabBars.buttons["Library"].tap()
        app.staticTexts["Downloads"].firstMatch.tap()
        XCTAssertTrue(track.waitForExistence(timeout: 20), "It's still there after a restart")
        XCTAssertEqual(track.label, kept)
        track.tap()
        mini.tap()
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        XCTAssertTrue(wait(20) { (3...25).contains(seconds(position)) }, "The downloaded song plays")
        picture("p4-offline")
    }

    /// Tapping Search while on it opens the keyboard: at first, over results, and from a page.
    func testSearchAgain() throws {
        app.launchEnvironment["AERI_TEST_AUDIO"] = "http://127.0.0.1:8765"
        app.launch()
        let icon = app.tabBars.buttons["Search"]
        icon.tap()
        sleep(2)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "The first tap only shows the page")
        icon.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "The second opens the keyboard")
        picture("s1-again")
        app.typeText("hozier\n")
        try XCTSkipUnless(app.buttons["track"].firstMatch.waitForExistence(timeout: 40), "YouTube Music didn't answer this machine")
        sleep(1)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        icon.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "Over results too")
        picture("s2-results")
        app.typeText("daft punk\n")
        XCTAssertTrue(app.staticTexts["Daft Punk"].firstMatch.waitForExistence(timeout: 40), "Typing replaces the old search")
        app.staticTexts["Daft Punk"].firstMatch.tap()
        sleep(4)
        icon.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "And from a page opened there")
        picture("s3-page")
    }

    /// Lyrics, themes, Google's sign-in page, and the library with a made-up account.
    func testAccountAndLook() throws {
        app.launchEnvironment["AERI_TEST_AUDIO"] = "http://127.0.0.1:8765"
        app.launch()
        app.tabBars.buttons["Search"].tap()
        let track = try search("hozier take me to church")
        track.tap()
        app.buttons["mini-player"].tap()
        app.buttons["lyrics"].firstMatch.tap()
        sleep(9)
        picture("l1-lyrics")
        app.buttons["close-player"].firstMatch.tap()
        sleep(1)

        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["Sign in with Google"].waitForExistence(timeout: 10), "Signed out, it offers to sign in")
        picture("a1-library-signed-out")
        app.buttons["Sign in with Google"].tap()
        XCTAssertTrue(app.webViews.textFields.firstMatch.waitForExistence(timeout: 40), "Google's page asks for the address")
        sleep(2)
        picture("a2-google")
        app.buttons["Cancel"].tap()
        app.buttons["Settings"].tap()
        sleep(1)
        picture("a3-settings")
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Theme'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Apple Music"].waitForExistence(timeout: 10), "The themes are there")
        sleep(2)
        picture("t1-themes")
        app.buttons["Apple Music"].tap()
        app.buttons["mini-player"].tap()
        sleep(3)
        picture("t2-apple-music")
        app.terminate()

        app.launchEnvironment["AERI_TEST_ACCOUNT"] = "1"
        app.launch()
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["Liked Music"].waitForExistence(timeout: 10))
        sleep(8)
        picture("a4-library")
        app.buttons["Artists"].tap()
        sleep(3)
        picture("a5-artists")
    }

    func testListening() throws {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["card"].firstMatch.waitForExistence(timeout: 40), "Home shows its shelves")
        sleep(4)
        picture("1-home")

        app.tabBars.buttons["Search"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        sleep(3)
        picture("2-search-start")
        field.tap()
        field.typeText("hozier cherry wine\n")
        let track = app.buttons["track"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 40), "Search finds songs")
        sleep(3)
        picture("3-results")

        track.tap()
        let mini = app.buttons["mini-player"]
        XCTAssertTrue(mini.waitForExistence(timeout: 10))
        mini.tap()
        let position = app.descendants(matching: .any)["position"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        var played = false
        for _ in 0..<30 where !played {
            sleep(1)
            played = (position.value as? String).map { $0 != "0:00" } ?? false
        }
        sleep(3)
        picture("4-now-playing")
        // YouTube turns some servers' addresses away; a phone's it takes.
        if !played { print("NOTE: no audio on this machine") }
        XCTContext.runActivity(named: played ? "AUDIO PLAYED" : "AUDIO REFUSED") { _ in }
        app.buttons["queue"].tap()
        sleep(2)
        picture("5-queue")
        app.buttons["queue"].tap()
        app.buttons["close-player"].firstMatch.tap()
        sleep(1)

        app.buttons["Albums"].firstMatch.tap()
        sleep(1)
        app.staticTexts["Take Me to Church EP"].firstMatch.tap()
        let all = app.buttons["download-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 30), "An album opens")
        sleep(3)
        picture("6-album")
        all.tap()
        sleep(12)
        picture("7-album-downloading")
        app.tabBars.buttons["Library"].tap()
        sleep(2)
        picture("8-library")
        app.staticTexts["Downloads"].firstMatch.tap()
        sleep(2)
        picture("9-downloads")
    }
}
