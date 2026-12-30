import StoreKitTest
import XCTest

final class MusTagUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "1"
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }

    func testOnboardingNavigationAndCompletion() {
        app.launchArguments.append("--ui-testing-onboarding")
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launch()
        let next = app.buttons["onboardingNext"]
        let back = app.buttons["onboardingBack"]
        let first = app.staticTexts["Start with one song"]
        let album = app.staticTexts["Fill in album details"]
        let transfer = app.staticTexts["Transfer over Wi-Fi"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Skip"].exists)
        XCTAssertFalse(back.exists)
        XCTAssertFalse(app.buttons["addAudioButton"].exists)
        XCTAssertTrue(next.isHittable)
        capture("guide-first")
        app.swipeRight()
        XCTAssertTrue(first.exists)
        app.swipeLeft()
        XCTAssertTrue(album.waitForExistence(timeout: 3))
        back.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        next.tap()
        XCTAssertTrue(album.waitForExistence(timeout: 3))
        capture("guide-album")
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        app.swipeLeft()
        if alert.waitForExistence(timeout: 2) { alert.buttons.firstMatch.tap() }
        XCTAssertTrue(transfer.waitForExistence(timeout: 6))
        XCTAssertEqual(next.label, "Get started")
        capture("guide-transfer")
        app.swipeRight()
        XCTAssertTrue(album.waitForExistence(timeout: 3))
        next.tap()
        XCTAssertTrue(transfer.waitForExistence(timeout: 5))
        next.tap()
        if alert.waitForExistence(timeout: 2) { alert.buttons.firstMatch.tap() }
        XCTAssertTrue(app.buttons["addAudioButton"].waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["addAudioButton"].waitForExistence(timeout: 5))
        XCTAssertFalse(first.exists)
    }

    func testColdLaunchRestoresPersistedLibraryWithoutShowingWelcome() {
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        launchWithFolders()
        let musicFolder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["folderRow_Empty Folder"].exists)
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].exists)

        // Reuse the isolated on-disk library in a new process, without reseeding it.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-with-folders" }
        app.launchArguments.append("--ui-testing-delay-library-load")
        app.launch()

        let loading = app.descendants(matching: .any).matching(identifier: "libraryLoadingState").firstMatch
        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 3))
        XCTAssertFalse(loading.exists)
        XCTAssertFalse(welcome.exists)
        XCTAssertFalse(app.buttons["addAudioButton"].exists)
        XCTAssertTrue(app.buttons["folderRow_Other Folder"].exists)
        XCTAssertTrue(app.buttons["folderRow_Empty Folder"].exists)
        capture("cold-launch-restoring-library")

        XCTAssertTrue(app.buttons["addAudioButton"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].exists)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        capture("cold-launch-restored-library")

        musicFolder.tap()
        XCTAssertTrue(app.buttons["audioRow_Nested Track.m4a"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["audioRow_Folder Track.m4a"].exists)
    }

    func testColdLaunchShowsWelcomeOnlyAfterConfirmingLibraryIsEmpty() {
        app.terminate()
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launchArguments.append("--ui-testing-delay-library-load")
        app.launch()

        let loading = app.descendants(matching: .any).matching(identifier: "libraryLoadingState").firstMatch
        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(loading.waitForExistence(timeout: 3))
        XCTAssertFalse(welcome.exists)
        XCTAssertFalse(app.buttons["addAudioButton"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        capture("cold-launch-checking-empty-library")

        XCTAssertTrue(welcome.waitForExistence(timeout: 15))
        XCTAssertFalse(loading.exists)
        XCTAssertTrue(app.buttons["addAudioButton"].exists)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        capture("cold-launch-confirmed-empty-library")
    }

    func testLibrarySearchOpensNestedTrackAndKeepsHomeNavigation() {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        launchWithFolders()
        let folder = app.buttons["folderRow_Other Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        let tabs = app.tabBars.buttons
        XCTAssertGreaterThan(tabs["搜索"].frame.midX, tabs["设置"].frame.midX)
        capture("library-search-tab")
        folder.tap()
        XCTAssertTrue(app.buttons["audioRow_Other Track.m4a"].waitForExistence(timeout: 5))
        tabs["搜索"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("nested artist")
        let nested = app.buttons["audioRow_Nested Track.m4a"]
        XCTAssertTrue(nested.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["audioRow_Other Track.m4a"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["audioRow_UI Test.m4a"].exists)
        capture("library-search-results")
        nested.tap()
        XCTAssertTrue(app.navigationBars["编辑标签"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nested Track.m4a"].exists)
        let album = app.descendants(matching: .any).matching(identifier: "tag_album").firstMatch
        album.tap()
        album.typeText("新专辑")
        app.navigationBars["编辑标签"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(nested.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "nested artist")
        search.tap()
        search.typeText(" missing")
        XCTAssertTrue(app.descendants(matching: .any)["librarySearchNoResults"].waitForExistence(timeout: 5))
        capture("library-search-no-results")
        search.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].waitForExistence(timeout: 5))
        search.tap()
        search.typeText("新专辑\n")
        XCTAssertTrue(nested.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].waitForNonExistence(timeout: 3))
        tabs["首页"].tap()
        XCTAssertTrue(app.navigationBars["Other Folder"].waitForExistence(timeout: 5))
    }

    func testHomeAndSettingsKeepSectionOrder() {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }
        XCUIDevice.shared.appearance = .light
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let add = app.buttons["addAudioButton"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertLessThan(add.frame.midY, app.buttons["welcomeFAQButton"].frame.midY)
        capture("welcome-zh")

        app.tabBars.buttons["设置"].tap()
        let picker = app.segmentedControls["recognitionProviderPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["scrapeScopeButton"].value as? String, "仅刮削缺失")
        XCTAssertEqual(app.buttons["lyricsSettingsButton"].value as? String, "仅手动")
        capture("settings-zh")
        var previous = picker
        for id in ["scrapeScopeButton", "matchingRulesButton", "lyricsSettingsButton", "renameOnSaveButton",
                   "backupHistoryButton", "storageSettingsButton", "licensesButton"] {
            let row = app.buttons[id]
            if !row.isHittable { app.swipeUp() }
            XCTAssertTrue(row.isHittable, id)
            XCTAssertLessThan(previous.frame.midY, row.frame.midY, id)
            previous = row
        }
        capture("settings-lower-zh")
        XCUIDevice.shared.appearance = .dark
        app.tabBars.buttons["首页"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        capture("welcome-dark-zh")
        app.tabBars.buttons["设置"].tap()
        app.swipeDown()
        XCTAssertTrue(picker.isHittable)
        capture("settings-dark-zh")
        selectRecognitionService("AcoustID")
        XCTAssertTrue(app.secureTextFields["apiKeyField"].waitForExistence(timeout: 3))
        capture("settings-key-zh")

        launchWithFolders()
        let folder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        let track = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(track.exists)
        XCTAssertLessThan(folder.frame.midY, track.frame.midY)
        capture("library-dark-zh")
        XCUIDevice.shared.appearance = .light
        app.tabBars.buttons["设置"].tap()
        app.tabBars.buttons["首页"].tap()
        XCTAssertTrue(app.buttons["identifyButton"].isHittable)
        capture("library-zh")
    }

    func testWelcomeAndSettingsAtAccessibilitySize() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let add = app.buttons["addAudioButton"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        capture("welcome-ax")
        let faq = app.buttons["welcomeFAQButton"]
        for _ in 0..<3 where !faq.isHittable { app.swipeUp() }
        XCTAssertTrue(faq.isHittable)
        XCTAssertTrue(add.isHittable)
        capture("welcome-actions-ax")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.segmentedControls["recognitionProviderPicker"].waitForExistence(timeout: 5))
        capture("settings-ax")
        #if DEBUG
        let modes = app.buttons["debugProModePicker"]
        XCTAssertTrue(modes.isHittable)
        modes.tap()
        app.buttons["Force Free"].tap()
        XCTAssertEqual(app.buttons["proSettingsButton"].value as? String, "Unlock")
        modes.tap()
        app.buttons["Follow StoreKit"].tap()
        #endif
        continueAfterFailure = true
        try app.performAccessibilityAudit(for: .textClipped)
        let rules = app.buttons["matchingRulesButton"]
        for _ in 0..<3 where !rules.isHittable { app.swipeUp() }
        XCTAssertTrue(rules.isHittable)
        capture("settings-rules-ax")
        try app.performAccessibilityAudit(for: .textClipped)
        app.swipeUp()
        capture("settings-storage-ax")
        try app.performAccessibilityAudit(for: .textClipped)
        let support = app.links["supportLink"]
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<3 where !support.isHittable || support.frame.maxY > tabBar.frame.minY { app.swipeUp() }
        XCTAssertTrue(support.isHittable)
        XCTAssertLessThanOrEqual(support.frame.maxY, tabBar.frame.minY)
        let feedback = app.buttons["feedbackButton"]
        if !feedback.isHittable || feedback.frame.maxY > tabBar.frame.minY { app.swipeUp() }
        XCTAssertTrue(feedback.isHittable)
        XCTAssertLessThanOrEqual(feedback.frame.maxY, tabBar.frame.minY)
        capture("settings-links-ax")
        try app.performAccessibilityAudit(for: .textClipped)
    }

    func testLibraryFAQOpensFromHomeAfterImport() {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        launchWithFolders()

        let faq = app.navigationBars.buttons["libraryFAQButton"]
        XCTAssertTrue(faq.waitForExistence(timeout: 10))
        XCTAssertEqual(faq.label, "常见问题")
        XCTAssertGreaterThan(faq.frame.midX, app.frame.midX)
        XCTAssertTrue(app.buttons["addAudioButton"].isHittable)
        XCTAssertFalse(app.buttons["welcomeFAQButton"].exists)
        capture("library-faq-button")

        faq.tap()
        let sheet = app.navigationBars["常见问题"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 3))
        let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "结果可能存在错误，但不会修改你的原始文件")).firstMatch
        XCTAssertTrue(notice.exists)
        capture("library-faq")
        app.buttons["welcomeFAQDoneButton"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 3))
        XCTAssertTrue(faq.isHittable)

        app.buttons["librarySelectButton"].tap()
        XCTAssertTrue(app.buttons["selectAllButton"].waitForExistence(timeout: 3))
        XCTAssertFalse(faq.exists)
        app.buttons["librarySelectButton"].tap()
        XCTAssertTrue(faq.waitForExistence(timeout: 3))
        app.buttons["folderRow_Music Folder"].tap()
        XCTAssertTrue(app.navigationBars["Music Folder"].waitForExistence(timeout: 3))
        XCTAssertFalse(faq.exists)
    }

    func testEmptyLibraryOffersAllImportSources() {
        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(welcome.waitForExistence(timeout: 8))
        let tabs = app.tabBars.buttons
        XCTAssertEqual(tabs.allElementsBoundByIndex.map(\.label), ["Home", "Connections", "Settings", "Search"])
        XCTAssertTrue(tabs["Home"].isSelected)
        tabs["Connections"].tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 3))
        XCTAssertTrue(tabs["Connections"].isSelected)
        app.buttons["connectionWiFiButton"].tap()
        XCTAssertTrue(app.navigationBars["Wi-Fi Transfer"].waitForExistence(timeout: 3))
        tabs["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        XCTAssertTrue(tabs["Settings"].isSelected)
        tabs["Home"].tap()
        XCTAssertTrue(welcome.waitForExistence(timeout: 3))
        XCTAssertTrue(tabs["Home"].isSelected)
        let brand = app.descendants(matching: .any).matching(identifier: "welcomeBrandLabel").firstMatch
        XCTAssertTrue(brand.exists)
        XCTAssertEqual(brand.label, "MusTag")
        capture("welcome-brand-header")
        let add = app.buttons["addAudioButton"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["reviewButton"].exists)

        let faq = app.buttons["welcomeFAQButton"]
        XCTAssertTrue(faq.exists)
        XCTAssertFalse(app.buttons["libraryFAQButton"].exists)
        faq.tap()
        XCTAssertTrue(app.navigationBars["Good to know"].waitForExistence(timeout: 3))
        let faqContent = app.descendants(matching: .any).matching(identifier: "welcomeFAQContent").firstMatch
        XCTAssertTrue(faqContent.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Matches can be wrong, but your original files stay unchanged.")).firstMatch.exists)
        app.buttons["welcomeFAQDoneButton"].tap()
        XCTAssertTrue(faq.waitForExistence(timeout: 3))

        add.tap()
        let importNavigation = app.navigationBars["Import music"]
        XCTAssertTrue(importNavigation.waitForExistence(timeout: 3),
                      "Welcome import must open the source list even when Connections has a nested page")
        capture("welcome-import-sources")
        XCTAssertTrue(app.buttons["connectionLocation_iCloud"].isHittable)
        XCTAssertTrue(app.buttons["connectionUSBButton"].isHittable)

        for identifier in ["connectionFilesButton", "connectionFolderButton"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.isHittable, identifier)
            button.tap()
            let cancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 8))
            cancel.tap()
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: cancel)
            waitForExpectations(timeout: 3)
            XCTAssertTrue(importNavigation.exists, "Cancelling the picker must return to import sources")
        }

        app.buttons["connectionWiFiButton"].tap()
        let wifiNavigation = app.navigationBars["Wi-Fi Transfer"]
        XCTAssertTrue(wifiNavigation.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["startWiFiTransferButton"].exists)
        wifiNavigation.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(importNavigation.waitForExistence(timeout: 3))

        app.buttons["connectionLocalFolderButton"].tap()
        let localNavigation = app.navigationBars["Local files"]
        XCTAssertTrue(localNavigation.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["refreshLocalFilesButton"].exists)
        localNavigation.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(importNavigation.waitForExistence(timeout: 3))

        app.buttons["addServerButton"].tap()
        allowLocalNetworkIfRequested()
        XCTAssertTrue(app.textFields["discoveryAddressField"].waitForExistence(timeout: 3))
        app.buttons["manualServiceButton"].tap()
        XCTAssertTrue(app.textFields["connectionHostField"].waitForExistence(timeout: 3))
        app.navigationBars["Configure service"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Add NAS or server"].buttons["Cancel"].tap()
        XCTAssertTrue(importNavigation.waitForExistence(timeout: 3))

        app.buttons["importSourcesDoneButton"].tap()
        XCTAssertTrue(welcome.waitForExistence(timeout: 3))
        XCTAssertTrue(tabs["Home"].isSelected)
        XCTAssertFalse(importNavigation.exists)
        tabs["Connections"].tap()
        XCTAssertTrue(wifiNavigation.waitForExistence(timeout: 3),
                      "Welcome import must preserve the Connections tab's existing navigation")
        tabs["Home"].tap()
        add.tap()
        XCTAssertTrue(importNavigation.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["connectionFilesButton"].isHittable,
                      "Reopening welcome import must start at the source list")
        app.buttons["importSourcesDoneButton"].tap()
        XCTAssertTrue(welcome.waitForExistence(timeout: 3))
    }

    func testCloudFilesAndFolderFromBothEntrypoints() {
        for action in ["Choose Files…", "Choose Folder…"] {
            if action == "Choose Files…" {
                app.tabBars.buttons["Connections"].tap()
            } else {
                app.tabBars.buttons["Home"].tap()
                app.buttons["addAudioButton"].firstMatch.tap()
            }
            let row = app.buttons["connectionLocation_iCloud"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            XCTAssertTrue(app.buttons["Choose Files…"].waitForExistence(timeout: 4))
            XCTAssertTrue(app.buttons["Choose Folder…"].exists)
            XCTAssertTrue(app.staticTexts["In Browse, choose iCloud Drive."].exists)
            app.buttons[action].tap()
            let cancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 8))
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
            XCTAssertTrue(row.isHittable)
        }
    }

    func testStorageLocationsInChinese() {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }
        XCUIDevice.shared.appearance = .light
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.tabBars.buttons["连接"].tap()
        let usb = app.buttons["connectionUSBButton"]
        XCTAssertTrue(usb.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["connectionLocation_iCloud"].label.contains("iCloud 云盘"))
        XCTAssertTrue(usb.label.contains("USB 传歌"))
        capture("connections-zh")
        usb.tap()
        XCTAssertTrue(app.navigationBars["USB 传歌"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["iTunes"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "文件共享")).firstMatch.exists)
        capture("usb-zh")
        app.segmentedControls.buttons["访达"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "访达侧边栏")).firstMatch.exists)
        app.segmentedControls.buttons["Apple 设备"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Windows")).firstMatch.exists)
        XCUIDevice.shared.appearance = .dark
        app.navigationBars["USB 传歌"].buttons.firstMatch.tap()
        XCTAssertTrue(usb.waitForExistence(timeout: 5))
        capture("connections-dark-zh")
    }

    #if targetEnvironment(simulator)
    func testUSBFileSharingReceivesNewAudioFromComputer() throws {
        let id = UUID().uuidString
        let temporary = FileManager.default.temporaryDirectory
        let state = temporary.appendingPathComponent("MusTagUITests-" + id, isDirectory: true)
        defer { app.terminate(); try? FileManager.default.removeItem(at: state) }
        app.terminate()
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = id
        app.launchEnvironment["MUSTAG_UI_TEST_TEMP_DIRECTORY"] = temporary.path
        app.launchArguments.append("--ui-testing-with-audio")
        app.launch()
        app.buttons["addAudioButton"].firstMatch.tap()
        app.buttons["connectionUSBButton"].tap()
        XCTAssertTrue(app.navigationBars["USB Transfer"].waitForExistence(timeout: 5))
        let library = state.appendingPathComponent("Music", isDirectory: true)
        let original = library.appendingPathComponent("UI Test.m4a")
        let audio = library.appendingPathComponent("From Mac.m4a")
        try FileManager.default.copyItem(at: original, to: audio)
        let file = app.buttons["usbFile_From Mac.m4a"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["usbFile_UI Test.m4a"].exists)
        capture("usb-received")
        file.tap()
        XCTAssertFalse(app.buttons["importUSBButton"].isEnabled)
        file.tap()
        app.buttons["importUSBButton"].tap()
        let done = app.buttons["usbImportResult"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        XCTAssertTrue(app.buttons["audioRow_From Mac.m4a"].waitForExistence(timeout: 6))
        XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: audio))
    }
    #endif

    func testSecondaryPagesInChinese() {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCUIDevice.shared.appearance = .light
        app.tabBars.buttons["连接"].tap()
        app.buttons["connectionWiFiButton"].tap()
        XCTAssertTrue(app.buttons["startWiFiTransferButton"].waitForExistence(timeout: 5))
        capture("wifi-zh")
        app.navigationBars["Wi-Fi 传歌"].buttons.firstMatch.tap()
        app.buttons["addServerButton"].tap()
        allowLocalNetworkIfRequested()
        let field = app.textFields["discoveryAddressField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["scanServicesButton"].isEnabled)
        capture("nas-zh")
        field.tap()
        field.typeText("nas.local")
        XCTAssertEqual(field.value as? String, "nas.local")
        XCTAssertTrue(app.buttons["scanServicesButton"].isEnabled)
        let manual = app.buttons["manualServiceButton"]
        XCTAssertTrue(manual.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("nas-address-zh")
        manual.tap()
        XCTAssertTrue(app.textFields["connectionHostField"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["connectionHostField"].value as? String, "nas.local")
        capture("configure-zh")
    }

    func testConnectionHelpAndTransferInDarkMode() {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }
        XCUIDevice.shared.appearance = .dark
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.tabBars.buttons["连接"].tap()
        app.buttons["connectionWiFiButton"].tap()
        XCTAssertTrue(app.buttons["startWiFiTransferButton"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["端口"].value as? String, "8080")
        capture("wifi-zh-dark")
        app.navigationBars["Wi-Fi 传歌"].buttons.firstMatch.tap()
        app.buttons["connectionOptions"].tap()
        app.buttons["连接帮助"].tap()
        XCTAssertTrue(app.navigationBars["连接帮助"].waitForExistence(timeout: 5))
        capture("help-zh-dark")
        app.buttons["完成"].tap()
        app.buttons["connectionLocalFolderButton"].tap()
        XCTAssertTrue(app.buttons["refreshLocalFilesButton"].waitForExistence(timeout: 5))
        capture("local-zh-dark")
    }

    @MainActor
    func testWiFiPairingFromComputer() async throws {
        let device = XCUIDevice.shared
        let appearance = device.appearance
        let orientation = device.orientation
        defer {
            device.appearance = appearance
            if orientation.isValidInterfaceOrientation { device.orientation = orientation }
        }
        device.appearance = .light
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        // The system presents the tabs in a vertical toolbar on narrow, short windows.
        app.buttons["连接"].firstMatch.tap()
        let entry = app.buttons["connectionWiFiButton"]
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        entry.tap()
        let start = app.buttons["startWiFiTransferButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        for _ in 0..<3 where !start.isHittable { app.swipeUp() }
        start.tap()
        allowLocalNetworkIfRequested()
        let address = app.staticTexts["wifiTransferURL"]
        XCTAssertTrue(address.waitForExistence(timeout: 6))
        if !address.isHittable { app.swipeDown() }
        let url = try XCTUnwrap(URL(string: address.label))
        XCTAssertEqual(url.scheme, "http")
        XCTAssertNil(url.query)
        let digits = app.staticTexts["wifiPairingCode"]
        let code = digits.label.filter(\.isNumber)
        XCTAssertEqual(code.count, 6)
        let status = app.staticTexts["wifiTransferStatus"]
        XCTAssertEqual(status.label, "等待电脑连接")
        capture("wifi-pairing-zh")
        if UIDevice.current.userInterfaceIdiom == .pad {
            device.orientation = .landscapeLeft
            XCTAssertEqual(digits.label.filter(\.isNumber), code)
            capture("wifi-pairing-landscape")
            device.orientation = .portrait
        }
        let copy = app.buttons["copyWiFiAddress"]
        for _ in 0..<4 where !copy.isHittable { app.swipeUp() }
        copy.tap()
        XCTAssertEqual(copy.label, "已复制")
        let port = try XCTUnwrap(url.port)
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/pair")))
        request.httpMethod = "POST"
        request.setValue(code, forHTTPHeaderField: "X-MusTag-Code")
        request.timeoutInterval = 5
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        device.appearance = .dark
        XCTAssertTrue(status.wait(for: \.label, toEqual: "已配对", timeout: 4))
        XCTAssertTrue(copy.wait(for: \.label, toEqual: "复制链接", timeout: 4))
        if !status.isHittable { app.swipeDown() }
        capture("wifi-paired-dark")
        let stop = app.buttons["stopWiFiTransferButton"]
        for _ in 0..<4 where !stop.isHittable { app.swipeUp() }
        if !status.isHittable { capture("wifi-actions-dark") }
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        XCTAssertFalse(digits.exists)
    }

    func testWiFiTransferValidatesPortAndStops() {
        app.tabBars.buttons["Connections"].tap()
        app.buttons["connectionWiFiButton"].tap()
        let port = app.textFields["Port"]
        XCTAssertTrue(port.waitForExistence(timeout: 5))
        let end = port.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5))
        end.tap()
        port.typeText("999")
        let start = app.buttons["startWiFiTransferButton"]
        start.tap()
        XCTAssertTrue(app.staticTexts["wifiTransferError"].waitForExistence(timeout: 5))
        end.tap()
        port.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "58421")
        XCTAssertEqual(port.value as? String, "58421")
        XCTAssertFalse(app.staticTexts["wifiTransferError"].exists)
        start.tap()
        allowLocalNetworkIfRequested()
        let stop = app.buttons["stopWiFiTransferButton"]
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        XCTAssertFalse(start.exists)
        if app.staticTexts["wifiTransferURL"].waitForExistence(timeout: 3) {
            XCTAssertTrue(app.buttons["copyWiFiAddress"].exists)
            XCTAssertTrue(app.buttons["Share address"].exists)
            capture("wifi-pairing-en")
        } else {
            XCTAssertTrue(app.staticTexts["Check Wi-Fi"].exists)
        }
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["copyWiFiAddress"].exists)
    }

    func testConnectionsGroupsAndImportEntrypoints() {
        app.tabBars.buttons["Connections"].tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 3))
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(app.staticTexts["NAS & servers"].exists)
        capture("13-connections")

        for identifier in ["connectionFilesButton", "connectionFolderButton"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.isHittable, identifier)
            button.tap()
            let cancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 8))
            cancel.tap()
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: cancel)
            waitForExpectations(timeout: 3)
            XCTAssertTrue(app.navigationBars["Connections"].exists)
            XCTAssertTrue(app.tabBars.buttons["Connections"].isSelected)
        }

        XCTAssertFalse(app.buttons["connectionService_webDAV"].exists)
        app.buttons["addServerButton"].tap()
        allowLocalNetworkIfRequested()
        let manual = app.buttons["manualServiceButton"]
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        capture("connection-discovery")
        manual.tap()
        let picker = app.buttons["connectionKindPicker"]
        let connect = app.buttons["saveConnectionButton"]
        XCTAssertFalse(connect.isEnabled)
        for service in ["SMB", "FTP", "Navidrome", "Subsonic", "FeiNiu Music", "WebDAV"] {
            picker.tap()
            app.buttons[service].tap()
            XCTAssertTrue(app.textFields["connectionHostField"].exists)
            XCTAssertTrue(app.textFields["connectionPortField"].exists)
            XCTAssertTrue(app.textFields["connectionPathField"].exists)
            XCTAssertEqual(app.segmentedControls["connectionSchemePicker"].exists, !["SMB", "FTP"].contains(service))
            if service == "SMB" { XCTAssertTrue(app.textFields["connectionDomainField"].exists) }
        }
        capture("connection-manual-webdav")
        app.navigationBars["Configure service"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Add NAS or server"].buttons["Cancel"].tap()

        XCTAssertEqual(app.buttons["connectionLocation_iCloud"].label, "iCloud Drive")
        XCTAssertTrue(app.buttons["connectionUSBButton"].label.contains("USB Transfer"))
        let wifi = app.buttons["connectionWiFiButton"]
        for _ in 0..<5 where !wifi.isHittable { list.swipeDown() }
        XCTAssertTrue(wifi.isHittable)
        wifi.tap()
        XCTAssertTrue(app.navigationBars["Wi-Fi Transfer"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["startWiFiTransferButton"].exists)
        XCTAssertEqual(app.textFields["Port"].value as? String, "8080")
        XCTAssertFalse(app.buttons["Stop transfer service"].exists)
        capture("15-wifi-transfer")
        app.navigationBars["Wi-Fi Transfer"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.tabBars.buttons["Connections"].isSelected)
    }

    private func allowLocalNetworkIfRequested() {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 1.5) {
            let allow = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "允许", "OK", "好"])).firstMatch
            if allow.exists { allow.tap() }
        }
    }

    func testManualWebDAVValidatesSavesAndEditsSavedEndpoint() throws {
        let server = try WebDAVUITestServer()
        try server.start()
        defer { server.stop() }
        app.launchEnvironment["MUSTAG_UI_TEST_CONNECTIONS_ID"] = UUID().uuidString
        app.launch()
        app.tabBars.buttons["Connections"].tap()
        app.buttons["addServerButton"].tap()
        allowLocalNetworkIfRequested()
        app.buttons["manualServiceButton"].tap()
        let host = app.textFields["connectionHostField"]
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        host.typeText("http://127.0.0.1:\(server.port)/dav\n")
        XCTAssertEqual(app.textFields["connectionHostField"].value as? String, "127.0.0.1")
        XCTAssertEqual(app.textFields["connectionPortField"].value as? String, String(server.port))
        XCTAssertEqual(app.textFields["connectionPathField"].value as? String, "/dav")
        app.buttons["saveConnectionButton"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "savedConnection_")).firstMatch
        XCTAssertTrue(app.staticTexts["This folder is empty."].waitForExistence(timeout: 10))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["This folder is empty."].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        app.tabBars.buttons["Connections"].tap()
        row.press(forDuration: 0.8)
        app.buttons["Edit connection"].tap()
        XCTAssertTrue(app.navigationBars["Edit connection"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.textFields["connectionPathField"].value as? String, "/dav")
        let name = app.textFields["connectionNameField"]
        name.tap()
        name.typeText(" Studio")
        app.buttons["saveConnectionButton"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Studio"))
        capture("connection-saved")
    }

    func testSameDeviceServicesSwitchWithoutDuplicateRows() throws {
        let first = try WebDAVUITestServer(includeFolder: true)
        let second = try WebDAVUITestServer()
        try first.start()
        defer { first.stop() }
        try second.start()
        defer { second.stop() }
        app.launchEnvironment["MUSTAG_UI_TEST_CONNECTIONS_ID"] = UUID().uuidString
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.tabBars.buttons["连接"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "savedConnection_"))
        var firstID = ""
        for (server, title) in [(first, "家庭 NAS"), (second, "录音室")] {
            let field = app.textFields["quickServerAddress"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText("http://127.0.0.1:\(server.port)/dav\n")
            let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discoveredService_webDAV|")).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10))
            result.tap()
            let name = app.textFields["connectionNameField"]
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.tap()
            name.typeText(title)
            app.buttons["saveConnectionButton"].tap()
            let content = server === first ? app.buttons["Jazz"] : app.staticTexts["此文件夹为空。"]
            XCTAssertTrue(content.waitForExistence(timeout: 8))
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(rows.count, 1)
            XCTAssertTrue(rows.firstMatch.label.hasPrefix(title))
            if server === first { firstID = rows.firstMatch.identifier }
        }
        let menu = app.buttons["connectionServices_127.0.0.1"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        capture("native-connections-grouped-zh")
        menu.tap()
        capture("native-service-switch-zh")
        app.buttons[firstID.replacingOccurrences(of: "savedConnection_", with: "useConnection_")].tap()
        XCTAssertTrue(app.buttons["Jazz"].waitForExistence(timeout: 6))
    }

    func testQuickConnectTemporarySessionDoesNotSaveTheServer() throws {
        let server = try WebDAVUITestServer()
        try server.start()
        defer { server.stop() }
        app.launchEnvironment["MUSTAG_UI_TEST_CONNECTIONS_ID"] = UUID().uuidString
        app.launch()
        app.tabBars.buttons["Connections"].tap()
        let field = app.textFields["quickServerAddress"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("http://127.0.0.1:\(server.port)/dav\n")
        let service = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discoveredService_webDAV|")).firstMatch
        XCTAssertTrue(service.waitForExistence(timeout: 10))
        service.tap()
        let toggle = app.switches["rememberConnectionToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["This session won’t save the server or password."].waitForExistence(timeout: 3))
        app.buttons["saveConnectionButton"].tap()
        XCTAssertTrue(app.staticTexts["This folder is empty."].waitForExistence(timeout: 10))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "savedConnection_")).firstMatch.exists)
    }

    func testQuickConnectResumesLastFolderAndReturnsToRoot() throws {
        let server = try WebDAVUITestServer(includeFolder: true)
        try server.start()
        defer { server.stop() }
        app.launchEnvironment["MUSTAG_UI_TEST_CONNECTIONS_ID"] = UUID().uuidString
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.tabBars.buttons["连接"].tap()
        let field = app.textFields["quickServerAddress"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        capture("native-connections-empty-zh")
        field.tap()
        field.typeText("http://127.0.0.1:\(server.port)/dav\n")
        let service = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discoveredService_webDAV|")).firstMatch
        XCTAssertTrue(service.waitForExistence(timeout: 12))
        capture("server-results-zh")
        service.tap()
        let name = app.textFields["connectionNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        capture("server-summary-zh")
        name.tap()
        name.typeText("家庭 NAS")
        app.buttons["saveConnectionButton"].tap()
        let folder = app.buttons["Jazz"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.tap()
        XCTAssertTrue(app.staticTexts["此文件夹为空。"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        app.tabBars.buttons["连接"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "savedConnection_")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.hasPrefix("家庭 NAS"))
        XCTAssertFalse(row.label.contains("NAS127"))
        XCTAssertTrue(row.label.contains("Jazz"))
        capture("native-connections-saved-zh")
        row.tap()
        let root = app.buttons["remoteBrowserRoot"]
        XCTAssertTrue(root.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["此文件夹为空。"].waitForExistence(timeout: 5))
        root.tap()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
    }

    func testAccessibilityAuditPreservesManualConnectionDraft() throws {
        app.tabBars.buttons["Connections"].tap()
        app.buttons["addServerButton"].tap()
        allowLocalNetworkIfRequested()
        app.buttons["manualServiceButton"].tap()
        let host = app.textFields["connectionHostField"]
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        host.typeText("studio.local\n")
        try app.performAccessibilityAudit(for: .textClipped)
        XCTAssertTrue(app.navigationBars["Configure service"].exists)
        XCTAssertEqual(host.value as? String, "studio.local")
    }

    func testBonjourDeviceStreamsWebDAVResultInChineseDarkMode() throws {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }
        let server = try WebDAVUITestServer(advertise: true)
        try server.start()
        defer { server.stop() }
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCUIDevice.shared.appearance = .dark
        app.tabBars.buttons["连接"].tap()
        app.buttons["addServerButton"].tap()
        allowLocalNetworkIfRequested()
        let device = app.buttons["bonjourDevice_" + (try server.advertisedHost())]
        XCTAssertTrue(device.waitForExistence(timeout: 12))
        capture("connection-bonjour-zh-dark")
        device.tap()
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                     "discoveredService_webDAV|", String(server.port))).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        capture("connection-scan-result-zh-dark")
        result.tap()
        XCTAssertTrue(app.navigationBars["配置服务"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.textFields["connectionHostField"].exists)
        capture("connection-discovered-config-zh-dark")
        app.buttons["serverDetailsDisclosure"].tap()
        XCTAssertEqual(app.textFields["connectionPortField"].value as? String, String(server.port))
    }

    func testNearbyDeviceOnConnectionsPageOpensSelectedHost() throws {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }
        let server = try WebDAVUITestServer(advertise: true)
        try server.start()
        defer { server.stop() }
        app.launchEnvironment["MUSTAG_UI_TEST_CONNECTIONS_ID"] = UUID().uuidString
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-connections.discoverNearby", "YES"]
        app.launch()
        XCUIDevice.shared.appearance = .dark
        app.tabBars.buttons["连接"].tap()
        allowLocalNetworkIfRequested()
        let host = try server.advertisedHost()
        let device = app.buttons["nearbyDevice_" + host]
        XCTAssertTrue(device.waitForExistence(timeout: 12))
        device.tap()
        let service = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                       "discoveredService_webDAV|", String(server.port))).firstMatch
        XCTAssertTrue(service.waitForExistence(timeout: 15))
        XCTAssertEqual(app.textFields["discoveryAddressField"].value as? String, host)
        service.tap()
        XCTAssertTrue(app.buttons["serverDetailsDisclosure"].waitForExistence(timeout: 4))
        app.buttons["serverDetailsDisclosure"].tap()
        XCTAssertEqual(app.textFields["connectionPortField"].value as? String, String(server.port))
    }

    func testImportedFoldersSeparateFilesAndOpenNestedTracks() {
        launchWithFolders()
        let musicFolder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["folderRow_Other Folder"].exists)
        XCTAssertTrue(app.buttons["folderRow_Empty Folder"].exists)
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].exists)
        XCTAssertFalse(app.buttons["audioRow_Folder Track.m4a"].exists)
        XCTAssertFalse(app.buttons["audioRow_Nested Track.m4a"].exists)
        XCTAssertFalse(app.buttons["audioRow_Other Track.m4a"].exists)
        capture("05-folder-library")

        musicFolder.tap()
        let nestedTrack = app.buttons["audioRow_Nested Track.m4a"]
        XCTAssertTrue(nestedTrack.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["audioRow_Folder Track.m4a"].exists)
        XCTAssertFalse(app.buttons["audioRow_UI Test.m4a"].exists)
        XCTAssertFalse(app.buttons["audioRow_Other Track.m4a"].exists)
        capture("06-folder-contents")
        nestedTrack.tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nested Track.m4a"].exists)
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(nestedTrack.waitForExistence(timeout: 3))
        app.navigationBars["Music Folder"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].exists)
    }

    private func checkMatchCard(_ matched: Int? = 1, skipped: Int = 0, dismiss: Bool = true,
                                file: StaticString = #filePath, line: UInt = #line) {
        let close = app.buttons["dismissMatchBatch"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), file: file, line: line)
        XCTAssertFalse(app.alerts.firstMatch.exists, file: file, line: line)
        if let matched {
            let headline = app.descendants(matching: .any)["matchBatchHeadline"].firstMatch
            XCTAssertTrue(headline.label.contains("\(matched) matched"), headline.label, file: file, line: line)
            if skipped > 0 {
                XCTAssertTrue(app.staticTexts["matchBatchNotes"].label.contains("Skipped (complete tags): \(skipped)"),
                              file: file, line: line)
            }
        }
        if dismiss { close.tap() }
    }

    func testLiveMatchCardUpdatesAndOpensOnlyThisBatch() {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "--ui-testing-shazam", "--ui-testing-live-match", "--ui-testing-lrclib"]
        launchWithFolders()
        let folder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 15))
        folder.tap()
        app.buttons["identifyButton"].tap()
        let gains = app.staticTexts["matchBatchGains"]
        XCTAssertTrue(gains.waitForExistence(timeout: 8))
        XCTAssertTrue(gains.label.contains("1 首新增封面"))
        XCTAssertTrue(gains.label.contains("1 首补全歌词"))
        XCTAssertEqual(app.staticTexts["matchBatchStatus"].label, "正在匹配 · 1/2")
        XCTAssertFalse(app.buttons["matchBatchReview"].exists)
        XCTAssertTrue(app.buttons["activeTaskStopButton"].exists)
        capture("live-match-progress")
        checkMatchCard(nil, dismiss: false)
        XCTAssertEqual(app.descendants(matching: .any)["matchBatchHeadline"].firstMatch.label, "已匹配 1 首")
        XCTAssertEqual(app.staticTexts["matchBatchStatus"].label, "本次处理 2 首")
        capture("live-match-complete")
        app.buttons["matchBatchIssues"].tap()
        XCTAssertTrue(app.buttons["retryFailedMatches"].waitForExistence(timeout: 5))
        let failed = app.buttons["matchIssue_Nested Track.m4a"]
        XCTAssertTrue(failed.exists)
        capture("live-match-issues")
        failed.tap()
        XCTAssertTrue(app.buttons["trackIdentifyButton"].waitForExistence(timeout: 5))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["retryFailedMatches"].waitForExistence(timeout: 5))
        app.buttons["retryFailedMatches"].tap()
        let stop = app.buttons["activeTaskStopButton"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["matchBatchStatus"].label, "正在重试 · 0/1")
        stop.tap()
        checkMatchCard(nil, dismiss: false)
        XCTAssertTrue(app.buttons["matchBatchIssues"].exists)
        app.buttons["matchBatchReview"].tap()
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Shazam matched title"].exists)
        app.buttons["取消"].tap()
        app.buttons["dismissMatchBatch"].tap()
        XCTAssertTrue(app.buttons["reviewButton"].exists)
    }

    func testScrapedMusicMovesAbovePendingMusicAndKeepsSelectionAfterRelaunch() {
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launchArguments.append("--ui-testing-shazam")
        launchWithFolders()
        let pendingHeader = app.descendants(matching: .any).matching(identifier: "pendingScrapeSectionHeader").firstMatch
        let scrapedHeader = app.descendants(matching: .any).matching(identifier: "scrapedSectionHeader").firstMatch
        XCTAssertTrue(pendingHeader.waitForExistence(timeout: 15))
        XCTAssertFalse(scrapedHeader.exists, "An empty scraped group should be hidden")

        app.buttons["folderRow_Music Folder"].tap()
        let pendingTrack = app.buttons["audioRow_Nested Track.m4a"]
        let scrapedTrack = app.buttons["audioRow_Folder Track.m4a"]
        XCTAssertTrue(scrapedTrack.waitForExistence(timeout: 5))
        XCTAssertTrue(pendingTrack.exists)
        app.buttons["librarySelectButton"].tap()
        scrapedTrack.tap()
        assertSelectionTitle("1 selected")
        app.buttons["identifyButton"].tap()
        checkMatchCard()
        let notice = app.alerts["Notice"]

        XCTAssertTrue(scrapedHeader.waitForExistence(timeout: 5))
        XCTAssertTrue(pendingHeader.exists)
        XCTAssertLessThan(scrapedHeader.frame.minY, scrapedTrack.frame.minY)
        XCTAssertLessThan(scrapedTrack.frame.minY, pendingHeader.frame.minY)
        XCTAssertLessThan(pendingHeader.frame.minY, pendingTrack.frame.minY)
        XCTAssertTrue(scrapedTrack.isSelected, "Moving between groups must keep the selected file")
        assertSelectionTitle("1 selected")
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 1")
        app.buttons["identifyButton"].tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No tracks are missing tags or cover art")).firstMatch.exists)
        notice.buttons["OK"].tap()
        XCTAssertTrue(scrapedTrack.isSelected)
        app.buttons["selectAllButton"].tap()
        assertSelectionTitle("2 selected")
        app.buttons["librarySelectButton"].tap()
        capture("scraped-and-pending-folder-groups")

        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-with-folders" }
        app.launch()
        let folder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 15))
        folder.tap()
        XCTAssertTrue(scrapedHeader.waitForExistence(timeout: 5))
        XCTAssertTrue(pendingHeader.exists)
        XCTAssertFalse(pendingTrack.exists)
        app.buttons["showPendingTracks"].tap()
        XCTAssertTrue(pendingTrack.waitForExistence(timeout: 5))
        XCTAssertLessThan(scrapedTrack.frame.minY, pendingTrack.frame.minY)
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 1", "Grouping must not save the draft")

        app.buttons["identifyButton"].tap()
        checkMatchCard(skipped: 1)
        XCTAssertFalse(pendingHeader.exists)
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 2")
        app.navigationBars["Music Folder"].buttons.element(boundBy: 0).tap()
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 2", "Matching the folder must leave other tracks untouched")
    }

    func testCompleteImportedMetadataJoinsScrapedGroupWithoutMatchingAndSurvivesRelaunch() {
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "--ui-testing-with-complete-tags"]
        launchWithFolders()
        let pendingHeader = app.descendants(matching: .any).matching(identifier: "pendingScrapeSectionHeader").firstMatch
        let completedHeader = app.descendants(matching: .any).matching(identifier: "scrapedSectionHeader").firstMatch
        XCTAssertTrue(completedHeader.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].exists)
        XCTAssertFalse(pendingHeader.exists, "A complete standalone file needs no recognition history")
        XCTAssertFalse(app.buttons["reviewButton"].exists)

        for pass in 0..<2 {
            let folder = app.buttons["folderRow_Music Folder"]
            XCTAssertTrue(folder.waitForExistence(timeout: 15))
            folder.tap()
            let completeTrack = app.buttons["audioRow_Folder Track.m4a"]
            let pendingTrack = app.buttons["audioRow_Nested Track.m4a"]
            XCTAssertTrue(completeTrack.waitForExistence(timeout: 5))
            XCTAssertTrue(pendingHeader.exists)
            XCTAssertTrue(completedHeader.exists)
            XCTAssertFalse(pendingTrack.exists)
            pendingHeader.tap()
            XCTAssertTrue(pendingTrack.waitForExistence(timeout: 5))
            XCTAssertLessThan(completedHeader.frame.minY, completeTrack.frame.minY)
            XCTAssertLessThan(completeTrack.frame.minY, pendingHeader.frame.minY)
            XCTAssertLessThan(pendingHeader.frame.minY, pendingTrack.frame.minY)
            XCTAssertFalse(app.buttons["reviewButton"].exists, "Classification must not create tag edits")
            if pass == 0 {
                capture("complete-imported-tags-and-pending-music-zh")
                app.terminate()
                app.launchArguments.removeAll { $0 == "--ui-testing-with-folders" }
                app.launch()
                XCTAssertTrue(completedHeader.waitForExistence(timeout: 15))
                XCTAssertFalse(pendingHeader.exists)
            }
        }
    }

    func testEmptyImportedFolderCanBeOpenedAndReturnedFrom() {
        launchWithFolders()
        let emptyFolder = app.buttons["folderRow_Empty Folder"]
        XCTAssertTrue(emptyFolder.waitForExistence(timeout: 15))
        emptyFolder.tap()
        let emptyState = app.descendants(matching: .any).matching(identifier: "folderEmptyState").firstMatch
        XCTAssertTrue(emptyState.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["audioRow_UI Test.m4a"].exists)
        app.navigationBars["Empty Folder"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(emptyFolder.waitForExistence(timeout: 3))
    }

    func testBulkImportedLibraryRemainsInteractiveWith600Files() {
        app.terminate()
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launchArguments += ["--ui-testing-with-bulk-audio", "--ui-testing-with-complete-tags"]
        app.launch()
        let folder = app.buttons["folderRow_Bulk Downloads"]
        XCTAssertTrue(folder.waitForExistence(timeout: 45))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-with-bulk-audio" }
        app.launchArguments.append("--ui-testing-delay-library-load")
        app.launch()
        XCTAssertTrue(folder.waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["welcomeScreen"].exists)
        XCTAssertFalse(app.buttons["addAudioButton"].exists)
        folder.tap()
        XCTAssertTrue(app.descendants(matching: .any)["folderDetailsLoading"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.navigationBars["Bulk Downloads"].exists)

        let select = app.buttons["librarySelectButton"]
        XCTAssertTrue(select.waitForExistence(timeout: 15))
        select.tap()
        assertSelectionTitle("Select items")
        let selectAll = app.buttons["selectAllButton"]
        selectAll.tap()
        assertSelectionTitle("600 selected")
        XCTAssertEqual(selectAll.label, "Deselect all")
        selectAll.tap()
        assertSelectionTitle("Select items")
        select.tap()

        let list = app.collectionViews.firstMatch
        let firstRowID = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "audioRow_")).firstMatch.identifier
        XCTAssertFalse(firstRowID.isEmpty)
        let firstRow = app.buttons[firstRowID]
        XCTAssertTrue(firstRow.isHittable)
        // The fixture has a solid indigo cover. Check the rendered thumbnail
        // without making its decorative image an accessibility element.
        let rendered = NSPredicate { _, _ in self.hasIndigoCover(firstRow.screenshot().image) }
        expectation(for: rendered, evaluatedWith: firstRow)
        waitForExpectations(timeout: 5)
        list.swipeUp()
        list.swipeUp()
        XCTAssertFalse(firstRow.isHittable, "The large folder must respond to scrolling")

        app.tabBars.buttons["Connections"].tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 3))
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.navigationBars["Bulk Downloads"].waitForExistence(timeout: 3))
        select.tap()
        assertSelectionTitle("Select items")
        select.tap()
        XCTAssertEqual(select.label, "Select")
    }

    private func hasIndigoCover(_ image: UIImage) -> Bool {
        guard let source = image.cgImage else { return false }
        let width = Int(image.size.width), height = Int(image.size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.draw(source, in: CGRect(origin: .zero, size: image.size))
        for y in 0..<height {
            var consecutive = 0
            for x in 0..<min(width, 100) {
                let offset = (y * width + x) * 4
                let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
                consecutive = b > 170 && b - r > 70 && abs(r - g) < 20 ? consecutive + 1 : 0
                if consecutive >= 30 { return true }
            }
        }
        return false
    }

    func testFolderSelectionAndReviewStayWithinTheFolder() {
        launchWithFolders()
        editTrack("UI Test.m4a", prefix: "Standalone ")
        let musicFolder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 5))
        musicFolder.tap()
        editTrack("Folder Track.m4a", prefix: "Folder ")

        let select = app.buttons["librarySelectButton"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        assertSelectionTitle("Select items")
        app.buttons["selectAllButton"].tap()
        assertSelectionTitle("2 selected")
        let review = app.buttons["reviewButton"]
        XCTAssertEqual(review.label, "Review 1")
        review.tap()
        let save = app.buttons["confirmSaveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertEqual(save.label, "Save changes")
        XCTAssertTrue(app.staticTexts["Folder Track.m4a"].exists)
        XCTAssertFalse(app.staticTexts["UI Test.m4a"].exists)
        XCTAssertFalse(app.staticTexts["Other Track.m4a"].exists)
        app.buttons["Cancel"].tap()

        XCTAssertTrue(select.waitForExistence(timeout: 3))
        select.tap()
        app.navigationBars["Music Folder"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 2")
        app.buttons["librarySelectButton"].tap()
        assertSelectionTitle("Select items")
        app.buttons["selectAllButton"].tap()
        assertSelectionTitle("4 selected")
    }

    func testBatchReviewSupportsFilteringSelectiveSaveAndSingleFieldRevert() {
        launchWithFolders()
        editTrack("UI Test.m4a", prefix: "Batch A ")
        let musicFolder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 5))
        musicFolder.tap()
        editTrack("Folder Track.m4a", prefix: "Batch B ")
        app.navigationBars["Music Folder"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 5))

        let review = app.buttons["reviewButton"]
        XCTAssertEqual(review.label, "Review 2")
        review.tap()

        let save = app.buttons["confirmSaveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        let summary = app.staticTexts["reviewSelectionSummary"]
        XCTAssertEqual(save.label, "Save changes")
        XCTAssertTrue(summary.label.hasPrefix("2 selected ·"))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewExpand_'"))
        XCTAssertEqual(rows.matching(NSPredicate(format: "label CONTAINS 'UI Test.m4a'")).count, 1)
        XCTAssertFalse(app.buttons["reviewFilterMenu"].exists, "Both files have the same change categories")
        capture("review-batch-2files")

        let toggles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewSelect_'"))
        XCTAssertEqual(toggles.count, 2)
        toggles.element(boundBy: 0).tap()
        XCTAssertTrue(summary.label.hasPrefix("1/2 selected ·"))
        selectReviewFilter("excluded")
        XCTAssertEqual(toggles.count, 1)
        selectReviewFilter("all")

        let track = rows.element(boundBy: 1)
        XCTAssertTrue(track.wait(for: \.isHittable, toEqual: true, timeout: 5))
        track.tap()
        let revert = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewRevertField_'")).firstMatch
        XCTAssertTrue(revert.wait(for: \.isHittable, toEqual: true, timeout: 5))
        revert.tap()
        XCTAssertEqual(summary.label, "0/1 selected")
        XCTAssertFalse(save.isEnabled)
        toggles.firstMatch.tap()
        XCTAssertTrue(summary.label.hasPrefix("1 selected ·"))
        XCTAssertTrue(save.isEnabled)

        capture("review-batch-modern")
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 15))
        XCTAssertTrue(review.waitForNonExistence(timeout: 5), "Saving the last change removes the review action")
    }

    func testChineseBackupInformationIsReadable() throws {
        try checkBackupInformation(chinese: true)
    }

    func testLargeReviewSearchFiltersAndPartialSave() {
        let appearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = appearance }
        app.terminate()
        app.launchArguments.append("--ui-testing-review-batch")
        app.launch()
        let review = app.buttons["reviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        XCTAssertEqual(review.label, "Review 13")
        review.tap()
        let save = app.buttons["confirmSaveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["reviewToggleExpandAllButton"].exists)
        let search = app.descendants(matching: .any)["reviewSearchField"]
        XCTAssertTrue(search.isHittable)
        XCTAssertGreaterThan(search.frame.midY, save.frame.maxY)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture("review-large-batch")

        search.tap()
        search.typeText("nonexistent")
        XCTAssertTrue(app.staticTexts["No matching files"].exists)
        // On iOS 18 a focused SwiftUI SearchField can keep its pre-keyboard accessibility frame.
        // Its clear button is inside the same 44-point field and tracks the visible capsule.
        let clear = app.buttons["Clear search"]
        XCTAssertTrue(clear.isHittable)
        XCTAssertEqual(search.value as? String, "nonexistent")
        XCTAssertLessThanOrEqual(app.buttons["Show all"].frame.maxY, clear.frame.minY)
        XCTAssertLessThanOrEqual(clear.frame.maxY, app.keyboards.firstMatch.frame.minY)
        capture("review-search-keyboard")
        search.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No matching files"].exists)
        app.buttons["Show all"].tap()

        selectReviewFilter("artwork")
        performReviewOption("reviewToggleExpandAllButton")
        XCTAssertTrue(app.staticTexts["Ensemble"].exists)
        XCTAssertTrue(app.buttons["originalArtworkPreview"].isEnabled)
        XCTAssertTrue(app.buttons["draftArtworkPreview"].isEnabled)
        capture("review-expanded-overwrite")
        selectReviewFilter("overwrites")
        performReviewOption("reviewSelectVisibleButton")
        XCTAssertTrue(app.staticTexts["reviewSelectionSummary"].label.hasPrefix("12/13 selected ·"))

        app.buttons["reviewMoreOptionsButton"].tap()
        app.buttons["About saving and undo"].tap()
        XCTAssertTrue(app.staticTexts["Safe local save"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        selectReviewFilter("additionsOnly")
        performReviewOption("reviewSelectVisibleButton")
        XCTAssertFalse(save.isEnabled)
        selectReviewFilter("overwrites")
        performReviewOption("reviewSelectVisibleButton")
        XCTAssertTrue(app.staticTexts["reviewSelectionSummary"].label.hasPrefix("1/13 selected ·"))
        save.tap()
        expectation(for: NSPredicate(format: "label == %@", "Review 12"), evaluatedWith: review)
        waitForExpectations(timeout: 15)
    }

    func testPullDownFromTopOfReviewListDismissesSheet() {
        app.launchArguments.append("--ui-testing-review-batch")
        app.launch()
        let review = app.buttons["reviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.tap()

        let list = app.collectionViews["reviewList"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        start.press(forDuration: 0.05, thenDragTo: end)

        XCTAssertTrue(list.waitForNonExistence(timeout: 5))
        XCTAssertTrue(review.isHittable)
        XCTAssertEqual(review.label, "Review 13")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    func testReviewDisclosureKeepsTrackInPlace() {
        app.launchArguments.append("--ui-testing-review-batch")
        app.launch()
        let review = app.buttons["reviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.tap()

        let headers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewExpand_'"))
        let revert = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewRevertField_'")).firstMatch
        // The first track has a long title and a cover diff. The ninth is below the initial viewport.
        for (file, nextFile) in [("Review 01.m4a", "Review 02.m4a"), ("Review 09.m4a", "Review 10.m4a")] {
            let track = headers.matching(NSPredicate(format: "label CONTAINS %@", file)).firstMatch
            let nextTrack = headers.matching(NSPredicate(format: "label CONTAINS %@", nextFile)).firstMatch
            reveal(nextTrack)
            XCTAssertTrue(track.isHittable)
            let headerFrame = track.frame
            let nextY = nextTrack.frame.minY

            track.tap()
            XCTAssertTrue(revert.waitForExistence(timeout: 5))
            XCTAssertEqual(track.frame, headerFrame)
            XCTAssertGreaterThanOrEqual(nextTrack.frame.minY - nextY, revert.frame.height)

            track.tap()
            XCTAssertTrue(revert.waitForNonExistence(timeout: 5))
            XCTAssertEqual(track.frame, headerFrame)
            XCTAssertEqual(nextTrack.frame.minY, nextY, accuracy: 1)
        }
    }

    func testFreeBatchReviewKeepsRightsAndBackupInformationReachableAtAccessibilitySize() {
        app.terminate()
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        app.launchArguments += ["--ui-testing-review-batch", "-UIPreferredContentSizeCategoryName",
                                "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let review = app.buttons["reviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.tap()
        let rights = app.staticTexts["reviewContentRights"]
        XCTAssertTrue(rights.waitForExistence(timeout: 5))
        XCTAssertTrue(rights.isHittable)
        let list = app.collectionViews["reviewList"]
        let backup = app.staticTexts["reviewBackupAccess"]
        for _ in 0..<4 where !backup.isHittable { list.swipeUp(velocity: .slow) }
        XCTAssertTrue(backup.isHittable)
        let save = app.buttons["confirmSaveButton"]
        XCTAssertTrue(save.isHittable)
        XCTAssertEqual(save.label, "Batch save · Pro")
        capture("free-review-ax")
    }

    func testBatchReviewControlsAtAccessibilitySize() {
        app.terminate()
        app.launchArguments += ["--ui-testing-review-batch", "-UIPreferredContentSizeCategoryName",
                                "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let review = app.buttons["reviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.tap()
        XCTAssertTrue(app.staticTexts["reviewContentRights"].waitForExistence(timeout: 5))
        capture("review-ax-batch")
        let search = app.descendants(matching: .any)["reviewSearchField"]
        XCTAssertTrue(search.isHittable)
        search.tap()
        search.typeText("Review 01")
        search.typeText("\n")
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 5))
        performReviewOption("reviewSelectVisibleButton")
        let summary = app.staticTexts["reviewSelectionSummary"]
        XCTAssertTrue(summary.label.hasPrefix("12/13 selected ·"))
        performReviewOption("reviewToggleExpandAllButton")
        let cover = app.buttons["draftArtworkPreview"]
        let list = app.collectionViews["reviewList"]
        for _ in 0..<5 where !cover.isHittable { list.swipeUp(velocity: .slow) }
        capture("review-ax-batch-cover")
        XCTAssertTrue(cover.isHittable)
    }

    func testEnglishBackupInformationAtAccessibilitySizeIsReadable() throws {
        try checkBackupInformation(chinese: false, largeText: true)
    }

    private func checkBackupInformation(chinese: Bool, largeText: Bool = false) throws {
        let appearance = XCUIDevice.shared.appearance
        if chinese { XCUIDevice.shared.appearance = .dark }
        defer { XCUIDevice.shared.appearance = appearance }
        let orientation = XCUIDevice.shared.orientation
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = chinese ? .landscapeLeft : .portrait
        }
        defer {
            if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = orientation }
        }
        app.terminate()
        app.launchArguments = ["--ui-testing", "--ui-testing-with-audio", "--ui-testing-shazam",
                               "-AppleLanguages", chinese ? "(zh-Hans)" : "(en)",
                               "-AppleLocale", chinese ? "zh_CN" : "en_US"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let identify = app.buttons["identifyButton"]
        XCTAssertTrue(identify.waitForExistence(timeout: 15))
        identify.tap()
        checkMatchCard(nil)
        app.buttons["reviewButton"].tap()
        let info = app.buttons["reviewMoreOptionsButton"]
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        capture(chinese ? "review-zh-cover" : "review-ax-cover")
        info.tap()
        app.buttons["reviewBackupInfoButton"].tap()
        let title = app.staticTexts[chinese ? "安全本地保存" : "Safe local save"]
        let message = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@",
            chinese ? "文件不会被修改。" : "files are never changed.")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        capture(chinese ? "review-zh-safety" : "review-ax-safety")
        XCTAssertTrue(title.isHittable)
        let doneReading = largeText ? app.buttons["reviewBackupDoneButton"] : app.alerts.firstMatch.buttons.firstMatch
        if largeText {
            let scroll = app.scrollViews.containing(.staticText, identifier: title.label).firstMatch
            XCTAssertTrue(scroll.exists)
            XCTAssertLessThanOrEqual(scroll.frame.maxY, doneReading.frame.minY)
            for _ in 0..<5 {
                if message.frame.maxY <= doneReading.frame.minY { break }
                scroll.swipeUp()
            }
            XCTAssertLessThanOrEqual(message.frame.maxY, doneReading.frame.minY)
            capture("review-ax-safety-end")
        } else {
            XCTAssertTrue(app.frame.contains(message.frame))
        }
        try app.performAccessibilityAudit(for: .textClipped)
        doneReading.tap()
        let preview = app.buttons["draftArtworkPreview"]
        reveal(preview)
        XCTAssertTrue(preview.isHittable)
        preview.tap()
        let done = app.buttons["artworkPreviewDoneButton"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        capture(chinese ? "review-zh-cover-preview" : "review-ax-cover-preview")
        done.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewExpand_'")).firstMatch
        reveal(row, towardTop: true)
        row.press(forDuration: 1)
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewResetArtwork_'")).firstMatch.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        let details = app.buttons["shazamMetadataDetailsButton"]
        reveal(details)
        XCTAssertTrue(details.isHittable)
        capture(chinese ? "review-zh-recognition" : "review-ax-recognition")
        details.tap()
        let closeDetails = app.buttons["shazamMetadataDetailsDoneButton"]
        XCTAssertTrue(closeDetails.waitForExistence(timeout: 5))
        closeDetails.tap()
        reveal(row, towardTop: true)
        row.press(forDuration: 1)
        app.buttons[chinese ? "撤销此文件全部修改" : "Discard draft changes"].tap()
        XCTAssertTrue(app.staticTexts[chinese ? "已无待保存的修改" : "No pending changes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["confirmSaveButton"].exists)
        capture(chinese ? "review-zh-empty" : "review-ax-empty")
    }

    func testBatchRemovalCanBeCancelledThenRemovesAllSelectedLibraryFiles() {
        launchWithFolders()
        let musicFolder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 15))
        let cleanup = app.buttons["batchCleanupMenu"]
        XCTAssertFalse(cleanup.exists)

        app.buttons["librarySelectButton"].tap()
        assertSelectionTitle("Select items")
        XCTAssertTrue(cleanup.exists)
        XCTAssertFalse(cleanup.isEnabled)
        let selectAll = app.buttons["selectAllButton"]
        selectAll.tap()
        assertSelectionTitle("4 selected")
        XCTAssertTrue(cleanup.isEnabled)
        capture("07-batch-removal-selection")
        performBatchCleanup("batchRemoveButton")
        let confirm = app.buttons["confirmRemoveButton"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Remove 4 selected files?"].exists)
        capture("08-batch-removal-confirmation")
        app.buttons["Cancel"].firstMatch.tap()

        assertSelectionTitle("4 selected")
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].exists)
        selectAll.tap()
        assertSelectionTitle("Select items")
        XCTAssertFalse(cleanup.isEnabled)
        selectAll.tap()
        assertSelectionTitle("4 selected")
        performBatchCleanup("batchRemoveButton")
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()

        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(cleanup.exists)
        XCTAssertTrue(app.navigationBars["MusTag"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["folderRow_Empty Folder"].exists)
        for name in ["Music Folder", "Other Folder"] {
            let folder = app.buttons["folderRow_\(name)"]
            XCTAssertTrue(folder.waitForExistence(timeout: 3))
            folder.tap()
            let emptyState = app.descendants(matching: .any).matching(identifier: "folderEmptyState").firstMatch
            XCTAssertTrue(emptyState.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["librarySelectButton"].exists)
            app.navigationBars[name].buttons.element(boundBy: 0).tap()
        }
    }

    func testBatchRemovalInFolderOnlyRemovesSelectedFiles() {
        launchWithFolders()
        let musicFolder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(musicFolder.waitForExistence(timeout: 15))
        musicFolder.tap()
        let firstTrack = app.buttons["audioRow_Folder Track.m4a"]
        let nestedTrack = app.buttons["audioRow_Nested Track.m4a"]
        XCTAssertTrue(firstTrack.waitForExistence(timeout: 5))
        let cleanup = app.buttons["batchCleanupMenu"]
        XCTAssertFalse(cleanup.exists)
        let select = app.buttons["librarySelectButton"]
        select.tap()
        XCTAssertFalse(cleanup.isEnabled)
        firstTrack.tap()
        assertSelectionTitle("1 selected")
        XCTAssertTrue(cleanup.isEnabled)
        performBatchCleanup("batchRemoveButton")
        let confirm = app.buttons["confirmRemoveButton"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()

        XCTAssertTrue(nestedTrack.waitForExistence(timeout: 3))
        XCTAssertFalse(firstTrack.exists)
        XCTAssertEqual(select.label, "Select")
        XCTAssertFalse(cleanup.exists)
        XCTAssertTrue(app.navigationBars["Music Folder"].waitForExistence(timeout: 3))
        select.tap()
        assertSelectionTitle("Select items")
        app.buttons["selectAllButton"].tap()
        assertSelectionTitle("1 selected")
        performBatchCleanup("batchRemoveButton")
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()

        let emptyState = app.descendants(matching: .any).matching(identifier: "folderEmptyState").firstMatch
        XCTAssertTrue(emptyState.waitForExistence(timeout: 5))
        XCTAssertFalse(nestedTrack.exists)
        app.navigationBars["Music Folder"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].waitForExistence(timeout: 3))
        XCTAssertTrue(musicFolder.exists)
        XCTAssertTrue(app.buttons["folderRow_Empty Folder"].exists)
        app.buttons["folderRow_Other Folder"].tap()
        XCTAssertTrue(app.buttons["audioRow_Other Track.m4a"].waitForExistence(timeout: 5))
        XCTAssertFalse(cleanup.exists)
    }

    func testLibrarySelectionToolbarInChineseDarkMode() {
        let appearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = appearance }
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "--ui-testing-auto-match"]
        launchWithFolders()
        XCTAssertTrue(app.buttons["folderRow_Music Folder"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.tabBars.firstMatch.isHittable)
        XCTAssertTrue(app.buttons["identifyButton"].exists)
        XCTAssertFalse(app.buttons["reviewButton"].exists)
        capture("schemeA-browsing-idle-dark-zh")

        app.buttons["librarySelectButton"].tap()
        XCTAssertFalse(app.tabBars.firstMatch.isHittable)
        XCTAssertFalse(app.buttons["addAudioButton"].exists)
        XCTAssertTrue(app.buttons["selectAllButton"].exists)
        let cleanup = app.buttons["batchCleanupMenu"]
        XCTAssertTrue(cleanup.waitForExistence(timeout: 3))
        XCTAssertFalse(cleanup.isEnabled)
        XCTAssertFalse(app.buttons["identifyButton"].isEnabled)

        app.buttons["folderSelection_Music Folder"].tap()
        assertSelectionTitle("已选 2 个文件")
        XCTAssertTrue(cleanup.isEnabled)
        XCTAssertTrue(app.buttons["identifyButton"].isEnabled)
        capture("schemeA-selection-dark-zh")

        cleanup.tap()
        XCTAssertTrue(app.buttons["batchRemoveButton"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["batchDeleteButton"].exists)
        capture("schemeA-cleanup-menu-dark-zh")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()

        app.buttons["identifyButton"].tap()
        checkMatchCard(nil)
        let review = app.buttons["reviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["identifyButton"].exists)
        XCTAssertTrue(cleanup.exists)
        capture("schemeA-selection-review-dark-zh")

        app.buttons["librarySelectButton"].tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["identifyButton"].exists)
        capture("schemeA-browsing-review-dark-zh")
    }

    func testSingleLocalFileDeletionCanBeCancelledThenConfirmed() {
        launchWithAudio()
        let row = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.swipeLeft()
        let delete = app.buttons["songDelete_UI Test.m4a"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.tap()
        let confirm = app.buttons["confirmLocalDeleteButton"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "localDeletionSummary").firstMatch.exists)
        app.buttons["cancelLocalDeleteButton"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 3))

        row.swipeLeft()
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        capture("local-delete-single-confirmation")
        confirm.tap()
        dismissDeletionNotice()
        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(welcome.waitForExistence(timeout: 8))
        XCTAssertFalse(row.exists)
    }

    func testMixedBatchDeletionRemovesFilesAndAllFoldersIncludingEmptyAfterRelaunch() {
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        launchWithFolders()
        XCTAssertTrue(app.buttons["folderRow_Music Folder"].waitForExistence(timeout: 15))
        app.buttons["librarySelectButton"].tap()
        let cleanup = app.buttons["batchCleanupMenu"]
        XCTAssertTrue(cleanup.exists)
        XCTAssertFalse(cleanup.isEnabled)
        app.buttons["selectAllButton"].tap()
        assertSelectionTitle("4 selected")
        XCTAssertTrue(cleanup.isEnabled)
        performBatchCleanup("batchDeleteButton")
        let confirm = app.buttons["confirmLocalDeleteButton"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        capture("local-delete-mixed-batch-confirmation")
        confirm.tap()
        dismissDeletionNotice()
        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(welcome.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["folderRow_Empty Folder"].exists)
        XCTAssertFalse(app.buttons["audioRow_UI Test.m4a"].exists)

        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-with-folders" }
        app.launch()
        XCTAssertTrue(welcome.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["folderRow_Music Folder"].exists)
        XCTAssertFalse(app.buttons["folderRow_Other Folder"].exists)
        XCTAssertFalse(app.buttons["folderRow_Empty Folder"].exists)
        XCTAssertFalse(app.buttons["audioRow_UI Test.m4a"].exists)
    }

    func testBatchFolderDeletionIncludesEmptyFolderAndPreservesUnselectedMusic() {
        launchWithFolders()
        XCTAssertTrue(app.buttons["folderRow_Music Folder"].waitForExistence(timeout: 15))
        app.buttons["librarySelectButton"].tap()
        app.buttons["folderSelection_Music Folder"].tap()
        app.buttons["folderSelection_Empty Folder"].tap()
        let cleanup = app.buttons["batchCleanupMenu"]
        XCTAssertTrue(cleanup.isEnabled)
        performBatchCleanup("batchDeleteButton")
        let confirm = app.buttons["confirmLocalDeleteButton"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        dismissDeletionNotice()

        let musicFolder = app.buttons["folderRow_Music Folder"]
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: musicFolder)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["folderRow_Empty Folder"].exists)
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].exists)
        let other = app.buttons["folderRow_Other Folder"]
        XCTAssertTrue(other.exists)
        other.tap()
        XCTAssertTrue(app.buttons["audioRow_Other Track.m4a"].waitForExistence(timeout: 5))
    }

    func testLocalFileBrowserDeletesSongPreviouslyRemovedFromLibrary() {
        launchWithAudio()
        let row = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        app.buttons["librarySelectButton"].tap()
        app.buttons["selectAllButton"].tap()
        performBatchCleanup("batchRemoveButton")
        let remove = app.buttons["confirmRemoveButton"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        remove.tap()
        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))

        app.tabBars.buttons["Connections"].tap()
        app.buttons["connectionLocalFolderButton"].tap()
        let localSong = app.descendants(matching: .any).matching(identifier: "localFileRow_UI Test.m4a").firstMatch
        XCTAssertTrue(localSong.waitForExistence(timeout: 5), "Removing a list record must leave the local audio discoverable")
        app.buttons["localFilesSelectButton"].tap()
        app.buttons["localFileSelection_UI Test.m4a"].tap()
        app.buttons["localFilesBatchDeleteButton"].tap()
        let confirm = app.buttons["confirmLocalDeleteButton"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        dismissDeletionNotice()
        let empty = app.descendants(matching: .any).matching(identifier: "localFilesEmptyState").firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["localFileSelection_UI Test.m4a"].exists)
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
    }

    #if targetEnvironment(simulator)
    func testStorageOverviewConfirmsHistoryCleanupAndKeepsRecentlyDeletedFiles() throws {
        let id = UUID().uuidString
        let temporary = FileManager.default.temporaryDirectory
        let state = temporary.appendingPathComponent("MusTagUITests-" + id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let trash = state.appendingPathComponent("Music/.Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let specimen = trash.appendingPathComponent("recoverable.mp3")
        let bytes = Data(repeating: 9, count: 100_000)
        try bytes.write(to: specimen)
        app.terminate()
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = id
        app.launchEnvironment["MUSTAG_UI_TEST_TEMP_DIRECTORY"] = temporary.path
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-backup-history"]
        app.launch()
        app.tabBars.buttons["Connections"].tap()
        app.buttons["connectionLocalFolderButton"].tap()
        let hint = app.descendants(matching: .any).matching(identifier: "recentlyDeletedNotice").firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 10))

        app.tabBars.buttons["Settings"].tap()
        let storage = app.buttons["storageSettingsButton"]
        for _ in 0..<4 where !storage.isHittable { app.swipeUp() }
        storage.tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        let clear = app.buttons["clearAllUndoButton"]
        for _ in 0..<4 where !clear.isHittable { app.swipeUp() }
        clear.tap()
        app.alerts.buttons["Cancel"].tap()
        let backups = state.appendingPathComponent("Backups")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: backups.path).isEmpty)
        clear.tap()
        app.alerts.buttons["Clear history"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["backupHistoryButton"].tap()
        XCTAssertTrue(app.staticTexts["No saved changes yet"].waitForExistence(timeout: 10))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: backups.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: specimen), bytes)
    }

    func testForegroundExternalDeletionUpdatesReviewAndClosesMissingFolderAndEditor() throws {
        let id = UUID().uuidString
        let temporary = FileManager.default.temporaryDirectory
        let state = temporary.appendingPathComponent("MusTagUITests-" + id, isDirectory: true)
        let library = state.appendingPathComponent("Music", isDirectory: true)
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = id
        app.launchEnvironment["MUSTAG_UI_TEST_TEMP_DIRECTORY"] = temporary.path
        defer {
            app.terminate()
            try? FileManager.default.removeItem(at: state)
        }
        launchWithFolders()
        editTrack("UI Test.m4a", prefix: "Unsaved ")
        app.buttons["reviewButton"].tap()
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        try FileManager.default.removeItem(at: library.appendingPathComponent("UI Test.m4a"))
        app.activate()
        let alert = app.alerts["Notice"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "draft")).firstMatch.exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["confirmSaveButton"].exists)
        app.buttons["Done"].tap()

        app.buttons["folderRow_Other Folder"].tap()
        app.buttons["audioRow_Other Track.m4a"].tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        try FileManager.default.removeItem(at: library.appendingPathComponent("Other Folder", isDirectory: true))
        app.activate()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["folderRow_Empty Folder"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["folderRow_Other Folder"].exists)
        XCTAssertFalse(app.navigationBars["Edit tags"].exists)
    }
    #endif

    func testEditorDeletionReturnsToLibrary() {
        launchWithAudio()
        let row = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let more = app.buttons["trackMoreButton"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["trackDeleteButton"].tap()
        let confirm = app.buttons["confirmLocalDeleteButton"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        dismissDeletionNotice()

        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(welcome.waitForExistence(timeout: 8), "Deleting the edited file should return to the library")
        XCTAssertFalse(app.navigationBars["Edit tags"].exists)
        XCTAssertFalse(row.exists)
    }

    func testImportSourcesSheetCanDeleteLocalSongAndReturnToWelcome() {
        launchWithAudio()
        XCTAssertTrue(app.buttons["audioRow_UI Test.m4a"].waitForExistence(timeout: 15))
        app.buttons["librarySelectButton"].tap()
        app.buttons["selectAllButton"].tap()
        performBatchCleanup("batchRemoveButton")
        let remove = app.buttons["confirmRemoveButton"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        remove.tap()
        let welcome = app.descendants(matching: .any).matching(identifier: "welcomeScreen").firstMatch
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        app.buttons["addAudioButton"].firstMatch.tap()
        let importNavigation = app.navigationBars["Import music"]
        XCTAssertTrue(importNavigation.waitForExistence(timeout: 3))
        app.buttons["connectionLocalFolderButton"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "localFileRow_UI Test.m4a").firstMatch.waitForExistence(timeout: 5))
        app.buttons["localFilesSelectButton"].tap()
        app.buttons["localFileSelection_UI Test.m4a"].tap()
        app.buttons["localFilesBatchDeleteButton"].tap()
        let confirm = app.buttons["confirmLocalDeleteButton"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "A deletion confirmation must present above the import sheet")
        capture("local-delete-inside-import-sheet")
        confirm.tap()
        dismissDeletionNotice()

        let empty = app.descendants(matching: .any).matching(identifier: "localFilesEmptyState").firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        app.navigationBars["Local files"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(importNavigation.waitForExistence(timeout: 3), "Deleting must preserve the enclosing import sheet")
        app.buttons["importSourcesDoneButton"].tap()
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
    }

    private func dismissDeletionNotice() {
        let notice = app.alerts["Notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 8))
        notice.buttons["OK"].tap()
    }

    func testMissingKeyCanBeConfiguredWithoutNetwork() {
        app.tabBars.buttons["Settings"].tap()
        selectRecognitionService("AcoustID")
        let status = app.descendants(matching: .any).matching(identifier: "recognitionStatus").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.value as? String, "Key required")
        let field = app.secureTextFields["apiKeyField"]
        XCTAssertTrue(field.exists)
        field.tap()
        let keyDraft = "local-ui-test-key"
        field.typeText(keyDraft)
        dismissFormKeyboard()
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.buttons["addAudioButton"].firstMatch.waitForExistence(timeout: 3))
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual((field.value as? String)?.count, keyDraft.count,
                       "Switching tabs must keep the unsaved key input")
        XCTAssertEqual(status.value as? String, "Key required")
        XCTAssertTrue(app.buttons["saveKeyButton"].exists)
        app.buttons["saveKeyButton"].tap()
        expectation(for: NSPredicate(format: "value == %@", "Configured"), evaluatedWith: status)
        waitForExpectations(timeout: 3)
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.buttons["addAudioButton"].firstMatch.waitForExistence(timeout: 3))
    }

    func testProBatchUnlockKeepsFolderAndWaitsForAnotherTap() {
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        app.launchArguments = ["--ui-testing", "--ui-testing-shazam", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        launchWithFolders()
        let folder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.tap()
        let match = app.buttons["identifyButton"]
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        capture("pro-library-zh")
        app.buttons["fetchLyricsButton"].tap()
        let close = app.buttons["closeProOffer"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        match.tap()
        let buy = app.buttons["proPurchase"]
        XCTAssertTrue(buy.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["proFeatureTitle"].label, "一次整理多首歌曲")
        checkProPolicyLinks(privacy: "隐私政策", terms: "用户条款")
        capture("pro-unlock-zh")
        buy.tap()
        XCTAssertTrue(buy.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["audioRow_Nested Track.m4a"].exists)
        XCTAssertFalse(app.buttons["reviewButton"].exists)
        match.tap()
        checkMatchCard(nil, dismiss: false)
        XCTAssertTrue(app.buttons["matchBatchReview"].exists)
    }

    func testFreeSingleMatchAndFolderShareFromImportSheet() {
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        app.launchArguments.append("--ui-testing-shazam")
        launchWithFolders()
        let single = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(single.waitForExistence(timeout: 10))
        single.tap()
        app.buttons["trackIdentifyButton"].tap()
        let review = app.buttons["trackReviewButton"]
        XCTAssertTrue(review.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        XCTAssertFalse(app.buttons["proPurchase"].exists)
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        app.buttons["addAudioButton"].firstMatch.tap()
        app.buttons["connectionLocalFolderButton"].tap()
        app.buttons["localFilesSelectButton"].tap()
        app.buttons["localFileSelection_Music Folder"].tap()
        let share = app.buttons["localFilesBatchShareButton"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let close = app.buttons["closeProOffer"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["proFeatureTitle"].label, "Share multiple files")
        XCTAssertFalse(app.otherElements["ActivityListView"].exists)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(share.isHittable)
    }

    func testProBatchSaveAndRenameKeepReviewSelectionIntact() {
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        launchWithFolders()
        editTrack("UI Test.m4a", prefix: "First ")
        app.buttons["folderRow_Music Folder"].tap()
        editTrack("Folder Track.m4a", prefix: "Second ")
        app.navigationBars["Music Folder"].buttons.element(boundBy: 0).tap()
        app.buttons["reviewButton"].tap()
        let save = app.buttons["confirmSaveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertEqual(save.label, "Batch save · Pro")
        save.tap()
        let close = app.buttons["closeProOffer"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["proFeatureTitle"].label, "Save selected tracks")
        capture("pro-unlock-en")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewSelect_'"))
        XCTAssertEqual(rows.count, 2)
        rows.firstMatch.tap()
        XCTAssertEqual(save.label, "Save changes")
        app.buttons["reviewMoreOptionsButton"].tap()
        app.buttons["reviewFilenameMenu"].tap()
        app.buttons["Title · Pro"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["reviewSelectionSummary"].label.hasPrefix("1/2 selected"))
        XCTAssertTrue(app.staticTexts["reviewBackupAccess"].exists)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 1")
    }

    func testProRenameAndBackupRestoreRequireUnlockAndConfirmation() {
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        app.launchArguments.append("--ui-testing-backup-history")
        launchWithAudio()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["renameOnSaveButton"].tap()
        app.buttons["filenamePolicy_artistTitle"].tap()
        let close = app.buttons["closeProOffer"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["filenamePolicyExample"].label, "Track01.flac → Track01.flac")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["backupHistoryButton"].tap()
        app.buttons["Restore original"].firstMatch.tap()
        let restore = app.buttons["confirmRestoreButton"]
        XCTAssertTrue(restore.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        restore.tap()
        let buy = app.buttons["proPurchase"]
        XCTAssertTrue(buy.waitForExistence(timeout: 5))
        buy.tap()
        XCTAssertTrue(buy.waitForNonExistence(timeout: 5))
        XCTAssertEqual(restore.label, "Confirm restore")
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Restored 2"].waitForExistence(timeout: 8))
    }

    func testSlowPaywallStaysInSettingsUntilReady() {
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        app.launchArguments.append("--ui-testing-delay-paywall")
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        let row = app.buttons["proSettingsButton"]
        let loading = NSPredicate(format: "value == %@", "Loading")
        settings.tap()
        row.tap()
        expectation(for: loading, evaluatedWith: row)
        waitForExpectations(timeout: 2)
        XCTAssertFalse(app.buttons["proRestore"].exists)
        XCTAssertFalse(app.buttons["proRetry"].exists)

        // Leaving Settings cancels the pending navigation, even if the request finishes.
        app.tabBars.buttons["Home"].tap()
        settings.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertEqual(row.value as? String, "Unlock")
        row.tap()
        XCTAssertTrue(app.buttons["proPurchase"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 3))
    }

    #if DEBUG
    func testDebugProModeKeepsLibraryAndPaywallAcrossRelaunch() {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        launchWithAudio()
        let track = app.buttons["audioRow_UI Test.m4a"]
        let row = app.buttons["proSettingsButton"]
        let picker = app.buttons["debugProModePicker"]
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        app.tabBars.buttons["设置"].tap()
        XCTAssertEqual(row.value as? String, "永久版")
        picker.tap()
        app.buttons["强制免费版"].tap()
        XCTAssertEqual(row.value as? String, "解锁")
        capture("debug-pro-free-zh")
        row.tap()
        XCTAssertTrue(app.buttons["proPurchase"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["首页"].tap()
        XCTAssertTrue(track.exists)

        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-with-audio" }
        app.launch()
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        app.tabBars.buttons["设置"].tap()
        XCTAssertEqual(row.value as? String, "解锁")
        picker.tap()
        app.buttons["强制 Pro 版"].tap()
        XCTAssertEqual(row.value as? String, "永久版")
        picker.tap()
        app.buttons["跟随 StoreKit"].tap()
        XCTAssertEqual(row.value as? String, "永久版")
    }
    #endif

    private func checkProPolicyLinks(privacy: String, terms: String) {
        for (id, title) in [("pro-privacyLink", privacy), ("pro-termsLink", terms)] {
            let link = app.links[id]
            XCTAssertTrue(link.isHittable, id)
            XCTAssertEqual(link.label, title)
        }
    }

    private func startLifetimeStoreKitSession() throws -> SKTestSession {
        let configuration = """
        {
          "identifier": "84315110-62C8-47D4-8A12-6422FEF862C0",
          "products": [{
            "displayPrice": "3.21", "familyShareable": false, "internalID": "6852336944",
            "localizations": [{"description": "Lifetime access", "displayName": "MusTag Pro Test", "locale": "en_US"}],
            "productID": "app.mustag.pro.lifetime", "referenceName": "MusTag Pro Test", "type": "NonConsumable"
          }],
          "settings": {"_locale": "en_US", "_storefront": "USA"},
          "nonRenewingSubscriptions": [], "subscriptionGroups": [], "version": {"major": 3, "minor": 0}
        }
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".storekit")
        try configuration.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        addTeardownBlock { [app] in
            app?.terminate()
            session.clearTransactions()
            session.resetToDefaultState()
        }
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        app.launchArguments.append("--ui-testing-storekit")
        return session
    }

    func testStoreKitLifetimePurchaseRelaunchRestoreAndRefund() throws {
        let session = try startLifetimeStoreKitSession()
        let active = app.descendants(matching: .any)["proActive"].firstMatch
        let buy = app.buttons["proPurchase"]
        func openPro() {
            app.launch()
            app.buttons["Settings"].firstMatch.tap()
            app.buttons["proSettingsButton"].tap()
        }
        openPro()
        XCTAssertTrue(buy.waitForExistence(timeout: 10))
        XCTAssertTrue(buy.label.contains("$3.21"), "Only purchase the local StoreKit test product")
        capture("storekit-offer")
        buy.tap()
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        let transaction = try XCTUnwrap(session.allTransactions().first)
        XCTAssertEqual(transaction.productIdentifier, "app.mustag.pro.lifetime")
        app.terminate()
        openPro()
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        XCTAssertFalse(buy.exists)
        app.buttons["proRestore"].tap()
        let notice = app.staticTexts["proNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertEqual(notice.label, "Lifetime purchase restored.")
        capture("storekit-restored")
        try session.refundTransaction(identifier: transaction.identifier)
        XCTAssertTrue(active.waitForNonExistence(timeout: 10))
        XCTAssertTrue(buy.waitForExistence(timeout: 10))
        XCTAssertTrue(buy.isHittable)

        session.askToBuyEnabled = true
        XCTAssertTrue(buy.label.contains("$3.21"))
        buy.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertEqual(notice.label, "Request sent. Pro unlocks after confirmation.")
        XCTAssertFalse(active.exists)
        XCTAssertTrue(buy.isHittable && buy.isEnabled)
        capture("storekit-pending")
        let pending = try XCTUnwrap(session.allTransactions().first { $0.identifier != transaction.identifier })
        try session.approveAskToBuyTransaction(identifier: pending.identifier)
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        XCTAssertFalse(notice.exists)
        XCTAssertFalse(buy.exists)
    }

    func testStoreKitRetryAfterPendingRequestWithoutApprovalUpdate() throws {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        let session = try startLifetimeStoreKitSession()
        session.askToBuyEnabled = true
        app.launch()
        app.buttons["设置"].firstMatch.tap()
        let row = app.buttons["proSettingsButton"]
        row.tap()
        let buy = app.buttons["proPurchase"]
        let notice = app.staticTexts["proNotice"]
        let active = app.descendants(matching: .any)["proActive"].firstMatch
        func requestPurchase() throws -> SKTestTransaction {
            XCTAssertTrue(buy.waitForExistence(timeout: 10))
            XCTAssertTrue(buy.label.contains("3.21"), "Only purchase the local StoreKit test product")
            buy.tap()
            XCTAssertTrue(notice.waitForExistence(timeout: 10))
            XCTAssertEqual(notice.label, "购买请求已发送，确认后将自动解锁 Pro。")
            XCTAssertFalse(active.exists)
            XCTAssertTrue(buy.isEnabled && buy.isHittable)
            XCTAssertEqual(session.allTransactions().count, 1)
            let pending = try XCTUnwrap(session.allTransactions().first)
            XCTAssertEqual(pending.productIdentifier, "app.mustag.pro.lifetime")
            XCTAssertTrue(pending.pendingAskToBuyConfirmation)
            return pending
        }

        let first = try requestPurchase()
        capture("storekit-request-sent")
        // Model a silent removal. Xcode's decline API can emit a verified purchase.
        try session.deleteTransaction(identifier: first.identifier)
        XCTAssertTrue(session.allTransactions().isEmpty)
        app.buttons["proRestore"].tap()
        XCTAssertTrue(notice.wait(for: \.label, toEqual: "未找到永久买断记录。", timeout: 10))
        XCTAssertFalse(active.exists)
        XCTAssertTrue(buy.isHittable && buy.isEnabled)
        capture("storekit-retry-available")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(row.value as? String, "解锁")
        row.tap()
        XCTAssertTrue(buy.waitForExistence(timeout: 10))
        XCTAssertFalse(notice.exists)
        let retry = try requestPurchase()
        try session.approveAskToBuyTransaction(identifier: retry.identifier)
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        XCTAssertFalse(buy.exists)
        XCTAssertFalse(notice.exists)
        capture("storekit-retry-approved")
    }

    func testLifetimeProStatusAndRestore() {
        app.launchEnvironment["MUSTAG_UI_TEST_PRO"] = "0"
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let row = app.buttons["proSettingsButton"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let purchase = app.buttons["proPurchase"]
        XCTAssertTrue(purchase.waitForExistence(timeout: 5))
        XCTAssertTrue(purchase.label.contains("$4.99"))
        checkProPolicyLinks(privacy: "Privacy policy", terms: "Terms of use")
        capture("pro-unlock-en")
        let restore = app.buttons["proRestore"]
        restore.tap()
        let notice = app.staticTexts["proNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 3))
        XCTAssertEqual(notice.label, "No lifetime purchase found.")
        purchase.tap()
        XCTAssertTrue(app.descendants(matching: .any)["proActive"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(purchase.exists)
        restore.tap()
        XCTAssertEqual(notice.label, "Lifetime purchase restored.")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(row.value as? String, "Lifetime")
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.buttons["addAudioButton"].firstMatch.waitForExistence(timeout: 3))
    }

    func testLocalizedSettingsLinks() throws {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }

        for chinese in [false, true] {
            XCUIDevice.shared.appearance = chinese ? .light : .dark
            if chinese {
                app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
                app.launch()
            }
            app.tabBars.buttons[chinese ? "设置" : "Settings"].tap()
            let links = [("privacyLink", chinese ? "隐私政策" : "Privacy policy"),
                         ("termsLink", chinese ? "用户条款" : "Terms of use"),
                         ("supportLink", chinese ? "技术支持" : "Technical support")]
            for (id, title) in links {
                let link = app.links[id]
                for _ in 0..<3 where !link.isHittable { app.swipeUp() }
                XCTAssertTrue(link.isHittable, id)
                XCTAssertEqual(link.label, title)
            }
            let feedback = app.buttons["feedbackButton"]
            for _ in 0..<3 where !feedback.isHittable { app.swipeUp() }
            XCTAssertTrue(feedback.isHittable)
            XCTAssertEqual(feedback.label, chinese ? "遇到问题联系我" : "Report a problem by email")
            XCTAssertLessThan(app.links["supportLink"].frame.maxY, feedback.frame.midY)
            capture(chinese ? "settings-links-zh" : "settings-links-en")
            try app.performAccessibilityAudit(for: .textClipped)
        }
    }

    #if targetEnvironment(simulator)
    func testFeedbackWithoutEmailAppShowsContactAndVersions() throws {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.tabBars.buttons["设置"].tap()
        let feedback = app.buttons["feedbackButton"]
        for _ in 0..<3 where !feedback.isHittable { app.swipeUp() }
        feedback.tap()
        let alert = app.alerts["无法打开邮件应用"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let message = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined()
        XCTAssertTrue(message.contains("support@netmusicapp.com"))
        XCTAssertTrue(message.contains("MusTag "))
        XCTAssertTrue(message.contains(UIDevice.current.systemVersion))
        XCTAssertTrue(alert.buttons["复制邮箱地址"].isHittable)
        XCTAssertTrue(alert.buttons["复制版本信息"].isHittable)
        capture("settings-feedback-fallback-zh")
        alert.buttons["取消"].tap()
        XCTAssertTrue(feedback.isHittable)
    }
    #endif

    func testLicensesAreReadableOffline() {
        app.tabBars.buttons["Settings"].tap()
        let licenses = app.buttons["licensesButton"]
        if !licenses.isHittable { app.swipeUp() }
        XCTAssertTrue(licenses.waitForExistence(timeout: 5))
        licenses.tap()
        app.buttons["taglibLicenseButton"].tap()
        let text = app.staticTexts["licenseText"]
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        XCTAssertTrue(text.label.localizedCaseInsensitiveContains("Mozilla Public License"))
        for name in ["Ogg", "Vorbis", "Opus", "OpusFile", "WavPack", "MonkeysAudio"] {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            let link = app.buttons["license-" + name]
            if !link.isHittable { app.swipeUp() }
            link.tap()
            XCTAssertTrue(text.waitForExistence(timeout: 3))
            XCTAssertTrue(text.label.localizedCaseInsensitiveContains("Redistribution and use"), name)
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let smb = app.buttons["SMBClient · MIT"]
        if !smb.isHittable { app.swipeUp() }
        smb.tap()
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        XCTAssertTrue(text.label.contains("MIT License"))
    }

    func testFilenameSettingPersistsAndUndoRestoresOriginalName() throws {
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        launchWithAudio()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["renameOnSaveButton"].tap()
        let example = app.staticTexts["filenamePolicyExample"]
        XCTAssertEqual(example.label, "Track01.flac → Track01.flac")
        app.buttons["filenamePolicy_artistTitle"].tap()
        XCTAssertEqual(example.label, "Track01.flac → Jay Chou - Sunny Day.flac")
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-with-audio" }
        app.launch()
        let original = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(original.waitForExistence(timeout: 10))
        original.tap()
        let title = app.descendants(matching: .any)["tag_title"].firstMatch
        title.tap()
        title.typeText("Concert")
        let name = "Test artist - " + (try XCTUnwrap(title.value as? String)) + ".m4a"
        dismissFormKeyboard()
        app.buttons["trackReviewButton"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
        app.buttons["confirmSaveButton"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 5))
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["audioRow_" + name].waitForExistence(timeout: 5))
        app.tabBars.buttons["Settings"].tap()
        app.buttons["backupHistoryButton"].tap()
        app.buttons["Restore original"].firstMatch.tap()
        let diff = app.descendants(matching: .any)["restoreFilenameDiff"].firstMatch
        XCTAssertTrue(diff.waitForExistence(timeout: 5))
        XCTAssertTrue(diff.label.contains(name + " → UI Test.m4a"))
        app.buttons["confirmRestoreButton"].tap()
        XCTAssertTrue(app.staticTexts["Restored"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(original.waitForExistence(timeout: 5))
    }

    func testSaveWithTrackNumberAndTitle() throws {
        launchWithAudio()
        let row = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let title = app.descendants(matching: .any)["tag_title"].firstMatch
        title.tap()
        title.typeText("Concert")
        let expectedName = "03 - " + (try XCTUnwrap(title.value as? String)) + ".m4a"
        dismissFormKeyboard()
        let track = app.descendants(matching: .any)["tag_trackNumber"].firstMatch
        reveal(track)
        track.tap()
        track.typeText("3/12")
        dismissFormKeyboard()
        app.buttons["trackReviewButton"].tap()
        app.buttons["reviewMoreOptionsButton"].tap()
        app.buttons["reviewFilenameMenu"].tap()
        app.buttons["Track number - Title"].tap()
        XCTAssertTrue(app.staticTexts[expectedName].waitForExistence(timeout: 5))
        app.buttons["confirmSaveButton"].tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 10))
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["audioRow_" + expectedName].waitForExistence(timeout: 10))
    }

    func testReviewFilenameOverrideKeepNameAndRevertTitle() throws {
        launchWithAudio()
        let song = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(song.waitForExistence(timeout: 10))
        song.tap()
        let title = app.descendants(matching: .any)["tag_title"].firstMatch
        title.tap()
        title.typeText("Edited")
        let name = (try XCTUnwrap(title.value as? String)) + ".m4a"
        dismissFormKeyboard()
        app.buttons["trackReviewButton"].tap()
        let toggle = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewToggleName_'")).firstMatch
        XCTAssertFalse(toggle.exists)
        app.buttons["reviewMoreOptionsButton"].tap()
        app.buttons["reviewFilenameMenu"].tap()
        app.buttons["Title"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertFalse(app.staticTexts[name].exists)
        XCTAssertTrue(toggle.label.contains("Use rename rule"))
        toggle.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewRevertField_' AND identifier ENDSWITH '_title'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 3))
        XCTAssertFalse(toggle.exists)
        XCTAssertFalse(app.staticTexts[name].exists)
        app.buttons["Done"].tap()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["renameOnSaveButton"].tap()
        XCTAssertEqual(app.staticTexts["filenamePolicyExample"].label, "Track01.flac → Track01.flac")
    }

    func testSaveRenamesWhenOnlyNonTitleTagChanges() throws {
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        launchWithAudio()
        let song = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(song.waitForExistence(timeout: 10))
        song.tap()
        let album = app.descendants(matching: .any)["tag_album"].firstMatch
        reveal(album)
        album.tap()
        album.typeText(" Deluxe")
        dismissFormKeyboard()
        app.buttons["trackReviewButton"].tap()
        app.buttons["reviewMoreOptionsButton"].tap()
        app.buttons["reviewFilenameMenu"].tap()
        app.buttons["Title"].tap()
        let expectedName = "Original title.m4a"
        XCTAssertTrue(app.staticTexts[expectedName].waitForExistence(timeout: 5))
        app.buttons["confirmSaveButton"].tap()
        XCTAssertTrue(app.staticTexts[expectedName].waitForExistence(timeout: 10))
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["audioRow_" + expectedName].waitForExistence(timeout: 5))
    }

    func testManualEditReviewSaveAndRestoreRealAudio() throws {
        launchWithAudio()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        capture("01-library")
        audio.tap()
        let title = app.descendants(matching: .any).matching(identifier: "tag_title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        capture("02-editor")
        title.tap()
        let originalTitle = "Original title"
        let insertedText = "Edited "
        title.typeText(insertedText)
        let editedTitle = try XCTUnwrap(title.value as? String)
        XCTAssertNotEqual(editedTitle, originalTitle)
        XCTAssertTrue(editedTitle.contains(insertedText))
        XCTAssertTrue(editedTitle.contains(originalTitle))
        XCTAssertEqual(editedTitle.count, originalTitle.count + insertedText.count)
        dismissFormKeyboard()
        app.tabBars.buttons["Connections"].tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 3))
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 3))
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertEqual(title.value as? String, editedTitle,
                       "Switching tabs must keep the current editor and its draft")
        app.buttons["trackReviewButton"].tap()
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Original title"].exists)
        XCTAssertTrue(app.staticTexts[editedTitle].exists)
        capture("03-review")
        app.buttons["confirmSaveButton"].tap()
        let review = app.buttons["trackReviewButton"]
        expectation(for: NSPredicate(format: "exists == true AND enabled == false"), evaluatedWith: review)
        waitForExpectations(timeout: 15)
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts[editedTitle].waitForExistence(timeout: 3))
        app.tabBars.buttons["Connections"].tap()
        let localFiles = app.buttons["Local music folder"]
        XCTAssertTrue(localFiles.waitForExistence(timeout: 3))
        localFiles.tap()
        XCTAssertTrue(app.navigationBars["Local files"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "localFileRow_UI Test.m4a").firstMatch.waitForExistence(timeout: 5),
                      "Local files must show the saved song at the library root")
        XCTAssertTrue(app.buttons["refreshLocalFilesButton"].exists)
        capture("16-saved-audio-local-location")
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.staticTexts[editedTitle].waitForExistence(timeout: 3),
                      "Opening the local file location must keep the saved edit")
        app.tabBars.buttons["Settings"].tap()
        app.buttons["backupHistoryButton"].tap()
        let restore = app.buttons["Restore original"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 3))
        restore.tap()
        XCTAssertTrue(app.navigationBars["Restore preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[editedTitle].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[originalTitle].exists)
        capture("restore-preview")
        app.buttons["confirmRestoreButton"].tap()
        XCTAssertTrue(app.staticTexts["Restored"].waitForExistence(timeout: 15))
        app.navigationBars["Undo changes"].buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.staticTexts["Original title"].waitForExistence(timeout: 5))
    }

    func testIdentifyWithoutKeyOpensSettingsFromEditor() {
        launchWithAudio()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        selectRecognitionService("AcoustID")
        let licenses = app.buttons["licensesButton"]
        if !licenses.isHittable { app.swipeUp() }
        licenses.tap()
        XCTAssertTrue(app.navigationBars["Acknowledgements"].waitForExistence(timeout: 3))
        app.tabBars.buttons["Home"].tap()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Acknowledgements"].waitForExistence(timeout: 3),
                      "Normal tab switching must preserve the settings navigation stack")
        app.tabBars.buttons["Home"].tap()
        audio.tap()
        app.buttons["trackIdentifyButton"].tap()
        let status = app.descendants(matching: .any).matching(identifier: "recognitionStatus").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Settings"].exists,
                      "Missing credentials must open the settings root, not its previous subpage")
        XCTAssertEqual(status.value as? String, "Key required")
        XCTAssertTrue(app.secureTextFields["apiKeyField"].exists)
        XCTAssertTrue(app.tabBars.buttons["Settings"].isSelected)
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["UI Test.m4a"].exists)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
    }

    func testRecognitionServiceSwitchShowsOnlyTheRequiredCredentials() {
        app.tabBars.buttons["Settings"].tap()
        let status = app.descendants(matching: .any).matching(identifier: "recognitionStatus").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.value as? String, "No API key needed")
        XCTAssertFalse(app.secureTextFields["apiKeyField"].exists)

        selectRecognitionService("AcoustID")
        XCTAssertEqual(status.value as? String, "Key required")
        XCTAssertTrue(app.secureTextFields["apiKeyField"].exists)
        app.tabBars.buttons["Home"].tap()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.value as? String, "Key required")

        selectRecognitionService("ShazamKit")
        XCTAssertEqual(status.value as? String, "No API key needed")
        XCTAssertFalse(app.secureTextFields["apiKeyField"].exists)
        app.tabBars.buttons["Home"].tap()
    }

    func testTaskCapsuleFollowsTabsAndStopsConcurrentRecognitionFromDetails() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-folders", "--ui-testing-shazam", "--ui-testing-pending-match"]
        app.launch()
        let capsule = app.buttons["activeTaskDetailsButton"]
        let identify = app.buttons["identifyButton"]
        XCTAssertTrue(identify.waitForExistence(timeout: 15))
        XCTAssertFalse(capsule.exists)
        identify.tap()
        XCTAssertTrue(capsule.waitForExistence(timeout: 5))
        XCTAssertFalse(identify.exists)
        for tab in ["Connections", "Settings"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(capsule.isHittable)
        }
        capture("task-capsule-identifying")
        capsule.tap()
        XCTAssertTrue(app.navigationBars["Task details"].waitForExistence(timeout: 5))
        let files = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "activeTaskFile_"))
        XCTAssertEqual(files.count, 3)
        capture("task-details-identifying")
        app.buttons["taskDetailsStopButton"].tap()
        XCTAssertTrue(capsule.waitForNonExistence(timeout: 8))
        app.tabBars.buttons["Home"].tap()
        checkMatchCard(nil)
        XCTAssertTrue(identify.isHittable)
    }

    func testTaskCapsuleAtAccessibilitySizeKeepsControlsSeparate() {
        let appearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .light
        defer { XCUIDevice.shared.appearance = appearance }
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-shazam", "--ui-testing-pending-match",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let identify = app.buttons["identifyButton"]
        XCTAssertTrue(identify.waitForExistence(timeout: 15))
        identify.tap()
        let capsule = app.buttons["activeTaskDetailsButton"]
        let stop = app.buttons["activeTaskStopButton"]
        XCTAssertTrue(capsule.waitForExistence(timeout: 5))
        XCTAssertTrue(capsule.isHittable)
        XCTAssertTrue(stop.isHittable)
        XCTAssertGreaterThanOrEqual(stop.frame.width, 44)
        XCTAssertLessThanOrEqual(capsule.frame.maxX, stop.frame.minX + 1)
        capture("task-capsule-accessibility-light")
        stop.tap()
        checkMatchCard(nil)
        XCTAssertFalse(capsule.exists)
    }

    func testEditorShowsPendingChangesAndRevertsOneField() {
        let appearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = appearance }
        XCUIDevice.shared.appearance = .light
        app.launchArguments = ["--ui-testing", "--ui-testing-shazam", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        launchWithAudio()
        let song = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(song.waitForExistence(timeout: 10))
        song.tap()
        let review = app.buttons["trackReviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertFalse(review.isEnabled)
        capture("editor-empty-zh")
        app.navigationBars["编辑标签"].buttons.element(boundBy: 0).tap()
        app.buttons["identifyButton"].tap()
        checkMatchCard(nil)
        song.tap()
        let pending = app.staticTexts["trackPendingChanges"]
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        XCTAssertEqual(pending.label, "8 项修改待确认")
        XCTAssertTrue(review.isEnabled)
        capture("editor-match-zh")
        XCUIDevice.shared.appearance = .dark
        let cover = app.buttons["trackCoverPreview"]
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        capture("editor-match-dark-zh")
        cover.tap()
        let done = app.buttons["artworkPreviewDoneButton"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        let title = app.descendants(matching: .any)["tag_title"].firstMatch
        XCTAssertEqual(title.value as? String, "Shazam matched title")
        title.swipeLeft()
        let revert = app.buttons["trackRevert_title"]
        XCTAssertTrue(revert.waitForExistence(timeout: 3))
        revert.tap()
        XCTAssertEqual(title.value as? String, "Original title")
        XCTAssertEqual(pending.label, "7 项修改待确认")
        XCTAssertTrue(review.isEnabled)
        let artist = app.descendants(matching: .any)["tag_artist"].firstMatch
        XCTAssertEqual(artist.value as? String, "Shazam matched artist")
        XCTAssertTrue(cover.isHittable)
    }

    func testEditorAtAccessibilitySize() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        launchWithAudio()
        let song = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(song.waitForExistence(timeout: 10))
        song.tap()
        let review = app.buttons["trackReviewButton"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        capture("editor-large")
        try app.performAccessibilityAudit(for: .textClipped)
        let album = app.descendants(matching: .any)["tag_album"].firstMatch
        reveal(album)
        album.tap()
        album.typeText(" New")
        XCTAssertFalse(review.exists)
        XCTAssertTrue(app.buttons["dismissKeyboardButton"].isHittable)
        app.buttons["dismissKeyboardButton"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        XCTAssertTrue(review.isEnabled)
        capture("editor-large-edit")
        let choose = app.buttons["chooseCoverFromFiles"]
        reveal(choose)
        XCTAssertTrue(choose.isHittable)
        capture("editor-large-cover")
        choose.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        cancel.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertTrue(review.isEnabled)
    }

    func testShazamChoicesKeepRecognitionAndLetUsersReviewTheCoverSource() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--ui-testing-with-audio", "--ui-testing-shazam",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        app.tabBars.buttons["设置"].tap()
        let rules = app.buttons["matchingRulesButton"]
        reveal(rules)
        rules.tap()
        let details = app.switches["lookUpAppleMusic"], covers = app.switches["downloadMatchedCovers"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        reveal(covers)
        XCTAssertEqual(details.value as? String, "1")
        XCTAssertEqual(covers.value as? String, "1")
        capture("shazam-choices-zh")
        details.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", "0"), evaluatedWith: details)
        waitForExpectations(timeout: 3)
        app.tabBars.buttons["首页"].tap()
        app.buttons["identifyButton"].tap()
        checkMatchCard(nil)
        app.buttons["reviewButton"].tap()
        XCTAssertTrue(app.staticTexts["reviewContentRights"].waitForExistence(timeout: 5))
        let source = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewCoverSource_'")).firstMatch
        XCTAssertEqual(source.label, "来自 Shazam 的封面")
        capture("shazam-review-zh")
        app.buttons["取消"].tap()
        audio.tap()
        let choose = app.buttons["chooseCoverFromFiles"]
        reveal(choose)
        XCTAssertTrue(choose.isHittable)
        XCTAssertEqual(app.staticTexts["draftCoverSource"].label, "来自 Shazam 的封面")
        capture("shazam-cover-zh")
        app.buttons["resetArtworkButton"].tap()
        XCTAssertTrue(app.staticTexts["draftCoverSource"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["trackReviewButton"].isEnabled)
    }

    func testShazamRecognizesWithoutKeyAndKeepsResultsInDraftUntilSaved() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-shazam"]
        app.launch()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        let status = app.descendants(matching: .any).matching(identifier: "recognitionStatus").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.value as? String, "No API key needed")
        XCTAssertFalse(app.secureTextFields["apiKeyField"].exists)
        app.tabBars.buttons["Home"].tap()

        app.buttons["identifyButton"].tap()
        checkMatchCard()
        let review = app.buttons["reviewButton"]
        XCTAssertTrue(review.isEnabled)
        review.tap()
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Original title"].exists)
        XCTAssertTrue(app.staticTexts["Shazam matched title"].exists)
        XCTAssertTrue(app.staticTexts["reviewContentRights"].exists)
        XCTAssertTrue(app.staticTexts["Cover from Apple Music"].exists)
        capture("apple-music-review-en")
        let reviewLink = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "reviewDraftAppleMusicLink_")).firstMatch
        XCTAssertTrue(reviewLink.exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(review.isEnabled)

        audio.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "draftAppleMusicLink").firstMatch.waitForExistence(timeout: 5))
        let details = app.buttons["shazamMetadataDetailsButton"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        let detailsDone = app.buttons["shazamMetadataDetailsDoneButton"]
        XCTAssertTrue(detailsDone.waitForExistence(timeout: 5))
        for (field, value) in [("subtitle", "Shazam supplementary details"),
                               ("isrc", "USAAA2600001"), ("appleMusicID", "456"),
                               ("releaseDate", "1998")] {
            let row = app.descendants(matching: .any).matching(identifier: "shazamMetadata_\(field)").firstMatch
            for _ in 0..<4 where !row.isHittable { app.swipeUp() }
            XCTAssertTrue(row.isHittable, field)
            XCTAssertEqual(row.value as? String, value, field)
        }
        detailsDone.tap()
        for (field, value) in [("title", "Shazam matched title"), ("artist", "Shazam matched artist"),
                               ("album", "Test album"), ("albumArtist", "Album artist"),
                               ("year", "1998"), ("trackNumber", "7"), ("discNumber", "2"), ("genre", "Pop")] {
            let input = app.descendants(matching: .any).matching(identifier: "tag_\(field)").firstMatch
            for _ in 0..<5 where !input.exists { app.swipeUp() }
            XCTAssertTrue(input.exists, field)
            XCTAssertEqual(input.value as? String, value, field)
        }
        let candidate = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "metadataCandidate_", "Test album")).firstMatch
        for _ in 0..<7 where !candidate.isHittable { app.swipeUp() }
        XCTAssertTrue(candidate.isHittable)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "metadataCandidate_")).count, 1,
                       "The Shazam match and its Apple Music details must share one candidate")
        XCTAssertTrue(candidate.isSelected)
        XCTAssertTrue(candidate.label.contains("Apple Music"))
        XCTAssertTrue(candidate.label.contains("Year 1998"))
        XCTAssertTrue(candidate.label.contains("Disc 2"))
        XCTAssertTrue(candidate.label.contains("Track 7"))
        XCTAssertFalse(candidate.label.contains("%"), "Shazam must not be presented as an AcoustID similarity score")
        let appleMusicLink = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "appleMusicLink_")).firstMatch
        XCTAssertTrue(appleMusicLink.exists)
        XCTAssertEqual(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "appleMusicLink_")).count, 1)
        XCTAssertEqual(candidate.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "appleMusicLink_")).count, 0,
            "The Apple Music link must be separate from applying a candidate")
        capture("11-shazam-candidate")
        app.buttons["trackReviewButton"].tap()
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 5))
        app.buttons["confirmSaveButton"].tap()
        let trackReview = app.buttons["trackReviewButton"]
        expectation(for: NSPredicate(format: "exists == true AND enabled == false"), evaluatedWith: trackReview)
        waitForExpectations(timeout: 15)
    }

    func testMatchRulesKeepTheOriginalReleaseAndAllowASingleTrackOverride() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-shazam", "--ui-testing-shazam-album-conflict"]
        app.launch()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        app.buttons["matchingRulesButton"].tap()
        let release = app.switches["protectMetadata_release"]
        XCTAssertFalse(release.exists)
        app.descendants(matching: .any).matching(identifier: "matchingRule_keepSelected").firstMatch.tap()
        XCTAssertTrue(release.waitForExistence(timeout: 5))
        for group in ["artwork", "genre", "titleAndArtist"] {
            XCTAssertTrue(app.switches["protectMetadata_\(group)"].exists)
        }
        // SwiftUI exposes the entire form row as the switch's accessibility frame.
        release.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", "1"), evaluatedWith: release)
        waitForExpectations(timeout: 3)

        app.tabBars.buttons["Home"].tap()
        app.buttons["identifyButton"].tap()
        checkMatchCard()
        audio.tap()
        XCTAssertEqual(app.buttons["trackIdentifyButton"].label, "Re-match")
        assertEditorTags([("title", "Shazam matched title"), ("album", "Test album"), ("year", ""), ("trackNumber", ""), ("discNumber", "")])

        let candidateID = "shazam:appleMusic:456"
        let retained = app.staticTexts["retainedMetadata_\(candidateID)"]
        let override = app.buttons["useAllMatchedInfo_\(candidateID)"]
        reveal(override)
        XCTAssertTrue(retained.label.contains("Album and release information"))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "metadataCandidate_")).count, 1)
        override.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: override)
        waitForExpectations(timeout: 15)
        assertEditorTags([("album", "Different catalog album"), ("albumArtist", "Album artist"),
                          ("year", "1998"), ("trackNumber", "7"), ("discNumber", "2")])
        XCTAssertTrue(app.buttons["trackReviewButton"].isEnabled)
        app.tabBars.buttons["Settings"].tap()
        XCTAssertEqual(release.value as? String, "1")
    }

    func testScrapeScopeSettingControlsBatchAndPersistsAcrossRelaunch() {
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launchArguments += ["--ui-testing-with-complete-tags", "--ui-testing-shazam"]
        launchWithFolders()

        app.tabBars.buttons["Settings"].tap()
        let scopeButton = app.buttons["scrapeScopeButton"]
        XCTAssertTrue(scopeButton.waitForExistence(timeout: 5))
        XCTAssertEqual(scopeButton.value as? String, "Missing tags or cover only")

        app.tabBars.buttons["Home"].tap()
        let folder = app.buttons["folderRow_Music Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 15))
        folder.tap()
        let completeTrack = app.buttons["audioRow_Folder Track.m4a"]
        XCTAssertTrue(completeTrack.waitForExistence(timeout: 5))

        // Under default missingOnly, complete Folder Track is skipped while incomplete Nested Track is matched.
        app.buttons["identifyButton"].tap()
        checkMatchCard(skipped: 1)
        let notice = app.alerts["Notice"]
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 1")

        // Now both tracks in Music Folder have complete metadata, so missingOnly skips both.
        app.buttons["identifyButton"].tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        let allSkipped = notice.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Skipped (complete tags): 2")).firstMatch
        XCTAssertTrue(allSkipped.exists)
        XCTAssertTrue(allSkipped.label.contains("No tracks are missing tags or cover art"))
        notice.buttons["OK"].tap()

        // Single-track detail re-match still works on a complete track even when scope is missingOnly.
        completeTrack.tap()
        let trackIdentify = app.buttons["trackIdentifyButton"]
        XCTAssertTrue(trackIdentify.waitForExistence(timeout: 5))
        XCTAssertEqual(trackIdentify.label, "Re-match")
        trackIdentify.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 15))
        XCTAssertTrue(notice.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Added to drafts: 1")).firstMatch.exists)
        notice.buttons["OK"].tap()
        app.buttons["trackMoreButton"].tap()
        app.buttons["Discard draft"].tap()
        app.buttons["Discard changes"].tap()
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()

        // Switch scraping scope to re-scrape all tracks and verify persistence across relaunch.
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(scopeButton.waitForExistence(timeout: 5))
        scopeButton.tap()
        let allOption = app.descendants(matching: .any).matching(identifier: "scrapeScope_all").firstMatch
        XCTAssertTrue(allOption.waitForExistence(timeout: 5))
        allOption.tap()
        app.navigationBars["Scraping scope"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(scopeButton.waitForExistence(timeout: 5))
        XCTAssertEqual(scopeButton.value as? String, "Re-scrape all tracks")

        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-with-folders" }
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(scopeButton.waitForExistence(timeout: 15))
        XCTAssertEqual(scopeButton.value as? String, "Re-scrape all tracks")

        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(folder.waitForExistence(timeout: 15))
        folder.tap()
        XCTAssertTrue(completeTrack.waitForExistence(timeout: 5))
        app.buttons["identifyButton"].tap()
        checkMatchCard(2)
        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 2")
    }

    func testAutomaticMatchingRanksCandidatesAndKeepsDraftUntilReviewSave() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-auto-match"]
        app.launch()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        let pendingHeader = app.descendants(matching: .any).matching(identifier: "pendingScrapeSectionHeader").firstMatch
        let scrapedHeader = app.descendants(matching: .any).matching(identifier: "scrapedSectionHeader").firstMatch
        XCTAssertTrue(pendingHeader.exists)
        XCTAssertFalse(scrapedHeader.exists)
        let batchReview = app.buttons["reviewButton"]
        XCTAssertFalse(batchReview.exists)
        app.buttons["identifyButton"].tap()

        checkMatchCard()
        let notice = app.alerts["Notice"]
        XCTAssertTrue(scrapedHeader.waitForExistence(timeout: 5))
        XCTAssertFalse(pendingHeader.exists)
        XCTAssertTrue(batchReview.isEnabled)
        XCTAssertEqual(batchReview.label, "Review 1")
        batchReview.tap()
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["draftArtworkPreview"].exists, "AcoustID does not supply album artwork")
        XCTAssertTrue(app.staticTexts["Original title"].exists)
        XCTAssertTrue(app.staticTexts["Matched title"].exists)
        capture("09-auto-match-review")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(batchReview.waitForExistence(timeout: 3))
        XCTAssertTrue(batchReview.isEnabled, "Cancelling review must keep the automatic draft")

        audio.tap()
        let rematch = app.buttons["trackIdentifyButton"]
        XCTAssertEqual(rematch.label, "Re-match")
        rematch.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 15))
        XCTAssertTrue(notice.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Added to drafts: 1")).firstMatch.exists)
        notice.buttons["OK"].tap()
        let highID = "metadataCandidate_10000000-0000-0000-0000-000000000001"
        let lowID = "metadataCandidate_10000000-0000-0000-0000-000000000002"
        let high = app.buttons[highID]
        let low = app.buttons[lowID]
        for _ in 0..<6 where !low.isHittable { app.swipeUp() }
        XCTAssertTrue(high.exists)
        XCTAssertTrue(low.exists)
        XCTAssertTrue(high.label.contains("97.00%"))
        XCTAssertTrue(low.label.contains("89.00%"))
        XCTAssertTrue(high.isSelected, "The highest similarity must be selected by default")
        XCTAssertFalse(low.isSelected)
        let rankedIDs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "metadataCandidate_")).allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(rankedIDs, [highID, lowID])
        capture("10-auto-match-candidates")

        let review = app.buttons["trackReviewButton"]
        XCTAssertTrue(review.isEnabled)
        review.tap()
        XCTAssertTrue(app.buttons["confirmSaveButton"].waitForExistence(timeout: 5))
        app.buttons["confirmSaveButton"].tap()
        expectation(for: NSPredicate(format: "exists == true AND enabled == false"), evaluatedWith: review)
        waitForExpectations(timeout: 15)
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["Matched title"].waitForExistence(timeout: 5))
        XCTAssertFalse(batchReview.exists)
        XCTAssertTrue(scrapedHeader.exists)
    }

    func testSelectedReleaseCoverRequiresReviewThenSavesAndRestores() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-with-cover"]
        app.launch()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        audio.tap()
        let candidate = app.buttons["metadataCandidate_ui-cover-release"]
        reveal(candidate)
        XCTAssertTrue(candidate.isHittable)
        candidate.tap()
        let review = app.buttons["trackReviewButton"]
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: review)
        waitForExpectations(timeout: 10)
        review.tap()
        let newCover = app.buttons["draftArtworkPreview"]
        XCTAssertTrue(newCover.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Original cover"].exists)
        XCTAssertTrue(app.staticTexts["No cover"].exists)
        capture("04-cover-review")
        newCover.tap()
        let done = app.buttons["artworkPreviewDoneButton"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        done.tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        XCTAssertTrue(review.isEnabled, "Cancelling review must leave a pending draft")
        review.tap()
        app.buttons["confirmSaveButton"].tap()
        expectation(for: NSPredicate(format: "exists == true AND enabled == false"), evaluatedWith: review)
        waitForExpectations(timeout: 15)
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["backupHistoryButton"].tap()
        let restore = app.buttons["Restore original"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 3))
        restore.tap()
        let currentCover = app.buttons["restoreCurrentCover"]
        XCTAssertTrue(currentCover.waitForExistence(timeout: 5))
        reveal(currentCover)
        XCTAssertTrue(app.staticTexts["No cover"].exists)
        currentCover.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        app.buttons["confirmRestoreButton"].tap()
        XCTAssertTrue(app.staticTexts["Restored"].waitForExistence(timeout: 15))
        app.navigationBars["Undo changes"].buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Home"].tap()
        audio.tap()
        let noCover = app.staticTexts["No embedded cover"]
        for _ in 0..<5 where !noCover.isHittable { app.swipeUp() }
        XCTAssertTrue(noCover.exists)
        XCTAssertFalse(review.isEnabled)
    }

    func testBackupHistorySearchAndStatusFilters() {
        let appearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .light
        defer { XCUIDevice.shared.appearance = appearance }
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-backup-history"]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["backupHistoryButton"].tap()
        let restore = app.buttons["Restore original"]
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["All 2"].exists)
        assertNoBackupExportOrTypeLabels()
        capture("undo-history-light")
        app.buttons["Restored 1"].tap()
        XCTAssertTrue(app.staticTexts["Restored"].exists)
        XCTAssertFalse(restore.exists)
        app.buttons["Pending 1"].tap()
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        app.buttons["All 2"].tap()
        let restored = app.staticTexts["Restored"]
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        search.tap()
        for term in ["周杰伦", "zhoujielun", "zjl 2003"] {
            search.typeText(term)
            XCTAssertEqual(search.value as? String, term)
            XCTAssertTrue(restored.waitForNonExistence(timeout: 5))
            XCTAssertTrue(restore.exists)
            search.buttons["Clear text"].tap()
            XCTAssertTrue(restored.waitForExistence(timeout: 5))
        }
        app.buttons["Pending 1"].tap()
        search.tap()
        search.typeText("zjl missing")
        let reset = app.buttons["resetBackupSearch"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Restored"].exists)
    }

    func testRestorePreviewAtAccessibilitySize() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-backup-history",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let history = app.buttons["backupHistoryButton"]
        reveal(history)
        history.tap()
        let restore = app.buttons["Restore original"]
        reveal(restore)
        assertNoBackupExportOrTypeLabels()
        restore.tap()
        let draft = app.staticTexts["Restoring also discards this file’s unsaved draft changes."]
        reveal(draft)
        assertNoBackupExportOrTypeLabels()
        let longValue = app.staticTexts["Live recording from the evening concert"]
        reveal(longValue)
        XCTAssertGreaterThan(longValue.frame.height, 40)
        XCTAssertLessThanOrEqual(longValue.frame.maxX, app.frame.maxX)
        let confirm = app.buttons["confirmRestoreButton"]
        XCTAssertTrue(confirm.isHittable)
        XCTAssertTrue(confirm.isEnabled)
        capture("restore-preview-accessibility")
        confirm.tap()
        XCTAssertTrue(app.navigationBars["Undo changes"].waitForExistence(timeout: 10))
        XCTAssertTrue(restore.waitForNonExistence(timeout: 10))
    }

    func testDamagedSaveShowsRefusalWithoutExportOrTypeLabels() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-backup-history", "--ui-testing-damaged-undo"]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["backupHistoryButton"].tap()
        let restore = app.buttons["Restore original"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        assertNoBackupExportOrTypeLabels()
        restore.tap()
        let message = app.staticTexts["This save record is incomplete or damaged. Its changes cannot be undone."]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["confirmRestoreButton"].isEnabled)
        assertNoBackupExportOrTypeLabels()
    }

    func testPermanentDeletionRemovesUndoHistoryInChineseDarkMode() {
        let appearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = appearance }
        app.terminate()
        app.launchArguments = ["--ui-testing", "--ui-testing-with-audio", "--ui-testing-backup-history",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        app.launch()
        let song = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(song.waitForExistence(timeout: 15))
        song.swipeLeft()
        app.buttons["songDelete_UI Test.m4a"].tap()
        app.buttons["confirmLocalDeleteButton"].tap()
        let notice = app.alerts.firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 8))
        notice.buttons.firstMatch.tap()
        app.tabBars.buttons["设置"].tap()
        let history = app.buttons["backupHistoryButton"]
        reveal(history)
        history.tap()
        XCTAssertTrue(app.staticTexts["尚无已保存的修改"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["恢复原文件"].exists)
        assertNoBackupExportOrTypeLabels()
        capture("undo-empty-after-permanent-deletion-zh-dark")
    }

    private func assertNoBackupExportOrTypeLabels(file: StaticString = #filePath, line: UInt = #line) {
        for label in ["Export backup", "导出备份", "Full-file backup · older version", "完整文件备份 · 旧版",
                      "Metadata backup · tags and covers", "元数据包 · 标签和封面"] {
            XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label))
                .firstMatch.exists, label, file: file, line: line)
        }
    }

    private func selectReviewFilter(_ filter: String) {
        let menu = app.buttons["reviewFilterMenu"]
        if !menu.wait(for: \.isHittable, toEqual: true, timeout: 2) {
            reveal(menu, towardTop: true)
        }
        menu.tap()
        app.buttons["reviewFilter_" + filter].tap()
    }

    private func performReviewOption(_ identifier: String) {
        app.buttons["reviewMoreOptionsButton"].tap()
        app.buttons[identifier].tap()
    }

    private func assertSelectionTitle(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.navigationBars.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", expected)).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 3), "Expected selection title starting with '\(expected)'", file: file, line: line)
    }

    private func performBatchCleanup(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let menu = app.buttons["batchCleanupMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3), file: file, line: line)
        menu.tap()
        let action = app.buttons[identifier]
        XCTAssertTrue(action.waitForExistence(timeout: 3), file: file, line: line)
        action.tap()
    }

    private func dismissFormKeyboard() {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let done = app.buttons["dismissKeyboardButton"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        done.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: keyboard)
        waitForExpectations(timeout: 3)
    }

    func testExportEntriesHideForDraftsAndCoexistBetweenSelectionAndSaveBanner() {
        launchWithFolders()
        let standalone = app.buttons["audioRow_UI Test.m4a"]
        let musicFolder = app.buttons["folderRow_Music Folder"]
        let emptyFolder = app.buttons["folderRow_Empty Folder"]
        XCTAssertTrue(standalone.waitForExistence(timeout: 15))
        XCTAssertTrue(musicFolder.exists)

        // 1A: Saved track in editor shows top-bar export menu and More menu export items.
        standalone.tap()
        let trackExport = app.buttons["trackExportMenuButton"]
        XCTAssertTrue(trackExport.waitForExistence(timeout: 5))
        trackExport.tap()
        let openInMenuItem = app.buttons["trackOpenInOtherAppButton"]
        XCTAssertTrue(openInMenuItem.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["trackShareButton"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        XCTAssertTrue(openInMenuItem.waitForNonExistence(timeout: 3))

        // Editing creates an unsaved draft -> immediately hides export entries in toolbar and More menu.
        let title = app.descendants(matching: .any).matching(identifier: "tag_title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Draft ")
        dismissFormKeyboard()
        XCTAssertFalse(trackExport.exists, "Unsaved drafts must hide the top-bar export menu")
        app.buttons["trackMoreButton"].tap()
        let deleteItem = app.buttons["trackDeleteButton"]
        XCTAssertTrue(deleteItem.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["trackMoreOpenInOtherAppButton"].exists)
        XCTAssertFalse(app.buttons["trackMoreShareButton"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        XCTAssertTrue(deleteItem.waitForNonExistence(timeout: 3))

        // Return to library: draft row hides context-menu export; saved folder shows Share; empty folder hides Share.
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(standalone.waitForExistence(timeout: 5))

        standalone.press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Delete local file"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Open in other app"].exists)
        XCTAssertFalse(app.buttons["Share"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()

        emptyFolder.press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Delete local folder"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Share audio")).firstMatch.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()

        musicFolder.press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Share audio (2 files)"].waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()

        // 4A Multi-select: saved folder -> direct Share button; mixed with draft -> Share hides and Review appears.
        let select = app.buttons["librarySelectButton"]
        select.tap()
        app.buttons["folderSelection_Music Folder"].tap()
        XCTAssertTrue(app.buttons["batchShareButton"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["reviewButton"].exists)

        standalone.tap()
        XCTAssertTrue(app.buttons["reviewButton"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["batchShareButton"].exists)
        XCTAssertFalse(app.buttons["batchExportMenu"].exists)

        // Saving from 4A exits selection mode automatically and hands off to 5A post-save banner.
        app.buttons["reviewButton"].tap()
        let save = app.buttons["confirmSaveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()

        let saveBannerMenu = app.buttons["activeTaskSaveExportMenu"]
        XCTAssertTrue(saveBannerMenu.waitForExistence(timeout: 15))
        XCTAssertEqual(select.label, "Select", "Saving from selection mode must exit selection mode")
        XCTAssertFalse(app.buttons["identifyButton"].exists, "Idle browsing bar must hide while 5A save banner is visible")
        capture("export-post-save-banner")

        // Entering 4A while 5A is displayed immediately dismisses 5A and shows 4A cleanly.
        select.tap()
        XCTAssertTrue(saveBannerMenu.waitForNonExistence(timeout: 3))
        standalone.tap()
        XCTAssertTrue(app.buttons["batchExportMenu"].waitForExistence(timeout: 3))
        select.tap()
        XCTAssertTrue(app.buttons["identifyButton"].waitForExistence(timeout: 3))
    }

    func testOpenInFallbackOpensSystemShareSheetAndLocalFilesShowsExportActions() {
        launchWithAudio()
        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 15))
        audio.tap()

        let exportMenu = app.buttons["trackExportMenuButton"]
        XCTAssertTrue(exportMenu.waitForExistence(timeout: 5))
        exportMenu.tap()
        app.buttons["trackOpenInOtherAppButton"].tap()

        // On a simulator without a third-party audio player, the fallback alert offers Share instead.
        let fallbackShare = app.buttons["exportFallbackShareButton"]
        if fallbackShare.waitForExistence(timeout: 5) {
            fallbackShare.tap()
        }

        let shareSheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 8))
        capture("export-share-sheet")
        let closeShare = app.buttons["Close"].firstMatch
        if closeShare.exists && closeShare.isHittable {
            closeShare.tap()
        } else {
            app.swipeDown()
        }
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: 5))

        // Connections -> Local music folder shows Open / Share in multi-select bar.
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Connections"].tap()
        app.buttons["connectionLocalFolderButton"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "localFileRow_UI Test.m4a").firstMatch.waitForExistence(timeout: 5))
        app.buttons["localFilesSelectButton"].tap()
        app.buttons["localFileSelection_UI Test.m4a"].tap()
        XCTAssertTrue(app.buttons["localFilesBatchExportMenu"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["localFilesBatchDeleteButton"].exists)
    }

    func testBulkFolderShareOpensQuicklyAndSupportsSaveToFiles() {
        app.terminate()
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = UUID().uuidString
        app.launchArguments += ["--ui-testing-with-bulk-audio"]
        app.launch()

        let folder = app.buttons["folderRow_Bulk Downloads"]
        XCTAssertTrue(folder.waitForExistence(timeout: 45))
        let addButton = app.buttons["addAudioButton"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 15))
        let ready = NSPredicate(format: "isEnabled == true")
        expectation(for: ready, evaluatedWith: addButton)
        waitForExpectations(timeout: 30)

        folder.press(forDuration: 1.0)
        let shareButton = app.buttons["Share audio (600 files)"]
        XCTAssertTrue(shareButton.waitForExistence(timeout: 5))
        shareButton.tap()

        let shareSheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 8))
        let header = shareSheet.descendants(matching: .any)["LP.CaptionBar.TopCaption"]
        XCTAssertTrue(header.waitForExistence(timeout: 3))
        XCTAssertEqual(header.label, "Bulk Downloads · 600 audio files")
        capture("export-bulk-600-share-sheet")

        // Verify Save to Files actually opens with lazy item sources (match both EN and ZH system labels)
        let savePredicate = NSPredicate(format: "label == %@ OR label == %@", "Save to Files", "保存到“文件”")
        let saveToFiles = shareSheet.descendants(matching: .any).matching(savePredicate).firstMatch
        XCTAssertTrue(saveToFiles.waitForExistence(timeout: 3))
        saveToFiles.tap()
        let saveConfirmPredicate = NSPredicate(format: "label == %@ OR label == %@", "Save", "存储")
        let saveConfirm = app.navigationBars.buttons.matching(saveConfirmPredicate).firstMatch
        let filesDialogAppeared = saveConfirm.waitForExistence(timeout: 20)
        capture("export-bulk-600-save-to-files")
        XCTAssertTrue(filesDialogAppeared, "Save to Files destination picker must open for bulk lazy share items")
        let cancelPredicate = NSPredicate(format: "label == %@ OR label == %@", "Cancel", "取消")
        let cancelFiles = app.navigationBars.buttons.matching(cancelPredicate).firstMatch
        if cancelFiles.exists {
            cancelFiles.tap()
        }
        let closePredicate = NSPredicate(format: "label == %@ OR label == %@", "Close", "关闭")
        let closeShare = app.buttons.matching(closePredicate).firstMatch
        if closeShare.waitForExistence(timeout: 3), closeShare.isHittable {
            closeShare.tap()
        } else if shareSheet.exists {
            app.swipeDown()
        }
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: 5))
    }

    private func launchWithAudio() {
        app.terminate()
        app.launchArguments.append("--ui-testing-with-audio")
        app.launch()
    }

    private func selectRecognitionService(_ name: String) {
        let picker = app.segmentedControls["recognitionProviderPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.buttons[name].tap()
    }

    private func launchWithFolders() {
        app.terminate()
        app.launchArguments.append("--ui-testing-with-folders")
        app.launch()
    }

    private func editTrack(_ fileName: String, prefix: String) {
        let audio = app.buttons["audioRow_\(fileName)"]
        XCTAssertTrue(audio.waitForExistence(timeout: 15))
        audio.tap()
        let title = app.descendants(matching: .any).matching(identifier: "tag_title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText(prefix)
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(audio.waitForExistence(timeout: 3))
    }

    private func reveal(_ element: XCUIElement, towardTop: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let reviewList = app.collectionViews["reviewList"]
        let list = reviewList.exists ? reviewList : app.collectionViews.firstMatch
        let save = app.buttons["confirmSaveButton"]
        let restore = app.buttons["confirmRestoreButton"]
        let editorActions = app.buttons["trackIdentifyButton"]
        let bounds = list.frame.intersection(app.frame)
        let top = bounds.minY + 4
        let summary = app.staticTexts["reviewSelectionSummary"]
        let footerTop = [summary, save, restore, editorActions].first(where: { $0.exists })?.frame.minY ?? bounds.maxY
        let bottom = min(bounds.maxY, footerTop) - 12
        let viewport = CGRect(x: bounds.minX, y: top, width: bounds.width, height: bottom - top)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<24 {
            var scrollBack = towardTop
            if element.exists {
                let frame = element.frame
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if !frame.isEmpty, viewport.contains(center), element.isHittable { return }
                if !frame.isEmpty { scrollBack = center.y < viewport.midY }
            }
            // A short drag keeps neighboring form fields and controls in view on smaller screens.
            let distance = viewport.height * (scrollBack ? -0.25 : 0.25)
            let start = origin.withOffset(CGVector(dx: viewport.midX, dy: viewport.midY + distance))
            let end = origin.withOffset(CGVector(dx: viewport.midX, dy: viewport.midY - distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTFail("Could not scroll to \(element) in \(viewport)", file: file, line: line)
    }

    private func assertEditorTags(_ values: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        let title = app.descendants(matching: .any).matching(identifier: "tag_title").firstMatch
        reveal(title, towardTop: true, file: file, line: line)
        for (field, expected) in values {
            let input = app.descendants(matching: .any).matching(identifier: "tag_\(field)").firstMatch
            reveal(input, file: file, line: line)
            XCTAssertTrue(input.exists, field, file: file, line: line)
            let value = input.value as? String ?? ""
            if expected.isEmpty {
                // Empty text fields may expose their placeholder as the accessibility value.
                XCTAssertTrue(value.isEmpty || value == input.label, "\(field): \(value)", file: file, line: line)
            } else {
                XCTAssertEqual(value, expected, field, file: file, line: line)
            }
        }
    }

    func testLRCLIBStandaloneBatchFetchAndSettings() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-lrclib"]
        app.launch()

        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))

        // Verify Lyrics (LRCLIB) settings page and Matching Rules lyrics protection toggle.
        app.tabBars.buttons["Settings"].tap()
        let lyricsSettings = app.buttons["lyricsSettingsButton"]
        XCTAssertTrue(lyricsSettings.waitForExistence(timeout: 5))
        lyricsSettings.tap()
        XCTAssertTrue(app.switches["lyricsAutoFetchToggle"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["lyricsSyncedOnlyToggle"].exists)
        app.navigationBars["Lyrics (LRCLIB)"].buttons.element(boundBy: 0).tap()

        app.buttons["matchingRulesButton"].tap()
        app.descendants(matching: .any).matching(identifier: "matchingRule_keepSelected").firstMatch.tap()
        let protectLyrics = app.switches["protectMetadata_lyrics"]
        XCTAssertTrue(protectLyrics.waitForExistence(timeout: 5))
        protectLyrics.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.switches["upgradePlainLyricsToggle"].waitForExistence(timeout: 3))
        app.descendants(matching: .any).matching(identifier: "matchingRule_preferMatch").firstMatch.tap()
        app.navigationBars["Match write rules"].buttons.element(boundBy: 0).tap()

        // Run standalone batch lyrics fetch directly from library bar.
        app.tabBars.buttons["Home"].tap()
        let fetchButton = app.buttons["fetchLyricsButton"]
        XCTAssertTrue(fetchButton.waitForExistence(timeout: 5))
        fetchButton.tap()
        let notice = app.alerts["Notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 15))
        XCTAssertTrue(notice.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Synced lyrics added to drafts: 1")).firstMatch.exists)
        notice.buttons["OK"].tap()

        XCTAssertEqual(app.buttons["reviewButton"].label, "Review 1")
    }

    func testLRCLIBAutoMatchSearchEditReviewSaveAndRestore() {
        app.terminate()
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-shazam", "--ui-testing-lrclib"]
        app.launch()

        let audio = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        app.buttons["identifyButton"].tap()
        checkMatchCard()
        audio.tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 5))
        let lyricsStatus = app.descendants(matching: .any).matching(identifier: "trackLyricsStatus").firstMatch
        reveal(lyricsStatus)
        XCTAssertTrue(lyricsStatus.label.contains("Synced lyrics"))

        // Manual LRCLIB search sheet & applying a candidate.
        let searchButton = app.buttons["searchLyricsButton"]
        reveal(searchButton)
        searchButton.tap()
        XCTAssertTrue(app.navigationBars["Search lyrics"].waitForExistence(timeout: 5))
        let applyCandidate = app.buttons["lrclibApply_9101"]
        XCTAssertTrue(applyCandidate.waitForExistence(timeout: 10))
        applyCandidate.tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 5))

        // Manual lyrics editor sheet.
        let editButton = app.buttons["editLyricsButton"]
        reveal(editButton)
        editButton.tap()
        XCTAssertTrue(app.navigationBars["Edit lyrics"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews["lyricsTextEditor"].exists)
        app.buttons["lyricsEditorDoneButton"].tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 5))

        // Review sheet shows lyrics diff & comparison sheet, then save.
        app.buttons["trackReviewButton"].tap()
        XCTAssertTrue(app.navigationBars["Review changes"].waitForExistence(timeout: 5))
        let compare = app.buttons["compareLyricsButton"]
        reveal(compare)
        compare.tap()
        XCTAssertTrue(app.navigationBars["Lyrics comparison"].waitForExistence(timeout: 5))
        app.buttons["lyricsComparisonDoneButton"].tap()
        XCTAssertTrue(app.navigationBars["Review changes"].waitForExistence(timeout: 5))
        app.buttons["confirmSaveButton"].tap()
        XCTAssertTrue(app.navigationBars["Edit tags"].waitForExistence(timeout: 15))

        // Verify undo history preview shows lyrics comparison and restores cleanly.
        app.navigationBars["Edit tags"].buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Settings"].tap()
        let backups = app.buttons["backupHistoryButton"]
        for _ in 0..<4 where !backups.isHittable { app.swipeUp() }
        backups.tap()
        let firstRecord = app.buttons["Restore original"]
        XCTAssertTrue(firstRecord.waitForExistence(timeout: 10))
        firstRecord.tap()
        XCTAssertTrue(app.navigationBars["Restore preview"].waitForExistence(timeout: 5))
        let restoreLyrics = app.descendants(matching: .any).matching(identifier: "restoreLyricsDiff").firstMatch
        reveal(restoreLyrics)
        XCTAssertTrue(restoreLyrics.exists)
        app.buttons["confirmRestoreButton"].tap()
        XCTAssertTrue(app.navigationBars["Undo changes"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Restored"].waitForExistence(timeout: 15))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension MusTagUITests {
    func testLyricsEditorRequiresSuccessfulLoadBeforeSubmitting() throws {
        app.terminate()
        let id = UUID().uuidString
        let temporary = FileManager.default.temporaryDirectory
        let state = temporary.appendingPathComponent("MusTagUITests-" + id)
        defer { app.terminate(); try? FileManager.default.removeItem(at: state) }
        app.launchEnvironment["MUSTAG_UI_TEST_LIBRARY_ID"] = id
        app.launchEnvironment["MUSTAG_UI_TEST_TEMP_DIRECTORY"] = temporary.path
        app.launchArguments += ["--ui-testing-with-audio", "--ui-testing-lrclib"]
        app.launch()

        let row = app.buttons["audioRow_UI Test.m4a"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        app.buttons["fetchLyricsButton"].tap()
        let notice = app.alerts["Notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 15))
        notice.buttons["OK"].tap()
        let files = try FileManager.default.contentsOfDirectory(at: state.appendingPathComponent("Lyrics"), includingPropertiesForKeys: nil)
        let blob = try XCTUnwrap(files.first)
        let original = try Data(contentsOf: blob)
        try Data("damaged".utf8).write(to: blob, options: .atomic)
        row.tap()
        let edit = app.buttons["editLyricsButton"]
        reveal(edit)
        edit.tap()
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        let done = app.buttons["lyricsEditorDoneButton"]
        XCTAssertFalse(done.isEnabled)
        try original.write(to: blob, options: .atomic)
        retry.tap()
        XCTAssertTrue(app.textViews["lyricsTextEditor"].waitForExistence(timeout: 5))
        XCTAssertTrue(done.isEnabled)
    }

    func testLocalBrowserHidesShareForEmptyFolder() {
        launchWithFolders()
        XCTAssertTrue(app.buttons["folderRow_Empty Folder"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Connections"].tap()
        app.buttons["connectionLocalFolderButton"].tap()
        let folder = app.descendants(matching: .any).matching(identifier: "localFileRow_Empty Folder").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        app.buttons["localFilesSelectButton"].tap()
        app.buttons["localFileSelection_Empty Folder"].tap()
        let share = app.buttons["localFilesBatchShareButton"]
        XCTAssertFalse(share.exists && share.isEnabled, "An empty folder exposes an enabled Share button")
    }
}
