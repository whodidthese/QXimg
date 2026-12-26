import CoreGraphics

/// 方向鍵在網格裡移動的方向。
enum GridDirection: Sendable {
    case left, right, up, down, first, last
}

/// 網格的排列：每一格大小相同，由左到右、由上到下。純計算，只算需要的項目，1 萬個項目也不必先算完。
struct GridGeometry: Equatable, Sendable {
    static let margin = 16.0
    static let minimumSpacing = 8.0

    let count: Int
    /// 看得到的寬度。
    let width: Double
    let cell: CGSize
    /// 螢幕的實體像素與點的比例。位置對齊實體像素，縮圖的邊緣才不會模糊。
    var backingScale = 1.0

    var columns: Int {
        max(1, Int(((width - Self.margin * 2 + Self.minimumSpacing) / (cell.width + Self.minimumSpacing)).rounded(.down)))
    }

    var rows: Int { (count + columns - 1) / columns }

    var contentHeight: Double {
        guard count > 0 else { return 0 }
        return Self.margin * 2 + Double(rows) * (cell.height + Self.minimumSpacing) - Self.minimumSpacing
    }

    /// 剩下的寬度平均分在每一欄之間。只有一欄時置中。
    private var columnPitch: Double {
        guard columns > 1 else { return 0 }
        return (width - Self.margin * 2 - cell.width) / Double(columns - 1)
    }

    private var rowPitch: Double { cell.height + Self.minimumSpacing }

    func frame(at index: Int) -> CGRect {
        let left = columns > 1 ? Self.margin + Double(index % columns) * columnPitch : max(0, (width - cell.width) / 2)
        return CGRect(x: (left * backingScale).rounded(.down) / backingScale,
                      y: Self.margin + Double(index / columns) * rowPitch, width: cell.width, height: cell.height)
    }

    /// 和這個範圍重疊的那幾列的所有項目。
    func indexes(in rect: CGRect) -> Range<Int> {
        guard count > 0, rect.height > 0 else { return 0..<0 }
        let first = max(0, Int(((rect.minY - Self.margin) / rowPitch).rounded(.down)))
        let last = Int(((rect.maxY - Self.margin) / rowPitch).rounded(.down))
        guard last >= first, first < rows else { return 0..<0 }
        return (first * columns)..<min(count, (last + 1) * columns)
    }

    /// 從 `index` 往某個方向走一格。到邊就停住。
    func neighbor(of index: Int, _ direction: GridDirection) -> Int {
        guard count > 0 else { return 0 }
        switch direction {
        case .left: return max(0, index - 1)
        case .right: return min(count - 1, index + 1)
        case .up: return index >= columns ? index - columns : index
        // 下一列比較短、正下方沒有項目時，走到最後一個。
        case .down: return index / columns < rows - 1 ? min(count - 1, index + columns) : index
        case .first: return 0
        case .last: return count - 1
        }
    }

    /// 捲動位置的上限。
    func maximumOffset(height: Double) -> Double { max(0, contentHeight - height) }

    /// 讓 `index` 看得到的捲動位置。`centered` 是放在中間，否則只捲最少的距離。
    func offset(revealing index: Int, from offset: Double, height: Double, centered: Bool) -> Double {
        let frame = frame(at: index)
        let target: Double
        if centered {
            target = frame.midY - height / 2
        } else if frame.minY - Self.minimumSpacing < offset {
            target = frame.minY - Self.margin
        } else if frame.maxY + Self.minimumSpacing > offset + height {
            target = frame.maxY + Self.margin - height
        } else {
            target = offset
        }
        return min(max(target, 0), maximumOffset(height: height)).rounded()
    }

    /// 等比縮進 `area` 並置中，不放大超過原本的像素。
    static func fit(_ size: CGSize, in area: CGRect, backingScale: Double) -> CGRect {
        guard size.width > 0, size.height > 0 else { return area }
        let scale = min(1 / backingScale, area.width / size.width, area.height / size.height)
        let fitted = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        func aligned(_ value: Double) -> Double { (value * backingScale).rounded() / backingScale }
        return CGRect(x: aligned(area.midX - fitted.width / 2), y: aligned(area.midY - fitted.height / 2),
                      width: fitted.width, height: fitted.height)
    }
}
