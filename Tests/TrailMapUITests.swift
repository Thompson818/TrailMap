import XCTest

final class TrailMapUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }
    override func tearDownWithError() throws {
        app?.terminate()
        try super.tearDownWithError()
    }
    private func launch(_ extra: [String] = [], reset: Bool = true) {
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-trailmap-ui-testing"] + (reset ? ["-reset-test-data"] : []) + extra
        app.launch()
    }
    private func navigateMapPicker() -> XCUIElement {
        app.buttons["navigate.mapPicker"]
    }
    private func navigateRouteBlock() -> XCUIElement {
        app.descendants(matching: .any)["navigate.routeBlock"]
    }
    private func navigateRoutePicker() -> XCUIElement {
        app.buttons["navigate.routePicker"]
    }
    private func navigateRouteToggle() -> XCUIElement {
        app.buttons["navigate.routeBlock.toggle"]
    }
    private func elevationProfile() -> XCUIElement {
        app.descendants(matching: .any)["navigate.elevationProfile"]
    }
    private func elevationUnavailable() -> XCUIElement {
        app.descendants(matching: .any)["navigate.elevationUnavailable"]
    }
    private func currentLocationButton() -> XCUIElement {
        app.buttons["Current location"]
    }
    private func assertNoLegacyRoutesUI(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.buttons["navigate.routes"].exists,
                       "The top circular routes button must not exist in the Navigation redesign", file: file, line: line)
        XCTAssertFalse(app.navigationBars["Routes"].exists,
                       "The Routes sheet must not exist in the Navigation redesign", file: file, line: line)
    }
    private func waitForLabel(_ expected: String, element: XCUIElement, timeout: TimeInterval = 3) {
        let event = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: timeout), .completed,
                       "Element label did not become \"\(expected)\"")
    }
    private func assertCollapsedRouteBlock(pickerValue: String, expectPlaceholder: Bool = false,
                                           file: StaticString = #filePath, line: UInt = #line) {
        let block = navigateRouteBlock()
        XCTAssertTrue(block.waitForExistence(timeout: 5), "Collapsed Route Block is missing", file: file, line: line)
        XCTAssertLessThan(block.frame.height, 100,
                          "Collapsed Route Block should remain materially shorter than the prior 112-point layout", file: file, line: line)
        XCTAssertGreaterThan(block.frame.minY, app.frame.midY,
                             "Route Block should be anchored in the lower half of the screen", file: file, line: line)
        let picker = navigateRoutePicker()
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "Route picker is missing", file: file, line: line)
        waitForValue(pickerValue, element: picker, timeout: 5)
        if expectPlaceholder {
            XCTAssertEqual(picker.label, "Search routes", file: file, line: line)
            XCTAssertFalse(navigateRouteToggle().exists,
                           "No grabber or empty pull-up details control may appear before route selection", file: file, line: line)
        } else {
            let toggle = navigateRouteToggle()
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), "Route Block expand toggle is missing", file: file, line: line)
            XCTAssertEqual(toggle.label, "Expand route details", file: file, line: line)
            XCTAssertGreaterThanOrEqual(toggle.frame.height, 34,
                                        "Route Block toggle must keep the compact full-width hit target", file: file, line: line)
        }
        XCTAssertFalse(elevationProfile().exists, "Collapsed Route Block must hide the elevation graph", file: file, line: line)
        XCTAssertFalse(elevationUnavailable().exists, "Collapsed Route Block must hide the elevation empty state", file: file, line: line)
    }
    private func selectNavigateRoute(_ name: String, timeout: TimeInterval = 5) {
        let picker = navigateRoutePicker()
        XCTAssertTrue(picker.waitForExistence(timeout: timeout))
        picker.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: timeout),
                      "Route picker should open the searchable Select route sheet")
        let choice = routeRow(named: name)
        XCTAssertTrue(choice.waitForExistence(timeout: timeout), "Missing route sheet row \"\(name)\"")
        choice.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: timeout),
                      "Selecting a route should dismiss the route sheet")
        waitForValue(name, element: picker, timeout: timeout)
    }

    private func routeSearchField(timeout: TimeInterval = 5) -> XCUIElement {
        let searchField = app.searchFields["Search routes"].firstMatch
        if searchField.waitForExistence(timeout: timeout) { return searchField }
        let textField = app.textFields["Search routes"].firstMatch
        XCTAssertTrue(textField.waitForExistence(timeout: 1), "Search routes field is missing")
        return textField
    }
    private func assertNavigateMap(_ name: String, timeout: TimeInterval = 8) {
        let picker = navigateMapPicker()
        XCTAssertTrue(picker.waitForExistence(timeout: timeout))
        XCTAssertTrue(picker.label.contains(name), "Current map pill label was \"\(picker.label)\"")
    }
    private func waitForValue(_ expected: String, element: XCUIElement, timeout: TimeInterval = 3) {
        let event = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: timeout), .completed,
                       "Element value did not become \"\(expected)\"")
    }
    private func open(_ name: String) {
        let text = app.staticTexts[name]
        XCTAssertTrue(text.waitForExistence(timeout: 12))
        text.tap()
        assertNavigateMap(name, timeout: 10)
    }
    private func routeRow(named name: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "navigate.route.", name))
            .firstMatch
    }
    private func revealTahoeCustomRoute(named name: String) {
        // Tahoe is alphabetically low enough that its collapsed nested rows can
        // be outside the ScrollView's materialized area. Filtering by the parent
        // map is also the intended search behavior: it keeps the map visible as
        // grouping context and auto-expands matching route content.
        let search = app.textFields["library.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "Library search is missing")
        search.tap()
        search.typeText("Tahoe")
        let tahoeID = "91F7DC60-EE90-411C-9A2F-E597F04B870E"
        let group = app.buttons["library.routeGroup.custom-\(tahoeID)"]
        XCTAssertTrue(group.waitForExistence(timeout: 8), "Custom Routes group is missing below Tahoe")
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8), "Saved route \(name) is not visible below Tahoe")
    }
    private func chooseNavigateMap(_ name: String) {
        navigateMapPicker().tap()
        let row = app.buttons[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        assertNavigateMap(name)
    }
    func testLibraryAlphabeticalAndLocationPromotion() {
        launch(["-location-bear"])
        XCTAssertTrue(app.staticTexts["At Your Location"].waitForExistence(timeout: 12))
        XCTAssertFalse(navigateMapPicker().exists)
        XCTAssertTrue(app.staticTexts["Covers your location"].exists)
        XCTAssertTrue(app.staticTexts["Bear Lake"].exists)
        XCTAssertTrue(app.staticTexts["10T41"].exists)
        attach("Location promoted library")
    }
    func testViewerControlsAndSwitch() {
        launch()
        open("10T41")

        let picker = navigateMapPicker()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let screen = app.frame
        XCTAssertGreaterThan(picker.frame.width, screen.width - 44,
                             "Map picker should span the screen except for standard horizontal margins")
        XCTAssertLessThanOrEqual(picker.frame.minX, 24,
                                 "Map picker should begin near the standard leading margin")
        XCTAssertGreaterThanOrEqual(screen.width - picker.frame.maxX, 8,
                                    "Map picker should preserve a trailing margin")
        XCTAssertLessThanOrEqual(screen.width - picker.frame.maxX, 24,
                                 "Map picker should end near the standard trailing margin")

        let compass = app.buttons["Reset map to north up"]
        let currentLocation = currentLocationButton()
        XCTAssertTrue(compass.waitForExistence(timeout: 5))
        XCTAssertTrue(currentLocation.waitForExistence(timeout: 5))
        for (name, control) in [("compass", compass), ("current location", currentLocation)] {
            XCTAssertTrue(screen.contains(control.frame), "\(name) control is outside the screen")
            XCTAssertGreaterThanOrEqual(control.frame.minY, picker.frame.maxY - 1,
                                        "\(name) control should sit below the full-width map pill")
        }
        XCTAssertFalse(compass.frame.intersects(currentLocation.frame),
                       "Compass and current-location controls must be distinct")

        XCTAssertFalse(app.buttons["Frame route"].exists)
        XCTAssertFalse(app.buttons["Choose map"].exists)
        XCTAssertFalse(app.buttons["Back to map library"].exists)
        assertNoLegacyRoutesUI()
        assertCollapsedRouteBlock(pickerValue: "No route selected", expectPlaceholder: true)
        let emptyRoutePicker = navigateRoutePicker()
        emptyRoutePicker.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 5))
        let emptyState = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "No routes on this map"))
            .firstMatch
        XCTAssertTrue(emptyState.waitForExistence(timeout: 5),
                      "The searchable route sheet should explain when no routes overlap the current map")
        XCTAssertFalse(routeRow(named: "No route selected").exists,
                       "The empty state must not be implemented as an explicit no-route row")
        app.navigationBars["Select Route"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5))
        attach("Portrait map viewer")

        compass.tap()
        chooseNavigateMap("Bear Lake")
        XCTAssertFalse(app.buttons["Choose map"].exists)
        XCTAssertFalse(app.buttons["Back to map library"].exists)
        assertNoLegacyRoutesUI()
        assertCollapsedRouteBlock(pickerValue: "No route selected", expectPlaceholder: true)
        attach("Map pill switched viewer")
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 5))
    }
    func testNavigateRouteVisibilityFilteringAndPersistence() {
        launch(["-seed-navigation-routes"])
        open("10T41")
        assertNoLegacyRoutesUI()
        assertCollapsedRouteBlock(pickerValue: "No route selected", expectPlaceholder: true)
        XCTAssertFalse(app.buttons["Frame route"].exists)

        chooseNavigateMap("Bear Lake")
        assertCollapsedRouteBlock(pickerValue: "No route selected", expectPlaceholder: true)
        let picker = navigateRoutePicker()
        picker.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 5),
                      "The route pill should open the searchable Select route sheet")

        let alpine = routeRow(named: "QA Alpine Loop")
        let lake = routeRow(named: "QA Lake Traverse")
        let partial = routeRow(named: "QA Partial Route")
        let crossing = routeRow(named: "QA Crossing Route")
        XCTAssertTrue(alpine.waitForExistence(timeout: 5))
        XCTAssertTrue(lake.waitForExistence(timeout: 2))
        XCTAssertTrue(partial.waitForExistence(timeout: 2))
        XCTAssertTrue(crossing.waitForExistence(timeout: 2))
        XCTAssertFalse(routeRow(named: "QA Outside Route").waitForExistence(timeout: 1),
                       "Routes that do not overlap the selected map must be filtered out")
        XCTAssertFalse(routeRow(named: "No route selected").exists,
                       "There must be no explicit no-route row in the searchable route sheet")

        alpine.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5),
                      "Choosing a route must dismiss the searchable route sheet")
        waitForValue("QA Alpine Loop", element: picker, timeout: 5)
        XCTAssertTrue(app.buttons["Frame route"].waitForExistence(timeout: 5))

        selectNavigateRoute("QA Lake Traverse")
        XCTAssertTrue(app.buttons["Frame route"].exists)
        XCTAssertFalse(app.navigationBars["Routes"].exists)

        app.terminate()
        launch(reset: false)
        assertNavigateMap("Bear Lake", timeout: 10)
        let persistedPicker = navigateRoutePicker()
        XCTAssertTrue(persistedPicker.waitForExistence(timeout: 8))
        waitForValue("QA Lake Traverse", element: persistedPicker, timeout: 8)
        XCTAssertTrue(app.buttons["Frame route"].waitForExistence(timeout: 5))

        chooseNavigateMap("10T41")
        let clearedPicker = navigateRoutePicker()
        XCTAssertTrue(clearedPicker.waitForExistence(timeout: 5))
        waitForValue("No route selected", element: clearedPicker, timeout: 5)
        XCTAssertEqual(clearedPicker.label, "Search routes")
        XCTAssertFalse(app.buttons["Frame route"].exists)

        app.terminate()
        launch(reset: false)
        assertNavigateMap("10T41", timeout: 10)
        chooseNavigateMap("Bear Lake")
        let restoredPicker = navigateRoutePicker()
        XCTAssertTrue(restoredPicker.waitForExistence(timeout: 5))
        waitForValue("No route selected", element: restoredPicker, timeout: 5)
        XCTAssertEqual(restoredPicker.label, "Search routes")
    }

    func testNavigateRouteSearchNarrowsResultsAndSelectsCorrectRoute() {
        launch(["-seed-navigation-routes"])
        open("Bear Lake")
        let picker = navigateRoutePicker()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 5))

        let search = routeSearchField()
        search.tap()
        search.typeText("alpine")
        let alpine = routeRow(named: "QA Alpine Loop")
        XCTAssertTrue(routeRow(named: "QA Lake Traverse").waitForNonExistence(timeout: 3),
                      "Route search should filter out QA Lake Traverse")
        XCTAssertTrue(alpine.waitForExistence(timeout: 5),
                      "Searching for alpine should keep QA Alpine Loop visible")
        XCTAssertFalse(routeRow(named: "QA Partial Route").exists,
                       "Route search should filter out QA Partial Route")
        XCTAssertFalse(routeRow(named: "QA Crossing Route").exists,
                       "Route search should filter out QA Crossing Route")

        alpine.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5),
                      "Selecting the searched route should dismiss the sheet")
        waitForValue("QA Alpine Loop", element: picker, timeout: 5)
        XCTAssertTrue(app.buttons["Frame route"].waitForExistence(timeout: 5))

        picker.tap()
        let selectedRow = routeRow(named: "QA Alpine Loop")
        XCTAssertTrue(selectedRow.waitForExistence(timeout: 5))
        XCTAssertEqual(selectedRow.value as? String, "Selected",
                       "The current route row should expose its selected state")
        app.navigationBars["Select Route"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5))
    }

    func testLibraryRouteGroupsAndUnassignedRoutes() {
        launch(["-seed-navigation-routes", "-link-seeded-routes", "-seed-included-routes"])
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 10))

        XCTAssertFalse(app.staticTexts["Custom Routes"].exists,
                       "Custom route groups must be hidden behind the map disclosure")
        XCTAssertFalse(app.staticTexts["Included Routes"].exists,
                       "Included route groups must be hidden behind the map disclosure")

        let bearDisclosure = app.buttons["Show routes for Bear Lake"]
        XCTAssertTrue(bearDisclosure.waitForExistence(timeout: 8))
        bearDisclosure.tap()
        XCTAssertTrue(app.staticTexts["Custom Routes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["QA Alpine Loop"].exists,
                       "Custom route rows remain collapsed inside their labeled group")
        let customGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Custom Routes")).firstMatch
        XCTAssertTrue(customGroup.waitForExistence(timeout: 5))
        customGroup.tap()
        XCTAssertTrue(app.staticTexts["QA Alpine Loop"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["QA Lake Traverse"].exists)

        let tahoeDisclosure = app.buttons["Show routes for Tahoe / Desolation"]
        XCTAssertTrue(tahoeDisclosure.waitForExistence(timeout: 8))
        tahoeDisclosure.tap()
        XCTAssertTrue(app.staticTexts["Included Routes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["QA Included Echo"].exists,
                       "Package route rows must not render directly in the Library list")
        let includedGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Included Routes")).firstMatch
        XCTAssertTrue(includedGroup.waitForExistence(timeout: 5))
        includedGroup.tap()
        XCTAssertTrue(app.staticTexts["Browse included routes"].waitForExistence(timeout: 5))

        let unassigned = app.descendants(matching: .any)["library.unassignedRoutes.header"]
        XCTAssertTrue(unassigned.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["QA Outside Route"].exists,
                       "Unassigned route rows must be collapsed by default")
        unassigned.tap()
        XCTAssertTrue(app.staticTexts["QA Outside Route"].waitForExistence(timeout: 5))
    }

    func testLibraryCustomRouteSurvivesMapRemovalAndRelinks() {
        launch(["-seed-navigation-routes", "-link-seeded-tahoe"])
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 10))
        let disclosure = app.buttons["Show routes for Tahoe / Desolation"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 8))
        disclosure.tap()
        let customGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Custom Routes")).firstMatch
        XCTAssertTrue(customGroup.waitForExistence(timeout: 5))
        customGroup.tap()
        XCTAssertTrue(app.staticTexts["QA Alpine Loop"].waitForExistence(timeout: 5))

        app.buttons["Actions for Tahoe / Desolation"].tap()
        app.buttons["Delete"].tap()
        let delete = app.buttons["Delete map"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        XCTAssertFalse(app.buttons["Actions for Tahoe / Desolation"].waitForExistence(timeout: 1),
                       "Removed map must leave the top-level Library list")
        let unassigned = app.descendants(matching: .any)["library.unassignedRoutes.header"]
        XCTAssertTrue(unassigned.waitForExistence(timeout: 8))
        unassigned.tap()
        XCTAssertTrue(app.staticTexts["QA Alpine Loop"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Map not installed"].exists)

        app.terminate()
        launch(reset: false)
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 10))
        let restoredDisclosure = app.buttons["Show routes for Tahoe / Desolation"]
        XCTAssertTrue(restoredDisclosure.waitForExistence(timeout: 10),
                      "Reinstalling/re-registering the map should restore its Library row")
        XCTAssertFalse(app.staticTexts["QA Alpine Loop"].exists,
                       "The relinked route must no longer appear as unassigned")
        restoredDisclosure.tap()
        let restoredCustomGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Custom Routes")).firstMatch
        XCTAssertTrue(restoredCustomGroup.waitForExistence(timeout: 5))
        restoredCustomGroup.tap()
        XCTAssertTrue(app.staticTexts["QA Alpine Loop"].waitForExistence(timeout: 5),
                      "The custom route should relink beneath the restored map without duplication")
    }

    func testLibraryIncludedRouteBrowserSearchFiltersAndOpensNavigate() {
        launch(["-seed-included-routes"])
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 10))
        let disclosure = app.buttons["Show routes for Tahoe / Desolation"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 8))
        disclosure.tap()
        let includedGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Included Routes")).firstMatch
        XCTAssertTrue(includedGroup.waitForExistence(timeout: 5))
        includedGroup.tap()
        let browse = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Browse included routes")).firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 5))
        browse.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["navigate.distanceFilter"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["navigate.gainFilter"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Difficulty")).firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Area")).firstMatch.exists)

        let search = routeSearchField()
        search.tap()
        search.typeText("Echo")
        let echo = routeRow(named: "QA Included Echo")
        XCTAssertTrue(echo.waitForExistence(timeout: 5))
        XCTAssertFalse(routeRow(named: "QA Included Loop").exists)
        echo.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5))
        let picker = navigateRoutePicker()
        waitForValue("QA Included Echo", element: picker, timeout: 8)
        XCTAssertTrue(app.buttons["navigate.routePicker.clear"].waitForExistence(timeout: 5))
    }

    func testLibrarySearchKeepsLinkedRoutesOutOfUnassigned() {
        launch(["-seed-navigation-routes", "-link-seeded-routes"])
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 10))
        let search = app.textFields["library.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("QA Alpine")
        XCTAssertTrue(app.staticTexts["QA Alpine Loop"].waitForExistence(timeout: 5))
        let unassigned = app.descendants(matching: .any)["library.unassignedRoutes.header"]
        XCTAssertFalse(unassigned.exists,
                       "A linked route matching search must not be reclassified as unassigned")
    }

    func testNavigateIncludedRouteCompactExpansionAndClearBehavior() {
        launch(["-seed-included-routes"])
        open("Tahoe / Desolation")
        let picker = navigateRoutePicker()
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        XCTAssertEqual(picker.label, "Search routes")
        XCTAssertFalse(navigateRouteToggle().exists,
                       "No empty pull-up panel or grabber may appear before selection")
        XCTAssertFalse(elevationProfile().exists)
        XCTAssertFalse(elevationUnavailable().exists)

        selectNavigateRoute("QA Included Echo")
        assertCollapsedRouteBlock(pickerValue: "QA Included Echo")
        XCTAssertTrue(app.buttons["navigate.routePicker.clear"].waitForExistence(timeout: 5))

        navigateRouteToggle().tap()
        XCTAssertTrue(elevationProfile().waitForExistence(timeout: 8))
        navigateRouteToggle().tap()
        XCTAssertFalse(elevationProfile().exists)

        app.buttons["navigate.routePicker.clear"].tap()
        waitForValue("No route selected", element: picker, timeout: 5)
        XCTAssertEqual(picker.label, "Search routes")
        XCTAssertFalse(app.navigationBars["Select Route"].exists,
                       "Clearing a route must not reopen the picker or another menu")
        XCTAssertFalse(navigateRouteToggle().exists)
    }

    func testNavigatePickerDistanceAndGainFilters() {
        launch(["-seed-included-routes"])
        open("Tahoe / Desolation")
        navigateRoutePicker().tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 8))
        XCTAssertTrue(routeRow(named: "QA Included Echo").waitForExistence(timeout: 5))
        XCTAssertTrue(routeRow(named: "QA Included Loop").exists)

        app.buttons["navigate.distanceFilter"].tap()
        let medium = app.buttons["5–15 km"].firstMatch
        XCTAssertTrue(medium.waitForExistence(timeout: 3))
        medium.tap()
        XCTAssertFalse(routeRow(named: "QA Included Echo").exists)
        XCTAssertTrue(routeRow(named: "QA Included Loop").waitForExistence(timeout: 3))

        app.buttons["navigate.gainFilter"].tap()
        let lowGain = app.buttons["Under 300 m"].firstMatch
        XCTAssertTrue(lowGain.waitForExistence(timeout: 3))
        lowGain.tap()
        XCTAssertTrue(routeRow(named: "QA Included Loop").exists)
        app.buttons["Clear"].tap()
        XCTAssertTrue(routeRow(named: "QA Included Echo").waitForExistence(timeout: 3))
        app.navigationBars["Select Route"].buttons["Cancel"].tap()
    }

    func testRouteBlockExpandCollapseAndElevationStates() {
        launch(["-seed-navigation-routes"])
        open("Bear Lake")
        selectNavigateRoute("QA Alpine Loop")
        assertCollapsedRouteBlock(pickerValue: "QA Alpine Loop")

        let toggle = navigateRouteToggle()
        toggle.tap()
        waitForLabel("Collapse route details", element: toggle, timeout: 5)
        XCTAssertTrue(elevationProfile().waitForExistence(timeout: 5),
                      "Expanding QA Alpine Loop should show its elevation graph")
        XCTAssertFalse(elevationUnavailable().exists)
        attach("Navigate Route Block expanded")

        toggle.tap()
        waitForLabel("Expand route details", element: toggle, timeout: 5)
        XCTAssertTrue(elevationProfile().waitForNonExistence(timeout: 3),
                      "Collapsing the Route Block must hide the elevation graph")
        XCTAssertFalse(elevationUnavailable().exists)

        toggle.tap()
        waitForLabel("Collapse route details", element: toggle, timeout: 5)
        XCTAssertTrue(elevationProfile().waitForExistence(timeout: 5))
        selectNavigateRoute("QA Lake Traverse")
        waitForLabel("Expand route details", element: toggle, timeout: 5)
        XCTAssertFalse(elevationProfile().exists,
                       "Selecting a replacement route must return to the compact summary")
        XCTAssertFalse(elevationUnavailable().exists)

        toggle.tap()
        XCTAssertTrue(elevationUnavailable().waitForExistence(timeout: 5),
                      "Expanding the seeded no-elevation route must show the empty state")
        XCTAssertFalse(elevationProfile().exists)

        toggle.tap()
        waitForLabel("Expand route details", element: toggle, timeout: 5)
        XCTAssertTrue(elevationUnavailable().waitForNonExistence(timeout: 3),
                      "Collapsing the Route Block must hide the elevation empty state")
        XCTAssertFalse(elevationProfile().exists)
    }

    func testRestoreMapAndLibrary() {
        launch()
        open("Bear Lake")
        app.terminate()
        launch(reset: false)
        assertNavigateMap("Bear Lake", timeout: 10)
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 5))
        app.terminate()
        launch(["-location-bear"], reset: false)
        XCTAssertTrue(app.staticTexts["At Your Location"].waitForExistence(timeout: 10))
        XCTAssertFalse(navigateMapPicker().exists)
    }
    func testCurrentLocationDoesNotAutoSwitchToMatchingMap() {
        launch(["-location-bear"])
        open("10T41")
        XCTAssertTrue(currentLocationButton().waitForExistence(timeout: 5))
        currentLocationButton().tap()
        XCTAssertTrue(app.staticTexts["Your current location is not on the selected map."].waitForExistence(timeout: 3))
        assertNavigateMap("10T41", timeout: 3)
    }
    func testCurrentLocationOutsideDoesNotSwitch() {
        launch(["-location-outside"])
        open("Bear Lake")
        XCTAssertTrue(currentLocationButton().waitForExistence(timeout: 5))
        currentLocationButton().tap()
        XCTAssertTrue(app.staticTexts["Your current location is not on the selected map."].waitForExistence(timeout: 3))
        assertNavigateMap("Bear Lake", timeout: 3)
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
    func testOverlappingMapsDoNotRequireChoice() {
        launch(["-location-bear", "-overlapping-maps"])
        XCTAssertTrue(app.staticTexts["At Your Location"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Bear Lake East"].exists)
        XCTAssertFalse(navigateMapPicker().exists)
        open("10T41")
        XCTAssertTrue(currentLocationButton().waitForExistence(timeout: 5))
        currentLocationButton().tap()
        XCTAssertTrue(app.staticTexts["Your current location is not on the selected map."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.navigationBars["Choose a location map"].exists,
                       "Current location must never offer or perform a map switch")
        assertNavigateMap("10T41", timeout: 3)
    }
    func testMissingRestoredMapReturnsToLibrary() {
        launch()
        open("Bear Lake")
        app.terminate()
        launch(["-missing-last-map"], reset: false)
        XCTAssertTrue(app.alerts["Import or library issue"].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 5))
        XCTAssertFalse(navigateMapPicker().exists)
    }
    func testUnavailableLocationKeepsMap() {
        launch()
        open("Bear Lake")
        XCTAssertTrue(currentLocationButton().waitForExistence(timeout: 5))
        currentLocationButton().tap()
        XCTAssertTrue(app.staticTexts["GPS location is unavailable."].waitForExistence(timeout: 3))
        assertNavigateMap("Bear Lake", timeout: 3)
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
        XCTAssertTrue(app.buttons["Contours"].exists)
        attach("Tahoe map layer controls")
    }

    func testSettingsSourcesAndStorageUsePushNavigation() {
        launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Imperial · mi / ft"].waitForExistence(timeout: 5))

        func assertSourceDetail(_ fragment: String, timeout: TimeInterval = 5) {
            let element = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] %@", fragment))
                .firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: timeout), "Missing source detail containing \(fragment)")
        }

        let sources = app.buttons["Data sources and licenses"]
        XCTAssertTrue(sources.waitForExistence(timeout: 10),
                      "Settings should consolidate sources into one tappable row")
        sources.tap()
        XCTAssertTrue(app.navigationBars["Data Sources"].waitForExistence(timeout: 5))
        for fragment in ["OpenStreetMap contributors", "ODbL", "USGS 3DEP", "Mapzen Terrarium",
                         "National Hydrography Dataset", "GNIS", "PAD-US",
                         "USDA Forest Service", "National Park Service"] {
            assertSourceDetail(fragment)
        }
        app.swipeUp()
        assertSourceDetail("MapLibre Native")
        assertSourceDetail("MapLibre GL JS")
        app.navigationBars["Data Sources"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5),
                      "Returning from Data Sources should restore the Settings screen")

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
        attach("Settings sources and storage breakdown")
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
        revealTahoeCustomRoute(named: "New Route")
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
        revealTahoeCustomRoute(named: "New Route")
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
        let undo = app.buttons["Undo"]
        let undoReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: undo)
        XCTAssertEqual(XCTWaiter.wait(for: [undoReady], timeout: 8), .completed,
                       "The first point edit never committed before Close was tapped")
        app.buttons["Close route editor"].tap()
        XCTAssertTrue(app.staticTexts["Close route editor?"].waitForExistence(timeout: 5))
        for label in ["Save and close", "Discard unsaved changes", "Keep editing", "Delete all points and pins"] {
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), "Missing close-prompt action \(label)")
        }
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

    func testSwitchMapPromptOmitsBulkDelete() {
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
        let picker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Current map:")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let glacier = app.buttons["Glacier National Park"].firstMatch
        XCTAssertTrue(glacier.waitForExistence(timeout: 5))
        glacier.tap()
        XCTAssertTrue(app.staticTexts["Change map?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save and switch"].exists)
        XCTAssertTrue(app.buttons["Discard current route"].exists)
        XCTAssertFalse(app.buttons["Delete all points and pins"].exists,
                       "Bulk delete is close-only and must not appear in the map-switch prompt")
        attach("Map switch prompt")
    }

    /// Visual regression: Glacier vector basemap must render tiles after
    /// opening the region (archive minzoom 6 vs fit-zoom was the blank-map bug).
    /// Screenshot is attached for manual review; structural assertions keep it
    /// non-flaky in CI.
    func testGlacierRegionOpensAndRenders() {
        launch()
        open("Glacier National Park")
        // Allow the style + tiles to load, then attach a screenshot for review.
        assertNavigateMap("Glacier National Park", timeout: 10)
        sleep(8)
        attach("glacier-region-open")
    }

    func testNavigateTerrainKeepsTheSameControls() {
        launch()
        open("Glacier National Park")

        let mode = app.buttons["navigate.terrain.mode"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"),
                                              object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed,
                       "Glacier's Navigate terrain toggle never became enabled")

        let search = app.buttons["Search"]
        search.tap()
        let field = app.textFields["Search places"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Logan Pass")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Logan Pass")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()

        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Search should close after choosing Logan Pass")
        let layers = app.buttons["Map layers"]
        let controls = [("map picker", navigateMapPicker()), ("route block", navigateRouteBlock()),
                        ("map layers", layers), ("search", search), ("current location", currentLocationButton())]

        func assertNavigateControls(in mapMode: String) {
            for (name, control) in controls {
                XCTAssertTrue(control.exists, "\(name) is missing in \(mapMode)")
                let frame = control.frame
                XCTAssertTrue(!frame.isEmpty && app.frame.contains(frame), "\(name) is not on screen in \(mapMode)")
            }
            XCTAssertFalse(done.exists, "\(mapMode) must not use a Done button to exit a modal")
            for name in ["Add point", "Add pin", "Undo", "Save route", "Close route editor"] {
                XCTAssertFalse(app.buttons[name].exists, "\(mapMode) must not show the Create control \(name)")
            }
        }

        waitForLabel("Map mode, 2D", element: mode)
        assertNavigateControls(in: "initial 2D")
        mode.tap()
        waitForLabel("Map mode, 3D", element: mode, timeout: 10)
        assertNavigateControls(in: "3D")
        mode.tap()
        waitForLabel("Map mode, 2D", element: mode, timeout: 10)
        assertNavigateControls(in: "restored 2D")

        layers.tap()
        // Check membership without activating any of the potentially offscreen menu items.
        for label in ["Relief", "Contours", "Vegetation", "Water", "Roads", "Trails",
                      "Peaks", "Facilities", "Boundaries", "Places", "Labels"] {
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), "Missing map layer: \(label)")
        }
    }

    func testCreateMapDoesNotOfferNavigateTerrainMode() {
        launch()
        openCreateMap("Glacier National Park")
        XCTAssertTrue(app.buttons["Add point"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["navigate.terrain.mode"].firstMatch.exists)
    }

    /// Both contour tiers must render at pinned cameras and disappear when
    /// disabled without hiding the trail layer. Keep screenshots for review.
    func testContoursRenderEvidence() {
        for (name, lat, lon) in [("Tahoe / Desolation", 38.875320, -120.102946),
                                  ("Glacier National Park", 48.696600, -113.717800)] {
            XCTContext.runActivity(named: name) { _ in
                launch(["-qa-map-probe", "-debug-camera", String(lon), String(lat), "14"])
                openCreateMap(name)
                let camera: (MapProbe) -> Bool = {
                    abs($0.lat - lat) < 0.0005 && abs($0.lon - lon) < 0.0005 && abs($0.zoom - 14) < 0.1
                }
                waitForMap { camera($0) && $0.regular > 0 && $0.index > 0 && $0.trails > 0 }
                attach("\(name) contours on")
                app.buttons["Map layers"].tap()
                app.buttons["Contours"].tap()
                waitForMap { camera($0) && $0.regular == 0 && $0.index == 0 && $0.trails > 0 }
                attach("\(name) contours off")
                app.buttons["Map layers"].tap()
                app.buttons["Contours"].tap()
                waitForMap { camera($0) && $0.regular > 0 && $0.index > 0 && $0.trails > 0 }
                app.terminate()
            }
        }
    }

    func testEchoLakeMixedRoute() {
        let flags = ["-qa-map-probe"]
        launch(flags)
        openCreateMap("Tahoe / Desolation")

        XCTContext.runActivity(named: "Find Echo Lake, pan and zoom without adding points") { _ in
            findPlace("Echo Lake", result: "Echo Lake", latitude: 38.834515, longitude: -120.0442977)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.43, dy: 0.39))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.42))
            start.press(forDuration: 0.08, thenDragTo: end)
            waitForMap { abs($0.lon - -120.0442977) > 0.0005 }
            app.pinch(withScale: 1.8, velocity: 1)
            XCTAssertFalse(app.buttons["Undo"].isEnabled)
            attach("Echo Lake map after pan and pinch")
        }

        XCTContext.runActivity(named: "Create a trail leg and an intentional straight leg") { _ in
            findPlace("Echo Trailhead", result: "Echo Trailhead", latitude: 38.8346508, longitude: -120.0442292)
            app.buttons["Add point"].tap()
            findPlace("38.843703,-120.058051", result: "Coordinates", latitude: 38.843703, longitude: -120.058051)
            app.buttons["Add point"].tap()
            awaitRouteReady()
            app.buttons["planner.routingMode"].tap()
            findPlace("38.846900,-120.057900", result: "Coordinates", latitude: 38.846900, longitude: -120.057900)
            app.buttons["Add point"].tap()
            awaitRouteReady()
            XCTAssertEqual(app.buttons["Undo"].value as? String, "3 edits available")
            assertStraightLeg()
            attach("Echo Lake mixed draft")
        }

        XCTContext.runActivity(named: "Recover the mixed draft and open the saved route in Navigate") { _ in
            app.terminate()
            launch(flags, reset: false)
            openCreateMap("Tahoe / Desolation")
            awaitRouteReady()
            assertStraightLeg()
            app.buttons["Save route"].tap()
            app.tabBars.buttons["Library"].tap()
            let route = app.staticTexts["New Route"].firstMatch
            XCTAssertTrue(route.waitForExistence(timeout: 8))
            route.tap()
            let navigate = app.buttons["Open in Navigate"]
            XCTAssertTrue(navigate.waitForExistence(timeout: 6))
            navigate.tap()
            assertNavigateMap("Tahoe / Desolation")
            let routePicker = navigateRoutePicker()
            XCTAssertTrue(routePicker.waitForExistence(timeout: 8))
            waitForValue("New Route", element: routePicker, timeout: 8)
            XCTAssertTrue(app.buttons["Frame route"].exists)
            for control in ["Add point", "Add pin", "Save route", "Close route editor"] {
                XCTAssertFalse(app.buttons[control].exists, "\(control) must not appear in Navigate")
            }
            assertNoLegacyRoutesUI()
            routePicker.tap()
            XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 5),
                          "Route selection should use the searchable Select route sheet")
            let newRouteChoice = routeRow(named: "New Route")
            XCTAssertTrue(newRouteChoice.waitForExistence(timeout: 5))
            XCTAssertFalse(app.navigationBars["Routes"].exists,
                           "Route selection must use the searchable sheet, not the removed Routes sheet")
            newRouteChoice.tap()
            XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5))
            waitForValue("New Route", element: routePicker, timeout: 5)
            attach("Echo Lake in Navigate")

            app.terminate()
            launch(flags, reset: false)
            assertNavigateMap("Tahoe / Desolation", timeout: 10)
            let persistedRoutePicker = navigateRoutePicker()
            XCTAssertTrue(persistedRoutePicker.waitForExistence(timeout: 8))
            waitForValue("New Route", element: persistedRoutePicker, timeout: 8)
        }
    }

    private struct MapProbe {
        let lat: Double
        let lon: Double
        let zoom: Double
        let regular: Int
        let index: Int
        let trails: Int

        init?(_ value: String?) {
            guard let fields = value?.split(separator: " "), fields.count == 7, fields[0] == "ready",
                  let lat = Double(fields[1]), let lon = Double(fields[2]), let zoom = Double(fields[3]),
                  let regular = Int(fields[4]), let index = Int(fields[5]), let trails = Int(fields[6]) else { return nil }
            self.lat = lat; self.lon = lon; self.zoom = zoom
            self.regular = regular; self.index = index; self.trails = trails
        }
    }

    private func openCreateMap(_ name: String) {
        app.tabBars.buttons["Create"].tap()
        let row = app.staticTexts[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 8))
    }

    private func waitForMap(_ matches: @escaping (MapProbe) -> Bool) {
        let map = app.descendants(matching: .any)["qa.mapProbe"].firstMatch
        let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard map.exists, let reading = MapProbe(map.value as? String) else { return false }
            return matches(reading)
        }, object: nil)
        let result = XCTWaiter.wait(for: [event], timeout: 24)
        if result != .completed {
            XCTFail("Map did not reach the expected camera/render state (\(result)); probe exists=\(map.exists), raw value=\(map.value as? String ?? "nil")")
        }
    }

    private func findPlace(_ name: String, result: String, latitude: Double, longitude: Double) {
        app.buttons["Search"].tap()
        let field = app.textFields["Search places"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        if (field.value as? String) != name {
            field.tap()
            field.typeText(String(repeating: "\u{8}", count: name.count + 4))
            field.typeText(name)
        }
        let target = app.buttons[result].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 12), "Missing search result \(result) for query \(name); field value was \(field.value as? String ?? "nil")")
        target.tap()
        waitForMap { abs($0.lat - latitude) < 0.0003 && abs($0.lon - longitude) < 0.0003 }
    }

    private func awaitRouteReady() {
        let save = app.buttons["Save route"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    }

    private func assertStraightLeg() {
        let profile = app.descendants(matching: .any)["planner.liveProfile"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        let value = profile.value as? String ?? ""
        XCTAssertTrue(value.localizedCaseInsensitiveContains("Straight line"),
                      "planner.liveProfile accessibility value was \"\(value)\"")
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
        let graph = app.descendants(matching: .any)["planner.liveProfile"].firstMatch
        let tabs = app.tabBars.firstMatch
        XCTAssertFalse(app.buttons["Map information"].exists)
        for (name, item) in [("save", save), ("map picker", picker), ("close", close),
                             ("search", search), ("frame", frame), ("north", north),
                             ("layers", layers), ("graph", graph), ("tabs", tabs)] {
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
