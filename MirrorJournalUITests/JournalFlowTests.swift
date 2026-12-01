import XCTest

final class JournalFlowTests: XCTestCase {
    @MainActor func testSignedOutEntryHidesJournalAndOffersEmailSignIn() {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_SIGN_IN_PREVIEW"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.textFields["account-email"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Continue with email"].isEnabled)
        XCTAssertFalse(app.tabBars.buttons["Today’s Journal"].exists)
        XCTAssertFalse(app.staticTexts["Historical journal fixture: every saved section can be read."].exists)
        XCTAssertFalse(app.buttons["Start"].exists)
        XCTAssertTrue(app.textFields["account-code"].exists)
        let capture = XCTAttachment(screenshot: app.screenshot()); capture.name = "Customer sign-in"; capture.lifetime = .keepAlways; add(capture)
    }

    @MainActor private func launchAccountFlow(id: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = id
        app.launchEnvironment["JOURNAL_SIGN_IN_PREVIEW"] = "1"
        app.launchEnvironment["JOURNAL_SYNTHETIC_AUTH"] = "1"
        app.launch()
        return app
    }
    @MainActor private func focus(_ element: XCUIElement, in app: XCUIApplication) {
        element.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { element.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), app.debugDescription)
    }
    @MainActor private func signInSyntheticAccount(_ app: XCUIApplication) {
        continueAfterFailure = false
        let email = app.textFields["account-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 8))
        XCTAssertFalse(app.tabBars.buttons["Today’s Journal"].exists)
        focus(email, in: app)
        for character in "tester@example.invalid" { email.typeText(String(character)) }
        XCTAssertEqual(email.value as? String, "tester@example.invalid", app.debugDescription)
        app.buttons["Done"].tap()
        app.buttons["Continue with email"].tap()
        XCTAssertTrue(app.staticTexts["Check your email. Tap the link on this phone to continue."].waitForExistence(timeout: 5))
        let code = app.textFields["account-code"]; focus(code, in: app)
        for digit in "123456" { code.typeText(String(digit)) }
        XCTAssertEqual(code.value as? String, "123456", app.debugDescription)
        let before = XCTAttachment(screenshot: app.screenshot()); before.name = "Before code verification"; before.lifetime = .keepAlways; add(before)
        app.buttons["Done"].tap()
        reveal(app.buttons["Verify code"], in: app, upwards: true)
        app.buttons["Verify code"].tap()
        XCTAssertTrue(app.navigationBars["Journal setup"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.tabBars.buttons["Today’s Journal"].exists)
    }
    @MainActor func testFirstUseSignInDeclineReopenAndChangeChoiceInSettings() {
        let app = launchAccountFlow(id: UUID().uuidString)
        defer { app.terminate() }
        signInSyntheticAccount(app)
        reveal(app.buttons["keep-journal-local"], in: app, upwards: true)
        app.buttons["keep-journal-local"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 8))
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["account-email"].exists)
        app.buttons["Settings"].tap(); app.buttons["AI sharing"].tap()
        XCTAssertTrue(app.navigationBars["Journal setup"].waitForExistence(timeout: 5))
        // Closing immediately after a local choice may interrupt the remote stop acknowledgment.
        let retry = app.buttons["Retry stopping AI"]
        if retry.waitForExistence(timeout: 2) { reveal(retry, in: app, upwards: true); retry.tap() }
        XCTAssertTrue(app.buttons["allow-ai-sharing"].waitForExistence(timeout: 8), app.debugDescription)
        reveal(app.buttons["allow-ai-sharing"], in: app, upwards: true)
        XCTAssertTrue(app.buttons["allow-ai-sharing"].wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        app.buttons["allow-ai-sharing"].tap()
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 10), app.debugDescription)
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["account-email"].exists)
    }
    @MainActor func testFirstUseSignInAgreeAndRememberCombinedChoice() {
        let app = launchAccountFlow(id: UUID().uuidString)
        defer { app.terminate() }
        signInSyntheticAccount(app)
        reveal(app.buttons["allow-ai-sharing"], in: app, upwards: true)
        XCTAssertTrue(app.buttons["allow-ai-sharing"].wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        app.buttons["allow-ai-sharing"].tap()
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 10), app.debugDescription)
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["account-email"].exists)
    }

    @MainActor private func openMyUI(_ app: XCUIApplication) {
        let link = app.buttons["My UI"]
        for _ in 0..<3 {
            if link.exists { break }
            let gear = app.buttons["Settings"]
            XCTAssertTrue(gear.waitForExistence(timeout: 5))
            gear.tap()
            if link.waitForExistence(timeout: 4) { break }
        }
        link.tap()
        XCTAssertTrue(app.navigationBars["My UI"].waitForExistence(timeout: 5))
    }

    @MainActor func testPersonalizeTalkMic() {
        let app = launch()
        let mic = app.buttons["live-voice-toggle"]
        func editor() {
            openMyUI(app)
        }
        editor()
        app.textFields.firstMatch.tap()
        app.textFields.firstMatch.typeText("Make my mic green")
        app.buttons["Update my UI"].tap()
        XCTAssertEqual(mic.value as? String, "green")
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.lifetime = .keepAlways
        add(proof)
        app.buttons["Apply"].tap()
        editor()
        app.textFields.firstMatch.tap()
        app.textFields.firstMatch.typeText("Make my mic blue")
        app.buttons["Update my UI"].tap()
        app.buttons["Cancel"].tap()
        XCTAssertEqual(mic.value as? String, "green")
        app.terminate()
        app.launch()
        XCTAssertTrue(mic.waitForExistence(timeout: 8))
        XCTAssertEqual(mic.value as? String, "green")
        editor()
        let undo = app.buttons["Undo last change"]
        XCTAssertTrue(app.navigationBars["My UI"].waitForExistence(timeout: 5))
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5), "Undo must be saved before leaving the editor.")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertNotEqual(mic.value as? String, "green")
    }

    #if targetEnvironment(simulator)
    @MainActor private func launchMicFixture(_ fixture: String, journalOnly: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_SIGN_IN_PREVIEW"] = "1"
        app.launchEnvironment["JOURNAL_SYNTHETIC_AUTH"] = "1"
        app.launch()
        signInSyntheticAccount(app)
        reveal(app.buttons["allow-ai-sharing"], in: app, upwards: true)
        XCTAssertTrue(app.buttons["allow-ai-sharing"].wait(for: \.isEnabled, toEqual: true, timeout: 8))
        app.buttons["allow-ai-sharing"].tap()
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchEnvironment["JOURNAL_MIC_FAILURE_FIXTURE"] = fixture
        app.launch()
        XCTAssertTrue(app.buttons["live-voice-toggle"].waitForExistence(timeout: 10))
        if journalOnly {
            for request in ["Move the mic to Journal", "Hide Talk"] {
                if !app.buttons["Settings"].isHittable { app.tabBars.buttons["Let’s Talk"].tap() }
                openMyUI(app)
                app.textFields.firstMatch.tap()
                app.textFields.firstMatch.typeText(request)
                app.buttons["Update my UI"].tap()
                app.buttons["Apply"].tap()
            }
            XCTAssertTrue(app.navigationBars["Today’s Journal"].exists)
            XCTAssertFalse(app.tabBars.buttons["Let’s Talk"].exists)
        }
        return app
    }

    @MainActor private func checkFailedMicStart(in app: XCUIApplication) {
        let mic = app.buttons["live-voice-toggle"]
        XCTAssertEqual(mic.label, "Start conversation")
        mic.tap()
        XCTAssertTrue(app.staticTexts["The signed-in AI service is unavailable. Saved work is kept."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Retry saved conversation"].isHittable)
    }

    @MainActor func testJournalMicShowsStartFailureWithTalkHidden() {
        checkFailedMicStart(in: launchMicFixture("start", journalOnly: true))
    }

    @MainActor func testDefaultTalkMicShowsStartFailure() {
        checkFailedMicStart(in: launchMicFixture("start", journalOnly: false))
    }

    @MainActor func testJournalMicRetriesFailedTranscriptionWithTalkHidden() {
        let app = launchMicFixture("transcription", journalOnly: true)
        XCTAssertTrue(app.staticTexts["Transcription paused. Your recording is kept."].isHittable)
        let retry = app.buttons["Retry offline transcription"]
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
        let journal = app.staticTexts["read-journal-" + dateKey(.now)]
        XCTAssertTrue(journal.label.contains("Synthetic microphone retry succeeded."))
    }

    #endif

    @MainActor func testMovedControlsAndHiddenTabsRecovery() {
        let app = launch()
        #if targetEnvironment(simulator)
        app.terminate()
        app.resetAuthorizationStatus(for: .microphone)
        app.launch()
        #endif
        func request(_ command: String) {
            if !app.buttons["Settings"].isHittable { app.tabBars.buttons["Let’s Talk"].tap() }
            openMyUI(app)
            app.textFields.firstMatch.tap()
            app.textFields.firstMatch.typeText(command)
            app.buttons["Update my UI"].tap()
            app.buttons["Apply"].tap()
        }
        request("Move the mic to Journal")
        XCTAssertTrue(app.navigationBars["Today’s Journal"].exists)
        XCTAssertTrue(app.buttons["live-voice-toggle"].exists)
        #if targetEnvironment(simulator)
        app.buttons["live-voice-toggle"].tap()
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        prompt.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch.tap()
        #endif
        app.tabBars.buttons["Let’s Talk"].tap()
        XCTAssertFalse(app.buttons["live-voice-toggle"].exists)
        request("Put the calendar in Let’s Talk")
        XCTAssertTrue(app.buttons["Previous month"].exists)
        request("Hide Journal")
        request("Hide Talk")
        XCTAssertTrue(app.staticTexts["Both tabs are hidden"].exists)
        app.buttons["Settings"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
        XCTAssertTrue(app.buttons["AI sharing"].exists)
        app.buttons["My UI"].tap()
        app.buttons["Layout options"].tap()
        app.buttons["Reset to original layout"].tap()
        app.buttons["Apply"].tap()
        XCTAssertTrue(app.buttons["live-voice-toggle"].exists)
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].exists)
    }

    @MainActor func testMoveRenameAndStyleInOneRequest() {
        let app = launch()
        openMyUI(app)
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText("Move For Tomorrow to the first tab, rename it to Next Steps, then make my mic green")
        app.buttons["Update my UI"].tap()
        XCTAssertTrue(app.staticTexts["Next Steps"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.buttons["live-voice-toggle"].value as? String, "green")
        app.buttons["Apply"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Next Steps"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.buttons["live-voice-toggle"].value as? String, "green")
    }

    @MainActor func testTomorrowMovesIntoTalkAfterPreviewAndReopen() {
        let app = launch()
        func requestMove(enterText: Bool) {
            openMyUI(app)
            let field = app.textFields.firstMatch
            if enterText {
                field.tap()
                field.typeText("move the for tommorow to first tab")
            }
            app.buttons["Update my UI"].tap()
        }
        requestMove(enterText: true)
        XCTAssertTrue(app.tabBars.buttons["Let’s Talk"].isSelected)
        XCTAssertTrue(app.staticTexts["Tomorrow"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["Tomorrow"].exists)
        requestMove(enterText: false)
        app.buttons["Apply"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Tomorrow"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["live-voice-toggle"].exists)
    }

    @MainActor func testHiddenReflectionCardRetainsItsSavedText() {
        let app = launch(journal: true)
        let day = dateKey(Calendar.current.date(byAdding: .day, value: -3, to: .now)!)
        let card = app.staticTexts["read-things i did right-" + day]
        func edit(_ command: String) {
            app.tabBars.buttons["Let’s Talk"].tap()
            openMyUI(app)
            app.textFields.firstMatch.tap()
            app.textFields.firstMatch.typeText(command)
            app.buttons["Update my UI"].tap()
            app.buttons["Apply"].tap()
        }
        if !app.tabBars.buttons["Today’s Journal"].isSelected { app.tabBars.buttons["Today’s Journal"].tap() }
        app.buttons["day-" + day].tap()
        XCTAssertEqual(card.label, "Historical success fixture")
        edit("Hide Things I did right")
        XCTAssertFalse(card.exists)
        edit("Add Things I did right")
        XCTAssertEqual(card.label, "Historical success fixture")
    }

    @MainActor func testMovedReflectionCardRetainsItsSavedText() {
        let app = launch(journal: true)
        let day = dateKey(Calendar.current.date(byAdding: .day, value: -3, to: .now)!)
        let card = app.staticTexts["read-things i did right-" + day]
        func edit(_ command: String) {
            app.tabBars.buttons["Let’s Talk"].tap()
            openMyUI(app)
            app.textFields.firstMatch.tap()
            app.textFields.firstMatch.typeText(command)
            app.buttons["Update my UI"].tap()
            app.buttons["Apply"].tap()
        }
        if !app.tabBars.buttons["Today’s Journal"].isSelected { app.tabBars.buttons["Today’s Journal"].tap() }
        app.buttons["day-" + day].tap()
        XCTAssertEqual(card.label, "Historical success fixture")
        edit("Put my Things I did right card on the first tab")
        XCTAssertTrue(app.tabBars.buttons["Let’s Talk"].isSelected)
        XCTAssertEqual(card.label, "Historical success fixture")
        edit("Move Things I did right to Journal")
        XCTAssertEqual(card.label, "Historical success fixture")
    }

    @MainActor func testWakeUpSetupAppearsInSettings() {
        let app = launch()
        defer { app.terminate() }
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
        let capture = XCTAttachment(screenshot: app.screenshot()); capture.name = "Account settings navigation"; capture.lifetime = .keepAlways; add(capture)
        XCTAssertTrue(app.buttons["Enable time confirmations"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Supabase"].exists)
    }

    @MainActor func testSleepWakeSettingsShowsDefaultWindowsAndRemembersSave() {
        let app = launchAccountFlow(id: UUID().uuidString)
        defer { app.terminate() }
        signInSyntheticAccount(app)
        reveal(app.buttons["keep-journal-local"], in: app, upwards: true)
        app.buttons["keep-journal-local"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
        XCTAssertTrue(app.tabBars.buttons["Today’s Journal"].waitForExistence(timeout: 8))
        app.buttons["Settings"].tap()
        app.buttons["Sleep and wake times"].tap()
        XCTAssertTrue(app.navigationBars["Sleep and wake times"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["sleep-window-summary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["wake-window-summary"].exists)
        app.buttons["Use defaults"].tap()
        let sleep = app.staticTexts["sleep-window-summary"].label
        let wake = app.staticTexts["wake-window-summary"].label
        XCTAssertTrue(sleep.contains("8:00")); XCTAssertTrue(sleep.contains("3:00"))
        app.buttons["Save"].tap()
        XCTAssertEqual(app.staticTexts["sleep-wake-save-status"].label, "Saved")
        app.terminate(); app.launch()
        app.buttons["Settings"].tap(); app.buttons["Sleep and wake times"].tap()
        XCTAssertEqual(app.staticTexts["sleep-window-summary"].label, sleep)
        XCTAssertEqual(app.staticTexts["wake-window-summary"].label, wake)
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = "Sleep and wake ranges"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor func testTalkRequiresExplicitAIChoiceAndNotNowKeepsJournalUsable() {
        let app = launch()
        app.buttons["Enable AI conversations"].tap()
        XCTAssertTrue(app.navigationBars["Journal setup"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Sign in"].exists)
        XCTAssertFalse(app.buttons["allow-ai-sharing"].exists)
        let proof = XCTAttachment(screenshot: app.screenshot()); proof.lifetime = .keepAlways; add(proof)
        reveal(app.buttons["Not now"], in: app, upwards: true)
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.buttons["live-voice-toggle"].exists)
        XCTAssertFalse(app.staticTexts["Connecting…"].exists)
        app.buttons["Today’s Journal"].tap()
        XCTAssertTrue(app.navigationBars["Today’s Journal"].exists)
        app.terminate()
        #if targetEnvironment(simulator)
        app.resetAuthorizationStatus(for: .microphone)
        #endif
        app.launch()
        XCTAssertTrue(app.buttons["live-voice-toggle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["live-voice-toggle"].label, "Record on this phone")
        XCTAssertFalse(app.buttons["allow-ai-sharing"].exists)
        #if targetEnvironment(simulator)
        defer { app.terminate() }
        app.buttons["live-voice-toggle"].tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let microphone = system.alerts.containing(NSPredicate(format: "label CONTAINS[c] %@", "microphone")).firstMatch
        guard microphone.waitForExistence(timeout: 8) else {
            XCTFail("Expected the system microphone permission request after selecting local recording.")
            return
        }
        let deny = microphone.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch
        deny.tap()
        XCTAssertTrue(app.staticTexts["Allow microphone access in Settings to record."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["allow-ai-sharing"].exists)
        #endif
    }
    @MainActor func testUnifiedSetupRequiresAccountAndRemainsAvailableAfterRelaunch() {
        let app = launch()
        app.buttons["Settings"].tap(); app.buttons["AI sharing"].tap()
        XCTAssertTrue(app.navigationBars["Journal setup"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["allow-ai-sharing"].exists)
        let signIn = app.buttons["Sign in"]
        reveal(signIn,in:app,upwards:true); signIn.tap()
        XCTAssertTrue(app.navigationBars["Supabase"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["Continue with email"].exists)
        app.terminate(); app.launch()
        // Signed-out accounts no longer have the old device-only AI approval shortcut.
        XCTAssertFalse(app.buttons["Enable AI conversations"].exists)
        app.buttons["Settings"].tap(); app.buttons["AI sharing"].tap()
        XCTAssertTrue(app.navigationBars["Journal setup"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["stop-ai-sharing"].exists)
        app.terminate()
    }
    @MainActor func testServerScheduleRoutesToSingleSetupWithoutSecondConsentAlert() {
        let app = launch()
        defer { app.terminate() }
        app.buttons["Settings"].tap(); app.buttons["AI usage"].tap()
        XCTAssertTrue(app.navigationBars["AI usage"].waitForExistence(timeout:5))
        let setup = app.buttons["Finish journal setup"]
        reveal(setup,in:app,upwards:true); setup.tap()
        XCTAssertTrue(app.navigationBars["Journal setup"].waitForExistence(timeout:5))
        XCTAssertFalse(app.alerts["Allow scheduled OpenAI sharing?"].exists)
        XCTAssertTrue(app.buttons["Sign in"].exists)
    }

    @MainActor
    func testTypedYesterdayWaitsForAccountAndUnratedControlDisappearsAfterSave() {
        let app=XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"]=UUID().uuidString
        app.launchEnvironment["JOURNAL_TYPED_ORGANIZATION_PREVIEW"]="1"
        app.launchEnvironment["MIRROR_INITIAL_TAB"]="journal"
        app.launch()
        let yesterday=dateKey(Calendar.current.date(byAdding:.day,value:-1,to:.now)!)
        let calendarDay=app.buttons["day-"+yesterday]
        XCTAssertTrue(calendarDay.waitForExistence(timeout:10));calendarDay.tap()
        let rating=app.buttons["yesterday-rating-4"]
        XCTAssertTrue(rating.waitForExistence(timeout:5))
        let plus=app.buttons["add-to-journal"];reveal(plus,in:app,upwards:true);plus.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
        let editor=app.textViews["journal-addition-text"]
        XCTAssertTrue(editor.waitForExistence(timeout:5));editor.tap();editor.typeText("My exact synthetic typed journal.")
        app.buttons["save-journal-addition"].tap()
        XCTAssertTrue(app.staticTexts["Text saved · allow OpenAI sharing in Settings to organize"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["read-journal-"+yesterday].label.contains("My exact synthetic typed journal."))
        // Saving a journal can select its date asynchronously. Wait for that handoff before Settings.
        for _ in 0..<3 {
            app.tabBars.buttons["Let’s Talk"].tap()
            if app.buttons["Settings"].waitForExistence(timeout:2) { break }
        }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:5))
        app.buttons["Settings"].tap(); app.buttons["AI sharing"].tap()
        XCTAssertTrue(app.navigationBars["Journal setup"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["Sign in"].exists)
        XCTAssertFalse(app.buttons["allow-ai-sharing"].exists)
        app.buttons["Today’s Journal"].tap()
        XCTAssertTrue(app.staticTexts["read-journal-"+yesterday].label.contains("My exact synthetic typed journal."))
        reveal(rating,in:app,upwards:false);rating.tap()
        let gone=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:rating)
        XCTAssertEqual(XCTWaiter.wait(for:[gone],timeout:5),.completed)
        app.terminate();app.launch()
        XCTAssertTrue(calendarDay.waitForExistence(timeout:10));calendarDay.tap()
        XCTAssertFalse(app.buttons["yesterday-rating-4"].exists)
        let screenshot=XCTAttachment(screenshot:app.screenshot());screenshot.name="Typed yesterday organized and rated";screenshot.lifetime = .keepAlways;add(screenshot)
    }

    @MainActor
    func testHomeRatingSavesWithoutPopupAndRemainsPendingWithoutCloud() {
        let app = launch()
        let rating = app.buttons["home-rating-4"]
        XCTAssertTrue(rating.waitForExistence(timeout: 10))
        rating.tap()
        XCTAssertEqual(rating.value as? String, "Selected, waiting to save online")
        XCTAssertTrue(app.staticTexts["Saved on phone · cloud backup unavailable"].exists)
        XCTAssertEqual(app.alerts.count, 0)
        XCTAssertEqual(app.sheets.count, 0)
        app.terminate()
        app.launch()
        XCTAssertTrue(rating.waitForExistence(timeout: 10))
        XCTAssertEqual(rating.value as? String, "Selected, waiting to save online")
        XCTAssertTrue(app.staticTexts["Saved on phone · cloud backup unavailable"].exists)
        app.buttons["home-rating-5"].tap()
        XCTAssertEqual(app.buttons["home-rating-5"].value as? String, "Selected, waiting to save online")
    }

    /// Read-only physical owner check; never changes canary or backup controls.
    @MainActor
    func testPhysicalOwnerReadbackWithoutActivation() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Physical acceptance is never run against Simulator fixtures.")
        #else
        guard ProcessInfo.processInfo.environment["JOURNAL_DEVICE_ACCEPTANCE"] == "1" else {
            throw XCTSkip("Requires an explicitly authorized physical-device acceptance run.")
        }
        let app=XCUIApplication();app.activate()
        let start=app.buttons["live-voice-toggle"]
        guard start.waitForExistence(timeout:10),start.label == "Start conversation",start.isEnabled else {
            XCTFail("Talk/processing is not idle; leaving the app running.");return
        }
        app.launchEnvironment=["JOURNAL_DAY_MEMORY_PROBE":dateKey(.now)]
        app.terminate();app.launch()
        guard start.waitForExistence(timeout:20),start.label == "Start conversation",start.isEnabled else {
            XCTFail("Startup has not settled; leaving the app running.");return
        }
        app.buttons["Settings"].tap();app.buttons["Supabase"].tap()
        XCTAssertTrue(app.buttons["Sign out"].waitForExistence(timeout:15))
        XCTAssertTrue(app.buttons["Pause Supabase backup"].exists)
        let capture=app.staticTexts["session-capture-description"],pause=app.switches["turn-uploads-paused"]
        reveal(capture,in:app,upwards:true);XCTAssertTrue(capture.exists)
        reveal(pause,in:app,upwards:true);XCTAssertEqual(pause.value as? String,"1")
        #endif
    }

    @MainActor
    func testPausedCheckpointRemainsVisibleAcrossRelaunch() {
        let app=XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"]=UUID().uuidString
        app.launchEnvironment["JOURNAL_CANARY_PAUSED_PREVIEW"]="1"
        app.launch()
        app.buttons["Settings"].tap();app.buttons["Supabase"].tap()
        let capture=app.staticTexts["session-capture-description"], paused=app.switches["turn-uploads-paused"]
        reveal(capture,in:app,upwards:true);XCTAssertTrue(capture.exists)
        reveal(paused,in:app,upwards:true);XCTAssertEqual(paused.value as? String,"1")
        let source=app.staticTexts["turn-pending-summary"]
        reveal(source,in:app,upwards:true);XCTAssertTrue(source.label.contains("1 session checkpoint(s) waiting"));XCTAssertTrue(source.label.contains("1 local recovery caption(s), not cloud rows"))
        let image=XCTAttachment(screenshot:app.screenshot());image.name="Retained paused session (synthetic)";image.lifetime = .keepAlways;add(image)
        app.terminate()
        // Do not recreate the pending-source fixture after killing the app process.
        app.launchEnvironment.removeValue(forKey: "JOURNAL_CANARY_PAUSED_PREVIEW")
        app.launch()
        app.buttons["Settings"].tap();app.buttons["Supabase"].tap()
        reveal(capture,in:app,upwards:true);XCTAssertTrue(capture.exists)
        reveal(paused,in:app,upwards:true);XCTAssertEqual(paused.value as? String,"1")
        reveal(source,in:app,upwards:true);XCTAssertTrue(source.label.contains("1 session checkpoint(s) waiting"));XCTAssertTrue(source.label.contains("1 local recovery caption(s), not cloud rows"))
    }

    @MainActor
    func testPersonalProfileShowsPartialScanAndAdvancesWithoutClaimingDayComplete() {
        let app=XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"]=UUID().uuidString
        app.launchEnvironment["JOURNAL_PROFILE_PARTIAL_PREVIEW"]="1"
        app.launch()
        app.buttons["Settings"].tap(); app.buttons["Personal profile"].tap()
        let progress=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Partial scan of ")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout:5))
        let before=progress.label
        let button=app.buttons["Check next completed day"]
        reveal(button,in:app,upwards:true); button.tap()
        XCTAssertTrue(progress.exists)
        XCTAssertNotEqual(progress.label,before)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","0 day snapshots fully scanned.")).firstMatch.exists)
        let image=XCTAttachment(screenshot:app.screenshot()); image.name="Partial profile scan (synthetic Simulator)"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor
    func testPersonalProfileShowsSevenHeldScansWithoutBlockingRecentProgress() {
        let app=XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"]=UUID().uuidString
        app.launchEnvironment["JOURNAL_PROFILE_PARTIAL_PREVIEW"]="1"
        app.launchEnvironment["JOURNAL_PROFILE_HELD_PREVIEW"]="1"
        app.launch()
        app.buttons["Settings"].tap(); app.buttons["Personal profile"].tap()
        let held=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Last checked: 7 unfinished scan(s) held")).firstMatch
        XCTAssertTrue(held.waitForExistence(timeout:5))
        let progress=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Partial scan of ")).firstMatch
        XCTAssertTrue(progress.exists)
        let before=progress.label
        let button=app.buttons["Check next completed day"]
        reveal(button,in:app,upwards:true); button.tap()
        XCTAssertNotEqual(progress.label,before)
        XCTAssertTrue(held.exists)
        reveal(held,in:app,upwards:false)
        let image=XCTAttachment(screenshot:app.screenshot()); image.name="Held scans and healthy progress (synthetic Simulator)"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor
    func testPersonalProfileAutomaticControlAndAcceptedItemsRemainSeparate() {
        let app=launch(); app.buttons["Settings"].tap(); app.buttons["Personal profile"].tap()
        XCTAssertTrue(app.navigationBars["Personal profile"].waitForExistence(timeout:5))
        let automatic=app.switches["profile-automatic-context"]
        XCTAssertTrue(automatic.waitForExistence(timeout:5)); XCTAssertEqual(automatic.value as? String,"1")
        automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(NSPredicate(format:"value == %@","0").evaluate(with:automatic))
        let controls=XCTAttachment(screenshot:app.screenshot()); controls.name="Automatic context disabled (synthetic Simulator)"; controls.lifetime = .keepAlways; add(controls)
        let toggle=app.switches["profile-use-in-talk"]
        reveal(toggle,in:app,upwards:true)
        XCTAssertTrue(toggle.waitForExistence(timeout:5)); XCTAssertEqual(toggle.value as? String,"0")
        reveal(app.buttons["Check next completed day"],in:app,upwards:true)
        XCTAssertTrue(app.buttons["Check next completed day"].exists)
        XCTAssertEqual(app.sheets.count,0)
        let image=XCTAttachment(screenshot:app.screenshot()); image.name="Personal profile review (synthetic Simulator)"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor
    func testAIUsageSettingsShowsReportedTotalsAndRefreshWithoutRequestingAI() {
        let app = launch()
        app.buttons["Settings"].tap()
        app.buttons["AI usage"].tap()
        XCTAssertTrue(app.navigationBars["AI usage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["hwmt-server-time"].firstMatch.waitForExistence(timeout: 5))
        func scrollUntilVisible(_ element: XCUIElement) {
            for _ in 0..<10 where !element.exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
            }
        }
        scrollUntilVisible(app.buttons["save-hwmt-server-schedule"])
        XCTAssertTrue(app.buttons["save-hwmt-server-schedule"].exists)
        scrollUntilVisible(app.staticTexts["usage-attempt-count"])
        XCTAssertTrue(app.staticTexts["Reported voice minutes"].waitForExistence(timeout: 5))
        let attempts = app.staticTexts["usage-attempt-count"]
        XCTAssertTrue(attempts.exists); XCTAssertEqual(attempts.label, "Attempts, 0")
        XCTAssertTrue(app.staticTexts["Reported input tokens"].exists)
        XCTAssertTrue(app.staticTexts["Reported output tokens"].exists)
        app.buttons["Refresh"].tap()
        XCTAssertTrue(app.staticTexts["Reported voice minutes"].exists)
        XCTAssertEqual(attempts.label, "Attempts, 0")
        XCTAssertEqual(app.sheets.count, 0)
        let image = XCTAttachment(screenshot: app.screenshot())
        scrollUntilVisible(app.staticTexts["Incomplete usage"])
        XCTAssertTrue(app.staticTexts["Incomplete usage"].exists)
        image.name = "AI usage summary (synthetic Simulator)"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor
    func testFullTranscriptRecoveryShowsAppendStatusWithoutMismatchChoice() {
        let app=XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"]=UUID().uuidString
        app.launchEnvironment["JOURNAL_FULL_TRANSCRIPT_RECOVERY_PREVIEW"]="1"
        app.launch()
        let recovery=app.buttons["Saved audio recovery"]
        XCTAssertTrue(recovery.waitForExistence(timeout:5));recovery.tap()
        XCTAssertTrue(app.staticTexts["Recovered text appended once · waiting for organization"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Keep existing text"].exists)
        XCTAssertFalse(app.buttons["Use recovered text as my words for this journal"].exists)
        XCTAssertTrue(app.buttons["Retry saved conversation"].exists)
        let image=XCTAttachment(screenshot:app.screenshot());image.name="Full transcript recovery (synthetic)";image.lifetime = .keepAlways;add(image)
    }

    @MainActor
    func testPendingRecoveryChoiceShowsHoldAndTheActualExistingText() {
        let app=XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"]=UUID().uuidString
        app.launchEnvironment["JOURNAL_RECOVERY_CHOICE_PREVIEW"]="1"
        app.launch()
        let recovery=app.buttons["Saved audio recovery"]
        XCTAssertTrue(recovery.waitForExistence(timeout:5)); recovery.tap()
        XCTAssertTrue(app.staticTexts["Source choice not finished · review and retry"].waitForExistence(timeout:5))
        let existing=app.buttons["Text that Keep existing will retain"]
        XCTAssertTrue(existing.exists); existing.tap()
        XCTAssertTrue(app.staticTexts["Original saved caption."].waitForExistence(timeout:5))
        let image=XCTAttachment(screenshot:app.screenshot()); image.name="Pending recovery choice (synthetic Simulator)"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor
    func testBackupCoverageExplainsLocalOnlyStateAndInactiveTranscriptCleanup() {
        let app=launch(); app.buttons["Settings"].tap(); app.buttons["Supabase"].tap()
        let audio=app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","30-day cleanup is not active")).firstMatch
        reveal(audio,in:app,upwards:true)
        XCTAssertTrue(audio.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","unfinished organization checkpoints")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","pending caption retry storage")).firstMatch.exists)
        app.swipeUp()
        let image=XCTAttachment(screenshot:app.screenshot()); image.name="Backup coverage (synthetic Simulator)"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor
    func testSupabaseSettingsRequiresSignInBeforeImport() {
        let app = launch()
        app.buttons["Settings"].tap()
        app.buttons["Supabase"].tap()
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["Continue with email"].exists)
        XCTAssertFalse(app.buttons["Review records to back up"].exists)
        XCTAssertFalse(app.buttons["Approve upload and enable backup"].exists)
        XCTAssertEqual(app.sheets.count,0)
        let image=XCTAttachment(screenshot:app.screenshot())
        image.name="Supabase owner sign-in"; image.lifetime = .keepAlways; add(image)
    }

    @MainActor
    func testStaleReflectionRefreshIsInlineAndOnlyInsideDisclosure() {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_STALE_REFLECTION_PREVIEW"] = "1"
        app.launchEnvironment["MIRROR_INITIAL_TAB"] = "journal"
        app.launch()
        let oldDate = Calendar.current.date(byAdding: .day, value: -3, to: .now)!
        let row = app.buttons["history-\(dateKey(oldDate))"]
        reveal(row, in: app, upwards: true)
        row.tap()
        let reflection = app.buttons["Reflection"]
        reveal(reflection, in: app, upwards: true)
        XCTAssertFalse(app.buttons["refresh-reflection"].isHittable)
        reflection.tap()
        let refresh = app.buttons["refresh-reflection"]
        reveal(refresh, in: app, upwards: true)
        XCTAssertTrue(refresh.label.contains("OpenAI"))
        XCTAssertEqual(app.sheets.count, 0)
        // Do not tap: this check verifies reachability without a paid request.
    }

    @MainActor
    func testLiveActivityPanelAppearsAndEndDismissesIt() {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_LOCK_SCREEN_PREVIEW"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["live-voice-toggle"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let top = system.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.01))
        let bottom = system.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.8))
        top.press(forDuration: 0.1, thenDragTo: bottom)
        let end = system.buttons["End journal conversation"]
        XCTAssertTrue(end.waitForExistence(timeout: 15), "The actual Live Activity must be visible in the system panel.")
        let allow = system.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let picture = XCTAttachment(screenshot: system.screenshot())
        picture.name = "SELF TALK Lock Screen panel"
        picture.lifetime = .keepAlways
        add(picture)
        end.tap()
        let removed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: end)
        wait(for: [removed], timeout: 15)
        app.activate()
        XCTAssertTrue(app.staticTexts["lock-screen-end-received"].waitForExistence(timeout: 5),
                      "End must reach the app's live-session handler, not only dismiss a stale card.")
    }

    @MainActor
    func testVoiceHomeKeepsTranscriptPrivateAndSettingsPushNormally() {
        let app = launch()
        let start = app.buttons["live-voice-toggle"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertEqual(start.frame.width, start.frame.height, accuracy: 1)
        XCTAssertEqual(start.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertEqual(app.textViews.count, 0)
        XCTAssertEqual(app.sheets.count, 0)
        app.buttons["Settings"].tap()
        app.buttons["OpenAI key"].tap()
        XCTAssertTrue(app.secureTextFields["Paste key"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.sheets.count, 0)
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(start.exists)
        app.buttons["Today’s Journal"].tap()
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["talk-about-day"].exists)
        XCTAssertEqual(app.textViews.count, 0)
    }

    @MainActor
    func testHistorySelectionUsesPinnedDayWhenSourceMidnightIsInAnotherTimeZone() {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_PINNED_DAY_PREVIEW"] = "1"
        app.launchEnvironment["MIRROR_INITIAL_TAB"] = "journal"
        app.launch()
        let key = dateKey(Calendar.current.date(byAdding: .day, value: -3, to: .now)!)
        let row = app.buttons["history-\(key)"]
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 10))
        reveal(row, in: app, upwards: true) // Lazy history rows are created only after scrolling.
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let words = app.staticTexts["read-journal-\(key)"]
        XCTAssertTrue(words.waitForExistence(timeout: 10))
        XCTAssertEqual(words.label, "Historical journal fixture: every saved section can be read.")
        XCTAssertFalse(app.buttons["manual-input"].exists)
        XCTAssertEqual(app.sheets.count, 0)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Pinned journal day after timezone restore"; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor
    func testManualAdditionAndOneTimeClockSave() {
        let app = launch(journal: true)
        let wake = app.buttons["Wake time"]
        reveal(wake, in: app, upwards: true)
        wake.tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(wake.exists)
        wake.tap()
        app.buttons["save-time"].tap()
        XCTAssertTrue(wake.exists)
        XCTAssertTrue(app.descendants(matching: .any)["action-toast"].waitForExistence(timeout: 3))
        wake.tap()
        let hour = app.pickerWheels.element(boundBy: 0)
        XCTAssertTrue(hour.waitForExistence(timeout: 3))
        let original = hour.value as? String
        hour.adjust(toPickerWheelValue: original == "8" ? "9" : "8")
        app.buttons["save-time"].tap()
        wake.tap()
        XCTAssertTrue(app.descendants(matching: .any)["action-toast"].label.contains("already been corrected once"))
        XCTAssertFalse(app.buttons["save-time"].exists)
        let plus = app.buttons["add-to-journal"]
        reveal(plus, in: app, upwards: true)
        plus.tap()
        let editor = app.textViews["journal-addition-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText("Typed exactly: a quiet afternoon.")
        app.buttons["save-journal-addition"].tap()
        XCTAssertTrue(app.staticTexts["read-journal-\(dateKey(.now))"].label.contains("Typed exactly: a quiet afternoon."))
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["add-to-journal"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Wake time"].exists)
    }

    @MainActor
    func testJournalRatingHistoryAndCloudSettingsStayAvailable() {
        let app = launch(journal: true)
        let today = app.buttons["day-\(dateKey(.now))"]
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["inline-rating"].exists)
        reveal(app.buttons["manual-input"], in: app, upwards: true)
        app.buttons["manual-input"].tap()
        let rating = app.buttons["inline-rating"]
        reveal(rating, in: app, upwards: false)
        rating.tap()
        app.segmentedControls["rating-picker"].buttons["4"].tap()
        reveal(today, in: app, upwards: false)
        XCTAssertTrue(today.label.contains("rating 4"))
        today.tap()
        XCTAssertFalse(rating.exists)
        XCTAssertEqual(app.sheets.count, 0)
        let oldDate = Calendar.current.date(byAdding: .day, value: -3, to: .now)!
        let row = app.buttons["history-\(dateKey(oldDate))"]
        reveal(row, in: app, upwards: true)
        row.tap()
        XCTAssertTrue(app.buttons["Today"].isHittable, "Selecting history must return to the inline reader.")
        let words = app.staticTexts["read-journal-\(dateKey(oldDate))"]
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        XCTAssertEqual(words.label, "Historical journal fixture: every saved section can be read.")
        if !words.frame.intersects(app.frame) { app.swipeUp() }
        XCTAssertTrue(
            words.frame.intersects(app.frame),
            "The selected journal must be visible, independently of the table preview.")
        XCTAssertEqual(app.textViews.count, 0)
        XCTAssertEqual(app.textFields.count, 0)
        XCTAssertEqual(app.sheets.count, 0)
        app.buttons["Let’s Talk"].tap()
        app.buttons["Settings"].tap()
        XCTAssertFalse(app.buttons["Google Sheets"].exists)
        XCTAssertTrue(app.buttons["Supabase"].exists)
    }

    @MainActor
    private func launch(journal: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_SIGN_IN_PREVIEW"] = "0"
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        if journal { app.launchEnvironment["MIRROR_INITIAL_TAB"] = "journal" }
        app.launch()
        return app
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, upwards: Bool) {
        for _ in 0..<6 {
            if element.isHittable && (!upwards || element.frame.maxY < app.frame.maxY - 100) { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: upwards ? 0.75 : 0.3))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: upwards ? 0.3 : 0.75))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    private func dateKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
