import Foundation
import ImageIO

/// 可以輸出的格式。
enum OutputFormat: String, CaseIterable, Sendable {
    case jpeg, png, heic, avif, tiff

    /// 這台系統實際能寫的，順序固定。整個執行期間只查一次。
    static let writable: [OutputFormat] = {
        let types = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
        return allCases.filter { types.contains($0.typeIdentifier) }
    }()

    var typeIdentifier: String {
        switch self {
        case .jpeg: "public.jpeg"
        case .png: "public.png"
        case .heic: "public.heic"
        case .avif: "public.avif"
        case .tiff: "public.tiff"
        }
    }

    /// 檔案內容的型別是不是這五種之一。
    init?(typeIdentifier: String) {
        // `public.heif` 是沒有標明編碼的 HEIF，副檔名與內容幾乎都是 HEIC。
        let type = typeIdentifier == "public.heif" ? "public.heic" : typeIdentifier
        guard let format = Self.allCases.first(where: { $0.typeIdentifier == type }) else { return nil }
        self = format
    }

    /// 有品質可以調。其他的不失真。
    var hasQuality: Bool { self != .png && self != .tiff }

    /// 實測寫出再讀回：HEIC 與 AVIF 都保留透明度（`ImageExporterTests`）。
    var supportsAlpha: Bool { self != .jpeg }

    /// 來源是 16 位元時能不能照樣輸出。
    var keeps16Bits: Bool { !hasQuality }

    /// 單邊的像素上限。JPEG 是格式的規定；其他的是 macOS 27 的 ImageIO 實測，超過就寫不出來或讀不回來。
    var maximumSide: Int {
        switch self {
        case .jpeg: 65535
        case .heic, .avif: 131_072
        case .png, .tiff: 200_000
        }
    }

    var defaultExtension: String { fileExtensions[0] }

    /// 算是這個格式的副檔名，小寫。
    var fileExtensions: [String] {
        switch self {
        case .jpeg: ["jpg", "jpeg", "jpe", "jfif"]
        case .png: ["png"]
        case .heic: ["heic", "heif", "hif"]
        case .avif: ["avif"]
        case .tiff: ["tiff", "tif"]
        }
    }

    /// 把檔名的副檔名換成這個格式的。原本就屬於這個格式時沿用原來的寫法（`.JPG`、`.tif`）。
    ///
    /// 「另存」使用者輸入的名稱也用它。結尾不是圖片的副檔名時（`照片.v2`）當成名稱的一部分，接在後面。
    func fileName(from name: String) -> String {
        let (baseName, fileExtension) = FileNaming.split(name)
        if fileExtensions.contains(fileExtension.lowercased()) { return name }
        let isImage = ImageFormat.canOpen(fileNamed: name) || Self.allCases.contains { $0.fileExtensions.contains(fileExtension.lowercased()) }
        return (isImage ? baseName : name) + "." + defaultExtension
    }
}

/// 使用者選的格式。
enum FormatChoice: Hashable, Sendable, RawRepresentable {
    /// 與原檔相同。
    case original
    case format(OutputFormat)

    init?(rawValue: String) {
        if rawValue == "original" {
            self = .original
        } else if let format = OutputFormat(rawValue: rawValue) {
            self = .format(format)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .original: "original"
        case .format(let format): format.rawValue
        }
    }
}

/// 輸出的大小。
enum OutputSize: Hashable, Sendable {
    case original
    /// 長邊的像素。
    case longSide(Int)
    /// 1 到 100。
    case percent(Int)

    /// 實際的寬高：等比例、不放大、取最接近的整數、每邊至少 1。`base` 是旋轉與裁切之後的尺寸。
    func applied(to base: PixelSize) -> PixelSize {
        func scaled(_ numerator: Int, _ denominator: Int) -> PixelSize {
            guard numerator < denominator else { return base }
            func side(_ value: Int) -> Int { max(1, (2 * value * max(0, numerator) + denominator) / (2 * denominator)) }
            return PixelSize(width: side(base.width), height: side(base.height))
        }
        return switch self {
        case .original: base
        case .longSide(let pixels): scaled(pixels, base.longSide)
        case .percent(let percent): scaled(percent, 100)
        }
    }
}

/// 一次輸出要用的設定。
struct ExportSettings: Hashable, Sendable {
    var size = OutputSize.original
    var format = FormatChoice.original
    /// 1 到 100，只對有品質的格式有用。
    var quality = 90
}
