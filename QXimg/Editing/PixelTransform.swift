import Foundation

/// 檔案儲存的像素到輸出的方向：先左右翻轉（可能沒有），再順時針轉幾個 90 度。EXIF 方向與使用者的旋轉合併成一個。
struct PixelTransform: Equatable, Sendable {
    let isMirrored: Bool
    let rotation: Rotation

    /// - Parameter orientation: EXIF 方向，1 到 8。
    init(orientation: Int, rotation: Rotation) {
        let turns: Int
        (isMirrored, turns) = switch orientation {
        case 2: (true, 0)
        case 3: (false, 2)
        case 4: (true, 2)
        case 5: (true, 3)
        case 6: (false, 1)
        case 7: (true, 1)
        case 8: (false, 3)
        default: (false, 0)
        }
        self.rotation = rotation.adding(quarterTurns: turns)
    }

    /// 輸出座標的框對應到儲存的像素的哪一塊。`stored` 是儲存的尺寸。
    func storedRect(of rect: CropRect, stored: PixelSize) -> CropRect {
        var rect = rect
        var canvas = rotation.swapsSides ? stored.swapped : stored
        for _ in 0..<rotation.quarterTurns {
            rect = rect.rotatedLeft(in: canvas)
            canvas = canvas.swapped
        }
        if isMirrored { rect.x = stored.width - rect.x - rect.width }
        return rect
    }

    /// `storedRect` 反過來：儲存的像素的一塊，在輸出的座標是哪一塊。
    func canvasRect(of rect: CropRect, stored: PixelSize) -> CropRect {
        var rect = rect
        if isMirrored { rect.x = stored.width - rect.x - rect.width }
        var canvas = stored
        for _ in 0..<rotation.quarterTurns {
            rect = rect.rotatedRight(in: canvas)
            canvas = canvas.swapped
        }
        return rect
    }
}
