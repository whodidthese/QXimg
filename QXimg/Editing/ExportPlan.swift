import Foundation
import ImageIO

/// 不能輸出的原因。寫入失敗（沒有權限、空間不足…）是 `FileOperationError`，取消是 `CancellationError`。
enum ExportError: Error, Equatable {
    /// 原檔不見了。
    case sourceMissing
    /// 原檔在，但沒有讀取權限。
    case sourceNotReadable
    /// 原檔不是圖片、已損壞，或沒有這一格。
    case cannotDecode
    /// 原圖超過 `ExportPlan.maximumPixels`。
    case tooManyPixels
    /// 輸出的尺寸超過格式的單邊上限，值是上限。
    case tooLargeForFormat(OutputFormat, maximumSide: Int)
    case encodingFailed
}

/// 決定輸出結果需要知道的原檔資訊。
struct ExportSource: Hashable, Sendable {
    var fileName: String
    /// 套用 EXIF 方向之後的尺寸。
    var pixelSize: PixelSize
    /// 檔案內容的型別，不是由副檔名推測的。
    var typeIdentifier: String
    var hasAlpha: Bool

    /// 在背景讀取，不解碼影像。失敗時丟出 `ExportError`。
    ///
    /// - Parameter frame: 動畫圖的第幾格，從 0 起算。
    @concurrent static func load(path: String, frame: Int? = nil) async throws -> ExportSource {
        do {
            let source = try ImageDecoder.openSource(path: path)
            let index = frame ?? ImageExporter.defaultFrame(of: source)
            let properties = ImageDecoder.properties(of: source, at: index)
            guard let size = ImageDecoder.pixelSize(in: properties) else { throw ExportError.cannotDecode }
            return ExportSource(fileName: (path as NSString).lastPathComponent, pixelSize: size,
                                typeIdentifier: CGImageSourceGetType(source) as String? ?? "",
                                hasAlpha: properties[kCGImagePropertyHasAlpha] as? Bool ?? false)
        } catch let error as ImageDecodeError {
            throw ExportError(error)
        }
    }
}

extension ExportError {
    init(_ error: ImageDecodeError) {
        self = switch error {
        case .fileNotFound: .sourceMissing
        case .notReadable: .sourceNotReadable
        case .unsupportedFormat, .corrupted: .cannotDecode
        }
    }
}

/// 輸出的預告：實際會輸出的寬高、格式與檔名。面板用它顯示，`ImageExporter` 照它輸出，所以兩邊一定相同。純計算。
struct ExportPlan: Hashable, Sendable {
    /// 原圖的像素上限。
    static let maximumPixels = 250_000_000

    /// 套用 EXIF 方向之後的原圖尺寸。
    var imageSize: PixelSize
    var rotation: Rotation
    /// 座標是旋轉之後的圖。整張都要時是 `nil`。
    var crop: CropRect?
    var outputSize: PixelSize
    var format: OutputFormat
    /// 1 到 100。
    var quality: Int
    /// 撞名時檔案層會再加編號。
    var fileName: String
    /// 座標是旋轉之後、裁切之前的圖。
    var markups: [Markup] = []
}

extension ExportPlan {
    /// - Parameter edit: 編輯面板關著時是 `nil`，等於沒有旋轉、裁切與標記。
    init(source: ExportSource, edit: EditState?, settings: ExportSettings, writable: [OutputFormat] = OutputFormat.writable) {
        let edit = edit ?? EditState(imageSize: source.pixelSize)
        let format = Self.format(settings.format, for: source, writable: writable)
        self.init(imageSize: edit.imageSize, rotation: edit.rotation, crop: edit.isCropped ? edit.crop : nil,
                  outputSize: settings.size.applied(to: edit.crop.size), format: format,
                  quality: min(max(settings.quality, 1), 100), fileName: format.fileName(from: source.fileName),
                  markups: edit.markups)
    }

    /// 選的格式這台系統不能寫時，當成「與原檔相同」。
    private static func format(_ choice: FormatChoice, for source: ExportSource, writable: [OutputFormat]) -> OutputFormat {
        if case .format(let format) = choice, writable.contains(format) { return format }
        if let format = OutputFormat(typeIdentifier: source.typeIdentifier), writable.contains(format) { return format }
        return source.hasAlpha ? .png : .jpeg
    }

    /// 不用解碼就知道不能輸出的原因。`ImageExporter` 會再檢查一次。
    var problem: ExportError? {
        if imageSize.width.multipliedReportingOverflow(by: imageSize.height).overflow
            || imageSize.width * imageSize.height > Self.maximumPixels { return .tooManyPixels }
        if outputSize.longSide > format.maximumSide { return .tooLargeForFormat(format, maximumSide: format.maximumSide) }
        return nil
    }
}
