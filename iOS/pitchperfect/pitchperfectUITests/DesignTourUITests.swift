//
//  DesignTourUITests.swift
//  pitchperfectUITests
//
//  Captures every screen for design review evidence.
//

import XCTest
import UserNotifications

final class DesignTourUITests: XCTestCase {
    func testWidgetGalleryShowsPitchPipe() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        app.launchArguments += ["-telemetry.chosen", "YES", "-telemetry.analytics", "NO", "-telemetry.crashes", "NO"]
        app.launch()
        XCUIDevice.shared.press(.home)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        try addPitchPipeWidget(to: springboard)

        let attachment = XCTAttachment(screenshot: springboard.screenshot())
        attachment.name = "widget-on-home"
        attachment.lifetime = .keepAlways
        add(attachment)

        let c4 = springboard.pitchCell("C, octave 4")
        XCTAssertTrue(c4.waitForExistence(timeout: 8), "The configured widget should expose C4")
        c4.tap()
        XCTAssertTrue(
            springboard.wait(for: .runningForeground, timeout: 3),
            "Sounding a widget pitch must keep the user on the Home Screen"
        )
        let playing = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "1"),
            object: c4
        )
        XCTAssertEqual(.completed, XCTWaiter.wait(for: [playing], timeout: 3))
        // A momentary optimistic Toggle flash is not persistent playback state.
        // Observe beyond both the timeline reload and the four-second audio loop.
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 1)
            XCTAssertEqual(c4.value as? String, "1", "The sounding note must stay selected after reload")
        }

        let sounding = XCTAttachment(screenshot: springboard.screenshot())
        sounding.name = "widget-sounding-c4-on-home"
        sounding.lifetime = .keepAlways
        add(sounding)

        let e4 = springboard.pitchCell("E, octave 4")
        e4.tap()
        XCTAssertTrue(springboard.staticTexts["2 NOTES"].waitForExistence(timeout: 8))
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 1)
            XCTAssertEqual(c4.value as? String, "1", "Adding E must leave C selected")
            XCTAssertEqual(e4.value as? String, "1", "Both sounding notes must stay selected")
        }
        let chord = XCTAttachment(screenshot: springboard.screenshot())
        chord.name = "widget-c4-e4-sustained-on-home"
        chord.lifetime = .keepAlways
        add(chord)

        c4.tap()
        let stopped = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", "1"),
            object: c4
        )
        XCTAssertEqual(.completed, XCTWaiter.wait(for: [stopped], timeout: 3))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertNotEqual(c4.value as? String, "1", "The second tap must leave the note off")
        XCTAssertEqual(e4.value as? String, "1", "Stopping C must not stop E")
        e4.tap()
        Thread.sleep(forTimeInterval: 2)
        XCTAssertNotEqual(e4.value as? String, "1", "Each note must toggle off independently")

        c4.tap()
        e4.tap()
        XCTAssertTrue(springboard.staticTexts["2 NOTES"].waitForExistence(timeout: 8))
        let fToF = springboard.buttons["Octave range F to F"].firstMatch
        XCTAssertTrue(fToF.waitForExistence(timeout: 3), "The widget should expose its F-to-F control")
        XCTAssertTrue(fToF.isHittable, "The F-to-F control should accept taps")
        fToF.tap()
        XCTAssertTrue(
            springboard.pitchCell("F, octave 5").waitForExistence(timeout: 8),
            "Selecting F to F should replace C4 with F5"
        )
        XCTAssertTrue(springboard.buttons["Octave range F to F"].firstMatch.isSelected)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertNotEqual(springboard.pitchCell("F, octave 4").value as? String, "1")
        XCTAssertNotEqual(springboard.pitchCell("A, octave 4").value as? String, "1")

        let highRange = XCTAttachment(screenshot: springboard.screenshot())
        highRange.name = "widget-f-to-f-on-home"
        highRange.lifetime = .keepAlways
        add(highRange)
    }

    func testWidgetRecognizesBarbershopInBothRanges() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        app.launchArguments += ["-telemetry.chosen", "YES", "-telemetry.analytics", "NO", "-telemetry.crashes", "NO"]
        app.launch()
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        try addPitchPipeWidget(to: springboard)
        let barbershop = springboard.staticTexts["BARBERSHOP!"].firstMatch

        // C7: the accidental cell is spoken as A sharp, equivalent to B flat.
        for label in ["C, octave 4", "E, octave 4", "G, octave 4", "A sharp, octave 4"] {
            springboard.pitchCell(label).tap()
        }
        XCTAssertTrue(barbershop.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(barbershop.exists, "The Easter egg must survive the widget reload")
        let screenshot = XCTAttachment(screenshot: springboard.screenshot())
        screenshot.name = "widget-barbershop-c7"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        springboard.pitchCell("C, octave 5").tap()
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(springboard.pitchCell("C, octave 5").isSounding)
        XCTAssertTrue(barbershop.exists, "Doubling the root at the octave must preserve C7")
        springboard.pitchCell("A sharp, octave 4").tap()
        XCTAssertTrue(springboard.staticTexts["4 NOTES"].waitForExistence(timeout: 8))
        XCTAssertFalse(barbershop.exists, "Removing the seventh must remove the Easter egg")

        springboard.buttons["Octave range F to F"].firstMatch.tap()
        XCTAssertTrue(springboard.pitchCell("F, octave 5").waitForExistence(timeout: 8))
        for label in ["F, octave 4", "A, octave 4", "C, octave 5", "D sharp, octave 5"] {
            springboard.pitchCell(label).tap()
        }
        XCTAssertTrue(barbershop.waitForExistence(timeout: 8), "The F-to-F range must recognize F7 too")
        springboard.buttons["Octave range C to C"].firstMatch.tap()
        XCTAssertTrue(springboard.pitchCell("C, octave 4").waitForExistence(timeout: 8))
        XCTAssertFalse(barbershop.exists)
    }

    func testCaptureEveryScreen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        app.launchArguments += ["-telemetry.chosen", "YES", "-telemetry.analytics", "NO", "-telemetry.crashes", "NO"]
        app.launch()

        func snap(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func tab(named name: String) -> XCUIElement {
            let candidates = [
                app.tabBars.buttons[name].firstMatch,
                app.buttons[name].firstMatch,
                app.cells[name].firstMatch,
                app.otherElements[name].firstMatch,
            ]
            return candidates.first { $0.exists }
                ?? app.descendants(matching: .any)[name]
        }

        snap("tour-pipe")
        for name in ["Notes", "Keys", "Songs"] {
            let item = tab(named: name)
            if item.waitForExistence(timeout: 5) {
                item.tap()
                sleep(1)
                snap("tour-\(name.lowercased())")
            }
        }
        tab(named: "Pitch Pipe").tap()
        sleep(1)
        let navigationGear = app.navigationBars.buttons.firstMatch
        let gear = navigationGear.exists ? navigationGear : app.buttons["Settings"].firstMatch
        if gear.waitForExistence(timeout: 5) {
            gear.tap()
            sleep(1)
            snap("tour-settings")
        }
    }
}

private extension XCUIElement {
    func readyForCapture(timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }
}

/// Opt-in capture of the native app with local example songs, without signing in.
final class StoreScreenshotTests: XCTestCase {
    func testCaptureStoreScreenshots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STORE_SCREENSHOTS"] == "1")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["STORE_SCREENSHOTS"] = "1"
        app.launchArguments += ["-telemetry.chosen", "YES", "-telemetry.analytics", "NO", "-telemetry.crashes", "NO"]
        app.launch()
        func tab(_ name: String) {
            let candidates = [app.tabBars.buttons[name].firstMatch, app.buttons[name].firstMatch,
                              app.cells[name].firstMatch, app.otherElements[name].firstMatch]
            let item = candidates.first { $0.exists } ?? app.descendants(matching: .any)[name].firstMatch
            XCTAssertTrue(item.readyForCapture(timeout: 15))
            XCTAssertTrue(item.isHittable)
            item.tap()
        }
        func snap(_ name: String) {
            // The native List's edit controls can finish animating after the
            // SwiftUI toolbar is already hittable on a loaded capture runner.
            Thread.sleep(forTimeInterval: 3)
            attachStoreScreenshot(name)
        }
        for (title, name) in [("Pitch Pipe", "01-pitch-pipe"), ("Notes", "02-notes"), ("Keys", "03-keys")] {
            tab(title)
            snap(name)
        }
        tab("Songs")
        let edit = app.navigationBars.buttons["Edit"]
        XCTAssertTrue(edit.readyForCapture(timeout: 10))
        edit.tap()
        // Each song row is one button, "Title, Key".
        func songRow(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(title), ")).firstMatch
        }
        if !songRow("Blue Skies").exists {
            for (index, title) in ["Blue Skies", "Down Our Way", "Heart of My Heart", "Shenandoah", "Sweet Adeline", "The Old Songs", "When You Were Sweet Sixteen", "You Are My Sunshine"].enumerated() {
                app.navigationBars.buttons["Add"].tap()
                let field = app.textFields.firstMatch
                XCTAssertTrue(field.readyForCapture(timeout: 10))
                field.tap()
                field.typeText(title)
                // Let SwiftUI receive the complete title before Return dismisses
                // focus. Sending both in one keyboard batch can submit a prefix.
                if field.value as? String != title {
                    // A loaded hosted runner can take well over five seconds to deliver a
                    // typed title to the SwiftUI field; the wait only bounds a stall.
                    let entered = XCTNSPredicateExpectation(
                        predicate: NSPredicate(format: "value == %@", title), object: field)
                    XCTAssertEqual(XCTWaiter.wait(for: [entered], timeout: 30), .completed)
                }
                XCTAssertEqual(field.value as? String, title)
                // Return works with both software and connected hardware keyboards.
                field.typeText("\n")
                XCTAssertEqual(field.value as? String, title)
                let keyName = ["F major", "C major", "G major", "D major"][index % 4]
                let key = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", keyName)).firstMatch
                XCTAssertTrue(key.exists)
                key.tap()
                // On iPad the list's Done button remains in the hierarchy behind
                // the editor sheet. Save through the sheet's navigation bar.
                let save = app.navigationBars["Add Song"].buttons["Done"]
                XCTAssertTrue(save.isHittable)
                save.tap()
                XCTAssertTrue(songRow(title).readyForCapture(timeout: 10))
                XCTAssertTrue(app.navigationBars.buttons["Add"].readyForCapture(timeout: 10))
            }
        }
        // Sort now lives in the edit-mode set-list menu.
        app.navigationBars.buttons["More"].tap()
        app.buttons["Sort Alphabetically"].tap()
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(edit.readyForCapture(timeout: 10))
        let info = app.buttons["More Info"].firstMatch
        let finishedEditing = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: info)
        XCTAssertEqual(XCTWaiter.wait(for: [finishedEditing], timeout: 10), .completed)
        let remove = app.images["minus.circle.fill"].firstMatch
        let finishedRemoving = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: remove)
        XCTAssertEqual(XCTWaiter.wait(for: [finishedRemoving], timeout: 10), .completed)
        snap("04-songs")
        edit.tap()
        XCTAssertTrue(app.navigationBars.buttons["Done"].readyForCapture(timeout: 10))
        XCTAssertTrue(info.readyForCapture(timeout: 10))
        XCTAssertTrue(remove.readyForCapture(timeout: 10))
        // iOS 27 names the control after the whole row: "Reorder Blue Skies, F".
        let reorder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reorder Blue Skies")).firstMatch
        XCTAssertTrue(reorder.readyForCapture(timeout: 10))
        snap("05-edit-songs")
        // Each row's detail disclosure opens the actual song editor.
        info.tap()
        XCTAssertTrue(app.textFields.firstMatch.readyForCapture(timeout: 10))
        snap("06-song-editor")
        // Relaunch the native app with the classic layout and a latched note.
        app.terminate()
        app.launchArguments += ["-depollsoft.pitchperfect.ClassicPitchPipe", "YES",
                                "-depollsoft.pitchperfect.ToggleNote", "YES"]
        app.launch()
        tab("Pitch Pipe")
        let range = app.segmentedControls["pitchpipe.range"]
        XCTAssertTrue(range.readyForCapture(timeout: 15))
        if range.buttons["F to E"].isSelected { range.buttons["C to B"].tap() }
        let note = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "A, octave 4")).firstMatch
        XCTAssertTrue(note.readyForCapture(timeout: 10))
        XCTAssertTrue(note.isHittable)
        note.tap()
        snap("07-classic-pitch-pipe")
    }
}

private extension XCTestCase {
    func attachStoreScreenshot(_ name: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
        // Fresh simulators can announce system features during a capture tour.
        // Dismiss the real banner, and retry if one arrives during the screenshot.
        for _ in 0..<3 {
            if banner.exists {
                banner.swipeUp()
                let dismissed = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "exists == false"), object: banner)
                XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
            }
            let screenshot = XCUIScreen.main.screenshot()
            if banner.exists { continue }
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "store-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
            return
        }
        XCTFail("A system notification is covering the store screenshot: \(name)")
    }
}

/// Run explicitly with TEST_RUNNER_STORE_NOTIFICATION_TEST=1 to exercise a real banner.
final class StoreScreenshotNotificationTests: XCTestCase {
    func testDismissesNotificationBeforeCapture() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STORE_NOTIFICATION_TEST"] == "1")
        continueAfterFailure = false
        let center = UNUserNotificationCenter.current()
        let authorized = expectation(description: "Notification permission")
        center.requestAuthorization(options: [.alert]) { granted, error in
            XCTAssertNil(error)
            XCTAssertTrue(granted)
            authorized.fulfill()
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        wait(for: [authorized], timeout: 5)
        let app = XCUIApplication()
        app.launchEnvironment["STORE_SCREENSHOTS"] = "1"
        app.launchArguments += ["-telemetry.chosen", "YES", "-telemetry.analytics", "NO", "-telemetry.crashes", "NO"]
        app.launch()
        let content = UNMutableNotificationContent()
        content.title = "Store capture notification check"
        content.body = "This banner must be dismissed before attaching the screenshot."
        let scheduled = expectation(description: "Schedule banner")
        let request = UNNotificationRequest(identifier: "store-capture-check", content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false))
        center.add(request) { error in
            XCTAssertNil(error)
            scheduled.fulfill()
        }
        defer { center.removeAllDeliveredNotifications() }
        wait(for: [scheduled], timeout: 5)
        let banner = springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        attachStoreScreenshot("notification-check")
        XCTAssertFalse(banner.exists)
    }
}
