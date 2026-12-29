import CoreGraphics
import Foundation

/// 一張圖的編輯內容：旋轉、裁切範圍、目前的比例與標記。每個操作都回傳新的值，舊的可以直接留在復原紀錄裡。
///
/// 任何時候 `crop` 都在圖片內、是整數、符合 `ratio` 的規則，而且就是會輸出的範圍，沒有另一份浮點數的框。
struct EditState: Equatable, Sendable {
    /// 套用 EXIF 方向之後、還沒旋轉的原圖尺寸。
    let imageSize: PixelSize
    private(set) var rotation = Rotation.none
    /// 座標是旋轉之後的圖。
    private(set) var crop: CropRect
    private(set) var ratio: CropRatio
    /// 由下到上（馬賽克例外，一律畫在最下面）。座標和 `crop` 相同，是旋轉之後的圖。
    private(set) var markups: [Markup] = []

    /// 剛換到一張圖的狀態：沒有旋轉，框是這個比例下最大、置中的。
    init(imageSize: PixelSize, ratio: CropRatio = .free) {
        self.imageSize = PixelSize(width: max(1, imageSize.width), height: max(1, imageSize.height))
        self.ratio = ratio
        crop = Self.largestCrop(ratio, in: self.imageSize)
    }

    /// 旋轉之後的圖片尺寸，也就是裁切框活動的範圍。
    var canvasSize: PixelSize { rotation.swapsSides ? imageSize.swapped : imageSize }
    /// 框等於整張圖就是沒有裁切。
    var isCropped: Bool { crop.size != canvasSize }
    /// 有旋轉、裁切或標記。
    var hasEdits: Bool { rotation != .none || isCropped || !markups.isEmpty }

    // MARK: 操作

    func rotatedLeft() -> EditState {
        rotated(-1, crop.rotatedLeft(in: canvasSize), markups.map { $0.rotatedLeft(in: canvasSize) })
    }

    func rotatedRight() -> EditState {
        rotated(1, crop.rotatedRight(in: canvasSize), markups.map { $0.rotatedRight(in: canvasSize) })
    }

    private func rotated(_ quarterTurns: Int, _ crop: CropRect, _ markups: [Markup]) -> EditState {
        var new = self
        new.markups = markups
        new.rotation = rotation.adding(quarterTurns: quarterTurns)
        new.crop = crop
        new.ratio = ratio.rotated
        return new
    }

    /// 換比例，保留框的中心與面積；放不下就縮到放得下，再推回圖片內。
    func with(ratio: CropRatio) -> EditState {
        guard ratio != self.ratio else { return self }
        let canvas = canvasSize
        let size: PixelSize
        if let sizes = CropSizes(ratio: ratio, canvas: canvas) {
            let area = Double(crop.width) * Double(crop.height)
            size = sizes.size(nearest: (area / (sizes.unitWidth * sizes.unitHeight)).squareRoot(),
                              width: canvas.width, height: canvas.height)
        } else {
            // 固定比例在很窄的圖上可以比最小值小，自由比例不行。
            size = PixelSize(width: max(crop.width, Self.minimumSide(canvas.width)),
                             height: max(crop.height, Self.minimumSide(canvas.height)))
        }
        var new = self
        new.ratio = ratio
        new.crop = Self.rect(size, doubledCenterX: 2 * crop.x + crop.width, doubledCenterY: 2 * crop.y + crop.height, in: canvas)
        return new
    }

    /// 回到目前比例下最大、置中的框。旋轉不變。
    func reset() -> EditState {
        var new = self
        new.crop = Self.largestCrop(ratio, in: canvasSize)
        return new
    }

    /// 拖曳裁切框。對**拖曳開始時**的狀態呼叫，不要接在上一次的結果後面，才不會累積誤差。
    ///
    /// - Parameter translation: 從開始到現在的位移，單位是圖片的像素（畫面的位移 ÷ 倍率），y 向下。
    func dragging(_ drag: CropDrag, by translation: CGSize) -> EditState {
        var new = self
        switch drag {
        case .move:
            new.crop.x = Self.pixel(Double(crop.x) + translation.width, 0, canvasSize.width - crop.width)
            new.crop.y = Self.pixel(Double(crop.y) + translation.height, 0, canvasSize.height - crop.height)
        case .resize(let handle):
            new.crop = resized(handle, by: translation)
        }
        return new
    }

    // MARK: 標記

    func markup(_ id: Markup.ID) -> Markup? { markups.first { $0.id == id } }

    /// 加在最上面。
    func adding(_ markup: Markup) -> EditState {
        var new = self
        new.markups.append(markup)
        return new
    }

    /// 換成 `id` 相同的新內容，上下順序不變。拖曳時每次都對**按下時**的物件算出新的值再放進來。沒有這個物件時不變。
    func replacing(_ markup: Markup) -> EditState {
        guard let index = markups.firstIndex(where: { $0.id == markup.id }) else { return self }
        var new = self
        new.markups[index] = markup
        return new
    }

    func removing(_ id: Markup.ID) -> EditState {
        var new = self
        new.markups.removeAll { $0.id == id }
        return new
    }

    // MARK: 計算

    private func resized(_ handle: CropHandle, by translation: CGSize) -> CropRect {
        let canvas = canvasSize
        // 框往外最多能長到多大：拖的那一邊到圖片邊緣為止。
        let roomX = handle.horizontal < 0 ? crop.x + crop.width : canvas.width - crop.x
        let roomY = handle.vertical < 0 ? crop.y + crop.height : canvas.height - crop.y
        let wantedWidth = Double(crop.width) + translation.width * Double(handle.horizontal)
        let wantedHeight = Double(crop.height) + translation.height * Double(handle.vertical)

        var size = crop.size
        guard let sizes = CropSizes(ratio: ratio, canvas: canvas) else {
            if handle.horizontal != 0 { size.width = Self.pixel(wantedWidth, Self.minimumSide(canvas.width), roomX) }
            if handle.vertical != 0 { size.height = Self.pixel(wantedHeight, Self.minimumSide(canvas.height), roomY) }
            return anchored(size, handle)
        }
        let (unitX, unitY) = (sizes.unitWidth, sizes.unitHeight)
        if handle.isCorner {
            // 指標投影到框的對角線上，往任何方向拖都連續。
            let step = (wantedWidth * unitX + wantedHeight * unitY) / (unitX * unitX + unitY * unitY)
            size = sizes.size(nearest: step, width: roomX, height: roomY)
        } else if handle.horizontal != 0 {
            // 另一個方向以中心對稱，所以最多長到中心到較近那一邊的兩倍。
            let doubledCenter = 2 * crop.y + crop.height
            size = sizes.size(nearest: wantedWidth / unitX, width: roomX,
                              height: min(doubledCenter, 2 * canvas.height - doubledCenter))
        } else {
            let doubledCenter = 2 * crop.x + crop.width
            size = sizes.size(nearest: wantedHeight / unitY, width: min(doubledCenter, 2 * canvas.width - doubledCenter),
                              height: roomY)
        }
        return anchored(size, handle)
    }

    /// 換成新的大小：拖的對面那一邊不動，沒有拖的方向以中心對稱。
    private func anchored(_ size: PixelSize, _ handle: CropHandle) -> CropRect {
        var rect = Self.rect(size, doubledCenterX: 2 * crop.x + crop.width, doubledCenterY: 2 * crop.y + crop.height, in: canvasSize)
        if handle.horizontal != 0 { rect.x = handle.horizontal > 0 ? crop.x : crop.x + crop.width - size.width }
        if handle.vertical != 0 { rect.y = handle.vertical > 0 ? crop.y : crop.y + crop.height - size.height }
        return rect
    }

    private static func largestCrop(_ ratio: CropRatio, in canvas: PixelSize) -> CropRect {
        let size = CropSizes(ratio: ratio, canvas: canvas).map { $0.size($0.steps.upperBound) } ?? canvas
        return rect(size, doubledCenterX: canvas.width, doubledCenterY: canvas.height, in: canvas)
    }

    /// 以某一點為中心的框，超出圖片就推回來。中心用兩倍的整數表示，才不會有半個像素的誤差。
    private static func rect(_ size: PixelSize, doubledCenterX: Int, doubledCenterY: Int, in canvas: PixelSize) -> CropRect {
        CropRect(x: min(max((doubledCenterX - size.width) >> 1, 0), canvas.width - size.width),
                 y: min(max((doubledCenterY - size.height) >> 1, 0), canvas.height - size.height),
                 width: size.width, height: size.height)
    }

    private static func minimumSide(_ side: Int) -> Int { min(CropSizes.minimumSide, side) }

    /// 取整並限制在範圍內。
    private static func pixel(_ value: Double, _ low: Int, _ high: Int) -> Int {
        value.isNaN ? low : Int(min(max(value.rounded(), Double(low)), Double(high)))
    }
}
