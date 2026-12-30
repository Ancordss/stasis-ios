import XCTest

final class StasisUITests: XCTestCase {
    private struct Credentials {
        let baseURL: String
        let token: String
        let pin: String
    }

    private func credentials() throws -> Credentials {
        let env = ProcessInfo.processInfo.environment
        guard let baseURL = env["STASIS_UI_BASE_URL"],
              let token = env["STASIS_UI_TOKEN"],
              let pin = env["STASIS_UI_PIN"],
              !baseURL.isEmpty, !token.isEmpty, !pin.isEmpty
        else {
            throw XCTSkip("Set STASIS_UI_BASE_URL, STASIS_UI_TOKEN, STASIS_UI_PIN in the scheme environment")
        }
        return Credentials(baseURL: baseURL, token: token, pin: pin)
    }

    @MainActor
    private func dismissPasswordSavePromptIfPresent(in app: XCUIApplication) {
        let notNowInApp = app.buttons["Not Now"]
        if notNowInApp.waitForExistence(timeout: 2) {
            notNowInApp.tap()
            return
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notNow = springboard.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 2) {
            notNow.tap()
        }
    }

    /// Pairs only when the pairing form is showing; returns once Apps is visible.
    @MainActor
    private func attachScreenshot(_ name: String, of app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func waitUntil(
        _ condition: @escaping () -> Bool,
        timeout: TimeInterval,
        pollInterval: TimeInterval = 0.25
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(pollInterval))
        }
        return condition()
    }

    /// Active session: with controls hidden the side handle appears; if the
    /// controls are open, the status pill.
    @MainActor
    private func sessionActive(in app: XCUIApplication) -> Bool {
        if app.buttons["Show controls"].exists { return true }
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Session status: Active'"))
            .firstMatch.exists
    }

    /// Opens an installed App from Apps and waits for the active App Session.
    @MainActor
    private func openAppSession(
        named name: String,
        in app: XCUIApplication
    ) {
        let appsNav = app.navigationBars["Apps"]
        XCTAssertTrue(appsNav.waitForExistence(timeout: 15), "Apps screen")
        let appRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        if appRow.waitForExistence(timeout: 15) {
            appRow.tap()
        } else {
            let fallback = app.staticTexts[name].firstMatch
            XCTAssertTrue(fallback.waitForExistence(timeout: 5), "\(name) app row")
            fallback.tap()
        }

        let found = waitUntil({ self.sessionActive(in: app) }, timeout: 30, pollInterval: 0.5)
        XCTAssertTrue(found, "Session should reach active state")
    }

    /// Opens the controls by tapping the minimal handle; does not touch the video to
    /// avoid interfering with the remote app.
    @MainActor
    private func revealSessionOverlayFromHidden(in app: XCUIApplication) {
        let reveal = app.buttons["Show controls"]
        if reveal.waitForExistence(timeout: 0.5) {
            reveal.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        }
    }

    /// Assumes the overlay is hidden, reveals it, and taps `title` before the
    /// 3 s auto-hide can race with accessibility queries.
    @MainActor
    private func tapOverlayControl(_ title: String, in app: XCUIApplication) {
        revealSessionOverlayFromHidden(in: app)
        let button = app.buttons[title]
        XCTAssertTrue(button.waitForExistence(timeout: 2.0), "\(title) overlay button")
        button.tap()
    }

    @MainActor
    private func closeSessionAndReturnToApps(in app: XCUIApplication) {
        tapOverlayControl("Close session", in: app)
        let appsNav = app.navigationBars["Apps"]
        let back = app.buttons["Back to Apps"]
        // Closing dismisses straight to Apps when the DELETE finishes before
        // SwiftUI pops; otherwise the closed-state overlay offers Back to Apps.
        _ = waitUntil({ appsNav.exists || back.exists }, timeout: 10, pollInterval: 0.25)
        if !appsNav.exists, back.exists {
            back.tap()
        }
        XCTAssertTrue(appsNav.waitForExistence(timeout: 10), "Back to Apps after closing session")
    }

    @MainActor
    private func pairIfNeeded(in app: XCUIApplication, credentials: Credentials) {
        let urlField = app.textFields["Server base URL"]
        let appsNav = app.navigationBars["Apps"]
        let startupDeadline = Date().addingTimeInterval(15)
        while !urlField.exists && !appsNav.exists && Date() < startupDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        if appsNav.exists {
            dismissPasswordSavePromptIfPresent(in: app)
            return
        }
        XCTAssertTrue(app.buttons["Scan QR"].waitForExistence(timeout: 10), "QR scan button")
        if !urlField.waitForExistence(timeout: 2) {
            let disclosure = app.buttons["Set Up Manually"].firstMatch
            if disclosure.waitForExistence(timeout: 5) {
                disclosure.tap()
            } else {
                let disclosureText = app.staticTexts["Set Up Manually"].firstMatch
                XCTAssertTrue(disclosureText.waitForExistence(timeout: 5), "Manual pairing disclosure")
                disclosureText.tap()
            }
        }
        XCTAssertTrue(urlField.waitForExistence(timeout: 10), "Pairing URL field")
        urlField.tap()
        urlField.typeText(credentials.baseURL)

        let tokenField = app.secureTextFields["Server token"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 5), "Pairing token field")
        tokenField.tap()
        tokenField.typeText(credentials.token)

        let connect = app.buttons["Connect to the Server"]
        if !connect.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "Connect button")
        connect.tap()

        let confirm = app.buttons["Confirm fingerprint and pair"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 20), "Fingerprint confirmation for \(credentials.pin)")
        confirm.tap()

        XCTAssertTrue(appsNav.waitForExistence(timeout: 20), "Apps screen after pairing")
        dismissPasswordSavePromptIfPresent(in: app)
    }

    @MainActor
    func testPairAppsAndOpenSession() throws {
        let env = ProcessInfo.processInfo.environment
        guard let baseURL = env["STASIS_UI_BASE_URL"],
              let token = env["STASIS_UI_TOKEN"],
              let pin = env["STASIS_UI_PIN"],
              !baseURL.isEmpty, !token.isEmpty, !pin.isEmpty
        else {
            throw XCTSkip("Set STASIS_UI_BASE_URL, STASIS_UI_TOKEN, STASIS_UI_PIN in the scheme environment")
        }

        let app = XCUIApplication()
        app.launch()

        let credentials = Credentials(baseURL: baseURL, token: token, pin: pin)
        pairIfNeeded(in: app, credentials: credentials)
        let appsNav = app.navigationBars["Apps"]
        XCTAssertTrue(appsNav.waitForExistence(timeout: 20), "Apps screen after pairing")

        // Server logs are available without SSH from the Apps menu.
        let serverMenu = app.buttons["Server Settings"]
        XCTAssertTrue(serverMenu.waitForExistence(timeout: 5), "Server menu")
        serverMenu.tap()
        let logsMenuItem = app.buttons["Server Logs"]
        XCTAssertTrue(logsMenuItem.waitForExistence(timeout: 5), "Logs menu item")
        logsMenuItem.tap()
        XCTAssertTrue(app.navigationBars["Server Logs"].waitForExistence(timeout: 10), "Logs screen")
        attachScreenshot("01-server-logs", of: app)
        let closeLogs = app.buttons["Close logs"]
        XCTAssertTrue(closeLogs.waitForExistence(timeout: 5), "Close logs")
        closeLogs.tap()
        XCTAssertTrue(appsNav.waitForExistence(timeout: 5), "Back on Apps")

        // Android Controls visible on the main screen: free memory.
        let controlsItem = app.buttons["Android Controls"].firstMatch
        XCTAssertTrue(controlsItem.waitForExistence(timeout: 5), "Android Controls card")
        controlsItem.tap()
        XCTAssertTrue(app.navigationBars["Android Controls"].waitForExistence(timeout: 10), "Controls sheet")
        let trimButton = app.buttons["Free Memory"]
        XCTAssertTrue(trimButton.waitForExistence(timeout: 5), "Free Memory button")
        trimButton.tap()
        let trimResult = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Memory freed'")).firstMatch
        XCTAssertTrue(trimResult.waitForExistence(timeout: 20), "Memory trim result")
        attachScreenshot("01-instance-controls", of: app)
        let closeControls = app.buttons["Close"]
        XCTAssertTrue(closeControls.waitForExistence(timeout: 5), "Close controls")
        closeControls.tap()
        XCTAssertTrue(appsNav.waitForExistence(timeout: 5), "Back on Apps after controls")

        // Per-app options menu: settings, force stop, and clear data.
        let appOptions = app.buttons["Options for F-Droid"]
        XCTAssertTrue(appOptions.waitForExistence(timeout: 5), "App options menu")
        appOptions.tap()
        XCTAssertTrue(app.buttons["App Settings"].waitForExistence(timeout: 5), "App settings action")
        XCTAssertTrue(app.buttons["Force Stop"].exists, "Force stop action")
        let clearDataAction = app.buttons["Clear Data"]
        XCTAssertTrue(clearDataAction.exists, "Clear data action")
        clearDataAction.tap()
        let cancelClear = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelClear.waitForExistence(timeout: 5), "Cancel clear data")
        cancelClear.tap()

        let appRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'F-Droid'")).firstMatch
        if !appRow.waitForExistence(timeout: 15) {
            // Rows may expose as static text/other element depending on SwiftUI accessibility.
            let fallback = app.staticTexts["F-Droid"].firstMatch
            XCTAssertTrue(fallback.waitForExistence(timeout: 5), "F-Droid app row")
            fallback.tap()
        } else {
            appRow.tap()
        }

        // Wait for the App Session to become active (controls start collapsed).
        let becameActive = waitUntil({ self.sessionActive(in: app) }, timeout: 30, pollInterval: 0.5)
        XCTAssertTrue(becameActive, "Session should reach active state")
        // Give H.264 config/keyframe and the first visible frame time to render.
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let sessionShot = XCTAttachment(screenshot: app.screenshot())
        sessionShot.lifetime = .keepAlways
        add(sessionShot)

        // Debug mode surfaces the HUD metrics over the video.
        revealSessionOverlayFromHidden(in: app)
        let debugToggle = app.buttons.matching(NSPredicate(
            format: "label == 'Enable Debug Mode' OR label == 'Disable Debug Mode'"
        )).firstMatch
        XCTAssertTrue(debugToggle.waitForExistence(timeout: 3), "Debug mode overlay button")
        debugToggle.tap()
        let debugHUD = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Debug mode.'"))
            .firstMatch
        XCTAssertTrue(debugHUD.waitForExistence(timeout: 5), "Debug HUD visible")
        attachScreenshot("01-session-debug-hud", of: app)

        // Close the App Session and return to Apps to leave the Server clean.
        revealSessionOverlayFromHidden(in: app)
        let closeButton = app.buttons["Close session"]
        if closeButton.waitForExistence(timeout: 5) {
            closeButton.tap()
        }
        let back = app.buttons["Back to Apps"]
        if back.waitForExistence(timeout: 10) {
            back.tap()
            XCTAssertTrue(appsNav.waitForExistence(timeout: 10), "Back to Apps after closing session")
        }
    }

    @MainActor
    func testShareExtensionCopiesAPKAndUploadsIt() throws {
        let credentials = try credentials()
        let app = XCUIApplication()
        app.launch()
        pairIfNeeded(in: app, credentials: credentials)
        XCTAssertTrue(app.navigationBars["Apps"].waitForExistence(timeout: 15), "Apps screen before sharing")

        // Host must stage diva-beta.apk in the simulator's "On My iPhone" File Provider
        // storage before running this test (see Scripts/run-ui-tests.sh).
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()

        let browse = files.tabBars.buttons["Browse"]
        if browse.waitForExistence(timeout: 5) {
            browse.tap()
        }
        let location = files.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'On My iPhone'"))
            .firstMatch
        XCTAssertTrue(location.waitForExistence(timeout: 15), "On My iPhone location in Files")
        location.tap()

        let file = files.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'diva-beta'"))
            .firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 15), "diva-beta.apk in Files On My iPhone")
        file.press(forDuration: 1.4)

        let shareAction = files.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Share'"))
            .firstMatch
        XCTAssertTrue(shareAction.waitForExistence(timeout: 8), "Share action in Files context menu")
        shareAction.tap()

        let stasisTarget = files.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Stasis'"))
            .firstMatch
        if !stasisTarget.waitForExistence(timeout: 8) {
            // Share sheet app row may be horizontally scrollable or listed vertically.
            let more = files.buttons.matching(NSPredicate(format: "label CONTAINS 'More'")).firstMatch
            if more.exists {
                more.tap()
            }
        }
        XCTAssertTrue(stasisTarget.waitForExistence(timeout: 10), "Stasis target in share sheet")
        stasisTarget.tap()

        let extensionTitle = files.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Add to Stasis'"))
            .firstMatch
        XCTAssertTrue(extensionTitle.waitForExistence(timeout: 15), "Share extension UI")
        let extensionDone = files.buttons["Close"]
        XCTAssertTrue(extensionDone.waitForExistence(timeout: 30), "Share extension completed copy")
        let shareShot = XCTAttachment(screenshot: files.screenshot())
        shareShot.lifetime = .keepAlways
        add(shareShot)
        extensionDone.tap()

        app.activate()
        XCTAssertTrue(app.navigationBars["Apps"].waitForExistence(timeout: 20), "Apps screen after returning from Share Extension")

        let uploadButton = app.buttons["Upload shared files"]
        XCTAssertTrue(uploadButton.waitForExistence(timeout: 15), "Shared upload row from App Group")
        let sharedShot = XCTAttachment(screenshot: app.screenshot())
        sharedShot.lifetime = .keepAlways
        add(sharedShot)
        uploadButton.tap()

        let confirmUpload = app.buttons["Upload"]
        XCTAssertTrue(confirmUpload.waitForExistence(timeout: 5), "Upload confirmation alert")
        confirmUpload.tap()

        // Wait for the Server install job to finish and Diva to appear in Apps.
        let divaRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'jakhar.aseem.diva'"))
            .firstMatch
        let deadline = Date().addingTimeInterval(120)
        while !divaRow.exists && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        let installShot = XCTAttachment(screenshot: app.screenshot())
        installShot.lifetime = .keepAlways
        add(installShot)
        XCTAssertTrue(divaRow.exists, "Diva App installed from shared APK")

        files.terminate()
    }

    @MainActor
    func testZZSessionInputAndBackgroundResume() throws {
        let credentials = try credentials()
        let app = XCUIApplication()
        app.launch()
        pairIfNeeded(in: app, credentials: credentials)
        openAppSession(named: "Diva", in: app)

        // Let the first H.264/audio frames render so the Android UI is visible.
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        attachScreenshot("01-diva-initial", of: app)

        // Touch: tap Diva's first challenge row ("1. Insecure Logging").
        // Coordinates are normalized to the 402x874 device screen; video is aspect-fit.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.40)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        // A tap toggles the session overlay; wait for it to auto-hide.
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        attachScreenshot("02-after-touch-item", of: app)

        // Keyboard: focus Diva's EditText (the tap goes straight to Android),
        // open the controls from the handle, and type with the invisible field.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        revealSessionOverlayFromHidden(in: app)
        let keyboardButton = app.buttons["Keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 5), "Keyboard overlay button")
        keyboardButton.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertTrue(app.buttons["Hide keyboard"].waitForExistence(timeout: 5), "Software keyboard active overlay")
        app.typeText("secretvendor")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        attachScreenshot("05-after-keyboard-text", of: app)
        // Dismiss the iOS keyboard through the overlay before backgrounding.
        revealSessionOverlayFromHidden(in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let hideKeyboard = app.buttons["Hide keyboard"]
        XCTAssertTrue(hideKeyboard.waitForExistence(timeout: 3), "Hide keyboard overlay button")
        hideKeyboard.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        // Wait for overlay auto-hide before backgrounding.
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))

        // scenePhase background → suspend; foreground → resume inside grace.
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        app.activate()
        // Wait without accessibility polling so MainActor is free to apply the
        // coordinator's active phase transition.
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        if app.buttons["Resume session"].exists {
            app.buttons["Resume session"].tap()
            RunLoop.current.run(until: Date().addingTimeInterval(3.5))
        }
        revealSessionOverlayFromHidden(in: app)
        XCTAssertTrue(
            waitUntil({ self.sessionActive(in: app) }, timeout: 5, pollInterval: 0.25),
            "Session resumes active after background"
        )
        XCTAssertFalse(app.staticTexts["Session suspended"].exists, "Suspended overlay should clear")
        attachScreenshot("06-resumed-after-background", of: app)

        // Let the overlay auto-hide, then use deterministic reveal-by-title taps.
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        tapOverlayControl("Back", in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        attachScreenshot("07-after-Back-1", of: app)
        // Overlay is still visible within its 3 s window; press Back again to
        // leave Diva's activity and return to its challenge list.
        let backButton = app.buttons["Back"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 1.5), "Back overlay button (second press)")
        backButton.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.8))
        attachScreenshot("07-after-Back-2", of: app)
        XCTAssertTrue(
            sessionActive(in: app) || app.buttons["Close session"].exists,
            "Session remains active after Back"
        )

        // Wait for overlay auto-hide, then scroll Diva's list with two fingers.
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        let window = app.windows.firstMatch
        window.pinch(withScale: 0.75, velocity: -1.0)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        attachScreenshot("03-after-two-finger-scroll", of: app)

        for title in ["Home", "Recents"] {
            RunLoop.current.run(until: Date().addingTimeInterval(3.2))
            tapOverlayControl(title, in: app)
            RunLoop.current.run(until: Date().addingTimeInterval(1.8))
            attachScreenshot("07-after-\(title)", of: app)
            XCTAssertTrue(
                sessionActive(in: app) || app.buttons["Close session"].exists,
                "Session remains active after \(title)"
            )
        }

        closeSessionAndReturnToApps(in: app)
    }
}
