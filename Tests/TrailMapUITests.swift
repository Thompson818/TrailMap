import XCTest

final class TrailMapUITests: XCTestCase {
    private var app: XCUIApplication!
    private let tahoeMapID = "91F7DC60-EE90-411C-9A2F-E597F04B870E"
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
    private func locationSection() -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "At Your Location")).firstMatch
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
    private func saveStatus() -> XCUIElement {
        app.descendants(matching: .any)["planner.saveStatus"]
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
        XCTAssertLessThan(block.frame.height, 135,
                          "Collapsed Route Block should stay compact while still showing the explicit elevation disclosure row", file: file, line: line)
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
            XCTAssertEqual(toggle.label, "Elevation profile", file: file, line: line)
            waitForValue("Collapsed", element: toggle, timeout: 5)
            XCTAssertGreaterThanOrEqual(toggle.frame.height, 44,
                                        "Route Block elevation disclosure must keep a full 44-point hit target", file: file, line: line)
        }
        XCTAssertFalse(elevationProfile().exists, "Collapsed Route Block must hide the elevation graph", file: file, line: line)
        XCTAssertFalse(elevationUnavailable().exists, "Collapsed Route Block must hide the elevation empty state", file: file, line: line)
    }
    private func selectNavigateRoute(_ name: String, timeout: TimeInterval = 5, searchQuery: String? = nil) {
        let picker = navigateRoutePicker()
        XCTAssertTrue(picker.waitForExistence(timeout: timeout))
        picker.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: timeout),
                      "Route picker should open the searchable Select route sheet")
        if let searchQuery {
            let search = routeSearchField(timeout: timeout)
            search.tap()
            search.typeText(searchQuery)
        }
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
        let group = app.buttons["library.routeGroup.custom-\(tahoeMapID)"]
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
        XCTAssertTrue(locationSection().waitForExistence(timeout: 12))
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
        launch(["-seed-navigation-routes", "-link-seeded-routes"])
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
        launch(["-seed-navigation-routes", "-link-seeded-routes"])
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

    func testNavigatePickerGroupsOwnershipAndCustomOnlyFilter() {
        launch(["-seed-navigation-routes", "-link-seeded-tahoe", "-seed-included-routes"])
        open("Tahoe / Desolation")
        navigateRoutePicker().tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 8))

        let customHeader = app.staticTexts["Custom Routes"]
        let includedHeader = app.staticTexts["Included Routes"]
        XCTAssertTrue(customHeader.waitForExistence(timeout: 5))
        XCTAssertTrue(includedHeader.waitForExistence(timeout: 5))
        XCTAssertLessThan(customHeader.frame.minY, includedHeader.frame.minY,
                          "Custom Routes must be the first ownership group")
        let custom = routeRow(named: "QA Alpine Loop")
        let included = routeRow(named: "QA Included Echo")
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        XCTAssertTrue(included.waitForExistence(timeout: 5))
        XCTAssertLessThan(custom.frame.minY, included.frame.minY,
                          "A custom route must sort before included package routes")

        let customOnly = app.buttons["navigate.customOnlyFilter"]
        XCTAssertTrue(customOnly.waitForExistence(timeout: 5))
        XCTAssertEqual(customOnly.value as? String, "Off")
        customOnly.tap()
        waitForValue("On", element: customOnly, timeout: 3)
        XCTAssertTrue(custom.exists)
        XCTAssertTrue(included.waitForNonExistence(timeout: 3))
        XCTAssertTrue(includedHeader.waitForNonExistence(timeout: 3))

        app.buttons["Clear"].tap()
        waitForValue("Off", element: customOnly, timeout: 3)
        XCTAssertTrue(routeRow(named: "QA Included Echo").waitForExistence(timeout: 3),
                      "Clear must restore the included routes without changing route selection")
        app.navigationBars["Select Route"].buttons["Cancel"].tap()
    }

    func testCreateElevationDisclosureKeepsEditingControlsReachable() {
        launch(["-qa-map-probe"])
        openCreateMap("Tahoe / Desolation")
        let toggle = app.buttons["planner.elevationProfile.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        XCTAssertEqual(toggle.label, "Elevation profile")
        waitForValue("Collapsed", element: toggle, timeout: 3)

        toggle.tap()
        waitForValue("Expanded", element: toggle, timeout: 3)
        let placeholder = app.descendants(matching: .any)["planner.profilePlaceholder"]
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5))

        var railFrames: [CGRect] = []
        for name in ["More Options", "Routing mode: Magnet", "Add pin", "Add point"] {
            let control = app.buttons[name]
            XCTAssertTrue(control.waitForExistence(timeout: 5), "Missing Create rail control \(name)")
            XCTAssertEqual(control.frame.height, 44, accuracy: 1.5, "\(name) must remain at least a 44-point target")
            railFrames.append(control.frame)
        }
        if let firstRail = railFrames.first {
            XCTAssertTrue(railFrames.allSatisfy { abs($0.minY - firstRail.minY) < 2 },
                          "Create editing controls must share one bottom row")
            for pair in zip(railFrames, railFrames.dropFirst()) {
                XCTAssertLessThan(pair.0.minX, pair.1.minX,
                                  "Create rail order must be More Options, routing mode, pin, point")
            }
            XCTAssertGreaterThan(firstRail.minY, placeholder.frame.maxY - 2,
                                 "Create editing controls must sit below the full-width elevation plot")
            var historyFrames: [CGRect] = []
            for identifier in ["planner.undo", "planner.redo"] {
                let history = app.buttons[identifier]
                XCTAssertTrue(history.waitForExistence(timeout: 5), "Missing Create history control \(identifier)")
                XCTAssertEqual(history.frame.height, 44, accuracy: 1.5, "\(identifier) must remain a 44-point target")
                XCTAssertLessThan(history.frame.maxY, firstRail.minY + 2,
                                  "\(identifier) must sit in the row above the editing rail")
                XCTAssertLessThan(history.frame.maxY, toggle.frame.minY + 2,
                                  "\(identifier) must float above the entire route create block")
                historyFrames.append(history.frame)
            }
            if historyFrames.count == 2 {
                XCTAssertLessThan(abs(historyFrames[0].minY - historyFrames[1].minY), 2,
                                  "Undo and redo must share one floating row")
                XCTAssertLessThan(abs(historyFrames[1].minX - historyFrames[0].maxX), 2,
                                  "Undo and redo must be adjacent segments of one connected pill")
            }
        }

        toggle.tap()
        waitForValue("Collapsed", element: toggle, timeout: 3)
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 3),
                      "Closing the Create elevation disclosure must hide the plot placeholder")
        for name in ["More Options", "Routing mode: Magnet", "Add pin", "Add point"] {
            XCTAssertTrue(app.buttons[name].exists,
                          "\(name) must remain reachable while the elevation plot is closed")
        }

        toggle.tap()
        waitForValue("Expanded", element: toggle, timeout: 3)
        XCTAssertTrue(placeholder.waitForExistence(timeout: 3))
    }

    func testLibraryRouteGroupsAndUnassignedRoutes() {
        launch(["-seed-navigation-routes", "-link-seeded-routes", "-seed-included-routes"])
        XCTAssertTrue(app.staticTexts["Maps"].waitForExistence(timeout: 10))
        attach("Library flat map rows")

        XCTAssertFalse(app.staticTexts["Custom Routes"].exists,
                       "Custom route groups must be hidden behind the map disclosure")
        XCTAssertFalse(app.staticTexts["Included Routes"].exists,
                       "Included route groups must be hidden behind the map disclosure")

        let bearDisclosure = app.buttons["Show routes for Bear Lake"]
        XCTAssertTrue(bearDisclosure.waitForExistence(timeout: 8))
        let bearTitle = app.staticTexts["Bear Lake"].firstMatch
        XCTAssertTrue(bearTitle.exists)
        XCTAssertLessThan(bearDisclosure.frame.maxX, bearTitle.frame.minX,
                          "Map route disclosure must be an independent leading control before the thumbnail/title")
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
        XCTAssertFalse(app.staticTexts["QA Included Echo"].exists,
                       "Package route rows must not render directly in the Library list")
        let includedBrowser = app.buttons["library.browseIncluded.\(tahoeMapID)"]
        XCTAssertTrue(includedBrowser.waitForExistence(timeout: 5),
                      "Included Routes must open the route browser directly")
        XCTAssertTrue(includedBrowser.label.contains("Included Routes"))
        includedBrowser.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 8))
        app.navigationBars["Select Route"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5))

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
        let browse = app.buttons["library.browseIncluded.\(tahoeMapID)"]
        XCTAssertTrue(browse.waitForExistence(timeout: 5))
        browse.tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["navigate.routeSort"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["navigate.customOnlyFilter"].exists,
                       "The included-route browser shares rows and formatting but not Navigate's custom-only filter")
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

    func testRouteExplorerOverlapWheelSelectionAndLayerPreference() {
        launch(["-seed-included-routes", "-debug-camera", "-120.12", "39.02", "15"])
        open("Tahoe / Desolation")
        XCTAssertTrue(navigateRoutePicker().waitForExistence(timeout: 8))
        let summary = app.descendants(matching: .any)["routeExplorer.accessibilitySummary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        let scale = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Map scale")).firstMatch
        XCTAssertTrue(scale.waitForExistence(timeout: 8), "Camera feedback should arrive before tapping the pinned start")
        let readiness = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "explorer hit testing ready"),
            object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [readiness], timeout: 10), .completed,
                       "Explorer hit testing must become ready before tapping the pinned fixture center")
        attach("Route Explorer clustered trailhead")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        attach("Route Explorer immediately after center tap")
        XCTAssertTrue(app.staticTexts["Overlapping routes"].waitForExistence(timeout: 8),
                      "Tapping the clustered trailhead should open overlap preview")
        XCTAssertTrue(app.staticTexts["QA Included Echo"].waitForExistence(timeout: 3))

        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 3), "Portrait standard text overlap resolution should use a wheel")
        wheel.adjust(toPickerWheelValue: "QA Included Loop")
        XCTAssertTrue(app.staticTexts["QA Included Loop"].waitForExistence(timeout: 3))

        let select = app.buttons["routeExplorer.select"]
        XCTAssertTrue(select.waitForExistence(timeout: 3))
        select.tap()
        waitForValue("QA Included Loop", element: navigateRoutePicker(), timeout: 8)
        XCTAssertTrue(summary.waitForNonExistence(timeout: 3),
                      "Route Explorer must be hidden while the committed route is active")

        XCTAssertTrue(app.buttons["navigate.routePicker.clear"].waitForExistence(timeout: 3))
        app.buttons["navigate.routePicker.clear"].tap()
        waitForValue("No route selected", element: navigateRoutePicker(), timeout: 5)
        XCTAssertTrue(summary.waitForExistence(timeout: 5),
                      "Clearing the active route should restore the remembered explorer layer")

        let explorerControl = app.buttons["mapControl.routeExplorer"]
        XCTAssertTrue(explorerControl.waitForExistence(timeout: 3))
        explorerControl.tap()
        XCTAssertTrue(summary.waitForNonExistence(timeout: 5),
                      "Turning off the persisted explorer layer should remove discovery affordances")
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

    func testNavigatePickerSort() {
        launch(["-seed-included-routes"])
        open("Tahoe / Desolation")
        navigateRoutePicker().tap()
        XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 8))
        let echo = routeRow(named: "QA Included Echo")
        let loop = routeRow(named: "QA Included Loop")
        XCTAssertTrue(echo.waitForExistence(timeout: 5))
        XCTAssertTrue(loop.exists)

        func assertOrder(_ first: XCUIElement, _ second: XCUIElement, _ label: String) {
            XCTAssertLessThan(first.frame.minY, second.frame.minY,
                              "\(label) should list \(first.label) before \(second.label)")
        }

        assertOrder(echo, loop, "Name")
        app.buttons["navigate.routeSort"].tap()
        app.buttons["Longest"].tap()
        assertOrder(loop, echo, "Longest")
        app.buttons["navigate.routeSort"].tap()
        app.buttons["Least elevation gain"].tap()
        assertOrder(loop, echo, "Least elevation gain")
        app.buttons["navigate.routeSort"].tap()
        app.buttons["Most elevation gain"].tap()
        assertOrder(echo, loop, "Most elevation gain")
        app.buttons["navigate.routeSort"].tap()
        app.buttons["Shortest"].tap()
        assertOrder(echo, loop, "Shortest")
        app.navigationBars["Select Route"].buttons["Cancel"].tap()
    }

    func testRouteBlockExpandCollapseAndElevationStates() {
        launch(["-seed-navigation-routes", "-link-seeded-routes"])
        open("Bear Lake")
        selectNavigateRoute("QA Alpine Loop")
        assertCollapsedRouteBlock(pickerValue: "QA Alpine Loop")

        let toggle = navigateRouteToggle()
        toggle.tap()
        waitForValue("Expanded", element: toggle, timeout: 5)
        XCTAssertTrue(elevationProfile().waitForExistence(timeout: 5),
                      "Expanding QA Alpine Loop should show its elevation graph")
        XCTAssertFalse(elevationUnavailable().exists)
        attach("Navigate Route Block expanded")

        toggle.tap()
        waitForValue("Collapsed", element: toggle, timeout: 5)
        XCTAssertTrue(elevationProfile().waitForNonExistence(timeout: 3),
                      "Collapsing the Route Block must hide the elevation graph")
        XCTAssertFalse(elevationUnavailable().exists)

        toggle.tap()
        waitForValue("Expanded", element: toggle, timeout: 5)
        XCTAssertTrue(elevationProfile().waitForExistence(timeout: 5))
        selectNavigateRoute("QA Lake Traverse")
        waitForValue("Collapsed", element: toggle, timeout: 5)
        XCTAssertFalse(elevationProfile().exists,
                       "Selecting a replacement route must return to the compact summary")
        XCTAssertFalse(elevationUnavailable().exists)

        toggle.tap()
        XCTAssertTrue(elevationUnavailable().waitForExistence(timeout: 5),
                      "Expanding the seeded no-elevation route must show the empty state")
        XCTAssertFalse(elevationProfile().exists)

        toggle.tap()
        waitForValue("Collapsed", element: toggle, timeout: 5)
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
        XCTAssertTrue(locationSection().waitForExistence(timeout: 10))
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
        XCTAssertTrue(locationSection().waitForExistence(timeout: 12))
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
    private var mapLayersPanel: XCUIElement {
        app.descendants(matching: .any)["mapLayers.panel"].firstMatch
    }

    private func openMapLayers() {
        let layers = app.buttons["mapControl.layers"]
        XCTAssertTrue(layers.waitForExistence(timeout: 10))
        layers.tap()
        XCTAssertTrue(mapLayersPanel.waitForExistence(timeout: 5))
    }

    private func closeMapLayers() {
        app.buttons["mapLayers.close"].tap()
        XCTAssertTrue(mapLayersPanel.waitForNonExistence(timeout: 5))
    }

    func testTahoeMapLayerPanelOffersLabelsAndContours() {
        launch()
        app.tabBars.buttons["Create"].tap()
        let tahoe = app.staticTexts["Tahoe / Desolation"]
        XCTAssertTrue(tahoe.waitForExistence(timeout: 15))
        tahoe.tap()

        openMapLayers()
        let contours = app.buttons["mapLayers.toggle.contours"]
        XCTAssertTrue(contours.waitForExistence(timeout: 5))
        let search = app.textFields["mapLayers.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("lAb")
        XCTAssertTrue(app.buttons["mapLayers.toggle.labels"].waitForExistence(timeout: 5))
        XCTAssertTrue(contours.waitForNonExistence(timeout: 5), "Search should hide nonmatching layers")
        attach("Tahoe map layer controls")
        search.typeText("qqq")
        XCTAssertTrue(app.staticTexts["No matching layers"].waitForExistence(timeout: 5))
        closeMapLayers()

        openMapLayers()
        XCTAssertTrue(contours.waitForExistence(timeout: 5), "Reopening should clear the search query")
        closeMapLayers()
    }

    func testSettingsSourcesAndStorageUsePushNavigation() {
        launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Miles (mi)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Feet (ft)"].exists)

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
        XCTAssertTrue(app.navigationBars["Offline Maps and Route Storage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Offline maps and route storage"].waitForExistence(timeout: 5))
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
        expandCreateElevationIfNeeded()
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
        revealTahoeCustomRoute(named: "Untitled Route")
        app.staticTexts["Untitled Route"].tap()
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
        revealTahoeCustomRoute(named: "Untitled Route")
        app.staticTexts["Untitled Route"].tap()
        XCTAssertTrue(app.buttons["Edit route"].waitForExistence(timeout: 5))
        app.buttons["Edit route"].tap()
        expandCreateElevationIfNeeded()
        XCTAssertTrue(app.descendants(matching: .any)["planner.liveProfile"].firstMatch.waitForExistence(timeout: 10))
        // Reopening a persisted route must show the saved status dot.
        waitForValue("Saved", element: saveStatus(), timeout: 5)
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
        waitForValue("Unsaved changes", element: saveStatus(), timeout: 5)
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
        let layers = app.buttons["mapControl.layers"]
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

        openMapLayers()
        let list = mapLayersPanel.scrollViews.firstMatch
        let lower = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let upper = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        for name in ["relief", "contours", "vegetation", "water", "roads", "trails",
                     "peaks", "facilities", "boundaries", "places", "labels"] {
            let row = app.buttons["mapLayers.toggle.\(name)"]
            for _ in 0..<3 {
                if row.isHittable { break }
                lower.press(forDuration: 0.05, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertTrue(row.isHittable, "Missing map layer: \(name)")
        }
        closeMapLayers()
    }

    func testCreateMapOffersTerrainModeAndKeepsEditingControls() {
        launch()
        openCreateMap("Glacier National Park")

        let mode = app.buttons["navigate.terrain.mode"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"),
                                              object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed,
                       "Glacier's Create terrain toggle never became enabled")

        func assertCreateEditingControls(in mapMode: String) {
            for identifier in ["planner.point", "planner.pin", "planner.elevationProfile.toggle"] {
                let control = app.buttons[identifier]
                XCTAssertTrue(control.waitForExistence(timeout: 5), "\(identifier) is missing in Create \(mapMode)")
                XCTAssertTrue(control.isHittable, "\(identifier) is not reachable in Create \(mapMode)")
            }
        }

        waitForLabel("Map mode, 2D", element: mode)
        assertCreateEditingControls(in: "2D")
        mode.tap()
        waitForLabel("Map mode, 3D", element: mode, timeout: 10)
        assertCreateEditingControls(in: "3D")
        mode.tap()
        waitForLabel("Map mode, 2D", element: mode, timeout: 10)
        assertCreateEditingControls(in: "restored 2D")
    }

    /// GeoPDF maps have no vector routing or elevation sidecar: the routing
    /// rail and elevation disclosure must present disabled straight-line state,
    /// and Settings must reach the map repository list.
    func testCreateGeoPDFCapabilitiesAndRepositorySettings() {
        launch(["-qa-map-probe"])
        openCreateMap("Bear Lake")
        let elevation = app.buttons["planner.elevationProfile.toggle"]
        let mode = app.buttons["planner.routingMode"]
        XCTAssertTrue(elevation.waitForExistence(timeout: 8))
        XCTAssertFalse(elevation.isEnabled)
        XCTAssertEqual(elevation.value as? String, "Unavailable")
        XCTAssertFalse(mode.isEnabled)
        XCTAssertEqual(mode.value as? String, "Line")
        let status = app.descendants(matching: .any)["planner.saveStatus"].firstMatch
        waitForValue("Unsaved changes", element: status, timeout: 4)
        attach("GeoPDF disabled controls - unsaved")
        app.tabBars.buttons["Settings"].tap()
        app.buttons["settings.mapRepositories"].tap()
        XCTAssertTrue(app.navigationBars["Map Repositories"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["TrailMap Official"].exists)
        XCTAssertTrue(app.staticTexts["Updates"].exists
                      || app.descendants(matching: .any)
                          .matching(NSPredicate(format: "label CONTAINS %@", "Updates")).firstMatch.exists)
        attach("Map Repositories")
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
                openMapLayers()
                let contours = app.buttons["mapLayers.toggle.contours"]
                waitForValue("On", element: contours)
                contours.tap()
                waitForValue("Off", element: contours)
                closeMapLayers()
                waitForMap { camera($0) && $0.regular == 0 && $0.index == 0 && $0.trails > 0 }
                attach("\(name) contours off")
                openMapLayers()
                contours.tap()
                waitForValue("On", element: contours)
                closeMapLayers()
                waitForMap { camera($0) && $0.regular > 0 && $0.index > 0 && $0.trails > 0 }
                app.terminate()
            }
        }
    }

    /// Native-vector evidence for production direction chevrons. The draft is
    /// intentionally rebuilt from the start/turnaround/start control points of
    /// the bundled "Eagle Falls Trailhead to Eagle Lake" out-and-back package
    /// route, then reopened at fixed QA cameras. This keeps the structural
    /// probe on MapLibre Native instead of the Navigate terrain WebView.
    func testNativeRouteDirectionChevronRenderEvidence() {
        let start = (lat: 38.951938, lon: -120.113084)
        let turnaround = (lat: 38.943491, lon: -120.121100)
        let centerLat = (start.lat + turnaround.lat) / 2
        let centerLon = (start.lon + turnaround.lon) / 2
        let probe = ["-qa-map-probe"]

        XCTContext.runActivity(named: "Create the out-and-back draft from bundled-route control points") { _ in
            launch(probe)
            openCreateMap("Tahoe / Desolation")
            addPointAtCoordinate(latitude: start.lat, longitude: start.lon)
            addPointAtCoordinate(latitude: turnaround.lat, longitude: turnaround.lon)
            awaitRouteReady(timeout: 20)
            addPointAtCoordinate(latitude: start.lat, longitude: start.lon)
            awaitRouteReady(timeout: 20)
            XCTAssertEqual(app.buttons["Undo"].value as? String, "3 edits available")
            attach("Native direction draft control points")
            app.terminate()
        }

        XCTContext.runActivity(named: "Hiking-zoom native vector arrows") { _ in
            launch(probe + ["-debug-camera", String(centerLon), String(centerLat), "14.6"], reset: false)
            openCreateMap("Tahoe / Desolation")
            awaitRouteReady(timeout: 20)
            let camera: (MapProbe) -> Bool = {
                abs($0.lat - centerLat) < 0.0005 && abs($0.lon - centerLon) < 0.0005 && abs($0.zoom - 14.6) < 0.12
            }
            waitForMap { camera($0) && $0.directionArrows > 0 }
            let reading = currentMapProbe()
            XCTAssertGreaterThan(reading?.directionArrows ?? 0, 0,
                                 "The native vector probe should count rendered direction chevrons at hiking zoom")
            attach("Native vector direction chevrons z14.6 count \(reading?.directionArrows ?? -1)")
            app.terminate()
        }

        XCTContext.runActivity(named: "Zoom-gated native vector arrows") { _ in
            launch(probe + ["-debug-camera", String(centerLon), String(centerLat), "13.4"], reset: false)
            openCreateMap("Tahoe / Desolation")
            awaitRouteReady(timeout: 20)
            let camera: (MapProbe) -> Bool = {
                abs($0.lat - centerLat) < 0.0005 && abs($0.lon - centerLon) < 0.0005 && abs($0.zoom - 13.4) < 0.12
            }
            waitForMap { camera($0) && $0.trails > 0 }
            // Give the restored route overlay time to install before treating zero
            // as zoom-gate evidence rather than merely "overlay not loaded yet".
            Thread.sleep(forTimeInterval: 2)
            let reading = currentMapProbe()
            XCTAssertEqual(reading?.directionArrows ?? -1, 0,
                           "The native vector probe must not count direction chevrons below minzoom 13.5")
            attach("Native vector direction chevrons z13.4 gated count \(reading?.directionArrows ?? -1)")
            app.terminate()
        }
    }

    /// Visual evidence for the real bundled package route in Navigate's terrain
    /// renderer. Chevrons are decorative and intentionally inaccessible, so the
    /// screenshots are the acceptance artifact; structural native-vector proof
    /// lives in testNativeRouteDirectionChevronRenderEvidence.
    func testNavigateIncludedRouteDirectionChevronVisualEvidence() {
        launch()
        open("Tahoe / Desolation")
        selectNavigateRoute("Eagle Falls Trailhead to Eagle Lake", searchQuery: "Eagle Lake")
        assertCollapsedRouteBlock(pickerValue: "Eagle Falls Trailhead to Eagle Lake")

        let mode = app.buttons["navigate.terrain.mode"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 18), .completed,
                       "Tahoe Navigate terrain mode never became ready")
        waitForLabel("Map mode, 2D", element: mode, timeout: 8)

        // Automatic route framing intentionally stays near the 2,000 ft scale;
        // the attachment records which sparse direction tier is visible there.
        Thread.sleep(forTimeInterval: 6)
        let framedScale = mapScaleAccessibilityLabel()
        attach("Navigate included Eagle Lake framed zoom direction gate")

        app.pinch(withScale: 2.0, velocity: 1)
        Thread.sleep(forTimeInterval: 4)
        let hikingScale = mapScaleAccessibilityLabel()
        XCTAssertNotNil(framedScale, "Navigate should expose the framed map scale")
        XCTAssertNotNil(hikingScale, "Navigate should expose the hiking-zoom map scale")
        if let framedScale, let hikingScale {
            XCTAssertNotEqual(hikingScale, framedScale, "Pinching to hiking zoom should change the Navigate map scale")
        }
        attach("Navigate included Eagle Lake hiking zoom 2D direction chevrons")

        // Rotate the same rendered route before terrain mode. The chevron images
        // are decorative, so the compass value is the structural rotation check
        // and the attachment is the directional visual artifact.
        let compass = app.buttons["Reset map to north up"]
        XCTAssertTrue(compass.waitForExistence(timeout: 5), "Navigate compass control is missing")
        app.rotate(0.65, withVelocity: 1)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertNotEqual(compass.value as? String, "0 degrees", "Rotate gesture should change the Navigate camera bearing")
        attach("Navigate included Eagle Lake rotated hiking zoom 2D direction chevrons")
        compass.tap()
        waitForValue("0 degrees", element: compass, timeout: 5)

        mode.tap()
        waitForLabel("Map mode, 3D", element: mode, timeout: 12)
        // Terrain is a separate WebKit renderer path and may still be materializing
        // after the status flips. Keep a diagnostic screenshot, but do not treat
        // decorative chevrons' lack of accessibility exposure as a failure.
        Thread.sleep(forTimeInterval: 12)
        attach("Navigate included Eagle Lake hiking zoom 3D renderer probe")
    }

    func testGeoPDFRouteDirectionChevronVisualEvidence() {
        launch(["-seed-navigation-routes", "-link-seeded-routes", "-seed-pdf-direction-route"])
        open("Bear Lake")
        selectNavigateRoute("QA PDF Out and Back", searchQuery: "PDF Out")
        assertCollapsedRouteBlock(pickerValue: "QA PDF Out and Back")

        let canvas = app.otherElements["mapCanvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 8), "GeoPDF canvas is missing")
        func scaleReading() -> Double? {
            guard let text = canvas.value as? String, let first = text.split(separator: " ").first else { return nil }
            return Double(first)
        }
        func waitForScale(_ matches: @escaping (Double) -> Bool, timeout: TimeInterval = 5) -> Double? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let value = scaleReading(), matches(value) { return value }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return nil
        }
        guard let hikingScale = waitForScale({ $0 > 0 && $0 <= 12 }) else {
            XCTFail("GeoPDF route framing did not reach the direction-arrow scale gate; probe value was \(canvas.value as? String ?? "nil")")
            return
        }
        attach("GeoPDF out-and-back hiking zoom direction chevrons")

        let zoomOut = app.buttons["qa.directionZoomOut"]
        XCTAssertTrue(zoomOut.waitForExistence(timeout: 5), "QA direction zoom control is missing")
        zoomOut.tap()
        guard let zoomedOutScale = waitForScale({ $0 > 12 }) else {
            XCTFail("GeoPDF zoom focus did not cross the direction-arrow scale gate; probe value was \(canvas.value as? String ?? "nil")")
            return
        }
        XCTAssertGreaterThan(zoomedOutScale, hikingScale)
        let scaleEvidence = "hikingScale=\(hikingScale)\nzoomedOutScale=\(zoomedOutScale)\ngate=12 metersPerPoint\n"
        let scaleAttachment = XCTAttachment(data: Data(scaleEvidence.utf8), uniformTypeIdentifier: "public.plain-text")
        scaleAttachment.name = "GeoPDF direction scale gate probe values"
        scaleAttachment.lifetime = .keepAlways
        add(scaleAttachment)
        attach("GeoPDF zoomed out direction gate")

        let frame = app.buttons["Frame route"]
        XCTAssertTrue(frame.waitForExistence(timeout: 5), "Frame route control is missing")
        frame.tap()
        Thread.sleep(forTimeInterval: 2)
        attach("GeoPDF reframed hiking zoom direction chevrons")

        let compass = app.buttons["Reset map to north up"]
        XCTAssertTrue(compass.waitForExistence(timeout: 5), "GeoPDF compass control is missing")
        app.rotate(0.65, withVelocity: 1)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertNotEqual(compass.value as? String, "0 degrees", "Rotate gesture should change the GeoPDF camera bearing")
        attach("GeoPDF rotated out-and-back direction chevrons")
        compass.tap()
        waitForValue("0 degrees", element: compass, timeout: 5)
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

        XCTContext.runActivity(named: "Save status tracks persisted state") { _ in
            waitForValue("Unsaved changes", element: saveStatus(), timeout: 5)
        }

        XCTContext.runActivity(named: "Recover the mixed draft and open the saved route in Map") { _ in
            app.terminate()
            launch(flags, reset: false)
            openCreateMap("Tahoe / Desolation")
            awaitRouteReady()
            assertStraightLeg()
            app.buttons["Save route"].tap()
            waitForValue("Saved", element: saveStatus(), timeout: 8)
            app.tabBars.buttons["Library"].tap()
            let tahoeDisclosure = app.buttons["Show routes for Tahoe / Desolation"]
            XCTAssertTrue(tahoeDisclosure.waitForExistence(timeout: 8))
            tahoeDisclosure.tap()
            let customGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Custom Routes")).firstMatch
            XCTAssertTrue(customGroup.waitForExistence(timeout: 5))
            customGroup.tap()
            let route = app.staticTexts["Untitled Route"].firstMatch
            XCTAssertTrue(route.waitForExistence(timeout: 8))
            route.tap()
            let navigate = app.buttons["Open in Map"]
            XCTAssertTrue(navigate.waitForExistence(timeout: 6))
            navigate.tap()
            assertNavigateMap("Tahoe / Desolation")
            let routePicker = navigateRoutePicker()
            XCTAssertTrue(routePicker.waitForExistence(timeout: 8))
            waitForValue("Untitled Route", element: routePicker, timeout: 8)
            XCTAssertTrue(app.buttons["Frame route"].exists)
            for control in ["Add point", "Add pin", "Save route", "Close route editor"] {
                XCTAssertFalse(app.buttons[control].exists, "\(control) must not appear in Navigate")
            }
            assertNoLegacyRoutesUI()
            routePicker.tap()
            XCTAssertTrue(app.navigationBars["Select Route"].waitForExistence(timeout: 5),
                          "Route selection should use the searchable Select route sheet")
            let newRouteChoice = routeRow(named: "Untitled Route")
            XCTAssertTrue(newRouteChoice.waitForExistence(timeout: 5))
            XCTAssertFalse(app.navigationBars["Routes"].exists,
                           "Route selection must use the searchable sheet, not the removed Routes sheet")
            newRouteChoice.tap()
            XCTAssertTrue(app.navigationBars["Select Route"].waitForNonExistence(timeout: 5))
            waitForValue("Untitled Route", element: routePicker, timeout: 5)
            attach("Echo Lake in Navigate")

            app.terminate()
            launch(flags, reset: false)
            assertNavigateMap("Tahoe / Desolation", timeout: 10)
            let persistedRoutePicker = navigateRoutePicker()
            XCTAssertTrue(persistedRoutePicker.waitForExistence(timeout: 8))
            waitForValue("Untitled Route", element: persistedRoutePicker, timeout: 8)
        }
    }

    private struct MapProbe {
        let lat: Double
        let lon: Double
        let zoom: Double
        let regular: Int
        let index: Int
        let trails: Int
        let directionArrows: Int

        init?(_ value: String?) {
            // Seven fields is the original contour probe contract; newer DEBUG
            // builds append rendered route-direction arrows as an optional eighth field.
            guard let fields = value?.split(separator: " "), fields.count >= 7, fields[0] == "ready",
                  let lat = Double(fields[1]), let lon = Double(fields[2]), let zoom = Double(fields[3]),
                  let regular = Int(fields[4]), let index = Int(fields[5]), let trails = Int(fields[6]) else { return nil }
            self.lat = lat; self.lon = lon; self.zoom = zoom
            self.regular = regular; self.index = index; self.trails = trails
            self.directionArrows = fields.count > 7 ? Int(fields[7]) ?? 0 : 0
        }
    }

    private func openCreateMap(_ name: String) {
        app.tabBars.buttons["Create"].tap()
        let row = app.staticTexts[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 8))
    }

    private func currentMapProbe() -> MapProbe? {
        let map = app.descendants(matching: .any)["qa.mapProbe"].firstMatch
        guard map.exists else { return nil }
        return MapProbe(map.value as? String)
    }

    @discardableResult
    private func waitForMap(_ matches: @escaping (MapProbe) -> Bool) -> MapProbe? {
        let map = app.descendants(matching: .any)["qa.mapProbe"].firstMatch
        let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard map.exists, let reading = MapProbe(map.value as? String) else { return false }
            return matches(reading)
        }, object: nil)
        let result = XCTWaiter.wait(for: [event], timeout: 24)
        if result != .completed {
            XCTFail("Map did not reach the expected camera/render state (\(result)); probe exists=\(map.exists), raw value=\(map.value as? String ?? "nil")")
            return nil
        }
        return currentMapProbe()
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

    private func addPointAtCoordinate(latitude: Double, longitude: Double) {
        let text = String(format: "%.6f,%.6f", latitude, longitude)
        findPlace(text, result: "Coordinates", latitude: latitude, longitude: longitude)
        // Route snapping is sensitive enough that the generic search-camera
        // tolerance is too coarse for package-route control points. Wait for
        // the focus animation to settle within a few meters before using the
        // crosshair as the input point.
        waitForMap { abs($0.lat - latitude) < 0.00007 && abs($0.lon - longitude) < 0.00007 }
        let addPoint = app.buttons["Add point"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: addPoint)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed,
                       "Add point did not become enabled at \(text)")
        XCTAssertTrue(addPoint.isHittable)
        addPoint.tap()
    }

    private func mapScaleAccessibilityLabel() -> String? {
        let scale = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Map scale:"))
            .firstMatch
        guard scale.exists else { return nil }
        return scale.label
    }

    private func awaitRouteReady(timeout: TimeInterval = 10) {
        let save = app.buttons["Save route"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed)
    }

    /// The Create elevation graph starts collapsed; helpers that assert plot
    /// content or full-layout geometry expand it first, mirroring the user.
    private func expandCreateElevationIfNeeded() {
        let profile = app.descendants(matching: .any)["planner.liveProfile"].firstMatch
        guard !profile.exists else { return }
        let toggle = app.buttons["planner.elevationProfile.toggle"]
        guard toggle.waitForExistence(timeout: 5), toggle.isEnabled else { return }
        if (toggle.value as? String) == "Collapsed" {
            toggle.tap()
            waitForValue("Expanded", element: toggle, timeout: 3)
        }
    }

    private func assertStraightLeg() {
        expandCreateElevationIfNeeded()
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
        expandCreateElevationIfNeeded()
        let close = app.buttons["Close route editor"]
        let save = app.buttons["Save route"]
        let picker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Current map:")).firstMatch
        let search = app.buttons["Search"]
        let frame = app.buttons["Frame route"]
        let north = app.buttons["Reset map to north up"]
        let layers = app.buttons["mapControl.layers"]
        let location = app.buttons["Current location"]
        let mode = app.buttons["navigate.terrain.mode"]
        let graph = app.descendants(matching: .any)["planner.liveProfile"].firstMatch
        let tabs = app.tabBars.firstMatch
        XCTAssertFalse(app.buttons["Map information"].exists)
        for (name, item) in [("save", save), ("map picker", picker), ("close", close),
                             ("search", search), ("frame", frame), ("north", north),
                             ("layers", layers), ("location", location), ("mode", mode),
                             ("graph", graph), ("tabs", tabs)] {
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
        let mapControls = [close, picker, save, search, frame, north, layers, location, mode]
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
                             ("layers", layers), ("location", location), ("mode", mode),
                             ("graph", graph), ("tabs", tabs)] {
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
