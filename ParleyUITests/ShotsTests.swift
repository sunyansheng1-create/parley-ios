import XCTest

/// Drives the real app in the simulator and saves App Store screenshots (run by the "Store screenshots" workflow).
final class ShotsTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var dir: String { env["SHOT_DIR"] ?? NSTemporaryDirectory() }
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        sleep(2)
        let img = XCUIScreen.main.screenshot()
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? img.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        let a = XCTAttachment(screenshot: img)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Dismiss system permission prompts (notifications, etc.) that would spoil a screenshot.
    private func dismissAlerts() {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for t in ["允许", "好", "Allow", "OK"] {
            let b = sb.alerts.buttons[t]
            if b.exists { b.tap() }
        }
    }

    private func wait(for el: XCUIElement, seconds: Int) -> Bool {
        for _ in 0..<seconds {
            dismissAlerts()
            if el.exists { return true }
            sleep(1)
        }
        dismissAlerts()
        return el.exists
    }

    /// Wait until member names are resolved (raw "@user:server" ids mean profiles are still loading).
    private func settleNames() {
        let raw = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '@parley_'"))
        for _ in 0..<40 {
            if raw.count == 0 { break }
            sleep(1)
        }
        sleep(2)
    }

    private func back() {
        let b = app.navigationBars.buttons.element(boundBy: 0)
        if b.exists { b.tap() }
        sleep(1)
    }

    func testShots() throws {
        let user = env["SHOT_USER"] ?? "parley_review"
        let pass = env["SHOT_PASS"] ?? ""
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-theme", "light"]
        app.launch()

        // 1. Login screen
        let userField = app.textFields["用户名"]
        XCTAssertTrue(wait(for: userField, seconds: 30), "login screen not shown")
        shot("5_login")

        userField.tap()
        userField.typeText(user)
        let passField = app.secureTextFields["密码"]
        passField.tap()
        passField.typeText(pass)
        app.buttons["登录"].tap()

        // 2. Room list (wait for the first sync)
        let group = app.staticTexts["周末徒步小队"].firstMatch
        XCTAssertTrue(wait(for: group, seconds: 150), "room list did not load")
        sleep(5)
        shot("1_chats")

        // 3. Group chat
        group.tap()
        sleep(4)
        settleNames()
        shot("2_group_chat")
        back()

        // 4. Direct chat
        let dm = app.staticTexts["陈思远"].firstMatch
        if dm.waitForExistence(timeout: 10) {
            dm.tap()
            sleep(4)
            settleNames()
            shot("3_direct_chat")
            back()
        }

        // 5. Settings
        let gear = app.navigationBars.buttons.element(boundBy: 0)
        if gear.exists {
            gear.tap()
            sleep(2)
            shot("4_settings")
        }
    }
}


