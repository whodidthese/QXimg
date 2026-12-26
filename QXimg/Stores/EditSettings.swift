import Foundation
import Observation

/// 編輯面板要記住的輸出設定，存在 `UserDefaults`。比例與面板的開關不記住。
@MainActor
@Observable
final class EditSettings {
    enum SizeMode: String, CaseIterable, Sendable {
        case original, longSide, percent
    }

    static let longSideRange = 1...200_000
    static let percentRange = 1...100
    static let qualityRange = 1...100

    private enum Key {
        static let sizeMode = "edit.sizeMode"
        static let longSide = "edit.longSide"
        static let percent = "edit.percent"
        static let format = "edit.format"
        static let quality = "edit.quality"
        static let saveFolder = "edit.saveFolder"
    }

    var sizeMode: SizeMode { didSet { defaults.set(sizeMode.rawValue, forKey: Key.sizeMode) } }
    /// 長邊的像素。數值要在 `longSideRange` 裡，由輸入的地方負責；`exportSettings` 會再限制一次。
    var longSide: Int { didSet { defaults.set(longSide, forKey: Key.longSide) } }
    var percent: Int { didSet { defaults.set(percent, forKey: Key.percent) } }
    var format: FormatChoice { didSet { defaults.set(format.rawValue, forKey: Key.format) } }
    var quality: Int { didSet { defaults.set(quality, forKey: Key.quality) } }
    /// 上次另存的資料夾。沒有另存過是 `nil`；不檢查還在不在。
    var saveFolder: URL? { didSet { defaults.set(saveFolder?.path, forKey: Key.saveFolder) } }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        func number(_ key: String, in range: ClosedRange<Int>, default fallback: Int) -> Int {
            guard let value = defaults.object(forKey: key) as? Int, range.contains(value) else { return fallback }
            return value
        }
        sizeMode = defaults.string(forKey: Key.sizeMode).flatMap(SizeMode.init) ?? .original
        longSide = number(Key.longSide, in: Self.longSideRange, default: 2048)
        percent = number(Key.percent, in: Self.percentRange, default: 50)
        format = defaults.string(forKey: Key.format).flatMap(FormatChoice.init) ?? .original
        quality = number(Key.quality, in: Self.qualityRange, default: 90)
        saveFolder = defaults.string(forKey: Key.saveFolder).flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil
        }
    }

    /// 交給 `ExportPlan` 的設定。
    var exportSettings: ExportSettings {
        func clamped(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }
        let size: OutputSize = switch sizeMode {
        case .original: .original
        case .longSide: .longSide(clamped(longSide, Self.longSideRange))
        case .percent: .percent(clamped(percent, Self.percentRange))
        }
        return ExportSettings(size: size, format: format, quality: clamped(quality, Self.qualityRange))
    }
}
