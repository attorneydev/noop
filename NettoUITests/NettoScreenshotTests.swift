// QA screenshots of the installed app with its pre-seeded data container (never resets/uninstalls).
//
// Env vars reach the test as TEST_RUNNER_<NAME> on the xcodebuild command line (the prefix is stripped):
//   TEST_RUNNER_NETTO_DAY=2026-12-12 TEST_RUNNER_NETTO_WORKOUT_START=1796403651 \
//   xcodebuild test -project Strand.xcodeproj -scheme NettoUITests -destination "id=<sim>" \
//     -derivedDataPath "$DD" -resultBundlePath /tmp/netto-qa.xcresult CODE_SIGNING_ALLOWED=NO
// Export the attachments:
//   xcrun xcresulttool export attachments --path /tmp/netto-qa.xcresult --output-path /tmp/netto-qa-shots
// Add `-only-testing:NettoUITests/NettoScreenshotTests/testWorkoutDetail` to run a single test.

import XCTest

final class NettoScreenshotTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = true
    }

    /// Taps "Allow" on a SpringBoard permission alert, and on an in-app alert if one is up.
    private func dismissAlerts(_ app: XCUIApplication) {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let inApp = app.alerts.buttons.firstMatch
        if inApp.exists { inApp.tap() }
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func launch(_ args: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        dismissAlerts(app)
        Thread.sleep(forTimeInterval: Double(ProcessInfo.processInfo.environment["NETTO_SETTLE"] ?? "") ?? 4) // let async data load settle (Debug builds are slow)
        return app
    }

    func testTodayDay() {
        let day = env["NETTO_DAY"] ?? "2026-12-12"
        let app = launch(["-nettoDay", day])
        shot("today-1")
        for i in 2...3 {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 1)
            shot("today-\(i)")
        }
    }

    func testWorkoutDetail() {
        let day = env["NETTO_DAY"] ?? "2026-12-04"
        let start = env["NETTO_WORKOUT_START"] ?? "1796403651"
        let app = launch(["-nettoDay", day, "-nettoOpenWorkoutStart", start])
        _ = app.scrollViews.firstMatch.waitForExistence(timeout: 8)
        shot("detail-1")
        // Scrub first, while the chart is still near the top of the sheet.
        let chart = app.otherElements.matching(NSPredicate(format: "label CONTAINS[c] 'heart rate'")).firstMatch
        let target = chart.exists ? chart : app
        let point = chart.exists ? target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                                 : app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        point.press(forDuration: 1.0)
        shot("detail-scrub")
        for i in 2...6 {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 1)
            shot("detail-\(i)")
        }
    }

    /// Pull-to-refresh on Today: drag down from the top, then capture the status line as it runs and after.
    func testPullRefresh() {
        let app = launch()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)),
                    withVelocity: .slow, thenHoldForDuration: 0.5)
        shot("pull-1")
        Thread.sleep(forTimeInterval: 3)
        shot("pull-2")
        Thread.sleep(forTimeInterval: 40)
        shot("pull-3")
    }

    func testScreens() {
        let app = launch()
        shot("launch")
        for name in ["Today", "Trends", "Sleep", "Coach", "More"] {
            let item = app.tabBars.buttons[name]
            if item.exists {
                item.tap()
                Thread.sleep(forTimeInterval: 2)
                shot("tab-\(name)")
            }
        }
    }

    /// Energy screen: Weeks stepped back to 9-15 Nov, then Months on November.
    func testEnergyWeek() {
        let app = launch()
        shot("energy-0-today")
        let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'energy' OR label CONTAINS[c] 'net'")).firstMatch
        if !tile.waitForExistence(timeout: 5) { app.swipeUp(); shot("energy-0b-today") }
        if tile.exists { tile.tap() }
        Thread.sleep(forTimeInterval: 4)
        shot("energy-1-current-week")
        let prev = app.buttons["Previous period"]
        for _ in 0..<5 { prev.tap(); Thread.sleep(forTimeInterval: 1.5) }
        Thread.sleep(forTimeInterval: 2)
        shot("energy-2-week-9-15-nov")
        app.swipeUp()
        shot("energy-3-week-scrolled")
        app.swipeDown()
        app.buttons["Months"].tap()
        Thread.sleep(forTimeInterval: 2)
        for _ in 0..<1 { prev.tap(); Thread.sleep(forTimeInterval: 1.5) }
        shot("energy-4-month")
    }

    /// Live banner layout editor, one row then two rows (More > App > Automations > Customize live heart rate).
    func testBannerEditor() {
        let app = launch()
        app.tabBars.buttons["More"].tap()
        Thread.sleep(forTimeInterval: 2)
        shot("banner-nav-0")
        let auto = app.staticTexts["Automations"].firstMatch
        for _ in 0..<8 where !(auto.exists && auto.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.5) }
        shot("banner-nav-1")
        auto.tap()
        Thread.sleep(forTimeInterval: 2)
        shot("banner-nav-2")
        let row = app.staticTexts["Customize live heart rate"].firstMatch
        if !row.waitForExistence(timeout: 5) { app.swipeUp() }
        row.tap()
        Thread.sleep(forTimeInterval: 3)
        app.buttons["One row"].tap()
        Thread.sleep(forTimeInterval: 1)
        shot("banner-one-row")
        app.buttons["Two rows"].tap()
        Thread.sleep(forTimeInterval: 1)
        shot("banner-two-rows")
    }

    /// Charge page: opens from the hero on NETTO_DAY (default 2026-12-13, a NOOP-scored day), then steps back
    /// one day at a time (12-12, then 12-11, a WHOOP import) with the page's own day bar.
    func testChargeDetail() {
        let day = env["NETTO_DAY"] ?? "2026-12-13"
        let app = launch(["-nettoDay", day, "-nettoOpenCharge", "1"])
        _ = app.staticTexts["Charge"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 4)
        shot("charge-1-\(day)")
        let page = app.scrollViews.firstMatch
        page.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        shot("charge-1b-scrolled")
        page.swipeUp(velocity: .slow); page.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        shot("charge-1c-bottom")
        page.swipeDown(velocity: .fast); page.swipeDown(velocity: .fast); page.swipeDown(velocity: .fast)
        let prev = app.buttons["Previous day"]
        for n in 2...3 {
            prev.tap()
            Thread.sleep(forTimeInterval: 4)
            shot("charge-\(n)-back-\(n - 1)")
        }
    }
    /// Rest page on NETTO_DAY (default 2026-12-13): top, then scrolled.
    func testRestDetail() { detail("Rest", hook: "-nettoOpenRest", day: env["NETTO_DAY"] ?? "2026-12-13", name: "rest") }

    /// Effort page on NETTO_DAY (default 2026-12-12): top, then scrolled.
    func testEffortDetail() { detail("Effort", hook: "-nettoOpenEffort", day: env["NETTO_DAY"] ?? "2026-12-12", name: "effort") }

    private func detail(_ title: String, hook: String, day: String, name: String) {
        let app = launch(["-nettoDay", day, hook, "1"])
        _ = app.staticTexts[title].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 8)
        shot("\(name)-1-\(day)")
        let page = app.scrollViews.firstMatch
        page.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        shot("\(name)-2-scrolled")
        page.swipeUp(velocity: .slow); page.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        shot("\(name)-3-bottom")
    }
}
