import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 資訊視窗要顯示的內容。檔案裡沒有的欄位是 `nil`，數值的寫法（單位、日期格式）由介面決定。
struct ImageInfo: Sendable, Equatable {
    struct Resolution: Sendable, Equatable {
        /// 套用方向之後的水平與垂直 DPI。
        var horizontal: Double
        var vertical: Double
    }

    /// 拍攝資訊。
    struct Capture: Sendable, Equatable {
        var camera: String?
        var lens: String?
        /// 公釐
        var focalLength: Double?
        /// f 值
        var aperture: Double?
        /// 秒
        var exposureTime: Double?
        var iso: Int?
        /// 相機當地的時間，檔案沒有寫時區。
        var date: DateComponents?
    }

    var typeIdentifier: String?
    /// 系統對這個型別的說明，語言跟隨系統。
    var kind: String?
    /// 套用方向之後的像素尺寸。
    var pixelSize: PixelSize?
    var fileSize: Int?
    var creationDate: Date?
    var modificationDate: Date?
    var colorProfile: String?
    /// `RGB`、`Gray`、`CMYK`、`Lab`
    var colorModel: String?
    var bitsPerComponent: Int?
    var resolution: Resolution?
    var capture = Capture()
    /// 靜態圖是 1。
    var frameCount = 1
    /// 動畫播放一輪的秒數。
    var duration: TimeInterval?
    /// 檔案裡有沒有拍攝位置。只記有無，座標不讀進來。
    var hasLocation = false

    /// 在背景讀取，不解碼影像。失敗時丟出 `ImageDecodeError`。
    @concurrent static func load(path: String) async throws -> ImageInfo {
        let source = try ImageDecoder.openSource(path: path)
        let animation = AnimationInfo(source: source)
        let index = animation.isAnimated ? 0 : CGImageSourceGetPrimaryImageIndex(source)
        let properties = ImageDecoder.properties(of: source, at: index)
        let swapped = ImageDecoder.orientation(in: properties) >= 5
        let file = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])

        var info = ImageInfo()
        info.typeIdentifier = CGImageSourceGetType(source) as String?
        info.kind = info.typeIdentifier.flatMap { UTType($0) }?.localizedDescription
        info.pixelSize = ImageDecoder.pixelSize(in: properties)
        info.fileSize = file?.fileSize
        info.creationDate = file?.creationDate
        info.modificationDate = file?.contentModificationDate
        info.colorProfile = properties[kCGImagePropertyProfileName] as? String
        info.colorModel = properties[kCGImagePropertyColorModel] as? String
        info.bitsPerComponent = properties[kCGImagePropertyDepth] as? Int
        if let x = properties[kCGImagePropertyDPIWidth] as? Double,
           let y = properties[kCGImagePropertyDPIHeight] as? Double, x > 0, y > 0 {
            info.resolution = swapped ? Resolution(horizontal: y, vertical: x) : Resolution(horizontal: x, vertical: y)
        }
        info.capture = capture(in: properties)
        info.frameCount = animation.frameCount
        info.duration = animation.isAnimated ? animation.totalDuration : nil
        let location = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        info.hasLocation = location?[kCGImagePropertyGPSLatitude] != nil && location?[kCGImagePropertyGPSLongitude] != nil
        return info
    }

    private static func capture(in properties: [CFString: Any]) -> Capture {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func text(_ value: Any?) -> String? {
            let trimmed = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        func positive(_ value: Any?) -> Double? {
            (value as? Double).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        }

        var capture = Capture()
        let make = text(tiff[kCGImagePropertyTIFFMake]), model = text(tiff[kCGImagePropertyTIFFModel])
        if let make, let model {
            // 很多相機的型號已經包含廠牌（Canon EOS R5），不重複寫。
            capture.camera = model.lowercased().hasPrefix(make.lowercased()) ? model : make + " " + model
        } else {
            capture.camera = model ?? make
        }
        capture.lens = text(exif[kCGImagePropertyExifLensModel])
        capture.focalLength = positive(exif[kCGImagePropertyExifFocalLength])
        capture.aperture = positive(exif[kCGImagePropertyExifFNumber])
        capture.exposureTime = positive(exif[kCGImagePropertyExifExposureTime])
        capture.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        capture.date = text(exif[kCGImagePropertyExifDateTimeOriginal]).flatMap(dateComponents)
        return capture
    }

    /// EXIF 的時間寫成 `2024:05:06 07:08:09`；沒有設定時鐘的相機會寫全 0 或空白。
    static func dateComponents(_ text: String) -> DateComponents? {
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == " " }).map { Int($0) }
        guard parts.count >= 6, let year = parts[0], let month = parts[1], let day = parts[2],
              let hour = parts[3], let minute = parts[4], let second = parts[5],
              year > 0, (1...12).contains(month), (1...31).contains(day) else { return nil }
        return DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    }
}
