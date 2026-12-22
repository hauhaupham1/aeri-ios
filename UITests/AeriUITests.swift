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
        app.swipeDown(velocity: .fast)
        sleep(1)

        app.buttons["Albums"].firstMatch.tap()
        sleep(1)
        app.staticTexts["Take Me to Church EP"].firstMatch.tap()
        let all = app.buttons["download-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 30), "An album opens")
        sleep(3)
        picture("6-album")
        all.tap()
        sleep(25)
        picture("7-album-downloading")
        app.tabBars.buttons["Library"].tap()
        sleep(2)
        picture("8-library")
        app.staticTexts["Downloads"].firstMatch.tap()
        sleep(2)
        picture("9-downloads")
    }
}
