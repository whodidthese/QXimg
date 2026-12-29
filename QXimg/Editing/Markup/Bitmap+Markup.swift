import Accelerate
import CoreGraphics

/// 每一格的平均，存法（色版、位元數、預乘與否）和來源相同。
struct MosaicAverages {
    let columns: Int
    let rows: Int
    /// 一格一格依序，每格 `components` 個數值。
    let values: [UInt16]
    fileprivate let makeSmall: ([UInt16]) throws -> Bitmap

    func makeBitmap() throws -> Bitmap { try makeSmall(values) }
}

/// 標記畫到像素上。
///
/// 馬賽克直接在原本的存法上平均與填滿。其他標記先畫在小塊的透明 `CGContext` 上，再自己疊回來，
/// 所以沒有蓋到的像素（包含半透明、不預乘的）一個值都不會變，也不用另外配置整張圖大小的記憶體。
extension Bitmap {
    // MARK: 馬賽克

    /// 每一格的平均。有透明度時用預乘的值平均，透明的像素不會把自己的顏色混進來。
    ///
    /// 逐列用 vDSP 加總，除錯版也一樣快。
    func averages(_ cells: MosaicCells) -> MosaicAverages {
        let count = components, bounds = cells.bounds, width = bounds.width
        let samples = vDSP_Length(width * count), pixels = vDSP_Length(width), step = vDSP_Stride(count)
        let most = Float(bitsPerComponent == 8 ? 255 : 65535)
        let isStraight = alpha == .last
        var row = [Float](repeating: 0, count: width * count), sums = row
        var values: [UInt16] = []
        values.reserveCapacity(cells.columns.count * cells.rows.count * count)
        for band in cells.rows {
            vDSP_vclr(&sums, 1, samples)
            for y in band {
                let start = buffer.data + y * buffer.rowBytes + bounds.x * bytesPerPixel
                if bitsPerComponent == 8 {
                    vDSP_vfltu8(start.assumingMemoryBound(to: UInt8.self), 1, &row, 1, samples)
                } else {
                    vDSP_vfltu16(start.assumingMemoryBound(to: UInt16.self), 1, &row, 1, samples)
                }
                row.withUnsafeBufferPointer { row in
                    sums.withUnsafeMutableBufferPointer { sums in
                        let row = row.baseAddress!, sums = sums.baseAddress!
                        guard isStraight else { return vDSP_vadd(row, 1, sums, 1, sums, 1, samples) }
                        let opacity = row + count - 1
                        for c in 0..<(count - 1) { vDSP_vma(row + c, step, opacity, step, sums + c, step, sums + c, step, pixels) }
                        vDSP_vadd(opacity, step, sums + count - 1, step, sums + count - 1, step, pixels)
                    }
                }
            }
            sums.withUnsafeBufferPointer { sums in
                for column in cells.columns {
                    let area = Double(column.count * band.count)
                    func total(_ c: Int) -> Double {
                        var sum: Float = 0
                        vDSP_sve(sums.baseAddress! + (column.lowerBound - bounds.x) * count + c, step, &sum, vDSP_Length(column.count))
                        return Double(sum)
                    }
                    let opacity = isStraight ? total(count - 1) : 0
                    for c in 0..<count {
                        let value = !isStraight || c == count - 1 ? total(c) / area : opacity == 0 ? 0 : total(c) / opacity
                        values.append(UInt16(min(value.rounded(), Double(most))))
                    }
                }
            }
        }
        let columns = cells.columns.count, rows = cells.rows.count
        return MosaicAverages(columns: columns, rows: rows, values: values) { [self] in try Bitmap(like: self, width: columns, height: rows, $0) }
    }

    /// 整格換成平均的顏色。兩個馬賽克重疊時要先把兩個的平均都算好再填，才都是從原圖算的。
    func fill(_ cells: MosaicCells, with averages: MosaicAverages) {
        let size = bytesPerPixel, bounds = cells.bounds
        for (rowIndex, band) in cells.rows.enumerated() {
            let first = buffer.data + band.lowerBound * buffer.rowBytes + bounds.x * size
            for (columnIndex, column) in cells.columns.enumerated() {
                let at = (rowIndex * cells.columns.count + columnIndex) * components
                // 一個像素重複到 16 位元組，交給系統填滿。
                var pattern = [UInt8](repeating: 0, count: 16)
                for i in 0..<(16 * 8 / bitsPerComponent) {
                    let value = averages.values[at + i % components]
                    if bitsPerComponent == 8 {
                        pattern[i] = UInt8(value)
                    } else {
                        pattern[2 * i] = UInt8(value & 255)
                        pattern[2 * i + 1] = UInt8(value >> 8)
                    }
                }
                memset_pattern16(first + (column.lowerBound - bounds.x) * size, pattern, column.count * size)
            }
            for y in band.dropFirst() { memcpy(first + (y - band.lowerBound) * buffer.rowBytes, first, bounds.width * size) }
        }
    }

    // MARK: 其他標記

    /// 分塊的邊長。分塊從旋轉之後的圖的左上角排起，和裁切框無關，所以裁切不會改變抗鋸齒。
    private static let tileSide = 512

    /// 把馬賽克以外的標記疊上去。只能用在 RGB（建立時 `allowsMarkup` 是 `true`）。
    ///
    /// - Parameters:
    ///   - markups: 座標是旋轉之後的圖。
    ///   - canvas: 旋轉之後、裁切之前的尺寸。
    ///   - imageSize: 原圖的尺寸，粗細與字級由它決定。只有解出來的尺寸和檔頭不同時才和 `canvas` 差幾個像素。
    ///   - visible: 只需要畫的範圍（裁切框）。
    ///   - origin: 這塊像素的左上角在儲存的圖裡的位置。
    func draw(_ markups: [Markup], canvas: PixelSize, imageSize: PixelSize, visible: CropRect, transform: PixelTransform, origin: (x: Int, y: Int)) throws {
        let area = visible.cgRect
        let drawings = markups.compactMap { MarkupDrawing($0, canvas: imageSize) }.filter { $0.touches(area) }
        guard !drawings.isEmpty else { return }
        let side = Self.tileSide, space = colorSpace
        // 16 位元的預乘格式：半透明的邊緣疊回去時沒有多餘的捨入。
        guard components == 4, let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 16, bytesPerRow: side * 8, space: space,
            bitmapInfo: Self.bitmapInfo(16, .premultipliedLast).rawValue), let data = context.data else { throw Failure.unsupported }
        context.translateBy(x: 0, y: Double(side))
        context.scaleBy(x: 1, y: -1)

        let stored = transform.rotation.swapsSides ? canvas.swapped : canvas
        /// 旋轉之後的圖的一個像素，在這塊記憶體的哪裡。
        func address(_ x: Int, _ y: Int) -> Int {
            let pixel = transform.storedRect(of: CropRect(x: x, y: y, width: 1, height: 1), stored: stored)
            return (pixel.y - origin.y) * buffer.rowBytes + (pixel.x - origin.x) * bytesPerPixel
        }
        let first = address(0, 0), stepX = address(1, 0) - first, stepY = address(0, 1) - first

        for tileY in (visible.y / side)...((visible.y + visible.height - 1) / side) {
            for tileX in (visible.x / side)...((visible.x + visible.width - 1) / side) {
                let left = tileX * side, top = tileY * side
                let tile = CGRect(x: left, y: top, width: side, height: side)
                let touching = drawings.filter { $0.touches(tile) }
                if touching.isEmpty { continue }
                try Task.checkCancellation()
                memset(data, 0, side * side * 8)
                context.saveGState()
                context.translateBy(x: Double(-left), y: Double(-top))
                autoreleasepool { for drawing in touching { drawing.draw(in: context) } }
                context.restoreGState()
                context.flush()
                let columns = max(visible.x, left)..<min(visible.x + visible.width, left + side)
                for y in max(visible.y, top)..<min(visible.y + visible.height, top + side) {
                    let ink = data + ((y - top) * side + columns.lowerBound - left) * 8
                    blend(ink.assumingMemoryBound(to: UInt16.self), count: columns.count,
                          onto: buffer.data + first + columns.lowerBound * stepX + y * stepY, step: stepX)
                }
            }
        }
    }

    /// 把一列預乘的 16 位元 RGBA 疊到像素上。完全透明的不碰。
    private func blend(_ ink: UnsafePointer<UInt16>, count: Int, onto start: UnsafeMutableRawPointer, step: Int) {
        let is8Bit = bitsPerComponent == 8, isStraight = alpha == .last, channels = alpha == .premultipliedLast ? 4 : 3
        let whole = UnsafeRawPointer(ink).assumingMemoryBound(to: UInt64.self)
        func load(_ pixel: UnsafeMutableRawPointer, _ c: Int) -> Int {
            is8Bit ? Int(pixel.load(fromByteOffset: c, as: UInt8.self)) * 257 : Int(pixel.load(fromByteOffset: 2 * c, as: UInt16.self))
        }
        func store(_ value: Int, _ pixel: UnsafeMutableRawPointer, _ c: Int) {
            let value = min(value, 65535)
            if is8Bit {
                pixel.storeBytes(of: UInt8((value + 128) / 257), toByteOffset: c, as: UInt8.self)
            } else {
                pixel.storeBytes(of: UInt16(value), toByteOffset: 2 * c, as: UInt16.self)
            }
        }
        var x = 0
        while x < count {
            defer { x += 1 }
            if whole[x] == 0 { continue }
            let source = ink + 4 * x, pixel = start + x * step
            let opacity = Int(source[3]), rest = 65535 - opacity
            if isStraight {
                // 結果的顏色 =（標記的預乘顏色 + 原本的顏色 × 原本的透明度 × 剩下的比例）÷ 結果的透明度。
                let below = load(pixel, 3), total = opacity * 65535 + below * rest
                if total == 0 { continue }
                for c in 0..<3 { store((Int(source[c]) * 65535 * 65535 + load(pixel, c) * below * rest + total / 2) / total, pixel, c) }
                store((total + 32767) / 65535, pixel, 3)
            } else {
                for c in 0..<channels { store(Int(source[c]) + (load(pixel, c) * rest + 32767) / 65535, pixel, c) }
            }
        }
    }
}
