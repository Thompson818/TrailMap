import XCTest

final class TrailMapUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }
    private func launch(_ extra: [String] = [], reset: Bool = true) {
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-trailmap-ui-testing"] + (reset ? ["-reset-test-data"] : []) + extra
        app.launch()
    }
    private func open(_ name: String) {
        let text = app.staticTexts[name]
        XCTAssertTrue(text.waitForExistence(timeout: 12))
        text.tap()
        XCTAssertTrue(app.buttons["Back to map library"].waitForExistence(timeout: 10))
    }
    func testLibraryAlphabeticalAndLocationPromotion() {
        launch(["-location-bear"])
        XCTAssertTrue(app.staticTexts["At Your Location"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["Back to map library"].exists)
        XCTAssertTrue(app.staticTexts["Covers your location"].exists)
        XCTAssertTrue(app.staticTexts["Bear Lake"].exists)
        XCTAssertTrue(app.staticTexts["10T41"].exists)
        attach("Location promoted library")
    }
    func testViewerControlsAndSwitch() {
        launch()
        open("10T41")
        XCTAssertTrue(app.buttons["Reset map to north up"].exists)
        XCTAssertTrue(app.buttons["Recenter map"].exists)
        XCTAssertTrue(app.buttons["Choose map"].exists)
        attach("Portrait map viewer")
        app.buttons["Reset map to north up"].tap()
        app.buttons["Choose map"].tap()
        XCTAssertTrue(app.navigationBars["Choose Map"].waitForExistence(timeout: 5))
        app.staticTexts["Bear Lake"].tap()
        XCTAssertTrue(app.staticTexts["Bear Lake"].waitForExistence(timeout: 8))
        attach("Landscape map viewer")
        app.buttons["Back to map library"].tap()
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 5))
    }
    func testRestoreMapAndLibrary() {
        launch()
        open("Bear Lake")
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(app.buttons["Back to map library"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Bear Lake"].exists)
        app.buttons["Back to map library"].tap()
        app.terminate()
        launch(["-location-bear"], reset: false)
        XCTAssertTrue(app.staticTexts["At Your Location"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Back to map library"].exists)
    }
    func testRecenterSwitchesToMatchingMap() {
        launch(["-location-bear"])
        open("10T41")
        app.buttons["Recenter map"].tap()
        XCTAssertTrue(app.staticTexts["Bear Lake"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Back to map library"].exists)
    }
    func testRecenterOutsideDoesNotSwitch() {
        launch(["-location-outside"])
        open("Bear Lake")
        app.buttons["Recenter map"].tap()
        XCTAssertTrue(app.staticTexts["Location is outside this map."].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Bear Lake"].exists)
    }
    func testRotationAndScale() {
        launch()
        open("Bear Lake")
        let compass = app.buttons["Reset map to north up"]
        let canvas = app.otherElements["mapCanvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        canvas.rotate(0.6, withVelocity: 1)
        compass.tap()
        XCTAssertEqual(compass.value as? String, "0 degrees")
        canvas.pinch(withScale: 1.5, velocity: 1)
        XCTAssertTrue(compass.exists)
        attach("North-up and zoom")
    }
    func testOverlappingMapsRequireChoice() {
        launch(["-location-bear", "-overlapping-maps"])
        XCTAssertTrue(app.staticTexts["At Your Location"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Bear Lake East"].exists)
        XCTAssertFalse(app.buttons["Back to map library"].exists)
        open("10T41")
        app.buttons["Recenter map"].tap()
        XCTAssertTrue(app.navigationBars["Choose a location map"].waitForExistence(timeout: 8))
        app.staticTexts["Bear Lake East"].tap()
        XCTAssertTrue(app.staticTexts["Bear Lake East"].waitForExistence(timeout: 8))
    }
    func testMissingRestoredMapReturnsToLibrary() {
        launch()
        open("Bear Lake")
        app.terminate()
        launch(["-missing-last-map"], reset: false)
        XCTAssertTrue(app.alerts["Import or library issue"].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Back to map library"].exists)
    }
    func testUnavailableLocationKeepsMap() {
        launch()
        open("Bear Lake")
        app.buttons["Recenter map"].tap()
        XCTAssertTrue(app.staticTexts["GPS location is unavailable."].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Back to map library"].exists)
    }
    func testRenameAndDelete() {
        launch()
        XCTAssertTrue(app.buttons["Actions for Bear Lake"].waitForExistence(timeout: 10))
        app.buttons["Actions for Bear Lake"].tap()
        app.buttons["Rename"].tap()
        let field = app.textFields["Name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9) + "Alpine")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Alpine"].waitForExistence(timeout: 5))
        app.buttons["Actions for Alpine"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Alpine")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["Delete map"].tap()
        XCTAssertTrue(app.staticTexts["10T41"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Actions for Alpine"].exists)
    }
    func testTahoeMapLayerMenuOffersLabelsAndContours() {
        launch()
        app.tabBars.buttons["Create"].tap()
        let tahoe = app.staticTexts["Tahoe / Desolation"]
        XCTAssertTrue(tahoe.waitForExistence(timeout: 15))
        tahoe.tap()
        let layers = app.buttons["Map layers"]
        XCTAssertTrue(layers.waitForExistence(timeout: 10))
        layers.tap()
        XCTAssertTrue(app.buttons["Labels"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Topo Lines"].exists)
        app.buttons["Topo Lines"].tap()
        XCTAssertTrue(layers.waitForExistence(timeout: 5))
        attach("Tahoe map layer controls")
    }

    func testSettingsStoragePageUsesFriendlyNamesAndPushNavigation() {
        launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Imperial · mi / ft"].waitForExistence(timeout: 5))
        let storage = app.buttons["Storage used"]
        XCTAssertTrue(storage.waitForExistence(timeout: 10))
        storage.tap()
        XCTAssertTrue(app.navigationBars["Storage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["TrailMap storage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Offline maps"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Tahoe / Desolation"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "UUID")).firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        attach("Settings storage breakdown")
    }

    func testTahoeLocalRouteAndDraftSurviveRelaunch() {
        launch()
        app.tabBars.buttons["Create"].tap()
        let tahoe = app.staticTexts["Tahoe / Desolation"]
        XCTAssertTrue(tahoe.waitForExistence(timeout: 15))
        tahoe.tap()
        // Points are placed at the crosshair: search a coordinate, let the map
        // focus, then tap "Add point" ("Point" rail button).
        func add(_ coordinate: String) {
            app.buttons["Search"].tap()
            let field = app.textFields["Search places"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(coordinate)
            let target = app.buttons["Coordinates"].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 5))
            target.tap()
            // Wait for the focus animation so the crosshair sits on the coordinate.
            Thread.sleep(forTimeInterval: 2)
            let addPoint = app.buttons["Add point"]
            let enabled = NSPredicate(format: "enabled == true")
            expectation(for: enabled, evaluatedWith: addPoint)
            waitForExpectations(timeout: 10)
            XCTAssertTrue(addPoint.isHittable)
            addPoint.tap()
        }

        add("38.878143,-120.088872")
        add("38.875320,-120.102946")
        XCTAssertTrue(app.descendants(matching: .any)["planner.liveProfile"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Accept direct legs"].exists)
        assertCreateControlsDoNotOverlap()
        add("38.883462,-120.108496")
        let earlySave = app.buttons["Save route"]
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: earlySave)
        waitForExpectations(timeout: 20)
        app.terminate()
        launch(reset: false)
        app.tabBars.buttons["Create"].tap()
        XCTAssertTrue(app.staticTexts["Tahoe / Desolation"].waitForExistence(timeout: 10))
        app.staticTexts["Tahoe / Desolation"].tap()
        let save = app.buttons["Save route"]
        let enabled = NSPredicate(format: "enabled == true")
        expectation(for: enabled, evaluatedWith: save)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.buttons["Accept direct legs"].exists)
        attach("Tahoe route and local two-segment elevation")
        save.tap()
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["New Route"].waitForExistence(timeout: 10))
        app.staticTexts["New Route"].tap()
        XCTAssertTrue(app.navigationBars["Route details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Edit route"].waitForExistence(timeout: 5))
        let share = app.buttons["Share route"]
        for _ in 0..<3 where !share.exists { app.swipeUp() }
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        let savedProfile = app.descendants(matching: .any)["planner.savedProfile"].firstMatch
        for _ in 0..<4 where !savedProfile.exists { app.swipeUp() }
        XCTAssertTrue(savedProfile.waitForExistence(timeout: 5))
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(app.staticTexts["New Route"].waitForExistence(timeout: 10))
        app.staticTexts["New Route"].tap()
        XCTAssertTrue(app.buttons["Edit route"].waitForExistence(timeout: 5))
        app.buttons["Edit route"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["planner.liveProfile"].firstMatch.waitForExistence(timeout: 10))
    }

    func testCreatePointPinUndoAndEditor() {
        launch()
        app.tabBars.buttons["Create"].tap()
        let tahoe = app.staticTexts["Tahoe / Desolation"]
        XCTAssertTrue(tahoe.waitForExistence(timeout: 15))
        tahoe.tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        XCTAssertFalse(undo.isEnabled)
        // A plain map tap no longer adds a point.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.38)).tap()
        XCTAssertFalse(undo.isEnabled)
        // "+ Point" adds a route point at the map center (crosshair).
        let addPoint = app.buttons["Add point"]
        XCTAssertTrue(addPoint.waitForExistence(timeout: 5))
        let pointEnabled = NSPredicate(format: "enabled == true")
        expectation(for: pointEnabled, evaluatedWith: addPoint)
        waitForExpectations(timeout: 10)
        addPoint.tap()
        attach("Create after adding point at center")
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: undo)
        waitForExpectations(timeout: 10)
        // Tapping the marker selects it and enables Delete; "+ Pin" is disabled
        // while a point is selected.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let delete = app.buttons["Delete point"]
        let deleteEnabled = NSPredicate(format: "enabled == true")
        expectation(for: deleteEnabled, evaluatedWith: delete)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["Add pin"].isEnabled)
        // Deleting the point clears the selection so "+ Pin" works again.
        delete.tap()
        // "+ Pin" drops a pin at the center and opens the pin editor.
        app.buttons["Add pin"].tap()
        XCTAssertTrue(app.navigationBars["Edit pin"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.textFields["Pin name"].exists)
        // Copy-coordinate lives in the edit sheet (moved out of the selection
        // info block), and coordinate entry is a single compact row.
        XCTAssertTrue(app.buttons["Copy coordinates"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textFields["Latitude"].exists)
        XCTAssertTrue(app.textFields["Longitude"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(undo.isEnabled)
        XCTAssertEqual(undo.value as? String, "3 edits available")
        undo.tap()
        XCTAssertEqual(undo.value as? String, "2 edits available")
        undo.tap()
        XCTAssertEqual(undo.value as? String, "1 edits available")
        undo.tap()
        XCTAssertEqual(undo.value as? String, "0 edits available")
        XCTAssertFalse(undo.isEnabled)
        XCTAssertTrue(app.buttons["Close route editor"].exists)
    }

    func testClosePromptOffersBulkDelete() {
        launch()
        app.tabBars.buttons["Create"].tap()
        let tahoe = app.staticTexts["Tahoe / Desolation"]
        XCTAssertTrue(tahoe.waitForExistence(timeout: 15))
        tahoe.tap()
        let addPoint = app.buttons["Add point"]
        XCTAssertTrue(addPoint.waitForExistence(timeout: 8))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: addPoint)
        waitForExpectations(timeout: 10)
        addPoint.tap()
        app.buttons["Close route editor"].tap()
        XCTAssertTrue(app.staticTexts["Close route editor?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save and close"].exists)
        XCTAssertTrue(app.buttons["Discard unsaved changes"].exists)
        XCTAssertTrue(app.buttons["Keep editing"].exists)
        XCTAssertTrue(app.buttons["Delete all points and pins"].exists)
        // Bulk-delete clears the route but keeps the editor open.
        app.buttons["Delete all points and pins"].tap()
        XCTAssertTrue(app.staticTexts["Close route editor?"].waitForNonExistence(timeout: 5))
        let addPointAgain = app.buttons["Add point"]
        XCTAssertTrue(addPointAgain.waitForExistence(timeout: 8))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: addPointAgain)
        waitForExpectations(timeout: 10)
        addPointAgain.tap()
        XCTAssertTrue(app.buttons["Close route editor"].exists)
    }

    /// Visual regression: Glacier vector basemap must render tiles after
    /// opening the region (archive minzoom 6 vs fit-zoom was the blank-map bug).
    /// Screenshot is attached for manual review; structural assertions keep it
    /// non-flaky in CI.
    func testGlacierRegionOpensAndRenders() {
        launch()
        open("Glacier National Park")
        // Allow the style + tiles to load, then attach a screenshot for review.
        let loaded = app.buttons["Back to map library"].waitForExistence(timeout: 10)
        XCTAssertTrue(loaded)
        sleep(8)
        attach("glacier-region-open")
    }

    /// VIS-04 evidence: contour lines must be visible when zoomed into steep
    /// terrain on both bundled vector regions. Screenshots are attached for
    /// review; structural assertions keep the test non-flaky.
    func testContoursRenderEvidence() {
        launch()
        app.tabBars.buttons["Create"].tap()
        let tahoe = app.staticTexts["Tahoe / Desolation"]
        XCTAssertTrue(tahoe.waitForExistence(timeout: 15))
        tahoe.tap()
        // Focus Glen Alpine (steep terrain, dense contours) and zoom into z12+.
        app.buttons["Search"].tap()
        let field = app.textFields["Search places"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("38.875320,-120.102946")
        let target = app.buttons["Coordinates"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        Thread.sleep(forTimeInterval: 3)
        app.pinch(withScale: 2.5, velocity: 1)
        Thread.sleep(forTimeInterval: 3)
        attach("tahoe-contours-glen-alpine")
        // Glacier near Logan Pass. The map picker menu lives inside the
        // editor chrome — switching maps may prompt to discard the draft.
        let picker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Current map:")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let glacier = app.buttons["Glacier National Park"]
        XCTAssertTrue(glacier.waitForExistence(timeout: 8))
        glacier.tap()
        if app.buttons["Discard current route"].waitForExistence(timeout: 3) {
            app.buttons["Discard current route"].tap()
        }
        Thread.sleep(forTimeInterval: 4)
        app.buttons["Search"].tap()
        let field2 = app.textFields["Search places"]
        XCTAssertTrue(field2.waitForExistence(timeout: 5))
        field2.tap()
        field2.typeText("48.696600,-113.717800")
        let target2 = app.buttons["Coordinates"].firstMatch
        XCTAssertTrue(target2.waitForExistence(timeout: 5))
        target2.tap()
        Thread.sleep(forTimeInterval: 3)
        app.pinch(withScale: 2.5, velocity: 1)
        Thread.sleep(forTimeInterval: 3)
        attach("glacier-contours-logan-pass")
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Check the compact Create overlay geometry on the route screen. This
    /// catches regressions where the top controls collide or the right rail
    /// covers the graph or native tab bar on phone-sized layouts.
    private func assertCreateControlsDoNotOverlap() {
        let close = app.buttons["Close route editor"]
        let save = app.buttons["Save route"]
        let picker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Current map:")).firstMatch
        let search = app.buttons["Search"]
        let frame = app.buttons["Frame route"]
        let north = app.buttons["Reset map to north up"]
        let layers = app.buttons["Map layers"]
        let info = app.buttons["Map information"]
        let graph = app.descendants(matching: .any)["planner.liveProfile"].firstMatch
        let tabs = app.tabBars.firstMatch
        for (name, item) in [("save", save), ("map picker", picker), ("close", close),
                             ("search", search), ("frame", frame), ("north", north),
                             ("layers", layers), ("map information", info), ("graph", graph), ("tabs", tabs)] {
            XCTAssertTrue(item.waitForExistence(timeout: 5), "Missing Create UI element: \(name)")
            XCTAssertTrue(app.frame.contains(item.frame), "\(name) is outside the phone screen")
        }
        for (a, b, label) in [(save, picker, "save / map picker"), (picker, close, "map picker / close"),
                              (search, layers, "search / layers"), (layers, frame, "layers / frame"),
                              (frame, north, "frame / compass")] {
            XCTAssertFalse(a.frame.intersects(b.frame), "Overlapping Create controls: \(label)")
        }
        XCTAssertFalse(graph.frame.intersects(tabs.frame), "Elevation graph overlaps app navigation")
        for railName in ["Undo", "Add point", "Add pin", "Routing mode: Magnet"] {
            let button = app.buttons[railName]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing route control: \(railName)")
            XCTAssertFalse(graph.frame.intersects(button.frame), "Elevation graph overlaps \(railName)")
            XCTAssertFalse(tabs.frame.intersects(button.frame), "App navigation overlaps \(railName)")
        }
        // The rail no longer carries a Delete button; deletion lives in the
        // selection info row and edit sheets. Without a selection there must
        // be no control labeled exactly "Delete" on screen.
        XCTAssertFalse(app.buttons["Delete"].exists, "Rail should not contain a Delete button")
        let rail = ["Undo", "Add point", "Add pin", "Routing mode: Magnet"].map { app.buttons[$0] }
        for first in rail.indices {
            for second in rail.indices where second > first {
                XCTAssertFalse(rail[first].frame.intersects(rail[second].frame),
                               "Route controls overlap: \(rail[first].label) / \(rail[second].label)")
            }
        }
        let mapControls = [close, picker, save, search, frame, north, layers]
        for first in mapControls.indices {
            for second in mapControls.indices where second > first {
                XCTAssertFalse(mapControls[first].frame.intersects(mapControls[second].frame),
                               "Map controls overlap: \(mapControls[first].label) / \(mapControls[second].label)")
            }
        }
        attach("Create overlay overlap check")

        // The phone also supports landscape. Check the same persistent controls
        // after rotation so the right rail cannot run into the graph or tabs.
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1)
        let landscapeBounds = app.frame
        for (name, item) in [("close", close), ("save", save), ("map picker", picker),
                             ("search", search), ("frame", frame), ("north", north),
                             ("layers", layers), ("graph", graph), ("tabs", tabs)] {
            XCTAssertTrue(landscapeBounds.contains(item.frame), "\(name) frame \(item.frame) is outside landscape screen \(landscapeBounds)")
        }
        XCTAssertFalse(graph.frame.intersects(tabs.frame), "Elevation graph overlaps app navigation in landscape")
        let landscapeRail = ["Undo", "Add point", "Add pin", "Routing mode: Magnet"].map { app.buttons[$0] }
        for railName in ["Undo", "Add point", "Add pin", "Routing mode: Magnet"] {
            let button = app.buttons[railName]
            XCTAssertTrue(landscapeBounds.contains(button.frame), "\(railName) frame \(button.frame) is outside landscape screen \(landscapeBounds)")
            XCTAssertFalse(graph.frame.intersects(button.frame), "Elevation graph overlaps \(railName) in landscape")
            XCTAssertFalse(tabs.frame.intersects(button.frame), "App navigation overlaps \(railName) in landscape")
        }
        for first in landscapeRail.indices {
            for second in landscapeRail.indices where second > first {
                XCTAssertFalse(landscapeRail[first].frame.intersects(landscapeRail[second].frame),
                               "Route controls overlap in landscape: \(landscapeRail[first].label) / \(landscapeRail[second].label)")
            }
        }
        attach("Create overlay landscape overlap check")
    }
}
