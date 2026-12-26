import Foundation
import Observation

/// 介面語言。名稱固定用該語言自己的寫法，不翻譯。
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case english = "en"
    case traditionalChinese = "zh-Hant"
    case simplifiedChinese = "zh-Hans"
    case japanese = "ja"

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .english: "English"
        case .traditionalChinese: "繁體中文"
        case .simplifiedChinese: "简体中文"
        case .japanese: "日本語"
        }
    }

    /// 從系統寫的語言代碼找出對應的語言，例如 `ja-TW`、`zh-Hant-TW`、`zh-HK`。不在這四種之內是 `nil`。
    init?(identifier: String) {
        let full = Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier)
        switch full.languageCode?.identifier {
        case "en": self = .english
        case "ja": self = .japanese
        case "zh": self = full.script?.identifier == "Hans" ? .simplifiedChinese : .traditionalChinese
        default: return nil
        }
    }
}

/// 只套用在這個 App 的語言。
///
/// 存在 App 自己設定裡的 `AppleLanguages`，和「系統設定」裡為個別 App 指定語言時寫的是同一個鍵，兩邊會一致。
/// 系統在 App 啟動時讀這個值，所以改了之後要重新啟動才會生效。
@MainActor
@Observable
final class LanguageSettings {
    private static let key = "AppleLanguages"

    /// 建立時的設定，也就是現在畫面上用的語言。App 啟動時就要建立，之後的變更才比得出來。
    let atLaunch: AppLanguage?
    /// 目前指定的語言。`nil` 是跟隨系統。
    private(set) var current: AppLanguage?
    var needsRestart: Bool { current != atLaunch }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let domain: String

    /// - Parameter domain: `defaults` 自己的設定檔的名稱。
    init(defaults: UserDefaults, domain: String) {
        self.defaults = defaults
        self.domain = domain
        atLaunch = Self.stored(defaults, domain)
        current = atLaunch
    }

    func choose(_ language: AppLanguage?) {
        if let language { defaults.set([language.rawValue], forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
        current = language
    }

    /// 語言也可能在「系統設定」裡被改過，設定視窗每次出現都重新讀。
    func refresh() {
        let stored = Self.stored(defaults, domain)
        if current != stored { current = stored }
    }

    /// 直接讀設定檔裡的值：`UserDefaults` 的一般讀法在沒有指定時，會回傳整個系統的語言清單。
    private static func stored(_ defaults: UserDefaults, _ domain: String) -> AppLanguage? {
        (defaults.persistentDomain(forName: domain)?[key] as? [String])?.first.flatMap(AppLanguage.init(identifier:))
    }
}
