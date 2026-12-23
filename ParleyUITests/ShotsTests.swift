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

    /// Tap a point of the screen via SpringBoard: works even when the app itself is too busy to answer queries.
    private func tapScreen(_ x: Double, _ y: Double) {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        sb.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    private func back() {
        if UIDevice.current.userInterfaceIdiom == .pad { tapScreen(0.03, 0.04) } else { tapScreen(0.095, 0.088) }
        sleep(3)
    }

    private func openChat(_ name: String, shot name2: String) {
        let row = app.staticTexts[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "chat \(name) not in list")
        row.tap()
        sleep(10)   // let the history load completely
        shot(name2)
        back()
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
        let first = app.staticTexts["陈思远"].firstMatch
        XCTAssertTrue(wait(for: first, seconds: 150), "room list did not load")
        sleep(8)
        shot("1_chats")

        // 3. Settings
        let gear = app.navigationBars.buttons.element(boundBy: 0)
        if gear.exists {
            gear.tap()
            sleep(2)
            shot("4_settings")
            let done = app.buttons["完成"]
            if done.exists { done.tap() }
            sleep(2)
        }

        // 4. Two direct chats
        openChat("陈思远", shot: "2_chat_chen")
        openChat("苏晴", shot: "3_chat_su")
    }
}
