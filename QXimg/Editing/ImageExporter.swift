import CoreGraphics
import Foundation
import ImageIO

/// 從原檔重新解碼，照 `ExportPlan` 處理並編碼成檔案。不決定檔名，也不碰目的地資料夾的其他檔案。
enum ImageExporter {
    /// 在背景把結果寫到 `url`，那裡必須還沒有檔案。失敗或取消時不留下檔案。
    ///
    /// 不能輸出時丟出 `ExportError`，寫入失敗丟出 `FileOperationError`，取消丟出 `CancellationError`。
    /// 原檔在顯示之後被換成另一種尺寸時丟出 `FileOperationError.sourceChanged`，因為裁切框已經對不上。
    ///
    /// - Parameter frame: 動畫圖要輸出第幾格，從 0 起算。不是動畫時用 `nil`。
    @concurrent static func write(_ plan: ExportPlan, from path: String, frame: Int? = nil, to url: URL) async throws {
        try Task.checkCancellation()
        // 編碼的結果整份在記憶體裡：ImageIO 就算寫進檔案，也是全部編好才一次寫出，而且失敗時不說原因。
        let data = try autoreleasepool { try encode(plan, path: path, frame: frame) }
        try save(data, to: url)
    }

    /// 在背景照 `plan` 處理，回傳 PNG 的資料，不寫檔。尺寸、裁切與標記和 `write` 相同，不管 `plan` 原本是哪一種格式。
    ///
    /// 錯誤和 `write` 相同，只是沒有寫入的部分。
    @concurrent static func pngData(_ plan: ExportPlan, from path: String, frame: Int? = nil) async throws -> Data {
        try Task.checkCancellation()
        var plan = plan
        plan.format = .png
        return try autoreleasepool { try encode(plan, path: path, frame: frame) }
    }

    /// 沒有指定第幾格時用哪一格，和 `ImageDecoder.decode` 相同。
    static func defaultFrame(of source: CGImageSource) -> Int {
        AnimationInfo(source: source).isAnimated ? 0 : CGImageSourceGetPrimaryImageIndex(source)
    }

    // MARK: 處理

    private static func encode(_ plan: ExportPlan, path: String, frame: Int?) throws -> Data {
        if let problem = plan.problem { throw problem }
        let source: CGImageSource
        do {
            source = try ImageDecoder.openSource(path: path)
        } catch let error as ImageDecodeError {
            throw ExportError(error)
        }
        let index = frame ?? defaultFrame(of: source)
        guard (0..<CGImageSourceGetCount(source)).contains(index) else { throw ExportError.cannotDecode }
        let properties = ImageDecoder.properties(of: source, at: index)
        guard let size = ImageDecoder.pixelSize(in: properties) else { throw ExportError.cannotDecode }
        guard size == plan.imageSize else { throw FileOperationError.sourceChanged }

        let transform = PixelTransform(orientation: ImageDecoder.orientation(in: properties), rotation: plan.rotation)
        let part = try pixels(of: source, at: index, plan: plan, transform: transform)
        let bitmap = part.bitmap
        let image: CGImage
        do {
            try Task.checkCancellation()
            // 先鋪白再縮小，結果和反過來相同，但不用處理透明度。
            if !plan.format.supportsAlpha { try bitmap.flattenOntoWhite() }
            try addMarkups(to: part, plan, transform)
            bitmap.crop(to: CropRect(x: part.crop.x - part.region.x, y: part.crop.y - part.region.y,
                                     width: part.crop.width, height: part.crop.height))
            try bitmap.scale(to: transform.rotation.swapsSides ? plan.outputSize.swapped : plan.outputSize)
            try Task.checkCancellation()
            try bitmap.apply(transform)
            image = try bitmap.makeImage()
        } catch is Bitmap.Failure {
            throw ExportError.encodingFailed
        }
        try Task.checkCancellation()

        // 容量先留足，沒寫到的部分不佔實際的記憶體。讓它邊寫邊長大的話，每次換大一點的區塊，放掉的舊區塊系統不會馬上收回：
        // 連續匯出時，每一張會多留一份輸出檔大小的記憶體，累積到約 2 GB 才降（macOS 27 實測）。
        let data = NSMutableData(capacity: image.bytesPerRow * image.height + (1 << 20)) ?? NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, plan.format.typeIdentifier as CFString, 1, nil) else {
            throw ExportError.encodingFailed
        }
        CGImageDestinationAddImage(destination, image, outputProperties(plan, properties, transform) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.encodingFailed }
        return data as Data
    }

    /// 解出來的一塊，方向還沒套用。座標都是儲存的像素。
    private struct Part {
        let bitmap: Bitmap
        /// 儲存的整張圖。
        let stored: PixelSize
        /// 要輸出的範圍。
        let crop: CropRect
        /// `bitmap` 涵蓋的範圍：`crop`，加上被它切到的馬賽克格子（要整格才能算平均）。
        let region: CropRect
        let mosaics: [MosaicCells]
        /// 馬賽克以外的標記，照上下順序。
        let markups: [Markup]
    }

    /// 解出要用的那一塊，方向還沒套用。
    ///
    /// 動畫圖也用 `CGImageSourceCreateImageAtIndex`：它給的是合成好的整格。`AnimationDecoder` 走縮圖功能，
    /// 半透明的像素會變成預乘的，單邊也有上限。
    private static func pixels(of source: CGImageSource, at index: Int, plan: ExportPlan, transform: PixelTransform) throws -> Part {
        guard let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw ExportError.cannotDecode
        }
        let expected = transform.rotation.swapsSides ? plan.canvasSize.swapped : plan.canvasSize
        var part = CropRect(x: 0, y: 0, width: image.width, height: image.height)
        // 少數格式（部分 RAW）解出來的尺寸可能和檔頭寫的差幾個像素，照比例換算。差太多就是解錯了。
        let scaleX = Double(image.width) / Double(expected.width), scaleY = Double(image.height) / Double(expected.height)
        guard abs(scaleX - 1) < 0.05, abs(scaleY - 1) < 0.05 else { throw ExportError.cannotDecode }
        if let crop = plan.crop {
            part = transform.storedRect(of: crop, stored: expected)
            if scaleX != 1 || scaleY != 1 {
                let left = Int(Double(part.x) * scaleX), top = Int(Double(part.y) * scaleY)
                part = CropRect(x: left, y: top, width: max(1, min(image.width - left, Int(Double(part.width) * scaleX))),
                                height: max(1, min(image.height - top, Int(Double(part.height) * scaleY))))
            }
        }

        let stored = PixelSize(width: image.width, height: image.height)
        var markups = plan.markups
        if stored != expected {
            let (x, y) = transform.rotation.swapsSides ? (scaleY, scaleX) : (scaleX, scaleY)
            markups = markups.map { $0.scaled(x: x, y: y) }
        }
        let mosaics = markups.compactMap { markup -> MosaicCells? in
            guard case .mosaic(let rect) = markup.shape else { return nil }
            let cells = MosaicGrid(rect: rect, canvas: plan.imageSize).stored(transform, stored: stored).touching(part)
            return cells.isEmpty ? nil : cells
        }
        markups.removeAll { $0.tool == .mosaic }
        let region = mosaics.reduce(part) { $0.union($1.bounds) }

        guard let cropped = image.cropping(to: region.cgRect), cropped.width == region.width, cropped.height == region.height else {
            throw ExportError.cannotDecode
        }
        do {
            // HEIC 與 AVIF 存成灰階加透明度時寫得出來，但系統讀不回來（macOS 27 實測）。
            let bitmap = try Bitmap(cropped, bitsPerComponent: image.bitsPerComponent > 8 && plan.format.keeps16Bits ? 16 : 8,
                                    allowsGrayAlpha: !plan.format.hasQuality || !plan.format.supportsAlpha,
                                    allowsMarkup: !markups.isEmpty)
            return Part(bitmap: bitmap, stored: stored, crop: part, region: region, mosaics: mosaics, markups: markups)
        } catch is Bitmap.Failure {
            throw ExportError.cannotDecode
        }
    }

    /// 馬賽克從原圖算，全部算好才填；其他標記疊在上面。
    private static func addMarkups(to part: Part, _ plan: ExportPlan, _ transform: PixelTransform) throws {
        let mosaics = part.mosaics.map { $0.offset(x: -part.region.x, y: -part.region.y) }
        let averages = mosaics.map(part.bitmap.averages)
        for (cells, averages) in zip(mosaics, averages) { part.bitmap.fill(cells, with: averages) }
        guard !part.markups.isEmpty else { return }
        try Task.checkCancellation()
        let canvas = transform.rotation.swapsSides ? part.stored.swapped : part.stored
        try part.bitmap.draw(part.markups, canvas: canvas, imageSize: plan.imageSize,
                             visible: transform.canvasRect(of: part.crop, stored: part.stored),
                             transform: transform, origin: (part.region.x, part.region.y))
    }

    /// 只列出要寫的。**不要把來源的屬性傳進來**，裡面有拍攝資訊與位置。
    private static func outputProperties(_ plan: ExportPlan, _ source: [CFString: Any], _ transform: PixelTransform) -> [CFString: Any] {
        var properties: [CFString: Any] = [:]
        if plan.format.hasQuality { properties[kCGImageDestinationLossyCompressionQuality] = Double(plan.quality) / 100 }
        if plan.format == .tiff { properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] }  // LZW
        if let x = source[kCGImagePropertyDPIWidth] as? Double, let y = source[kCGImagePropertyDPIHeight] as? Double, x > 0, y > 0 {
            properties[kCGImagePropertyDPIWidth] = transform.rotation.swapsSides ? y : x
            properties[kCGImagePropertyDPIHeight] = transform.rotation.swapsSides ? x : y
        }
        return properties
    }

    // MARK: 寫檔

    private static func save(_ data: Data, to url: URL) throws {
        try Task.checkCancellation()
        let path = url.path
        let output = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o666)
        guard output >= 0 else {
            throw errno == ENOENT || errno == ENOTDIR ? FileOperationError.destinationFolderMissing : FileOperations.error(errno, path, path)
        }
        defer { close(output) }
        do {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    try Task.checkCancellation()
                    let count = Darwin.write(output, bytes.baseAddress! + offset, min(bytes.count - offset, 4 << 20))
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw FileOperations.error(errno, path, path)
                    }
                    offset += count
                }
            }
        } catch {
            unlink(path)
            throw error
        }
    }
}

private extension ExportPlan {
    /// 旋轉之後、裁切之前的尺寸。
    var canvasSize: PixelSize { rotation.swapsSides ? imageSize.swapped : imageSize }
}
