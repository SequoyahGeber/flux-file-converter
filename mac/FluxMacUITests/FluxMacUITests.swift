import XCTest
import SharedStrings
import SharedTestSupport

/// Flux's Mac UI tests (FX-A-14/B-20; PLAN §4.11 shared flows, D-086, D-105), on SharedKit's shared flows with fast
/// reuse (D-083): one launch, then an in-place reset between tests. They drive "Flux UITests.app"
/// (`scripts/mac-uitest.sh`), a sandboxed Debug build with its own bundle id, so `-resetData` never reaches the
/// installed Flux's settings, and Save All writes only into a folder inside that app's own container.
@MainActor
final class FluxMacUITests: XCTestCase {
    static let bundleID = "com.sequoyah.flux.mac.uitest"
    /// `.test-output/mac-uitests/Flux UITests.app` in this repository; `FLUX_MAC_UITEST_APP` overrides it.
    static var appURL: URL {
        if let path = ProcessInfo.processInfo.environment["FLUX_MAC_UITEST_APP"] { return URL(fileURLWithPath: path) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appending(path: ".test-output/mac-uitests/Flux UITests.app")
    }

    private var app: XCUIApplication!

    /// D-134: the app stays up between tests (D-083), and its in-place reset closes Settings, the shortcuts window and
    /// sheets. After the last test it quits, so nothing is left on the owner's screen; scripts/mac-uitest.sh also quits
    /// it on failure or timeout.
    nonisolated override class func tearDown() {
        MainActor.assumeIsolated { XCUIApplication(bundleIdentifier: bundleID).terminate() }
        super.tearDown()
    }

    private func start(_ flags: [String] = [], waitForPage: Bool = true) {
        continueAfterFailure = false
        app = XCUIApplication(url: Self.appURL)
        UITestAppReuse.launchOrReset(app, bundleID: Self.bundleID, flags: ["-uiTesting"] + flags)
        app.activate()  // a system panel from another app can hold the keyboard
        if waitForPage {
            XCTAssertTrue(SharedUIFlows.appears(element(in: page, startingWith: "Convert files"), within: 20),
                          "The converter page did not load")
        }
    }

    private var page: XCUIElement { app.webViews.firstMatch }
    private func menuItem(_ menu: String, _ title: String) -> XCUIElement { app.menuBars.menuBarItems[menu].menuItems[title] }
    /// Web buttons carry their text as `title`, and a web page's heading keeps its text in a child static text (the
    /// heading's own value is its level): look for any element whose label, title or value starts with `text`.
    private func element(in root: XCUIElement, startingWith text: String, type: XCUIElement.ElementType = .any) -> XCUIElement {
        root.descendants(matching: type).matching(NSPredicate(format: "label BEGINSWITH %@ OR title BEGINSWITH %@ OR value BEGINSWITH %@", text, text, text)).firstMatch
    }
    private func becomes(_ element: XCUIElement, _ format: String, within timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: format)
        return SharedUIFlows.waitUntil(timeout) { predicate.evaluate(with: element) }
    }

    func testHelpMenuHasTheStandardItems() {
        start()
        SharedUIFlows.assertHelpMenu(in: app, appName: "Flux", hasOnboarding: false)
    }

    func testKeyboardShortcutsListEveryMenuShortcut() {
        start()
        let help = app.menuBars.menuBarItems["Help"]
        let item = menuItem("Help", "Keyboard Shortcuts")
        help.click()
        // Three runs on 4 December showed the click land on Help with no menu opening: one more click if none opened.
        if !SharedUIFlows.appears(item, within: 3) { help.click() }
        XCTAssertTrue(SharedUIFlows.appears(item, within: SharedUIFlows.timeout), "The Help menu lists Keyboard Shortcuts")
        item.click()
        XCTAssertTrue(SharedUIFlows.appears(app.descendants(matching: .any)[SharedAccessibilityID.Shortcuts.window], within: SharedUIFlows.timeout))
        // Each row is one element labelled "<action>, <keys>" since SharedKit 0.4.4 (SK-B-10), not a text per key, in
        // a lazy grid: search for the action (the field is focused on open) to bring its row in, as Mac Control does.
        let search = app.descendants(matching: .any)[SharedAccessibilityID.Shortcuts.search]
        XCTAssertTrue(SharedUIFlows.appears(search, within: SharedUIFlows.timeout), "The shortcuts window has a search field")
        for (term, shortcut) in [("feedback", "⌥⌘/"), ("search formats", "⌘F"), ("search formats", "⌘K"), ("start", "⌘↩")] {
            search.click()
            search.typeKey("a", modifierFlags: .command)
            search.typeText(XCUIKeyboardKey.delete.rawValue + term)
            let row = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", shortcut, shortcut)).firstMatch
            XCTAssertTrue(SharedUIFlows.appears(row, within: SharedUIFlows.timeout), "The shortcuts window lists \(shortcut)")
        }
    }

    func testSettingsHasTheStandardSectionsAndVersion() {
        start()
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(SharedUIFlows.appears(element(in: app, startingWith: "Output folder"), within: SharedUIFlows.timeout), "Settings did not open on ⌘,")
        SharedUIFlows.assertSettingsSections(in: app, appSections: ["Output folder", "Appearance", "Diagnostics"])
        SharedUIFlows.assertAboutShowsVersion(in: app)
    }

    func testFeedbackFromTheHelpMenu() {
        start()
        SharedUIFlows.sendFeedback(in: app) { SharedUIFlows.openFeedbackFromHelpMenu(app) }
    }

    /// FX-B-12: with nothing queued, Start and Cancel are dimmed, so the shortcut can't silently do nothing.
    func testStartAndCancelAreDimmedWithNothingToDo() {
        start()
        let startItem = menuItem("File", "Start Conversion, Compression or Archive")
        XCTAssertTrue(becomes(startItem, "enabled == false"), "Start is dimmed with an empty queue")
        XCTAssertFalse(menuItem("File", "Cancel Batch").isEnabled, "Cancel is dimmed with no batch running")
        XCTAssertTrue(menuItem("Go", "All Formats").isEnabled, "Go items work while nothing runs")
    }

    /// FX-B-12: Edit ▸ Search Formats… (⌘F) opens All Formats.
    func testSearchFormatsShortcutOpensTheFormatList() {
        start()
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(SharedUIFlows.appears(page.textFields["Search formats"], within: SharedUIFlows.timeout),
                      "⌘F opens All Formats")
    }

    /// FX-B-12 and FX-B-11: the sample converts from ⌘↩, Start dims once nothing is left, and Save all saves the result
    /// into the test folder (the stand-in for a Settings folder) without a panel.
    func testConvertWithTheMenuThenSaveAll() {
        start(["-demo"])
        let startItem = menuItem("File", "Start Conversion, Compression or Archive")
        XCTAssertTrue(becomes(startItem, "enabled == true"), "Start is available with the sample queued")
        app.typeKey(.return, modifierFlags: .command)
        let saveAs = page.buttons["Save as…"].firstMatch
        XCTAssertTrue(SharedUIFlows.appears(saveAs, within: 60), "The sample converted")
        XCTAssertTrue(becomes(startItem, "enabled == false"), "Start dims once nothing is left to start")
        let saveAll = element(in: page, startingWith: "Save all", type: .button)
        XCTAssertTrue(SharedUIFlows.appears(saveAll, within: 10), "Save all is offered for the unsaved result")
        XCTAssertTrue([saveAll.label, saveAll.title].contains("Save all to “Flux UI test saves”"), "\(saveAll.title) \(saveAll.label)")
        saveAll.click()
        let toast = element(in: page, startingWith: "Saved 1 file to")
        XCTAssertTrue(SharedUIFlows.appears(toast, within: 20), "Save all reports what it saved")
        XCTAssertTrue(SharedUIFlows.appears(page.buttons["Show in Finder"].firstMatch, within: 10), "The result is marked saved")
        XCTAssertFalse(saveAll.exists, "Nothing is left to save")
        XCTAssertTrue(element(in: page, startingWith: "Share", type: .button).exists, "Each result has a Share button")
    }

    /// FX-B-22: when the page can't load, the alert keeps a way forward: feedback brings the alert back when the form
    /// closes, and Try again loads the page.
    func testLaunchFailureOffersFeedbackThenTryAgain() {
        start(["-simulateLaunchFailure"], waitForPage: false)
        let alert = app.dialogs.matching(NSPredicate(format: "label == 'Flux could not start' OR title == 'Flux could not start'")).firstMatch
        let tryAgain = app.buttons["Try again"].firstMatch
        XCTAssertTrue(SharedUIFlows.appears(tryAgain, within: 20), "The launch-failure alert appears: \(alert.debugDescription)")
        XCTAssertTrue(app.buttons["Quit Flux"].exists)
        app.buttons["Send Feedback…"].firstMatch.click()
        let close = app.descendants(matching: .any)[SharedAccessibilityID.Feedback.close]
        XCTAssertTrue(SharedUIFlows.appears(close, within: SharedUIFlows.timeout), "The feedback form opens")
        close.click()
        XCTAssertTrue(SharedUIFlows.appears(tryAgain, within: 10), "The alert comes back after the form closes")
        tryAgain.click()
        XCTAssertTrue(SharedUIFlows.appears(element(in: page, startingWith: "Convert files"), within: 20), "Try again loads the page")
    }
}
