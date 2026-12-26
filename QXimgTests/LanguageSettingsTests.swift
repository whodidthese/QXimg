import XCTest

final class LanguageSettingsTests: TemporaryFolderTestCase {
    func testIdentifiers() {
        let expected: KeyValuePairs<String, AppLanguage?> = [
            "en": .english, "en-GB": .english, "en-TW": .english,
            "zh-Hant": .traditionalChinese, "zh-Hant-TW": .traditionalChinese, "zh-TW": .traditionalChinese,
            "zh-HK": .traditionalChinese, "zh-Hant-HK": .traditionalChinese, "zh-MO": .traditionalChinese,
            "zh-Hans": .simplifiedChinese, "zh-Hans-CN": .simplifiedChinese, "zh-CN": .simplifiedChinese,
            "zh-SG": .simplifiedChinese, "zh-Hans-TW": .simplifiedChinese, "zh": .simplifiedChinese,
            "ja": .japanese, "ja-JP": .japanese, "ja-TW": .japanese,
            "fr-FR": nil, "ko": nil, "yue-Hant": nil, "": nil,
        ]
        for (identifier, language) in expected { XCTAssertEqual(AppLanguage(identifier: identifier), language, identifier) }
        for language in AppLanguage.allCases { XCTAssertEqual(AppLanguage(identifier: language.rawValue), language) }
    }

    @MainActor func testChoosing() throws {
        let domain = file("defaults").path, defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        func stored() -> [String]? { defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String] }
        let settings = LanguageSettings(defaults: defaults, domain: domain)
        // 沒有指定時，一般的讀法會讀到整個系統的語言清單。
        XCTAssertNil(settings.atLaunch)
        XCTAssertFalse(settings.needsRestart)
        settings.choose(.japanese)
        XCTAssertEqual(stored(), ["ja"])
        XCTAssertTrue(settings.needsRestart)
        settings.choose(nil)
        XCTAssertNil(stored())
        XCTAssertFalse(settings.needsRestart)

        // 「系統設定」寫的代碼帶有地區。
        defaults.set(["zh-Hant-TW", "en-TW"], forKey: "AppleLanguages")
        settings.refresh()
        XCTAssertEqual(settings.current, .traditionalChinese)
        XCTAssertTrue(settings.needsRestart)
        let next = LanguageSettings(defaults: defaults, domain: domain)
        XCTAssertEqual(next.atLaunch, .traditionalChinese)
        next.choose(.traditionalChinese)
        XCTAssertFalse(next.needsRestart)
        defaults.set(["fr-FR"], forKey: "AppleLanguages")
        next.refresh()
        XCTAssertNil(next.current)
    }
}

final class RelaunchHelperTests: TemporaryFolderTestCase {
    /// 等舊的程序結束才打開，而且參數原封不動，檔名有空格與引號也一樣。
    func testWaitsAndPassesArguments() throws {
        let opener = file("opener.sh"), log = file("log"), app = "/tmp/A pp.app"
        try "#!/bin/sh\nfor a in \"$@\"; do echo \"$a\"; done > '\(log.path).tmp'\nmv '\(log.path).tmp' '\(log.path)'\n".write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        let image = file("it's $HOME \"1\" 圖.png")
        try Data().write(to: image)
        for (path, expected) in [(image.path, "-a\n\(app)\n\(image.path)\n"), (nil, app + "\n"), (file("gone.png").path, app + "\n")] {
            try? FileManager.default.removeItem(at: log)
            let old = Process()
            old.executableURL = URL(fileURLWithPath: "/bin/cat")
            let input = Pipe()
            old.standardInput = input
            try old.run()
            let helper = RelaunchHelper.make(app: app, image: path, waitingFor: old.processIdentifier, opener: opener.path)
            try helper.run()
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertTrue(helper.isRunning)
            XCTAssertFalse(FileManager.default.fileExists(atPath: log.path), "舊的程序還在，不打開")
            try input.fileHandleForWriting.close()
            old.waitUntilExit()
            helper.waitUntilExit()
            XCTAssertEqual(helper.terminationStatus, 0)
            XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), expected)
        }
    }
}
