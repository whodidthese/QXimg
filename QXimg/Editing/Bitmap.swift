import Accelerate
import CoreGraphics
import Foundation

/// 可以直接處理的像素。由 `ImageExporter` 在背景的單一函式裡使用，不跨執行緒。
///
/// 半透明的像素維持來源的存法（預乘或不預乘），所以裁切、旋轉、直接輸出都不會改變任何一個值。
/// `CGContext` 只接受預乘的格式，經過它就會失真，所以這裡用 vImage。
final class Bitmap {
    enum Failure: Error { case unsupported, outOfMemory }

    private(set) var buffer: vImage_Buffer
    /// 灰階 1、灰階加透明度 2、RGB（含透明度或填充）4。
    private(set) var components: Int
    let bitsPerComponent: Int
    private(set) var alpha: CGImageAlphaInfo
    let colorSpace: CGColorSpace

    var size: PixelSize { PixelSize(width: Int(buffer.width), height: Int(buffer.height)) }
    var hasAlpha: Bool { alpha == .last || alpha == .premultipliedLast }
    var bytesPerPixel: Int { components * bitsPerComponent / 8 }

    /// 解壓 `image`。RGB 與灰階保留原本的色彩空間，其他的（CMYK、索引色、Lab、延伸範圍）轉成 sRGB。
    ///
    /// - Parameters:
    ///   - allowsGrayAlpha: `false` 時，灰階加透明度的圖也轉成 sRGB。
    ///   - allowsMarkup: `true` 時，畫不了彩色的（灰階、只能讀的描述檔）也轉成 sRGB，之後才能用 `draw`。
    init(_ image: CGImage, bitsPerComponent: Int, allowsGrayAlpha: Bool = true, allowsMarkup: Bool = false) throws {
        self.bitsPerComponent = bitsPerComponent
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        // ImageIO 對沒有描述檔的圖已經給 sRGB 或灰階 Gamma 2.2。
        let isOpaque = [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
        if let space = image.colorSpace, space.model == .rgb || space.model == .monochrome && (isOpaque || allowsGrayAlpha),
           space.copyICCData() != nil, !CGColorSpaceUsesExtendedRange(space),
           !allowsMarkup || space.model == .rgb && space.supportsOutput {
            colorSpace = space
        } else {
            colorSpace = sRGB
        }
        let isGray = colorSpace.model == .monochrome
        switch image.alphaInfo {
        case .last, .first: alpha = .last
        case .premultipliedLast, .premultipliedFirst: alpha = .premultipliedLast
        case .alphaOnly: throw Failure.unsupported
        default: alpha = isGray ? .none : .noneSkipLast
        }
        components = isGray ? (alpha == .none ? 1 : 2) : 4
        buffer = vImage_Buffer()

        guard var format = Self.format(components, bitsPerComponent, alpha, colorSpace) else { throw Failure.unsupported }
        if vImageBuffer_InitWithCGImage(&buffer, &format, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError { return }

        // vImage 不認得 10 位元的 HEIC 與 AVIF 這類擠在一起的格式，改用 CGContext 畫。
        // 它們沒有透明度；萬一有，也只能用預乘的。
        if hasAlpha { alpha = .premultipliedLast }
        buffer = vImage_Buffer()
        buffer = try Self.allocate(image.width, image.height, bytesPerPixel: components * bitsPerComponent / 8)
        guard let context = CGContext(data: buffer.data, width: image.width, height: image.height,
                                      bitsPerComponent: bitsPerComponent, bytesPerRow: buffer.rowBytes, space: colorSpace,
                                      bitmapInfo: Self.bitmapInfo(bitsPerComponent, alpha).rawValue)
        else { throw Failure.unsupported }
        memset(buffer.data, 0, buffer.rowBytes * image.height)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// 和 `other` 存法相同的一小塊，用在馬賽克的預覽。`values` 一個一個像素依序。
    init(like other: Bitmap, width: Int, height: Int, _ values: [UInt16]) throws {
        (components, bitsPerComponent, alpha, colorSpace) = (other.components, other.bitsPerComponent, other.alpha, other.colorSpace)
        buffer = try Self.allocate(width, height, bytesPerPixel: other.bytesPerPixel)
        for y in 0..<height {
            let row = buffer.data + y * buffer.rowBytes
            for x in 0..<(width * components) {
                let value = values[y * width * components + x]
                if bitsPerComponent == 8 {
                    row.storeBytes(of: UInt8(value), toByteOffset: x, as: UInt8.self)
                } else {
                    row.storeBytes(of: value, toByteOffset: 2 * x, as: UInt16.self)
                }
            }
        }
    }

    deinit { free(buffer.data) }

    // MARK: 處理

    /// 透明的地方鋪上白色。只用在 8 位元（不能存透明度的格式都是 8 位元）。
    func flattenOntoWhite() throws {
        guard hasAlpha else { return }
        precondition(bitsPerComponent == 8)
        let isPremultiplied = alpha == .premultipliedLast
        if components == 4 {
            try check(vImageFlatten_RGBA8888(&buffer, &buffer, [255, 255, 255, 255], isPremultiplied, vImage_Flags(kvImageNoFlags)))
            alpha = .noneSkipLast
            return
        }
        try replace(width: size.width, height: size.height, components: 1) { source, target in
            for y in 0..<Int(source.height) {
                let from = (source.data + y * source.rowBytes).assumingMemoryBound(to: UInt8.self)
                let to = (target.data + y * target.rowBytes).assumingMemoryBound(to: UInt8.self)
                for x in 0..<Int(source.width) {
                    let value = Int(from[2 * x]), opacity = Int(from[2 * x + 1])
                    let color = isPremultiplied ? value : (value * opacity + 127) / 255
                    to[x] = UInt8(min(255, color + 255 - opacity))
                }
            }
            return kvImageNoError
        }
        alpha = .none
    }

    /// 只留下一塊。在原本的記憶體裡搬動，不另外配置。
    func crop(to rect: CropRect) {
        guard rect.size != size else { return }
        for y in 0..<rect.height {
            memmove(buffer.data + y * buffer.rowBytes, buffer.data + (rect.y + y) * buffer.rowBytes + rect.x * bytesPerPixel, rect.width * bytesPerPixel)
        }
        buffer.width = vImagePixelCount(rect.width)
        buffer.height = vImagePixelCount(rect.height)
    }

    /// 用 Lanczos 取樣縮放。
    func scale(to size: PixelSize) throws {
        guard size != self.size else { return }
        if hasAlpha { return try scaleWithAlpha(to: size) }
        try replace(width: size.width, height: size.height, components: components) { source, target in
            Self.resample(&source, &target, components, bitsPerComponent)
        }
    }

    /// 透明的像素不影響旁邊的顏色。結果是不預乘的。
    ///
    /// 用預乘、只佔一半範圍的 16 位元計算：Lanczos 在邊緣會超出原本的最大值，如果透明度在那裡被截掉、顏色沒有，
    /// 除回來之後不透明的邊緣會多一圈亮邊。
    private func scaleWithAlpha(to size: PixelSize) throws {
        let flags = vImage_Flags(kvImageNoFlags)
        let count = components, bits = bitsPerComponent
        var wide = try Self.allocate(self.size.width, self.size.height, bytesPerPixel: count * 2)
        defer { free(wide.data) }
        /// 把每個色版當成一個像素。
        func planar(_ buffer: vImage_Buffer) -> vImage_Buffer {
            vImage_Buffer(data: buffer.data, height: buffer.height, width: buffer.width * vImagePixelCount(count), rowBytes: buffer.rowBytes)
        }
        var source = planar(buffer), values = planar(wide)
        try check(bits == 8 ? vImageConvert_Planar8To16U(&source, &values, flags) : vImageCopyBuffer(&source, &values, 2, flags))
        if alpha == .last {
            if count == 4 {
                try check(vImagePremultiplyData_RGBA16U(&wide, &wide, flags))
            } else {
                Self.premultiplyGray(wide)
            }
        }
        let halves = (0...65535).map { UInt16($0 / 2) }
        try check(vImageLookupTable_Planar16(&values, &values, halves, flags))

        var small = try Self.allocate(size.width, size.height, bytesPerPixel: count * 2)
        defer { free(small.data) }
        try check(Self.resample(&wide, &small, count, 16))
        try replace(width: size.width, height: size.height, components: count) { _, target in
            if bits == 8 {
                Self.unpremultiplyHalves(small, count, into: target) { UInt8(($0 * 255 + 32767) / 65535) }
            } else {
                Self.unpremultiplyHalves(small, count, into: target) { UInt16($0) }
            }
            return kvImageNoError
        }
        alpha = .last
    }

    private static func resample(_ source: inout vImage_Buffer, _ target: inout vImage_Buffer, _ components: Int, _ bits: Int) -> vImage_Error {
        let flags = vImage_Flags(kvImageHighQualityResampling)
        return switch (components, bits) {
        case (1, 8): vImageScale_Planar8(&source, &target, nil, flags)
        case (1, _): vImageScale_Planar16U(&source, &target, nil, flags)
        case (2, _): vImageScale_CbCr16U(&source, &target, nil, flags)
        case (_, 8): vImageScale_ARGB8888(&source, &target, nil, flags)
        default: vImageScale_ARGB16U(&source, &target, nil, flags)
        }
    }

    /// vImage 沒有灰階加透明度的版本。
    private static func premultiplyGray(_ buffer: vImage_Buffer) {
        for y in 0..<Int(buffer.height) {
            let row = (buffer.data + y * buffer.rowBytes).assumingMemoryBound(to: UInt16.self)
            for x in 0..<Int(buffer.width) { row[2 * x] = UInt16((Int(row[2 * x]) * Int(row[2 * x + 1]) + 32767) / 65535) }
        }
    }

    /// 顏色除以透明度，透明度放大回原本的範圍。
    private static func unpremultiplyHalves<Value>(_ source: vImage_Buffer, _ components: Int, into target: vImage_Buffer,
                                                   _ convert: (Int) -> Value) {
        for y in 0..<Int(source.height) {
            let from = (source.data + y * source.rowBytes).assumingMemoryBound(to: UInt16.self)
            let to = (target.data + y * target.rowBytes).assumingMemoryBound(to: Value.self)
            for x in 0..<Int(source.width) {
                let pixel = x * components, opacity = Int(from[pixel + components - 1])
                for c in 0..<(components - 1) {
                    to[pixel + c] = convert(opacity == 0 ? 0 : min(65535, (Int(from[pixel + c]) * 65535 + opacity / 2) / opacity))
                }
                // 不透明的 65535 減半之後是 32767。
                to[pixel + components - 1] = convert(opacity >= 32767 ? 65535 : opacity * 2)
            }
        }
    }

    /// 只搬動像素，不改變任何值。
    func apply(_ transform: PixelTransform) throws {
        if transform.isMirrored {
            try move(width: size.width, height: size.height) { source, target, flags in
                switch bytesPerPixel {
                case 1: vImageHorizontalReflect_Planar8(&source, &target, flags)
                case 2: vImageHorizontalReflect_Planar16U(&source, &target, flags)
                case 4: vImageHorizontalReflect_ARGB8888(&source, &target, flags)
                default: vImageHorizontalReflect_ARGB16U(&source, &target, flags)
                }
            }
        }
        guard transform.rotation != .none else { return }
        // vImage 的常數是逆時針的次數。
        let turns = UInt8(4 - transform.rotation.quarterTurns)
        let target = transform.rotation.swapsSides ? size.swapped : size
        try move(width: target.width, height: target.height) { source, target, flags in
            switch bytesPerPixel {
            case 1: vImageRotate90_Planar8(&source, &target, turns, 0, flags)
            case 2: vImageRotate90_Planar16U(&source, &target, turns, 0, flags)
            case 4: vImageRotate90_ARGB8888(&source, &target, turns, [0, 0, 0, 0], flags)
            default: vImageRotate90_ARGB16U(&source, &target, turns, [0, 0, 0, 0], flags)
            }
        }
    }

    /// 不複製像素。回傳的影像會留住這個物件，之後不要再改它。
    func makeImage() throws -> CGImage {
        let owner = Unmanaged.passRetained(self)
        guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: buffer.data, size: buffer.rowBytes * size.height,
                                            releaseData: { info, _, _ in Unmanaged<Bitmap>.fromOpaque(info!).release() })
        else {
            owner.release()
            throw Failure.outOfMemory
        }
        guard let image = CGImage(width: size.width, height: size.height, bitsPerComponent: bitsPerComponent,
                                  bitsPerPixel: bytesPerPixel * 8, bytesPerRow: buffer.rowBytes, space: colorSpace,
                                  bitmapInfo: Self.bitmapInfo(bitsPerComponent, alpha), provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent)
        else { throw Failure.unsupported }
        return image
    }

    // MARK: 工具

    private func move(width: Int, height: Int,
                      _ body: (inout vImage_Buffer, inout vImage_Buffer, vImage_Flags) -> vImage_Error) throws {
        try replace(width: width, height: height, components: components) { body(&$0, &$1, vImage_Flags(kvImageNoFlags)) }
    }

    /// 處理到新的一塊記憶體，成功後換掉舊的。
    private func replace(width: Int, height: Int, components: Int,
                         _ body: (inout vImage_Buffer, inout vImage_Buffer) -> vImage_Error) throws {
        var target = try Self.allocate(width, height, bytesPerPixel: components * bitsPerComponent / 8)
        var source = buffer
        let result = body(&source, &target)
        guard result == kvImageNoError else {
            free(target.data)
            throw result == kvImageMemoryAllocationError ? Failure.outOfMemory : Failure.unsupported
        }
        free(buffer.data)
        buffer = target
        self.components = components
    }

    private func check(_ error: vImage_Error) throws {
        if error != kvImageNoError { throw Failure.unsupported }
    }

    private static func allocate(_ width: Int, _ height: Int, bytesPerPixel: Int) throws -> vImage_Buffer {
        var buffer = vImage_Buffer()
        guard vImageBuffer_Init(&buffer, vImagePixelCount(height), vImagePixelCount(width), UInt32(bytesPerPixel * 8),
                                vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Failure.outOfMemory }
        return buffer
    }

    static func bitmapInfo(_ bits: Int, _ alpha: CGImageAlphaInfo) -> CGBitmapInfo {
        CGBitmapInfo(rawValue: alpha.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0))
    }

    private static func format(_ components: Int, _ bits: Int, _ alpha: CGImageAlphaInfo, _ space: CGColorSpace) -> vImage_CGImageFormat? {
        vImage_CGImageFormat(bitsPerComponent: bits, bitsPerPixel: bits * components, colorSpace: space,
                             bitmapInfo: bitmapInfo(bits, alpha))
    }
}
