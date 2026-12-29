import CoreGraphics
import Foundation

/// 馬賽克的格子：從範圍的左上角排起，最右與最下的一格放不下時只有一部分。單位是整數像素。
struct MosaicGrid: Equatable, Sendable {
    let rect: CropRect
    let cell: Int

    init(rect: CropRect, canvas: PixelSize) { self.init(rect: rect, cell: MarkupMetrics(canvas: canvas).mosaicCell) }

    init(rect: CropRect, cell: Int) {
        self.rect = rect
        self.cell = cell
    }

    var columns: Int { (rect.width + cell - 1) / cell }
    var rows: Int { (rect.height + cell - 1) / cell }

    /// 每一欄、每一列的範圍，座標是旋轉之後的圖。
    var columnRanges: [Range<Int>] { Self.split(rect.x, rect.width, cell) }
    var rowRanges: [Range<Int>] { Self.split(rect.y, rect.height, cell) }

    private static func split(_ start: Int, _ length: Int, _ cell: Int) -> [Range<Int>] {
        stride(from: 0, to: length, by: cell).map { start + $0..<start + min($0 + cell, length) }
    }

    /// 同樣的格子在儲存的像素裡的位置，由小到大。`stored` 是儲存的尺寸。
    func stored(_ transform: PixelTransform, stored: PixelSize) -> MosaicCells {
        let columns = columnRanges.map { transform.storedRect(of: CropRect(x: $0.lowerBound, y: rect.y, width: $0.count, height: rect.height), stored: stored) }
        let rows = rowRanges.map { transform.storedRect(of: CropRect(x: rect.x, y: $0.lowerBound, width: rect.width, height: $0.count), stored: stored) }
        let (across, down) = transform.rotation.swapsSides ? (rows, columns) : (columns, rows)
        return MosaicCells(columns: across.map { $0.x..<$0.x + $0.width }.sorted { $0.lowerBound < $1.lowerBound },
                           rows: down.map { $0.y..<$0.y + $0.height }.sorted { $0.lowerBound < $1.lowerBound })
    }
}

/// 一塊像素上的格子。相鄰的格子緊接著，沒有空隙。
struct MosaicCells: Equatable, Sendable {
    var columns: [Range<Int>]
    var rows: [Range<Int>]

    var isEmpty: Bool { columns.isEmpty || rows.isEmpty }
    /// 全部格子合起來的範圍。
    var bounds: CropRect {
        guard let left = columns.first?.lowerBound, let right = columns.last?.upperBound,
              let top = rows.first?.lowerBound, let bottom = rows.last?.upperBound else { return CropRect(x: 0, y: 0, width: 0, height: 0) }
        return CropRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// 只留下和 `rect` 有重疊的，每一格仍然完整。
    func touching(_ rect: CropRect) -> MosaicCells {
        MosaicCells(columns: columns.filter { $0.overlaps(rect.x..<rect.x + rect.width) }, rows: rows.filter { $0.overlaps(rect.y..<rect.y + rect.height) })
    }

    func offset(x: Int, y: Int) -> MosaicCells {
        MosaicCells(columns: columns.map { $0.lowerBound + x..<$0.upperBound + x }, rows: rows.map { $0.lowerBound + y..<$0.upperBound + y })
    }
}

/// 畫面上的馬賽克：一格一個像素的小圖，用最近點放大。格子的位置與大小和輸出相同，顏色接近。
struct MosaicPreview: Sendable {
    /// 寬高是格子的欄數與列數，方向是旋轉之後的圖。
    let image: CGImage
    /// `image` 要放的位置（旋轉之後的圖片像素）。最右與最下的格子不完整時比 `clip` 大。
    let frame: CGRect
    /// 馬賽克的範圍，超出的部分要裁掉。
    let clip: CGRect

    /// 在背景計算。取消或影像無法處理時是 `nil`。
    ///
    /// - Parameters:
    ///   - rect: 馬賽克的範圍，座標是旋轉之後的圖。
    ///   - image: 顯示用的影像，可以比原圖小。方向已經套用，**還沒有旋轉**（`DecodedImage.image`）。
    ///   - imageSize: 原圖的尺寸（`EditState.imageSize`）。
    @concurrent static func make(rect: CropRect, image: CGImage, imageSize: PixelSize, rotation: Rotation) async -> MosaicPreview? {
        if Task.isCancelled { return nil }
        return autoreleasepool { try? compute(rect: rect, image: image, imageSize: imageSize, rotation: rotation) }
    }

    private static func compute(rect: CropRect, image: CGImage, imageSize: PixelSize, rotation: Rotation) throws -> MosaicPreview {
        let transform = PixelTransform(orientation: 1, rotation: rotation)
        let grid = MosaicGrid(rect: rect, canvas: imageSize)
        let cells = grid.stored(transform, stored: imageSize)
        /// 換成顯示用影像的像素，每一格至少一個像素。
        func scaled(_ ranges: [Range<Int>], _ from: Int, _ to: Int) -> [Range<Int>] {
            ranges.map {
                let low = min(max($0.lowerBound * to / from, 0), to - 1)
                return low..<min(max((2 * $0.upperBound * to + from) / (2 * from), low + 1), to)
            }
        }
        let shown = MosaicCells(columns: scaled(cells.columns, imageSize.width, image.width), rows: scaled(cells.rows, imageSize.height, image.height))
        let bounds = shown.bounds
        guard !shown.isEmpty, let part = image.cropping(to: bounds.cgRect) else { throw Bitmap.Failure.unsupported }
        let small = try Bitmap(part, bitsPerComponent: 8).averages(shown.offset(x: -bounds.x, y: -bounds.y)).makeBitmap()
        try small.apply(transform)
        return MosaicPreview(image: try small.makeImage(),
                             frame: CGRect(x: rect.x, y: rect.y, width: grid.columns * grid.cell, height: grid.rows * grid.cell), clip: rect.cgRect)
    }

    /// 座標的規定和 `MarkupDrawing.draw` 相同。
    func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: clip)
        context.interpolationQuality = .none
        // `CGContext` 畫影像時 y 向上。
        context.translateBy(x: frame.minX, y: frame.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: frame.size))
    }
}
