import XCTest

final class TrailMapUITests: XCTestCase {
    func testEchoLakeExploration() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        func launch(_ reset: Bool) {
            app.launchArguments = ["-trailmap-ui-testing"] + (reset ? ["-reset-test-data"] : [])
            app.launch()
        }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        func dump(_ name: String) {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = name
            tree.lifetime = .keepAlways
            add(tree)
        }
        func openTahoe() {
            app.tabBars.buttons["Create"].tap()
            let tahoe = app.staticTexts["Tahoe / Desolation"]
            XCTAssertTrue(tahoe.waitForExistence(timeout: 20))
            tahoe.tap()
            XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 10))
        }
        func find(_ query: String, _ result: String, screenshot: String? = nil) {
            app.buttons["Search"].tap()
            let field = app.textFields["Search places"]
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText(query)
            let target = app.buttons[result].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 8))
            if let screenshot { capture(screenshot) }
            target.tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 8))
            // Exploratory screenshot waits for camera animation and tile redraw.
            Thread.sleep(forTimeInterval: 1.5)
        }
        func place() {
            let button = app.buttons["Add point"]
            XCTAssertTrue(button.isHittable && button.isEnabled)
            button.tap()
        }
        func settled() {
            let save = app.buttons["Save route"]
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
            XCTAssertTrue(app.descendants(matching: .any)["planner.liveProfile"].firstMatch.waitForExistence(timeout: 10))
        }
        launch(true)
        capture("01-library")
        openTahoe()
        Thread.sleep(forTimeInterval: 2)
        capture("02-tahoe-overview")
        find("Echo Lake", "Echo Lake", screenshot: "03-named-search")
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        capture("04-echo-at-default-search-zoom")
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.49, dy: 0.39))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.67, dy: 0.42))
        center.press(forDuration: 0.1, thenDragTo: end)
        app.pinch(withScale: 1.8, velocity: 1.1)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        capture("05-echo-after-pan-and-zoom")
        find("Echo Trailhead", "Echo Trailhead")
        place()
        find("38.843703,-120.058051", "Coordinates")
        place()
        settled()
        app.buttons["Frame route"].tap()
        Thread.sleep(forTimeInterval: 1)
        capture("06-on-trail")
        app.buttons["planner.routingMode"].tap()
        XCTAssertEqual(app.buttons["planner.routingMode"].label, "Routing mode: Line")
        find("38.846900,-120.057900", "Coordinates")
        place()
        settled()
        app.buttons["Frame route"].tap()
        Thread.sleep(forTimeInterval: 1)
        capture("07-mixed-trail-and-line")
        dump("07-mixed-accessibility-tree")
        app.buttons["Save route"].tap()
        XCTAssertTrue(app.staticTexts["Route saved to Library."].waitForExistence(timeout: 4))
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["New Route"].waitForExistence(timeout: 10))
        capture("08-library-after-save")
        app.staticTexts["New Route"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Route details"].waitForExistence(timeout: 8))
        capture("09-saved-route-detail")
        app.buttons["Edit route"].tap()
        XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 8))
        settled()
        let mode = app.buttons["planner.routingMode"]
        if mode.label != "Routing mode: Line" { mode.tap() }
        find("38.844189,-120.060104", "Coordinates")
        place()
        settled()
        app.buttons["Frame route"].tap()
        Thread.sleep(forTimeInterval: 1)
        capture("10-four-point-draft-before-relaunch")
        dump("10-four-point-draft-tree")
        app.terminate()
        launch(false)
        XCTAssertTrue(app.staticTexts["New Route"].waitForExistence(timeout: 12))
        app.staticTexts["New Route"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Edit route"].waitForExistence(timeout: 8))
        app.buttons["Edit route"].tap()
        settled()
        app.buttons["Frame route"].tap()
        Thread.sleep(forTimeInterval: 1)
        capture("11-four-point-draft-after-relaunch")
        dump("11-relaunched-draft-tree")
        app.buttons["Save route"].tap()
        XCTAssertTrue(app.staticTexts["Route saved to Library."].waitForExistence(timeout: 4))
    }
}
