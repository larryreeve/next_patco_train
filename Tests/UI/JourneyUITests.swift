import XCTest

@MainActor
final class JourneyUITests: XCTestCase {
    private var app: XCUIApplication!

    func testSafetyActionsStayInPlaceWithGPSAtLargeText() {
        var baseline: [CGRect] = []
        for state in ["-safetyStoppedPreview", "-safetyMovingPreview"] {
            app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES", state,
                                   "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            app.launch()
            let safety = app.tabBars.buttons["Safety"].firstMatch
            XCTAssertTrue(safety.waitForExistence(timeout: 15))
            safety.tap()
            let emergency = app.buttons["safety.call911"]
            let police = app.buttons["safety.callPolice"]
            XCTAssertTrue(emergency.waitForExistence(timeout: 5))
            XCTAssertTrue(emergency.isHittable)
            XCTAssertTrue(police.isHittable)
            let frames = [emergency.frame, police.frame]
            if baseline.isEmpty { baseline = frames }
            XCTAssertEqual(frames, baseline)
            XCTAssertFalse(app.buttons["safety.pinned911"].exists)
            app.swipeUp()
            XCTAssertTrue(app.buttons["safety.pinned911"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["safety.pinnedPolice"].isHittable)
            attachScreen(state + "LargeText")
            if state == "-safetyStoppedPreview" { app.terminate() }
        }
    }

    func testSafetyHistoryCannotBeMistakenForCurrentDirection() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES", "-safetyHistoryPreview"]
        app.launch()
        let safety = app.tabBars.buttons["Safety"].firstMatch
        XCTAssertTrue(safety.waitForExistence(timeout: 15))
        safety.tap()
        let guidance = app.staticTexts["safety.dispatchGuidance"]
        XCTAssertTrue(guidance.waitForExistence(timeout: 8))
        XCTAssertTrue(guidance.label.contains("Last known location at"))
        XCTAssertTrue(guidance.label.contains("Between"))
        XCTAssertFalse(guidance.label.contains("Heading"))
        XCTAssertTrue(guidance.label.contains("Last direction: Eastbound"))
        XCTAssertFalse(guidance.label.contains("Next stop:"))
        XCTAssertTrue(app.buttons["safety.call911"].isHittable)
        XCTAssertTrue(app.buttons["safety.callPolice"].isHittable)
        attachScreen("SafetyHistory")
    }

    func testCaptureSafetyLocationStates() {
        for (flag, estimate) in [
            ("-safetyStoppedPreview", "At Franklin Square station"),
            ("-safetyMovingPreview", "Next stop: 9/10th and Locust")
        ] {
            app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES", flag]
            app.launch()
            let safety = app.tabBars.buttons["Safety"].firstMatch
            XCTAssertTrue(safety.waitForExistence(timeout: 15))
            safety.tap()
            let label = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'Estimated location'", estimate)).firstMatch
            XCTAssertTrue(label.waitForExistence(timeout: 8))
            XCTAssertTrue(label.isHittable)
            XCTAssertGreaterThan(label.frame.minY, app.buttons["safety.callPolice"].frame.maxY)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = flag
            shot.lifetime = .keepAlways
            add(shot)
            if flag == "-safetyMovingPreview" {
                reveal(app.buttons["At the station"], bottom: safetyListBottom)
                XCTAssertTrue(app.buttons["At the station"].isHittable)
                let lower = XCTAttachment(screenshot: app.screenshot())
                lower.name = "SafetyLower"
                lower.lifetime = .keepAlways
                add(lower)
            }
            if flag == "-safetyStoppedPreview" { app.terminate() }
        }
    }

    func testTravelTextAlerts() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let info = app.tabBars.buttons["Information"]
        XCTAssertTrue(info.waitForExistence(timeout: 15))
        app.tabBars.buttons["Trip Planning"].tap()
        XCTAssertFalse(app.buttons["PATCO text alerts"].exists)
        attachScreen("PlanningAlerts")
        info.tap()
        let pdf = app.buttons["PATCO alert instructions (PDF)"]
        reveal(pdf, maximumSwipes: 15)
        attachScreen("InformationAlerts")
        pdf.tap()
        let close = app.buttons["Close alert instructions"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        attachScreen("AlertPDF")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        let signup = app.buttons["Sign up for text alerts"]
        reveal(signup)
        // XCTest can report an element under the translucent header as hittable.
        if signup.frame.minY < app.frame.height * 0.2 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        }
        signup.tap()
        XCTAssertTrue(app.staticTexts["PATCOWEEKEND"].waitForExistence(timeout: 5))
        attachScreen("SignupAlerts")
        reveal(app.buttons["Manage or unsubscribe"])
        app.buttons["Manage or unsubscribe"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'STOP'")).firstMatch.exists)
    }

    func testSafetyPDFResources() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES", "-safetyUseBundledPDF", "-safetyNoGPSPreview"]
        app.launch()
        let safety = app.tabBars.buttons["Safety"].firstMatch
        XCTAssertTrue(safety.waitForExistence(timeout: 15))
        safety.tap()
        let button = app.buttons["PATCO safety brochure (PDF)"]
        reveal(button, bottom: safetyListBottom)
        XCTAssertFalse(app.buttons["PATCO emergency contacts (PDF)"].exists)
        attachScreen("SafetyResources")
        button.tap()
        let viewer = app.navigationBars["PATCO Safety Tips"]
        XCTAssertTrue(viewer.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Offline copy"].waitForExistence(timeout: 5))
        attachScreen("PATCO Safety Tips")
        viewer.buttons["Close safety guide"].tap()
        XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
    }

    func testCaptureSafetyScreen() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES", "-safetyUseBundledPDF", "-safetyNoGPSPreview"]
        app.launch()
        let safety = app.tabBars.buttons["Safety"].firstMatch
        XCTAssertTrue(safety.waitForExistence(timeout: 15))
        safety.tap()
        XCTAssertTrue(app.buttons["safety.call911"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Determining direction and next station…"].exists)
        XCTAssertTrue(app.buttons["safety.callPolice"].isHittable)
        XCTAssertFalse(app.buttons["safety.pinned911"].exists)
        XCTAssertFalse(app.buttons["safety.pinnedPolice"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Estimated location'")).firstMatch.exists)
        let dispatchGuidance = app.staticTexts["safety.dispatchGuidance"]
        XCTAssertTrue(dispatchGuidance.isHittable)
        XCTAssertTrue(dispatchGuidance.label.contains("Your station or next stop"))
        XCTAssertTrue(dispatchGuidance.label.contains("What’s happening"))
        let exampleButton = app.buttons["safety.dispatchCarNumber"]
        XCTAssertTrue(exampleButton.isHittable)
        XCTAssertTrue(exampleButton.label.contains("Car number, if known"))
        XCTAssertGreaterThan(dispatchGuidance.frame.minY, app.buttons["safety.callPolice"].frame.maxY)
        XCTAssertTrue(app.staticTexts["Call first. Share what you know."].isHittable)
        attachScreen("Safety")
        exampleButton.tap()
        let carExample = app.navigationBars["Car number example"]
        XCTAssertTrue(carExample.waitForExistence(timeout: 5))
        carExample.buttons["Close safety photo"].tap()
        XCTAssertTrue(carExample.waitForNonExistence(timeout: 5))
        let reporting = app.descendants(matching: .any)["safety.reporting"].firstMatch
        reveal(reporting, bottom: safetyListBottom)
        XCTAssertGreaterThan(reporting.frame.minY, dispatchGuidance.frame.maxY)
        let brochure = app.buttons["PATCO safety brochure (PDF)"]
        reveal(brochure, bottom: safetyListBottom)
        XCTAssertTrue(brochure.isHittable)
        XCTAssertTrue(app.buttons["safety.pinned911"].isHittable)
        XCTAssertTrue(app.buttons["safety.pinnedPolice"].isHittable)
        reveal(app.buttons["Finding your car number"], bottom: safetyListBottom)
        app.buttons["Finding your car number"].tap()
        XCTAssertTrue(app.staticTexts["Look above the door at either end of the train car, next to the EXIT sign. In this example, the car number is 1039."].exists)
        XCTAssertTrue(app.staticTexts["Don’t delay calling for help to find it."].exists)
        let carNumberPhoto = app.buttons["safety.carNumberPhoto"]
        reveal(carNumberPhoto, bottom: safetyListBottom)
        if carNumberPhoto.frame.maxY > app.buttons["safety.pinned911"].frame.minY - 12 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.72))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.43)))
        }
        let expanded = XCTAttachment(screenshot: app.screenshot())
        expanded.name = "SafetyCarNumber"
        expanded.lifetime = .keepAlways
        add(expanded)
        carNumberPhoto.tap()
        let example = app.navigationBars["Car number example"]
        XCTAssertTrue(example.waitForExistence(timeout: 5))
        example.buttons["Close safety photo"].tap()
        XCTAssertTrue(example.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Where's the car number?"].exists)

        app.buttons["Finding your car number"].tap()
        reveal(app.buttons["PATCO safety brochure (PDF)"], bottom: safetyListBottom)
        app.buttons["PATCO safety brochure (PDF)"].tap()
        let guide = app.navigationBars["PATCO Safety Tips"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Offline copy"].waitForExistence(timeout: 5))
        guide.buttons["Close safety guide"].tap()
        XCTAssertTrue(guide.waitForNonExistence(timeout: 5))
        app.buttons["At the station"].tap()

        reveal(app.buttons["safety.PATCOStationPlatform"], bottom: safetyListBottom)
        XCTAssertFalse(app.staticTexts["What to report"].exists)
        XCTAssertTrue(app.buttons["At the station"].isHittable)
        let platform = app.buttons["safety.PATCOStationPlatform"]
        let parking = app.buttons["safety.PATCOStationParking"]
        let fareGate = app.buttons["safety.PATCOStationFareGate"]
        XCTAssertTrue(platform.isHittable && parking.isHittable && fareGate.isHittable)
        XCTAssertLessThan(platform.frame.midX, parking.frame.midX)
        XCTAssertLessThan(parking.frame.midX, fareGate.frame.midX)
        XCTAssertEqual(platform.frame.midY, fareGate.frame.midY, accuracy: 1)
        let guidance = XCTAttachment(screenshot: app.screenshot())
        guidance.name = "SafetyGuidance"
        guidance.lifetime = .keepAlways
        add(guidance)

        for (stationPhoto, title) in [(platform, "Platform"), (parking, "Parking lot"), (fareGate, "Fare gates")] {
            stationPhoto.tap()
            let viewer = app.navigationBars[title]
            XCTAssertTrue(viewer.waitForExistence(timeout: 5))
            attachScreen(title)
            viewer.buttons["Close safety photo"].tap()
            XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
            XCTAssertTrue(stationPhoto.wait(for: \.isHittable, toEqual: true, timeout: 5))
        }

        XCTAssertFalse(app.staticTexts["See the intercom photo"].exists)
        reveal(app.buttons["On the train"], bottom: safetyListBottom)
        app.buttons["On the train"].tap()
        let photo = app.descendants(matching: .any).matching(identifier: "safety.intercomPhoto").firstMatch
        reveal(photo, bottom: safetyListBottom)
        let location = app.staticTexts["safety.intercomLocation"]
        XCTAssertTrue(location.exists)
        XCTAssertLessThanOrEqual(location.frame.maxX, photo.frame.minX)
        let intercom = XCTAttachment(screenshot: app.screenshot())
        intercom.name = "SafetyIntercomPhoto"
        intercom.lifetime = .keepAlways
        add(intercom)

        photo.tap()
        let viewer = app.navigationBars["Emergency intercom"]
        XCTAssertTrue(viewer.waitForExistence(timeout: 5))
        attachScreen("SafetyIntercomEnlarged")
        viewer.buttons["Close safety photo"].tap()
        XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))

        app.tabBars.buttons["Trip Planning"].firstMatch.tap()
        XCTAssertTrue(app.buttons["planning.arriveBy"].waitForExistence(timeout: 5))
        let planning = XCTAttachment(screenshot: app.screenshot())
        planning.name = "TripPlanning"
        planning.lifetime = .keepAlways
        add(planning)
    }

    func testCaptureCompleteInformationScreen() {
        app.launchArguments = ["-showInformation", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["information.title"].waitForExistence(timeout: 15))
        let scroll = app.scrollViews.firstMatch
        for page in 1...8 {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Information-\(page)"
            shot.lifetime = .keepAlways
            add(shot)
            if app.buttons["View MIT license"].isHittable { return }
            scroll.swipeUp(velocity: .slow)
        }
    }

    func testUndergroundMapDoesNotShowOldTrainPosition() {
        app.launchEnvironment["PATCO_TEST_ROUTE_DIRECTORY"] = "patco-ui-\(UUID().uuidString)"
        app.launchEnvironment["PATCO_UI_NOW"] = String(floor(Date().timeIntervalSince1970))
        app.launchArguments = ["-arrivalScreenPreview", "-journeyUITests", "-undergroundTrackingPreview"]
        app.launch()
        let expand = app.buttons["trip.map.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 15))
        reveal(expand)
        XCTAssertFalse(app.descendants(matching: .any)["trip.map.trainPosition"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Underground-route-map"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testExpandedTripRouteMap() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview"]
        app.launch()
        let expand = app.buttons["trip.map.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 15))
        reveal(expand)
        expand.tap()
        let closeMap = app.navigationBars["Route map"].buttons["Close route map"]
        XCTAssertTrue(closeMap.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Expanded-trip-route-map"
        shot.lifetime = .keepAlways
        add(shot)
        let ashland = app.buttons["trip.map.station.2"].firstMatch
        XCTAssertTrue(ashland.waitForExistence(timeout: 5))
        ashland.tap()
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.57)).screenPoint
        let centered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = ashland.frame
            return !frame.isEmpty && abs(frame.midX - center.x) < 25
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [centered], timeout: 10), .completed)
        let focused = XCTAttachment(screenshot: app.screenshot())
        focused.name = "Focused-trip-route-map"
        focused.lifetime = .keepAlways
        add(focused)
        closeMap.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
    }

    func testWaitingForDepartureAndSavedStationLocation() {
        app.launchArguments = ["-arrivalScreenPreview", "-waitingForDeparturePreview"]
        app.launch()
        let waiting = app.descendants(matching: .any)["trip.waitingForDeparture"]
        XCTAssertTrue(waiting.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["trip.nextStop"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["trip.reminders"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["trip.schedule.departure"].firstMatch.label.contains("Scheduled departure"))
        XCTAssertTrue(app.descendants(matching: .any)["trip.schedule.arrival"].firstMatch.label.contains("Scheduled arrival"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "WaitingForDeparture"
        shot.lifetime = .keepAlways
        add(shot)
        let station = app.buttons["trip.stop.4"]
        reveal(station)
        XCTAssertTrue(station.isHittable)
        station.tap()
        XCTAssertTrue(app.buttons["Get directions"].waitForExistence(timeout: 5))
        let offline = XCTAttachment(screenshot: app.screenshot())
        offline.name = "SavedStationLocation"
        offline.lifetime = .keepAlways
        add(offline)
    }

    func testCaptureDepartureReminder() {
        app.launchArguments += ["-beforeTripTrackingPreview"]
        app.launch()
        let lockScreen = app.switches["trip.lockScreen"]
        reveal(lockScreen)
        XCTAssertTrue(lockScreen.label.contains("Show schedule on Lock Screen"))
        let reminders = app.descendants(matching: .any)["trip.reminders"].firstMatch
        reveal(reminders)
        reminders.tap()
        let leave = app.switches["trip.reminder.leave"]
        reveal(leave)
        leave.tap()
        let confirmation = app.staticTexts["Set reminder?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "LeaveReminderConfirmation"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Set reminder"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.buttons["Allow"].waitForExistence(timeout: 3) {
            springboard.alerts.buttons["Allow"].tap()
        }
        let timing = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Reminder at")).firstMatch
        XCTAssertTrue(timing.waitForExistence(timeout: 6))
        reveal(timing)
        let enabled = XCTAttachment(screenshot: app.screenshot())
        enabled.name = "LeaveReminderEnabled"
        enabled.lifetime = .keepAlways
        add(enabled)
        leave.tap()
    }

    func testTrainsAfterTimeShowsScheduledDepartures() {
        app.launchArguments = ["-storeScreenshots", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let route = app.buttons["home.route.summary"]
        XCTAssertTrue(route.waitForExistence(timeout: 15))
        let startingRoute = route.label
        app.tabBars.buttons["Trip Planning"].firstMatch.tap()
        let entry = app.buttons["planning.trainsAfter"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        let find = app.buttons["schedule.findTrains"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        XCTAssertFalse(find.isEnabled)
        attachScreen("Trains-after-form")
        app.buttons["schedule.departureTime"].tap()
        let time = app.navigationBars["Departure time"]
        XCTAssertTrue(time.waitForExistence(timeout: 5))
        app.buttons["schedule.setArrivalTime"].tap()
        let result = app.buttons.matching(identifier: "schedule.departuresAfterResult").firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 25))
        XCTAssertTrue(result.label.contains("Arrives"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "TrainsAfterResults"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        reveal(result)
        result.tap()
        let closeDetails = app.buttons["Close trip details"]
        XCTAssertTrue(closeDetails.waitForExistence(timeout: 5))
        let details = XCTAttachment(screenshot: app.screenshot())
        details.name = "PlannedDepartureDetails"
        details.lifetime = .keepAlways
        add(details)
        closeDetails.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        app.navigationBars["Depart after"].buttons["Close trip planner"].tap()
        XCTAssertTrue(app.tabBars.buttons["Trip Planning"].firstMatch.isSelected)
        app.tabBars.buttons["Departures"].firstMatch.tap()
        XCTAssertEqual(route.label, startingRoute)
    }

    func testRoundTripPlannerKeepsDeparturesRoute() {
        app.launchArguments = ["-storeScreenshots", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let route = app.buttons["home.route.summary"]
        XCTAssertTrue(route.waitForExistence(timeout: 15))
        let startingRoute = route.label
        app.tabBars.buttons["Trip Planning"].firstMatch.tap()
        let entry = app.buttons["planning.roundTrip"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.buttons["roundTrip.findOutbound"].waitForExistence(timeout: 5))
        attachScreen("Round-trip-form")
        app.buttons["roundTrip.findOutbound"].tap()
        let outbound = app.buttons.matching(identifier: "roundTrip.outboundOption").firstMatch
        XCTAssertTrue(outbound.waitForExistence(timeout: 25))
        reveal(outbound)
        outbound.tap()
        XCTAssertTrue(app.staticTexts["15/16th and Locust to Ashland"].exists)
        let findReturn = app.buttons["roundTrip.findReturn"]
        reveal(findReturn)
        findReturn.tap()
        let inbound = app.buttons.matching(identifier: "roundTrip.returnOption").firstMatch
        XCTAssertTrue(inbound.waitForExistence(timeout: 25))
        reveal(inbound)
        inbound.tap()
        let summary = app.navigationBars["Your round trip"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Change outbound"].exists)
        XCTAssertTrue(app.buttons["Change return"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "RoundTripSummary"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Change outbound"].tap()
        app.navigationBars["Change outbound"].buttons["Cancel"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["roundTrip.viewReturn"].exists)
        app.buttons["Change outbound"].tap()
        app.buttons["roundTrip.findOutbound"].tap()
        XCTAssertTrue(outbound.waitForExistence(timeout: 25))
        reveal(outbound)
        outbound.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["roundTrip.viewReturn"].exists)
        for leg in ["Outbound", "Return"] {
            let viewDeparture = app.buttons["roundTrip.view\(leg)"]
            reveal(viewDeparture)
            viewDeparture.tap()
            let close = app.buttons["Close trip details"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
            XCTAssertTrue(summary.waitForExistence(timeout: 5))
        }
        summary.buttons["Close round trip"].tap()
        app.tabBars.buttons["Departures"].firstMatch.tap()
        XCTAssertEqual(route.label, startingRoute)
    }

    func testArriveByPlannerScreen() {
        app.launchArguments = ["-storeScreenshots", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let menu = app.tabBars.buttons["Trip Planning"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 20))
        menu.tap()
        let arriveBy = app.buttons["planning.arriveBy"]
        XCTAssertTrue(arriveBy.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["planning.startingRoute"].exists)
        let lastTrain = app.buttons["home.lastTrain"]
        XCTAssertTrue(lastTrain.isEnabled)
        let menuShot = XCTAttachment(screenshot: app.screenshot())
        menuShot.name = "Trip-planning-menu"
        menuShot.lifetime = .keepAlways
        add(menuShot)
        arriveBy.tap()
        XCTAssertTrue(app.descendants(matching: .any)["schedule.arrivalDate"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["schedule.tomorrow"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Arrive-by-planner"
        shot.lifetime = .keepAlways
        add(shot)
        let findTrains = app.buttons["schedule.findTrains"]
        let chooseTime = app.buttons["schedule.arrivalTime"]
        XCTAssertTrue(chooseTime.isHittable)
        XCTAssertFalse(findTrains.isEnabled)
        chooseTime.tap()
        let timeSheet = app.navigationBars["Arrival time"]
        XCTAssertTrue(timeSheet.waitForExistence(timeout: 5))
        attachScreen("Arrival-time-picker")
        timeSheet.buttons["Cancel"].tap()
        XCTAssertTrue(chooseTime.waitForExistence(timeout: 5))
        XCTAssertFalse(findTrains.isEnabled)
        chooseTime.tap()
        let setTime = app.buttons["schedule.setArrivalTime"]
        XCTAssertTrue(setTime.waitForExistence(timeout: 5))
        setTime.tap()
        let edit = app.buttons["Edit search"]
        XCTAssertTrue(edit.waitForExistence(timeout: 25))
        let results = XCTAttachment(screenshot: app.screenshot())
        results.name = "Arrive-by-results"
        results.lifetime = .keepAlways
        add(results)
        app.navigationBars.firstMatch.buttons["Close trip planner"].tap()
        XCTAssertTrue(lastTrain.waitForExistence(timeout: 5))
        lastTrain.tap()
        let lastTrainTitle = app.navigationBars["Late-night trains"]
        XCTAssertTrue(lastTrainTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["lastTrain.from"].firstMatch.exists)
        let lastDeparture = app.buttons["lastTrain.lastOption"]
        let overnightSummary = app.staticTexts["lastTrain.overnightSummary"]
        let scheduleAnswer = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in lastDeparture.exists || overnightSummary.exists },
            object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [scheduleAnswer], timeout: 15), .completed)
        if lastDeparture.exists {
            XCTAssertLessThan(lastDeparture.frame.minY, app.descendants(matching: .any)["lastTrain.from"].firstMatch.frame.minY)
        } else {
            let overnight = app.descendants(matching: .any).matching(identifier: "lastTrain.overnightDeparture").firstMatch
            reveal(overnight)
            XCTAssertTrue(overnight.label.contains("Arrives"))
            XCTAssertFalse(app.buttons["lastTrain.remind"].exists)
        }
        let lastTrainShot = XCTAttachment(screenshot: app.screenshot())
        lastTrainShot.name = "Last-train-tonight"
        lastTrainShot.lifetime = .keepAlways
        add(lastTrainShot)
        let chosenTrain = lastDeparture.exists ? lastDeparture : app.buttons["lastTrain.overnightDeparture"].firstMatch
        reveal(chosenTrain)
        chosenTrain.tap()
        let closeDetails = app.buttons["Close trip details"]
        XCTAssertTrue(closeDetails.waitForExistence(timeout: 5))
        closeDetails.tap()
        XCTAssertTrue(lastTrainTitle.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.88))
            .press(forDuration: 0.05, thenDragTo:
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.35)))
        attachScreen("Last-train-tonight-scrolled")
    }

    func testCaptureWarmDepartureSheets() {
        app.launchArguments = ["-storeScreenshots", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let chooseDate = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Choose departure date")).firstMatch
        XCTAssertTrue(chooseDate.waitForExistence(timeout: 15))
        chooseDate.tap()
        XCTAssertTrue(app.navigationBars["Select departure date"].waitForExistence(timeout: 5))
        let sheet = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        sheet.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.13)))
        attachScreen("Departure-date-picker")

        for (name, flags) in [
            ("Before-boarding", ["-beforeTripTrackingPreview", "-untrackedTrackingPreview"]),
            ("On-board", ["-departureTimesPreview"])
        ] {
            app.terminate()
            app.launchEnvironment["PATCO_TEST_ROUTE_DIRECTORY"] = "patco-ui-\(UUID().uuidString)"
            app.launchEnvironment["PATCO_UI_NOW"] = String(floor(Date().timeIntervalSince1970))
            app.launchArguments = ["-arrivalScreenPreview", "-journeyUITests"] + flags
            app.launch()
            let header = app.staticTexts["Departure Details"]
            XCTAssertTrue(header.waitForExistence(timeout: 10))
            let destination = app.buttons["trip.stop.14"]
            for page in 1...6 {
                attachScreen("\(name)-\(page)")
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.88))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.34))
                if destination.isHittable {
                    start.press(forDuration: 0.05, thenDragTo: end)
                    attachScreen("\(name)-end")
                    break
                }
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            XCTAssertTrue(destination.isHittable)
        }
    }

    private func attachScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-arrivalScreenPreview", "-journeyUITests"]
        app.launchEnvironment["PATCO_TEST_ROUTE_DIRECTORY"] = "patco-ui-\(UUID().uuidString)"
        app.launchEnvironment["PATCO_UI_NOW"] = String(floor(Date().timeIntervalSince1970))
    }

    override func tearDown() {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
        super.tearDown()
    }

    private var safetyListBottom: CGFloat {
        let pinned = app.buttons["safety.pinned911"]
        return pinned.exists ? (pinned.frame.minY - 30) / app.frame.height : 0.75
    }

    private func reveal(_ element: XCUIElement, maximumSwipes: Int = 8, bottom: CGFloat = 0.85) {
        for _ in 0..<maximumSwipes {
            if element.exists && element.isHittable { return }
            // Swipe beside the map so its pan gesture does not consume list scrolling.
            let aboveViewport = element.exists && element.frame.midY < app.frame.midY
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: aboveViewport ? 0.25 : bottom))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: aboveViewport ? bottom : 0.25)))
        }
        XCTAssertTrue(element.isHittable, "Control should be reachable by scrolling")
    }

    func testSavedRoutesAfterManualTravelModeSelection() {
        app.launchArguments = ["-storeScreenshots", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let car = app.buttons["Car"]
        let walk = app.buttons["Walk"]
        XCTAssertTrue(car.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Auto"].exists)
        XCTAssertTrue(car.wait(for: \.isSelected, toEqual: true, timeout: 5))
        walk.tap()
        XCTAssertTrue(walk.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(car.isSelected)
        car.tap()
        XCTAssertTrue(car.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(walk.isSelected)
        app.buttons["home.route.options"].tap()
        XCTAssertTrue(app.navigationBars["Saved routes"].waitForExistence(timeout: 5))
    }

    func testSpecialScheduleCardSpacing() {
        app.launchArguments = ["-storeScreenshots", "-previewScheduleBanner", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Special schedule applied'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        app.activate()
        attachScreen("ScheduleSpacing")
    }

    func testSavedRoutesFromDepartures() {
        app.launchArguments = ["-storeScreenshots", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let options = app.buttons["home.route.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 15))
        attachScreen("RouteShortcuts")
        options.tap()
        XCTAssertTrue(app.navigationBars["Saved routes"].waitForExistence(timeout: 5))
        attachScreen("Saved-routes")
    }

    func testCaptureHomeDeparturesOverview() {
        app.launchArguments = ["-storeScreenshots", "-previewUnlikelyDeparture",
                               "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let rows = app.buttons.matching(identifier: "departure.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["Recommended"].exists)
        let directions = app.buttons["departures.stationDirections"]
        let refresh = app.buttons["departures.refresh"]
        XCTAssertTrue(directions.isHittable && refresh.isHittable)
        XCTAssertGreaterThan(directions.frame.midY, refresh.frame.midY)
        let date = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose departure date,'")).firstMatch
        XCTAssertTrue(date.label.hasPrefix("Choose departure date, Today, "))
        XCTAssertTrue(app.staticTexts["Later departures"].exists)

        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        capture("Home-Top")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
            .press(forDuration: 0.05, thenDragTo:
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38)))
        capture("Home-Departures-Scrolled")
        reveal(date)
        date.tap()
        let tomorrow = app.buttons["schedule.tomorrow"]
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5))
        tomorrow.tap()
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5))
        let heading = app.staticTexts["departures.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.hasPrefix("Departures for "))
        XCTAssertFalse(app.staticTexts["Later departures"].exists)
        reveal(heading)
        capture("Home-Future-Departures")
    }

    func testCaptureVersion14StoreScreenshots() {
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        app.launchArguments = ["-storeScreenshots", "-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(identifier: "departure.row").firstMatch.waitForExistence(timeout: 20))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        capture("Store-01-Departures")
        app.buttons["home.route.options"].tap()
        XCTAssertTrue(app.staticTexts["Saved routes"].waitForExistence(timeout: 5))
        capture("Store-02-Saved-Routes")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Information"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Information"].tap()
        app.buttons["information.stations"].tap()
        XCTAssertTrue(app.navigationBars["Stations & directions"].waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(10))
        capture("Store-06-Stations")
        app.terminate()
        app.launchEnvironment["PATCO_TEST_ROUTE_DIRECTORY"] = "patco-ui-\(UUID().uuidString)"
        app.launchEnvironment["PATCO_UI_NOW"] = String(floor(Date().timeIntervalSince1970))
        app.launchArguments = ["-arrivalScreenPreview", "-journeyUITests", "-untrackedTrackingPreview", "-beforeTripTrackingPreview"]
        app.launch()
        XCTAssertTrue(app.switches["trip.start"].waitForExistence(timeout: 15))
        capture("Store-05-Trip-Details")
        app.terminate()
        app.launchEnvironment["PATCO_TEST_ROUTE_DIRECTORY"] = "patco-ui-\(UUID().uuidString)"
        app.launchEnvironment["PATCO_UI_NOW"] = String(floor(Date().timeIntervalSince1970))
        app.launchArguments = ["-arrivalScreenPreview", "-journeyUITests", "-undergroundTrackingPreview"]
        app.launch()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 15))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        capture("Store-07-Trip-Progress")
    }

    func testHomeRouteTitleAccessibilityAndDirections() {
        for largeText in [false, true] {
            app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
            if largeText {
                app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            }
            app.launch()
            let route = app.buttons["home.route.summary"]
            XCTAssertTrue(route.waitForExistence(timeout: 15))
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = largeText ? "Home accessibility text" : "Home departures and directions"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            if largeText { XCTAssertGreaterThan(route.frame.height, 70) }
            let directions = app.buttons["departures.stationDirections"]
            reveal(directions)
            XCTAssertTrue(directions.isEnabled)
            if !largeText { app.terminate() }
        }
    }

    func testInformationFullHeightTab() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let close = app.tabBars.buttons["Departures"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(information.isSelected)
        XCTAssertLessThan(app.navigationBars["Information"].frame.midY, app.frame.height * 0.25)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Full height Information"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        close.tap()
        XCTAssertTrue(app.buttons["home.route.summary"].waitForExistence(timeout: 5))
    }

    func testDiagnosticsScheduleVersions() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        app.staticTexts["information.title"].tap(withNumberOfTaps: 5, numberOfTouches: 1)
        let schedule = app.buttons["Schedule Data"]
        reveal(schedule)
        schedule.tap()
        XCTAssertTrue(app.staticTexts["Active feed version"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Bundled feed version"].exists)
        let firstDay = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "diagnostics.scheduleDay.")
        ).firstMatch
        let group = app.buttons["Special schedules by date"]
        reveal(group)
        XCTAssertFalse(firstDay.isHittable)
        group.tap()
        reveal(firstDay)
        let list = XCTAttachment(screenshot: app.screenshot())
        list.name = "ScheduleDates"
        list.lifetime = .keepAlways
        add(list)
        firstDay.tap()
        let detail = app.staticTexts["Latest attempt"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        reveal(detail)
        let expanded = XCTAttachment(screenshot: app.screenshot())
        expanded.name = "ScheduleDetails"
        expanded.lifetime = .keepAlways
        add(expanded)
    }

    func testDiagnosticsVersionInformation() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let title = app.staticTexts["information.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        let versionRow = app.buttons["diagnostics.versionInformation"]
        XCTAssertTrue(versionRow.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["diagnostics.currentVersion"].exists)
        let cardScreenshot = XCTAttachment(screenshot: app.screenshot())
        cardScreenshot.name = "Diagnostics version row"
        cardScreenshot.lifetime = .keepAlways
        add(cardScreenshot)
        versionRow.tap()
        let current = app.staticTexts["diagnostics.currentVersion"]
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        for prefix in ["Active feed version: ", "Bundled feed version: "] {
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertGreaterThan(row.label.count, prefix.count)
        }
        let minimum = app.staticTexts["diagnostics.minimumVersion"]
        XCTAssertTrue(minimum.waitForExistence(timeout: 15))
        XCTAssertTrue(minimum.label.contains("1.4.0 (Build 67)"))
        XCTAssertTrue(app.staticTexts["Force upgrade: Disabled"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Diagnostics version information"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testFeedbackFormValidationAndCancel() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let feedback = app.buttons["information.feedback"]
        reveal(feedback)
        feedback.tap()
        let send = app.buttons["feedback.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Send feedback form"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let message = app.textFields["feedback.message"]
        message.tap()
        message.typeText("   ")
        XCTAssertFalse(send.isEnabled)
        message.typeText("A suggestion")
        XCTAssertTrue(send.isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 3))
        let discardScreenshot = XCTAttachment(screenshot: app.screenshot())
        discardScreenshot.name = "Feedback discard confirmation"
        discardScreenshot.lifetime = .keepAlways
        add(discardScreenshot)
        app.buttons["Keep editing"].tap()
        XCTAssertTrue((message.value as? String)?.contains("A suggestion") == true)
        app.buttons["Cancel"].tap()
        app.buttons["Discard feedback"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: send)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
    }

    func testRequiredUpgradeScreenCannotBeDismissed() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launchEnvironment["PATCO_UI_UPGRADE_POLICY"] = """
        {"schemaVersion":2,
         "appStore":{"enforcementEnabled":true,"minimumSupportedVersion":"999.0","minimumSupportedBuild":1,"message":"Please update Next PATCO Train to continue."},
         "testFlight":{"enforcementEnabled":true,"minimumSupportedVersion":"999.0","minimumSupportedBuild":1,"message":"Please update Next PATCO Train to continue."}}
        """
        app.launch()
        let update = app.buttons["upgrade.update"]
        XCTAssertTrue(update.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Update Required"].exists)
        app.swipeDown()
        XCTAssertTrue(update.isHittable)
        app.buttons["upgrade.checkAgain"].tap()
        XCTAssertTrue(update.waitForExistence(timeout: 5))
    }

    func testNormalLaunchRespondsToDepartureSelectionAndRelaunch() {
        // Do not use the detail-preview entry point: this must exercise ContentView.
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        for iteration in 0..<2 {
            app.launch()
            let row = app.buttons.matching(identifier: "departure.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), "Normal startup must finish rendering")
            reveal(row)
            row.tap()
            let close = app.buttons["Close trip details"]
            XCTAssertTrue(close.waitForExistence(timeout: 5), "The departure list must respond to taps")
            close.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            if iteration == 0 { app.terminate() }
        }
    }

    func testStationsInInformation() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["home.route.summary"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["home.stations"].exists)
        let reverse = app.buttons["Reverse route"]
        let options = app.buttons["home.route.options"]
        XCTAssertTrue(options.isHittable)
        XCTAssertTrue(reverse.isHittable)
        let summary = app.buttons["home.route.summary"]
        XCTAssertEqual(summary.frame.midY, reverse.frame.midY, accuracy: 1)
        XCTAssertLessThanOrEqual(summary.frame.maxX, reverse.frame.minX)
        XCTAssertGreaterThan(options.frame.midY, reverse.frame.maxY)
        let home = XCTAttachment(screenshot: app.screenshot())
        home.name = "Compact home route controls"
        home.lifetime = .keepAlways
        add(home)
        app.tabBars.buttons["Information"].tap()
        let stations = app.buttons["information.stations"]
        XCTAssertTrue(stations.waitForExistence(timeout: 5))
        reveal(stations)
        XCTAssertTrue(stations.isHittable)
        let review = app.buttons["information.writeReview"]
        XCTAssertTrue(review.exists)
        XCTAssertGreaterThanOrEqual(review.frame.minY, stations.frame.maxY)
        let info = XCTAttachment(screenshot: app.screenshot())
        info.name = "Information Stations section"
        info.lifetime = .keepAlways
        add(info)
        stations.tap()
        XCTAssertTrue(app.navigationBars["Stations & directions"].waitForExistence(timeout: 5))
        let stationPage = app.buttons["stations.information.Lindenwold"]
        reveal(stationPage)
        XCTAssertGreaterThanOrEqual(stationPage.frame.width, 44 - 0.001)
        XCTAssertTrue(app.buttons["Walking directions to Lindenwold"].exists)
        XCTAssertTrue(app.buttons["Driving directions to Lindenwold"].exists)
        stationPage.tap()
        XCTAssertTrue(app.navigationBars["Lindenwold Station"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["View official station page"].exists)
        app.buttons["Close station information"].tap()
        XCTAssertTrue(app.navigationBars["Stations & directions"].waitForExistence(timeout: 5))
    }

    func testInformationHelpAndScheduleDetails() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        reveal(app.staticTexts["information.scheduleValidity"])
        XCTAssertTrue(app.buttons["Refresh regular timetable"].isHittable)
        XCTAssertTrue(app.buttons["Refresh special schedules"].isHittable)
        XCTAssertFalse(app.buttons["Schedule details"].exists)
        let schedule = XCTAttachment(screenshot: app.screenshot())
        schedule.name = "Schedule status and help"
        schedule.lifetime = .keepAlways
        add(schedule)
        let tracking = app.descendants(matching: .any).matching(identifier: "information.trackingAccuracy").firstMatch
        reveal(tracking)
        let help = XCTAttachment(screenshot: app.screenshot())
        help.name = "Help and privacy sections"
        help.lifetime = .keepAlways
        add(help)
    }

    func testLastTrainBrowserDoesNotChangeActiveRoute() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let route = app.buttons["home.route.summary"]
        XCTAssertTrue(route.waitForExistence(timeout: 15))
        let initial = route.label
        app.tabBars.buttons["Trip Planning"].tap()
        app.buttons["home.lastTrain"].tap()
        let reverse = app.buttons["lastTrain.reverse"]
        XCTAssertTrue(reverse.waitForExistence(timeout: 10))
        reverse.tap()
        XCTAssertTrue(app.buttons["lastTrain.from"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Last train tonight"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Close late-night trains"].tap()
        app.tabBars.buttons["Departures"].tap()
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        XCTAssertEqual(route.label, initial)
    }

    func testLastTrainReminderCreateRemoveFlow() throws {
        // Friday and Saturday can have continuous service. Exercise a future weekday.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let monday = try XCTUnwrap(calendar.nextDate(after: Date(), matching: DateComponents(hour: 18, weekday: 2), matchingPolicy: .nextTime))
        app.launchEnvironment["PATCO_UI_EVENING"] = String(monday.timeIntervalSince1970)
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        app.tabBars.buttons["Trip Planning"].tap()
        let entry = app.buttons["home.lastTrain"]
        XCTAssertTrue(entry.waitForExistence(timeout: 15))
        entry.tap()
        XCTAssertTrue(app.buttons["lastTrain.reverse"].waitForExistence(timeout: 10))
        let existingReminder = app.buttons["Remove reminder"]
        if existingReminder.exists {
            reveal(existingReminder)
            existingReminder.tap()
            XCTAssertTrue(existingReminder.waitForNonExistence(timeout: 5))
        }
        let disclosure = app.descendants(matching: .any)["Leave-by reminder"].firstMatch
        let overnight = app.staticTexts["lastTrain.overnightSummary"]
        let last = app.buttons["lastTrain.lastOption"]
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            overnight.exists || last.exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 30), .completed)
        if overnight.exists {
            XCTAssertFalse(disclosure.exists)
            return XCTFail("Reminder fixture requires a service break")
        }
        if app.staticTexts["Scheduled departure has passed"].exists {
            XCTAssertFalse(disclosure.exists)
            return XCTFail("Expected a future departure")
        }
        reveal(disclosure)
        disclosure.tap()
        let setReminder = app.buttons["lastTrain.remind"]
        XCTAssertTrue(setReminder.waitForExistence(timeout: 5))
        if !setReminder.isEnabled {
            XCTAssertTrue(app.staticTexts["The leave-by time has passed for this travel allowance. Check upcoming departures."].exists)
            return XCTFail("Expected a future leave-by time")
        }
        reveal(setReminder)
        setReminder.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        // Swiping down can dismiss the sheet instead of scrolling the list.
        XCTAssertTrue(setReminder.wait(for: \.label, toEqual: "Replace leave-by reminder", timeout: 10))
        let remove = app.buttons["Remove reminder"]
        reveal(remove)
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertTrue(setReminder.wait(for: \.label, toEqual: "Set leave-by reminder", timeout: 5))
    }

    func testRouteScheduleExplanationRemoved() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["home.route.summary"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["schedule.routeChanges"].exists)
        XCTAssertFalse(app.staticTexts["What changed for this route"].exists)
    }

    func testInformationShowsReviewAction() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let review = app.buttons["information.writeReview"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        reveal(review)
        XCTAssertTrue(review.isHittable)
        let feedback = app.buttons["information.feedback"]
        XCTAssertTrue(feedback.exists)
        XCTAssertGreaterThanOrEqual(feedback.frame.minY, review.frame.maxY)
        XCTAssertLessThanOrEqual(feedback.frame.minY - review.frame.maxY, 12)
        let patcoOnX = app.buttons["information.patcoOnX"]
        XCTAssertTrue(patcoOnX.exists)
        XCTAssertLessThan(patcoOnX.frame.maxY, feedback.frame.minY)
        XCTAssertTrue(app.staticTexts["Write a review"].exists)
    }

    func testEnabledDiagnosticsAppearsImmediatelyBelowInformationTitle() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let title = app.staticTexts["information.title"]
        let diagnostics = app.staticTexts["information.diagnostics.title"]
        let review = app.buttons["information.writeReview"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertFalse(diagnostics.exists)
        XCTAssertTrue(review.exists)

        title.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 5))
        XCTAssertTrue(diagnostics.isHittable, "Enabling diagnostics should reveal it without scrolling")
        XCTAssertGreaterThan(diagnostics.frame.minY, title.frame.maxY)
        XCTAssertLessThan(diagnostics.frame.minY, review.frame.minY)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Diagnostics directly below title"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        title.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(diagnostics.waitForNonExistence(timeout: 5))
        XCTAssertTrue(review.exists)
    }

    #if PATCO_BLUETOOTH_ENABLED
    func testBluetoothLearningExportAvailable() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let title = app.staticTexts["information.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(app.staticTexts["information.diagnostics.title"].waitForExistence(timeout: 5))
        let learning = app.descendants(matching: .any).matching(identifier: "diagnostics.bluetoothLearning").firstMatch
        reveal(learning)
        learning.tap()
        let export = app.buttons["Export fingerprints"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        XCTAssertTrue(export.isEnabled)
        export.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 5)
                      || app.buttons["Copy"].exists || app.buttons["Save to Files"].exists)
    }

    func testBluetoothSurveyRequiresExplicitStart() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let title = app.staticTexts["information.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(app.staticTexts["information.diagnostics.title"].waitForExistence(timeout: 5))
        let survey = app.descendants(matching: .any).matching(identifier: "diagnostics.bluetoothSurvey").firstMatch
        for _ in 0..<12 {
            if survey.exists && survey.isHittable { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.66)))
        }
        XCTAssertTrue(survey.isHittable)
        survey.tap()
        XCTAssertTrue(app.navigationBars["Wireless Survey"].waitForExistence(timeout: 5))
        let start = app.buttons["bluetoothSurvey.startStop"]
        for _ in 0..<8 {
            if start.exists && start.isHittable { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.76))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.53)))
        }
        XCTAssertTrue(start.isHittable)
        XCTAssertEqual(start.label, "Start survey")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Not scanning")).firstMatch.exists)
        let surveyControls = XCTAttachment(screenshot: app.screenshot())
        surveyControls.name = "Wireless survey controls"
        surveyControls.lifetime = .keepAlways
        add(surveyControls)
        XCTAssertFalse(app.alerts.firstMatch.exists, "Opening diagnostics must not request Bluetooth permission")
        let includeBluetooth = app.switches["survey.includeBluetooth"]
        XCTAssertTrue(includeBluetooth.exists)
        reveal(includeBluetooth)
        XCTAssertEqual(includeBluetooth.value as? String, "1")
        includeBluetooth.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -24, dy: 0)).tap()
        expectation(for: NSPredicate(format: "value == %@", "0"), evaluatedWith: includeBluetooth)
        waitForExpectations(timeout: 5)
        start.tap()
        XCTAssertEqual(start.label, "Stop survey")
        let networkUpdated = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Cellular path" )).firstMatch
        XCTAssertTrue(networkUpdated.waitForExistence(timeout: 5))
        let updated = NSPredicate(format: "NOT (label CONTAINS %@)", "Waiting for network update")
        expectation(for: updated, evaluatedWith: networkUpdated)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.alerts.firstMatch.exists, "Cellular-only survey must not request Bluetooth permission")
        start.tap()
        XCTAssertEqual(start.label, "Start survey")
        let export = app.buttons["Export survey"]
        for _ in 0..<10 {
            if export.exists && export.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(export.isHittable)
        let connectivity = app.descendants(matching: .any).matching(identifier: "survey.connectivity.cellular").firstMatch
        for _ in 0..<8 {
            if connectivity.exists && connectivity.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(connectivity.isHittable)
        let deviceCount = app.staticTexts["survey.recentDeviceCount"]
        for _ in 0..<8 {
            if deviceCount.exists && deviceCount.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(deviceCount.isHittable)
        XCTAssertEqual(deviceCount.label, "0 recent signals")
    }

    #else
    func testBluetoothUnavailableInRelease() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let title = app.staticTexts["information.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(app.staticTexts["information.diagnostics.title"].waitForExistence(timeout: 5))
        for _ in 0..<5 {
            XCTAssertFalse(app.descendants(matching: .any)["diagnostics.bluetoothSurvey"].firstMatch.exists)
            app.swipeUp()
        }
        XCTAssertFalse(app.alerts.firstMatch.exists, "Diagnostics must not request Bluetooth access")
    }

    #endif

    func testTripTrackingStartsWithBluetoothPermissionOptional() {
        // Use the independent route directory supplied by setUp, not the route
        // saved during a normal-app diagnostics launch.
        app.launchArguments.append("-untrackedTrackingPreview")
        app.launch()
        let start = app.switches["trip.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        reveal(start)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        start.tap()
        #if PATCO_BLUETOOTH_ENABLED
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if prompt.waitForExistence(timeout: 2) {
            XCTAssertTrue(prompt.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Bluetooth'")).firstMatch.exists)
            prompt.buttons["Don’t Allow"].tap()
        }
        #endif
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "Tracking must work without granting Bluetooth access")
    }

    func testObservedDepartureRowPreservesSchedule() {
        app.launchArguments.append("-departureTimesPreview")
        app.launch()
        let time = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Observed departure ")).firstMatch
        reveal(time)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Observed departure ")).count, 1)
        XCTAssertFalse(app.staticTexts["Passed"].exists)
        XCTAssertTrue(time.label.contains("Scheduled departure "))
    }

    func testWeakGPSArrivalRequiresConfirmation() {
        app.launchArguments.append("-weakArrivalPreview")
        app.launch()
        let arrive = app.buttons["trip.arrive"]
        reveal(arrive)
        XCTAssertTrue(arrive.isEnabled)
        XCTAssertTrue(arrive.isHittable)
        XCTAssertGreaterThanOrEqual(arrive.frame.height, 44)
        arrive.tap()
        XCTAssertTrue(app.staticTexts["Your location does not confirm arrival. This will end tracking and show return departures."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["trip.stop"].exists, "Showing the prompt must leave tracking active")
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Mark as arrived", "trip.arrive")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Return to departures"].waitForExistence(timeout: 5))
    }

    func testMarkArrivalIsBelowDestination() {
        app.launch()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["I've arrived"].exists)
        let top = XCTAttachment(screenshot: app.screenshot())
        top.name = "Trip controls without prominent arrival button"
        top.lifetime = .keepAlways
        add(top)
        assertArrivalActionBelowDestination()
    }

    func testMarkArrivalAtAccessibilityTextSize() {
        app.launchArguments += ["-arrivalStopsPreview", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        assertArrivalActionBelowDestination()
    }

    private func assertArrivalActionBelowDestination() {
        let arrive = app.buttons["trip.arrive"]
        XCTAssertTrue(arrive.waitForExistence(timeout: 10))
        reveal(arrive)
        if arrive.frame.maxY > app.frame.maxY - 60 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)))
        }
        XCTAssertEqual(arrive.label, "Mark as arrived")
        XCTAssertTrue(arrive.isHittable)
        XCTAssertGreaterThanOrEqual(arrive.frame.height, 44)
        let destination = app.buttons["trip.stop.14"]
        XCTAssertTrue(destination.exists)
        XCTAssertGreaterThanOrEqual(arrive.frame.minY, destination.frame.maxY - 1)
        XCTAssertFalse(destination.buttons["trip.arrive"].exists, "Arrival must be separate from the station-information button")
        XCTAssertLessThanOrEqual(arrive.frame.maxX, app.frame.maxX - 20)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Mark as arrived beneath destination"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testMarkArrivalHiddenBeforeDepartureAndWithoutTracking() {
        for flag in ["-beforeTripTrackingPreview", "-untrackedTrackingPreview"] {
            app.launchArguments += [flag]
            app.launch()
            XCTAssertTrue(app.staticTexts["Route map"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["trip.arrive"].exists)
            if flag == "-beforeTripTrackingPreview" { app.terminate() }
            app.launchArguments.removeAll { $0 == flag }
        }
    }

    func testTrainSpeedAppearsAndExpiresWithoutNewGPS() {
        app.launchArguments.append("-trainSpeedPreview")
        app.launch()
        let label = app.descendants(matching: .any).matching(identifier: "trip.speed").firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertTrue(label.label.contains("45 mph"))
        let location = app.descendants(matching: .any).matching(identifier: "trip.follow").firstMatch
        XCTAssertTrue(location.exists)
        XCTAssertLessThan(location.frame.maxY, label.frame.minY)
        XCTAssertLessThanOrEqual(label.frame.maxX, app.frame.maxX)
        XCTAssertFalse(app.buttons["trip.map.yourLocation"].exists)
        let expired = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: label)
        XCTAssertEqual(XCTWaiter.wait(for: [expired], timeout: 15), .completed)
    }

    func testCompactSummaryOmitsLocationDetails() {
        app.launch()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 10))
        let details = app.descendants(matching: .any).matching(identifier: "trip.locationDetails").firstMatch
        XCTAssertFalse(details.exists)
        XCTAssertFalse(app.staticTexts["Location details"].exists)
        let compact = XCTAttachment(screenshot: app.screenshot())
        compact.name = "Compact trip summary"
        compact.lifetime = .keepAlways
        add(compact)
        let provenance = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Last detected at")).firstMatch
        XCTAssertFalse(provenance.exists)
        XCTAssertTrue(app.switches["trip.stop"].exists)
    }

    func testCompactSummaryAccessibilityText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        reveal(app.switches["trip.stop"])
        XCTAssertTrue(app.switches["trip.stop"].isHittable)
        reveal(app.switches["trip.lockScreen"])
        XCTAssertTrue(app.descendants(matching: .any)["trip.lockScreen"].firstMatch.exists)
    }

    func testPreTripSummaryPrioritizesLeaveBy() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview"]
        app.launch()
        let leave = app.descendants(matching: .any).matching(identifier: "trip.leaveBy").firstMatch
        let departure = app.descendants(matching: .any).matching(identifier: "trip.schedule.departure").firstMatch
        let arrival = app.descendants(matching: .any).matching(identifier: "trip.schedule.arrival").firstMatch
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        XCTAssertLessThan(leave.frame.maxY, departure.frame.minY)
        XCTAssertLessThan(departure.frame.minX, arrival.frame.minX)
        let start = app.switches["trip.start"]
        XCTAssertTrue(start.isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Refined pre-trip summary"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        start.tap()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
    }

    func testPreTripTrackingToggleKeepsPosition() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview"]
        assertTrackingToggleKeepsPosition()
    }

    func testInTripTrackingToggleKeepsPosition() {
        app.launchArguments += ["-untrackedTrackingPreview"]
        assertTrackingToggleKeepsPosition()
    }

    func testAccessibilityTrackingToggleKeepsPosition() {
        app.launchArguments += ["-untrackedTrackingPreview",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        assertTrackingToggleKeepsPosition()
    }

    private func assertTrackingToggleKeepsPosition() {
        app.launch()
        let start = app.switches["trip.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        reveal(start)
        // isHittable also accepts a partially clipped large-text row. Measure only
        // after revealing the whole control, not the scroll needed to expose it.
        for _ in 0..<5 where start.frame.maxY > app.frame.maxY - 80 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)))
        }
        XCTAssertLessThanOrEqual(start.frame.maxY, app.frame.maxY - 80)
        for _ in 0..<2 {
            let initialY = start.frame.minY
            start.tap()
            let stop = app.switches["trip.stop"]
            XCTAssertTrue(stop.waitForExistence(timeout: 5))
            XCTAssertEqual(stop.frame.minY, initialY, accuracy: 2,
                           "Enabling progress must keep the toggle in place")
            let activeY = stop.frame.minY
            stop.tap()
            XCTAssertTrue(start.waitForExistence(timeout: 5))
            XCTAssertEqual(start.frame.minY, activeY, accuracy: 2,
                           "Disabling progress must keep the toggle in place")
        }
    }

    func testPreTripSummaryAccessibilityLayout() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let departure = app.descendants(matching: .any).matching(identifier: "trip.schedule.departure").firstMatch
        let arrival = app.descendants(matching: .any).matching(identifier: "trip.schedule.arrival").firstMatch
        reveal(arrival)
        // XCTest can round shared row edges differently by a fraction of a point.
        XCTAssertLessThanOrEqual(departure.frame.maxY, arrival.frame.minY + 0.001)
        let layout = XCTAttachment(screenshot: app.screenshot())
        layout.name = "Pre-trip summary at accessibility XXXL"
        layout.lifetime = .keepAlways
        add(layout)
        reveal(app.switches["trip.start"])
        XCTAssertTrue(app.switches["trip.start"].isHittable)
    }

    func testInferredStopUsesQuietEstimatedStatus() {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip.arrival.estimated"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["trip.progress.status"].exists)
        XCTAssertTrue(app.staticTexts["trip.nextStop"].exists)
        let earlier = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show earlier stations'")).firstMatch
        if earlier.exists {
            reveal(earlier)
            earlier.tap()
        }
        let stop = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Passed, inferred from trip progress")).firstMatch
        reveal(stop)
        XCTAssertTrue(stop.label.contains("Passed (estimated)"))
        XCTAssertTrue(stop.label.contains("Scheduled departure"))
        XCTAssertFalse(app.staticTexts["Passed (inferred)"].exists)
        XCTAssertFalse(stop.label.contains("Inferred from route progress"))
        XCTAssertFalse(stop.label.contains("Passed, confirmed by location"))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Quiet estimated progress"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testHomeRouteControlsAndDatePicker() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let summary = app.buttons["home.route.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        let originalRoute = summary.label
        let reverse = app.buttons["Reverse route"]
        XCTAssertTrue(reverse.isEnabled)
        reverse.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", originalRoute),
            object: summary)], timeout: 5), .completed)
        reverse.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", originalRoute),
            object: summary)], timeout: 5), .completed)

        let edit = app.buttons["home.route.summary"]
        edit.tap()
        XCTAssertTrue(app.staticTexts["From"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["To"].exists)
        edit.tap()
        XCTAssertFalse(app.staticTexts["From"].exists)

        let date = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose departure date,'")).firstMatch
        date.tap()
        let close = app.buttons["Close date picker"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        date.tap()
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 5))
        app.buttons["Today"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "departure.row").firstMatch.waitForExistence(timeout: 5))
    }

    func testStationBrowserPreservesRouteAndOffersDirections() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let route = app.buttons["home.route.summary"]
        XCTAssertTrue(route.waitForExistence(timeout: 15))
        let originalRoute = route.label
        app.tabBars.buttons["Information"].tap()
        app.buttons["information.stations"].tap()
        XCTAssertTrue(app.navigationBars["Stations & directions"].waitForExistence(timeout: 10))
        let directions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Walking directions to ")).firstMatch
        reveal(directions)
        XCTAssertTrue(directions.exists)
        let browserShot = XCTAttachment(screenshot: app.screenshot())
        browserShot.name = "Station browser"
        browserShot.lifetime = .keepAlways
        add(browserShot)
        XCTAssertTrue(directions.isHittable)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Driving directions to ")).firstMatch.isHittable)
        app.buttons["Close stations and directions"].tap()
        app.tabBars.buttons["Departures"].tap()
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        XCTAssertEqual(route.label, originalRoute)
    }

    func testTripPlanningPreservesDepartureDate() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let route = app.buttons["home.route.summary"]
        XCTAssertTrue(route.waitForExistence(timeout: 15))
        let originalRoute = route.label
        let date = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose departure date,'")).firstMatch
        let today = date.label
        date.tap()
        app.buttons["schedule.tomorrow"].tap()
        XCTAssertTrue(app.buttons["schedule.tomorrow"].waitForNonExistence(timeout: 5))
        XCTAssertNotEqual(date.label, today)
        app.tabBars.buttons["Trip Planning"].tap()
        XCTAssertTrue(app.buttons["planning.trainsAfter"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["planning.leaveNow"].exists)
        attachScreen("TripPlanningMenu")
        app.tabBars.buttons["Departures"].tap()
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        XCTAssertEqual(route.label, originalRoute)
        XCTAssertNotEqual(date.label, today)
    }

    func testTomorrowShortcutPreservesRoute() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let route = app.buttons["home.route.summary"]
        XCTAssertTrue(route.waitForExistence(timeout: 15))
        let originalRoute = route.label
        let date = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose departure date,'")).firstMatch
        let todayLabel = date.label
        date.tap()
        let tomorrow = app.buttons["schedule.tomorrow"]
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5))
        let pickerShot = XCTAttachment(screenshot: app.screenshot())
        pickerShot.name = "Date picker appearance"
        pickerShot.lifetime = .keepAlways
        add(pickerShot)
        tomorrow.tap()
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5))
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        XCTAssertEqual(route.label, originalRoute)
        XCTAssertNotEqual(date.label, todayLabel)
        date.tap()
        app.buttons["Today"].tap()
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5))
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        XCTAssertEqual(date.label, todayLabel)
    }

    func testStationBrowserAccessibilityLayout() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let information = app.tabBars.buttons["Information"]
        XCTAssertTrue(information.waitForExistence(timeout: 15))
        information.tap()
        let browser = app.buttons["information.stations"]
        XCTAssertTrue(browser.waitForExistence(timeout: 15))
        reveal(browser)
        browser.tap()
        XCTAssertTrue(app.navigationBars["Stations & directions"].waitForExistence(timeout: 10))
        let directions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Walking directions to ")).firstMatch
        reveal(directions)
        XCTAssertTrue(directions.isHittable)
        let driving = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Driving directions to ")).firstMatch
        reveal(driving)
        XCTAssertTrue(driving.isHittable)
    }

    func testStationMapExpandsAndClosesWithoutChangingRoute() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let route = app.buttons["home.route.summary"]
        XCTAssertTrue(route.waitForExistence(timeout: 15))
        let originalRoute = route.label
        app.tabBars.buttons["Information"].tap()
        app.buttons["information.stations"].tap()
        let expand = app.buttons["stations.expandMap"]
        XCTAssertTrue(expand.waitForExistence(timeout: 10))
        let inlineHeight = app.maps.firstMatch.frame.height
        let inlineScreenshot = XCTAttachment(screenshot: app.screenshot())
        inlineScreenshot.name = "Station map location marker"
        inlineScreenshot.lifetime = .keepAlways
        add(inlineScreenshot)
        expand.tap()
        let close = app.buttons["stations.closeFullScreenMap"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let map = app.maps.firstMatch
        XCTAssertGreaterThan(map.frame.height, inlineHeight * 1.5)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let initialExpanded = XCTAttachment(screenshot: app.screenshot())
        initialExpanded.name = "Expanded map preserves inline camera"
        initialExpanded.lifetime = .keepAlways
        add(initialExpanded)
        map.swipeLeft()
        app.buttons["Show all stations"].tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Expanded station map"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        close.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Walking directions to ")).firstMatch.exists)
        app.buttons["Close stations and directions"].tap()
        app.tabBars.buttons["Departures"].tap()
        XCTAssertEqual(route.label, originalRoute)
    }

    func testPhoneLocationVisibleBeforeTracking() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview", "-phoneLocationPreview"]
        app.launch()
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 10))
        reveal(map)
        XCTAssertTrue(app.buttons["trip.map.yourLocation"].exists)
        XCTAssertFalse(app.buttons["trip.follow"].exists)
    }

    func testYourLocationRecentersMapBeforeTracking() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview", "-phoneLocationPreview"]
        assertYourLocationRestoresMap(tracking: false)
        XCTAssertTrue(app.switches["trip.start"].exists, "Recentering must not start tracking")
    }

    func testYourLocationRecentersMapDuringTracking() {
        app.launchArguments += ["-phoneLocationPreview"]
        assertYourLocationRestoresMap(tracking: true)
        let follow = app.buttons["trip.follow"]
        XCTAssertTrue(waitForValue("Following", on: follow), "Recenter map must restore trip focus")
        reveal(follow)
        follow.tap()
        XCTAssertTrue(waitForValue("Following", on: follow))
    }

    private func assertYourLocationRestoresMap(tracking: Bool) {
        app.launch()
        let recenter = app.buttons[tracking ? "trip.follow" : "trip.map.yourLocation"]
        XCTAssertTrue(recenter.waitForExistence(timeout: 10))
        XCTAssertEqual(recenter.label, tracking ? "Follow trip progress" : "Recenter map")
        reveal(recenter)
        if recenter.frame.maxY > app.frame.maxY - 60 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)))
        }
        let map = app.maps.firstMatch
        if tracking { XCTAssertTrue(waitForValue("Following", on: app.buttons["trip.follow"])) }
        let stationPredicate = NSPredicate(
            format: "label BEGINSWITH %@ OR label BEGINSWITH %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
            "Origin: ", "Destination: ", ", detected", ", not detected", ", passed, inferred")
        let stations = app.descendants(matching: .any).matching(stationPredicate)
        let markerPrefixes = tracking ? ["8th and Market,", "9/10th and Locust,"] : ["Origin: ", "Destination: "]
        let mapFrame = map.frame
        let originalPositions = markerPrefixes.map { prefix in
            let marker = stations.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
            XCTAssertTrue(marker.exists)
            let frame = marker.frame
            XCTAssertFalse(frame.isEmpty)
            XCTAssertTrue(mapFrame.contains(CGPoint(x: frame.midX, y: frame.midY)), "Normal framing must include \(prefix)")
            return (label: marker.label, point: CGPoint(x: frame.midX - mapFrame.minX, y: frame.midY - mapFrame.minY))
        }
        if !tracking {
            XCTAssertTrue(originalPositions.contains { $0.label.hasPrefix("Origin: ") })
            XCTAssertTrue(originalPositions.contains { $0.label.hasPrefix("Destination: ") })
        }
        for swipeLeft in [true, false] {
            if swipeLeft { map.swipeLeft() } else { map.swipeRight() }
            if tracking { XCTAssertTrue(waitForValue("Paused", on: app.buttons["trip.follow"])) }
            recenter.tap()
            for original in originalPositions {
                let marker = stations.matching(NSPredicate(format: "label == %@", original.label)).firstMatch
                let restored = NSPredicate { _, _ in
                    guard marker.exists, !marker.frame.isEmpty else { return false }
                    let frame = marker.frame
                    let mapFrame = map.frame
                    return abs(frame.midX - mapFrame.minX - original.point.x) < 6
                        && abs(frame.midY - mapFrame.minY - original.point.y) < 6
                }
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: nil)], timeout: 5),
                    .completed, "Recenter must restore the normal scale and position for \(original.label)")
            }
            if tracking { XCTAssertTrue(waitForValue("Following", on: app.buttons["trip.follow"])) }
        }
    }

    func testHomeTripShortcutUpdatesImmediatelyOnStartAndCancel() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let row = app.buttons.matching(identifier: "departure.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let start = app.switches["trip.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        reveal(start)
        start.tap()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
        app.buttons["Close trip details"].tap()
        let shortcut = app.buttons["home.trip.shortcut"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 2), "Starting must not wait for the 30-second timeline")
        shortcut.tap()
        let stop = app.switches["trip.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        reveal(stop)
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        app.buttons["Close trip details"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: shortcut)], timeout: 2), .completed,
            "Cancellation must remove the shortcut without waiting for the timeline")
    }

    func testLockScreenDisplayIsIndependentOfTracking() throws {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview"]
        app.launch()
        let display = app.switches["trip.lockScreen"]
        XCTAssertTrue(display.waitForExistence(timeout: 10))
        reveal(display)
        guard display.isEnabled else { throw XCTSkip("Live Activities disabled on this simulator") }
        if display.value as? String == "1" { display.tap() }
        display.tap()
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: display)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 10), .completed)
        XCTAssertTrue(app.switches["trip.start"].exists, "Showing the schedule must not start tracking")
        XCTAssertFalse(app.switches["trip.stop"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.switches["trip.start"].waitForExistence(timeout: 10))
        XCTAssertEqual(display.value as? String, "1")
        reveal(app.switches["trip.start"])
        app.switches["trip.start"].tap()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
        XCTAssertEqual(display.value as? String, "1", "Starting tracking must not hide the display")
        app.switches["trip.stop"].tap()
        XCTAssertTrue(app.switches["trip.start"].waitForExistence(timeout: 5))
        XCTAssertEqual(display.value as? String, "1", "Stopping tracking must preserve the display")
        XCTAssertFalse(app.sheets.buttons["Cancel tracking"].exists)
        app.switches["trip.start"].tap()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
        reveal(display)
        display.tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: display)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        XCTAssertTrue(app.switches["trip.stop"].exists, "Hiding the display must not stop tracking")
    }

    func testTrackingWithoutLockScreenSurvivesRelaunchAndCancellation() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview"]
        app.launch()
        let start = app.switches["trip.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["trip.lockScreen"].exists,
                      "Lock Screen display must be available before tracking starts")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Scheduled departure:'")).firstMatch.exists)
        reveal(start)
        start.tap()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
        reveal(app.switches["trip.lockScreen"])
        XCTAssertTrue(app.descendants(matching: .any)["trip.lockScreen"].firstMatch.exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 10))
        reveal(app.switches["trip.stop"])
        app.switches["trip.stop"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(app.sheets.buttons["Cancel tracking"].exists)
        start.tap()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
        app.switches["trip.stop"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(start.waitForExistence(timeout: 10), "Cancellation must survive relaunch")
        XCTAssertFalse(app.switches["trip.stop"].exists)
    }

    func testRoutePickerLastStationRemainsReachable() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let summary = app.buttons["home.route.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        app.buttons["home.route.summary"].tap()
        waitForStableFrame(app.buttons["home.route.to"])
        app.buttons["home.route.to"].tap()
        let eighth = app.buttons["8th and Market"]
        XCTAssertTrue(eighth.waitForExistence(timeout: 5))
        eighth.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH %@", "to 8th and Market"),
            object: summary)], timeout: 5), .completed)
        for field in ["from", "to"] {
            let picker = app.buttons["home.route.\(field)"]
            if summary.value as? String == "Collapsed" { app.buttons["home.route.summary"].tap() }
            waitForStableFrame(picker)
            picker.tap()
            let last = app.buttons["15/16th and Locust"]
            for _ in 0..<5 where !last.isHittable {
                let start = app.buttons["Broadway"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -180)))
            }
            XCTAssertTrue(last.isHittable)
            // Let periodic home updates run while the list stays at its end.
            RunLoop.current.run(until: Date().addingTimeInterval(35))
            XCTAssertTrue(last.isHittable, "Home updates must not reset station scrolling")
            if field == "to" {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Station selector scrolled to last station"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
            last.tap()
            if field == "from" {
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "label BEGINSWITH %@", "15/16th and Locust to"),
                    object: summary)], timeout: 5), .completed)
                if summary.value as? String == "Collapsed" { app.buttons["home.route.summary"].tap() }
                waitForStableFrame(picker)
                picker.tap()
                let ashland = app.buttons["Ashland"]
                for _ in 0..<5 where !ashland.isHittable { app.swipeDown() }
                ashland.tap()
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "label BEGINSWITH %@", "Ashland to"),
                    object: summary)], timeout: 5), .completed)
            }
            if field == "to" {
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "label ENDSWITH %@", "to 15/16th and Locust"),
                    object: summary)], timeout: 5), .completed)
            }
        }
    }

    private func waitForStableFrame(_ element: XCUIElement) {
        var previous = CGRect.null
        var stableSamples = 0
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard element.exists else { stableSamples = 0; return false }
            let frame = element.frame
            stableSamples = element.isHittable && frame == previous ? stableSamples + 1 : 0
            previous = frame
            return stableSamples >= 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    }

    func testRoutePickerCommitsSelectedEndpoints() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let summary = app.buttons["home.route.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        let origin = summary.label.hasPrefix("Woodcrest to") ? "Ashland" : "Woodcrest"
        let destination = summary.label.hasSuffix("to Haddonfield") ? "Westmont" : "Haddonfield"
        app.buttons["home.route.summary"].tap()
        let from = app.buttons["home.route.from"]
        XCTAssertTrue(from.waitForExistence(timeout: 5))
        from.tap()
        app.buttons[origin].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH %@", "\(origin) to"),
            object: summary)], timeout: 5), .completed)
        // Route selection may collapse the editor when station detection updates.
        if !app.buttons["home.route.to"].isHittable { app.buttons["home.route.summary"].tap() }
        app.buttons["home.route.to"].tap()
        app.buttons[destination].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "\(origin) to \(destination)"),
            object: summary)], timeout: 5), .completed)
    }

    func testFaresDisclosureIdentifiesBothStations() {
        app.launchArguments += ["-untrackedTrackingPreview", "-beforeTripTrackingPreview"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip.schedule.arrival"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["trip.arrival.estimated"].firstMatch.exists)
        let fares = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Fares & accessibility'")).firstMatch
        reveal(fares)
        let departureInfo = app.buttons["Station information for departure, Ashland"]
        let destinationInfo = app.buttons["Station information for destination, 15/16th and Locust"]
        XCTAssertFalse(departureInfo.exists)
        fares.tap()
        reveal(destinationInfo)
        XCTAssertTrue(departureInfo.exists)
        XCTAssertTrue(destinationInfo.isHittable)
        attachScreen("Expanded-fares")
    }

    func testScheduledAndEstimatedTimesAndMapFollowing() {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip.arrival.estimated"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Scheduled Departure"].exists,
                       "An underway trip prioritizes arrival over its past departure")
        XCTAssertTrue(app.descendants(matching: .any)["trip.arrival.scheduled"].firstMatch.exists)
        let follow = app.buttons["trip.follow"]
        reveal(follow)
        follow.tap()
        XCTAssertTrue(waitForValue("Following", on: follow))
        let map = app.maps.firstMatch
        reveal(map)
        map.swipeLeft()
        XCTAssertTrue(waitForValue("Paused", on: follow))
        reveal(follow)
        follow.tap()
        XCTAssertTrue(waitForValue("Following", on: follow))
    }

    func testSignalLossDoesNotInventAnETA() {
        app.launchArguments += ["-staleTrackingPreview"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip.arrival.scheduled"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Unavailable"].exists)
        XCTAssertFalse(app.staticTexts["trip.progress.status"].exists)
        XCTAssertTrue(app.staticTexts["trip.nextStop"].label.contains("Next expected stop"))
        let status = app.staticTexts["trip.arrival.locationStatus"]
        XCTAssertFalse(app.staticTexts["trip.stops.locationStatus"].exists)
        reveal(status)
        XCTAssertTrue(status.label.contains("Location unavailable"))
        XCTAssertFalse(app.staticTexts["Phone location unavailable"].exists,
                       "The station list already explains the missing location")
        XCTAssertTrue(app.switches["trip.stop"].exists)
        XCTAssertTrue(app.buttons["trip.arrive"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Single location-unavailable status"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testTimeProjectionDoesNotClaimCurrentStation() {
        app.launchArguments += ["-projectedTrackingPreview"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip.arrival.estimated"].firstMatch.waitForExistence(timeout: 10))
        let arrivalStatus = app.staticTexts["trip.arrival.locationStatus"]
        XCTAssertTrue(arrivalStatus.exists)
        XCTAssertTrue(arrivalStatus.label.contains("Location unavailable"))
        XCTAssertFalse(app.staticTexts["On time"].exists)
        let arrivalScreenshot = XCTAttachment(screenshot: app.screenshot())
        arrivalScreenshot.name = "Estimated arrival with location limitation"
        arrivalScreenshot.lifetime = .keepAlways
        add(arrivalScreenshot)
        XCTAssertFalse(app.staticTexts["trip.progress.status"].exists)
        XCTAssertTrue(app.staticTexts["trip.nextStop"].label.contains("Next expected stop"))
        XCTAssertFalse(app.staticTexts["trip.stops.locationStatus"].exists)
        XCTAssertTrue(arrivalStatus.label.contains("Progress estimated"))
        XCTAssertFalse(app.staticTexts["Near this station"].exists)
        XCTAssertFalse(app.staticTexts["Possible location"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Prediction without current-station claim"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testUndergroundStationAndETAStayVisible() {
        app.launchArguments += ["-undergroundTrackingPreview"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip.arrival.estimated"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["trip.nextStop"].exists)
        XCTAssertFalse(app.staticTexts["trip.progress.status"].exists)
        XCTAssertFalse(app.staticTexts["trip.estimatedStation"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Updated")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Unavailable"].exists)
        XCTAssertFalse(app.staticTexts["Possible location"].exists)
        XCTAssertFalse(app.staticTexts["Near this station"].exists)
        let stop = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "trip.stop.", "Est. arrival")).firstMatch
        reveal(stop)
        XCTAssertTrue(stop.isHittable, "Estimated stop arrivals remain in the station list")
    }

    func testArrivalConfirmationPersistsCompletion() {
        app.launch()
        let arrived = app.buttons["trip.arrive"]
        XCTAssertTrue(arrived.waitForExistence(timeout: 10))
        reveal(arrived)
        arrived.tap()
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Mark as arrived", "trip.arrive")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Return to departures"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Return to departures"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["trip.stop"].exists)
    }

    func testAccessibilityTextSizeKeepsControlsReachable() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let options = app.switches["trip.stop"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        reveal(options)
        XCTAssertGreaterThanOrEqual(options.frame.width, 44)
        XCTAssertGreaterThanOrEqual(options.frame.height, 44)
        let follow = app.buttons["trip.follow"]
        // At accessibility XXXL the station timeline spans more than eight compact screens.
        reveal(follow, maximumSwipes: 16)
        XCTAssertTrue(follow.isHittable)
        XCTAssertLessThanOrEqual(follow.frame.maxX, app.frame.maxX)
    }

    private func waitForValue(_ value: String, on element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    func testCommuteSurvivesBackgroundAndColdLaunchThenCancelsFromHome() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        let row = app.buttons.matching(identifier: "departure.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let start = app.switches["trip.start"]
        reveal(start)
        start.tap()
        XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
        app.buttons["Close trip details"].tap()
        let shortcut = app.buttons["home.trip.shortcut"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(shortcut.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(shortcut.waitForExistence(timeout: 15))
        shortcut.tap()
        let stop = app.switches["trip.stop"]
        reveal(stop)
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        app.buttons["Close trip details"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["home.route.summary"].waitForExistence(timeout: 15))
        XCTAssertFalse(shortcut.exists)
    }

    func testRepeatedTrackingCyclesDoNotLeaveGhostHomeShortcuts() {
        app.launchArguments = ["-hasSeenLocationPermissionExplanation", "YES"]
        app.launch()
        for cycle in 0..<3 {
            let row = app.buttons.matching(identifier: "departure.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), "cycle \(cycle)")
            row.tap()
            let start = app.switches["trip.start"]
            reveal(start)
            start.tap()
            XCTAssertTrue(app.switches["trip.stop"].waitForExistence(timeout: 5))
            app.buttons["Close trip details"].tap()
            let shortcut = app.buttons["home.trip.shortcut"]
            XCTAssertTrue(shortcut.waitForExistence(timeout: 5))
            shortcut.tap()
            let stop = app.switches["trip.stop"]
            reveal(stop)
            stop.tap()
            XCTAssertTrue(start.waitForExistence(timeout: 5))
            app.buttons["Close trip details"].tap()
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: shortcut)], timeout: 5), .completed)
        }
    }
}
