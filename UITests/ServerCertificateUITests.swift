import XCTest

final class ServerCertificateUITests: XCTestCase {
    func testDeclineThenTrustCertificateAndBrowseAfterRelaunch() throws {
        continueAfterFailure = false
        let server = try WebDAVUITestServer(useTLS: true)
        try server.start()
        defer { server.stop() }

        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MUSTAG_UI_TEST_CONNECTIONS_ID"] = UUID().uuidString
        let address = "https://127.0.0.1:\(server.port)/dav"
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "savedConnection_")).firstMatch
        let alert = app.alerts["Trust this server certificate?"]

        launchConnections(app)
        openConfiguration(app, address: address)
        app.buttons["saveConnectionButton"].tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let details = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "SHA-256")).firstMatch
        XCTAssertTrue(details.exists)
        XCTAssertTrue(details.label.contains("127.0.0.1"))
        XCTAssertTrue(details.label.contains("Subject: MusTag Loopback Test"))
        XCTAssertTrue(details.label.contains("Issuer: MusTag Loopback Test"))
        XCTAssertTrue(details.label.contains("Valid:"))
        XCTAssertNotNil(details.label.range(of: #"(?:[0-9A-F]{2}:){31}[0-9A-F]{2}"#, options: .regularExpression))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "connection-review-certificate"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Configure service"].exists)
        XCTAssertEqual(app.textFields["connectionHostField"].value as? String, "127.0.0.1")

        app.terminate()
        launchConnections(app)
        XCTAssertFalse(row.exists, "Declining must leave the saved connection store empty")
        openConfiguration(app, address: address)
        app.buttons["saveConnectionButton"].tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.staticTexts["This folder is empty."].waitForExistence(timeout: 10))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("Manually trusted certificate"))

        app.terminate()
        launchConnections(app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["This folder is empty."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    private func launchConnections(_ app: XCUIApplication) {
        app.launch()
        let tab = app.tabBars.buttons["Connections"]
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        tab.tap()
        XCTAssertTrue(app.buttons["addServerButton"].waitForExistence(timeout: 5))
    }

    private func openConfiguration(_ app: XCUIApplication, address: String) {
        app.buttons["addServerButton"].tap()
        let systemAlert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if systemAlert.waitForExistence(timeout: 1.5) {
            let allow = systemAlert.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "允许", "OK", "好"])).firstMatch
            if allow.exists { allow.tap() }
        }
        app.buttons["manualServiceButton"].tap()
        let host = app.textFields["connectionHostField"]
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        host.typeText(address + "\n")
    }
}
