import CoreGraphics
import Foundation
import ImageIO

struct PixelSize: Hashable, Sendable {
    var width: Int
    var height: Int
    var longSide: Int { max(width, height) }
}

/// 可以直接顯示的影像：方向已套用、已解壓完成。
struct DecodedImage: Sendable {
    let image: CGImage
    /// 原圖套用方向之後的像素尺寸，和 `image` 有沒有縮小無關。
    let pixelSize: PixelSize
    /// `image` 比原圖小。
    let wasDownscaled: Bool
    /// 檔案裡有多格動畫，要用 `AnimationDecoder` 播放；`image` 是第一格。
    let isAnimated: Bool

    /// 影像在記憶體裡的大小。
    var byteCount: Int { image.bytesPerRow * image.height }
}

enum ImageDecodeError: Error, Equatable {
    case fileNotFound
    /// 檔案在，但沒有讀取權限。
    case notReadable
    /// 副檔名不是能開啟的圖片格式，內容也解不出來。
    case unsupportedFormat
    /// 副檔名是圖片，但內容不是圖片或已損壞。
    case corrupted
}

/// 把檔案解成 `CGImage`。會讀檔並佔用 CPU，不可以在主執行緒呼叫。
enum ImageDecoder {
    /// 單邊的像素上限，超出就無法放進單一 GPU 貼圖。
    static let maximumPixelSize = 16384

    /// 解出靜態圖，或動畫的第一格。長邊不超過 `maxPixelSize`；原圖比較小時不放大。
    static func decode(path: String, maxPixelSize: Int) throws -> DecodedImage {
        try autoreleasepool {
            let source = try openSource(path: path)
            let isAnimated = AnimationInfo(source: source).isAnimated
            let index = isAnimated ? 0 : CGImageSourceGetPrimaryImageIndex(source)
            guard let result = frame(of: source, at: index, maxPixelSize: maxPixelSize) else {
                throw failure(path: path)
            }
            return DecodedImage(image: result.image, pixelSize: result.pixelSize,
                                wasDownscaled: result.image.width < result.pixelSize.width
                                    || result.image.height < result.pixelSize.height,
                                isAnimated: isAnimated)
        }
    }

    /// 開啟檔案。內容不是圖片時 ImageIO 仍會回傳物件，所以要看格數。
    static func openSource(path: String) throws -> CGImageSource {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options),
              CGImageSourceGetCount(source) > 0 else { throw failure(path: path) }
        return source
    }

    static func failure(path: String) -> ImageDecodeError {
        if access(path, F_OK) != 0 { return errno == EACCES ? .notReadable : .fileNotFound }
        if access(path, R_OK) != 0 { return .notReadable }
        return ImageFormat.canOpen(fileNamed: path) ? .corrupted : .unsupportedFormat
    }

    static func properties(of source: CGImageSource, at index: Int) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
    }

    static func orientation(in properties: [CFString: Any]) -> Int {
        let value = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (1...8).contains(value) ? value : 1
    }

    /// 套用方向之後的像素尺寸。
    static func pixelSize(in properties: [CFString: Any]) -> PixelSize? {
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        return orientation(in: properties) >= 5 ? PixelSize(width: height, height: width)
                                                : PixelSize(width: width, height: height)
    }

    /// 解出某一格，方向已套用、已解壓。色彩空間、位元深度與透明度由 ImageIO 照原檔保留。
    static func frame(of source: CGImageSource, at index: Int,
                      maxPixelSize: Int) -> (image: CGImage, pixelSize: PixelSize)? {
        let properties = properties(of: source, at: index)
        let limit = min(max(maxPixelSize, 1), maximumPixelSize)

        func create(applyingTransform: Bool) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: applyingTransform,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
            ] as CFDictionary)
        }

        guard let image = create(applyingTransform: true) else { return nil }
        guard let size = pixelSize(in: properties) else {
            return (image, PixelSize(width: image.width, height: image.height))
        }
        if matches(image, size, limit: limit) { return (image, size) }

        // 水平與垂直 DPI 不同時，WithTransform 會連像素比例一起校正，寬高就和像素尺寸不成比例。
        // 規格的寬高與 100% 都以像素為準，所以改成自己套用方向。
        if let raw = create(applyingTransform: false),
           let upright = apply(orientation: orientation(in: properties), to: raw),
           matches(upright, size, limit: limit) {
            return (upright, size)
        }
        // 有些格式解出來的尺寸和檔頭寫的不同。沒有縮小時以實際的影像為準。
        return (image, size.longSide <= limit ? PixelSize(width: image.width, height: image.height) : size)
    }

    /// 影像的寬高是不是等於 `size` 依上限等比例縮小的結果（容許捨入差 1 像素）。
    private static func matches(_ image: CGImage, _ size: PixelSize, limit: Int) -> Bool {
        let scale = min(1, Double(limit) / Double(size.longSide))
        return abs(Double(image.width) - Double(size.width) * scale) <= 1
            && abs(Double(image.height) - Double(size.height) * scale) <= 1
    }

    private static func apply(orientation: Int, to image: CGImage) -> CGImage? {
        if orientation == 1 { return image }
        let swapped = orientation >= 5
        let width = swapped ? image.height : image.width, height = swapped ? image.width : image.height
        guard let space = image.colorSpace,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: image.bitsPerComponent,
                                      bytesPerRow: 0, space: space, bitmapInfo: image.bitmapInfo.rawValue)
        else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        // CGContext 的原點在左下角。
        let transform: CGAffineTransform = switch orientation {
        case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: w, ty: h)
        case 6: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: h)
        case 7: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        default: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: w, ty: 0)
        }
        context.interpolationQuality = .none
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}
