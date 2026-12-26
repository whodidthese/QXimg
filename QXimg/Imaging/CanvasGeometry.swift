import CoreGraphics
import Foundation

enum ZoomMode: Equatable, Sendable {
    /// 符合視窗：整張圖縮到畫布內，比畫布小的圖維持 100%。
    case fit
    /// 固定倍率。1 是一個圖片像素對一個螢幕實體像素。
    case scale(Double)
}

/// 倍率的範圍與級距。
enum ZoomScale {
    static let minimum = 0.05
    static let maximum = 32.0
    /// 到這個倍率就不做平滑處理，直接看得到像素格。
    static let pixelated = 4.0
    static let steps = [0.05, 0.1, 0.25, 0.33, 0.5, 0.67, 1, 1.5, 2, 3, 4, 8, 16, 32]

    /// 下一個級距。已經到頭時回傳 `nil`。
    static func step(from scale: Double, up: Bool) -> Double? {
        // 容許一點誤差：從視窗讀回來的倍率不一定剛好等於設定的值。
        up ? steps.first { $0 > scale * 1.001 } : steps.last { $0 < scale * 0.999 }
    }
}

/// 畫布的倍率與位置計算。純計算，不依賴螢幕與視窗。
///
/// 「文件座標」是圖片在 100% 時的大小，單位是點，也就是像素 ÷ 螢幕倍率，原點在左下角。
/// `origin` 是畫布左下角在文件座標裡的位置；圖片比畫布小時是負的。
struct CanvasGeometry: Equatable, Sendable {
    /// 原圖套用方向（編輯時還有旋轉）之後的像素尺寸。
    var pixelSize: PixelSize
    /// 視窗所在螢幕的倍率（`backingScaleFactor`）。
    var backingScale: Double
    /// 畫布的大小，單位是點。
    var viewport: CGSize
    /// 「符合視窗」在四周留多少點。編輯面板開著時才有，角落的控制點才抓得到。
    var fitMargin = 0.0

    var documentSize: CGSize {
        CGSize(width: Double(pixelSize.width) / backingScale, height: Double(pixelSize.height) / backingScale)
    }

    /// 「符合視窗」的倍率，最大是 1。
    var fitScale: Double {
        guard viewport.width > 0, viewport.height > 0, pixelSize.width > 0, pixelSize.height > 0 else { return 1 }
        // 畫布小到連留白都放不下時，仍然要有一點圖。
        let width = max(viewport.width - 2 * fitMargin, 1), height = max(viewport.height - 2 * fitMargin, 1)
        return min(1, width / documentSize.width, height / documentSize.height)
    }

    /// 很長的圖「符合視窗」時可能比 5% 還小，這時以符合視窗的倍率為下限。
    var minimumScale: Double { min(ZoomScale.minimum, fitScale) }

    func scale(for mode: ZoomMode) -> Double {
        switch mode {
        case .fit: fitScale
        case .scale(let scale): clamped(scale)
        }
    }

    func clamped(_ scale: Double) -> Double {
        scale.isFinite ? min(max(scale, minimumScale), ZoomScale.maximum) : 1
    }

    /// 圖片有沒有超出畫布，可不可以平移。
    func overflows(at scale: Double) -> Bool {
        documentSize.width * scale > viewport.width + 0.5 || documentSize.height * scale > viewport.height + 0.5
    }

    /// 目前的影像不夠清楚，要換成完整解析度。`shown` 是目前顯示的影像實際的像素尺寸。
    func needsFullResolution(at scale: Double, shown: PixelSize) -> Bool {
        shown.longSide < pixelSize.longSide && Double(pixelSize.longSide) * scale > Double(shown.longSide) + 1
    }

    // MARK: 位置

    /// 換成倍率 `scale` 之後，讓文件座標的 `point` 出現在畫布的 `location`（點，左下角為原點）。
    func origin(at scale: Double, placing point: CGPoint, at location: CGPoint) -> CGPoint {
        constrained(CGPoint(x: point.x - location.x / scale, y: point.y - location.y / scale), at: scale)
    }

    /// 讓文件座標的 `center` 在畫布中央。
    func origin(at scale: Double, centeredOn center: CGPoint) -> CGPoint {
        origin(at: scale, placing: center, at: CGPoint(x: viewport.width / 2, y: viewport.height / 2))
    }

    func center(ofOrigin origin: CGPoint, at scale: Double) -> CGPoint {
        CGPoint(x: origin.x + viewport.width / scale / 2, y: origin.y + viewport.height / scale / 2)
    }

    /// 限制在可以捲動的範圍內：圖片比畫布小的方向置中，其他方向不露出圖片以外的地方。
    func constrained(_ origin: CGPoint, at scale: Double) -> CGPoint {
        Self.constrained(origin, visible: CGSize(width: viewport.width / scale, height: viewport.height / scale),
                         document: documentSize, pixelsPerUnit: scale * backingScale)
    }

    /// - Parameter pixelsPerUnit: 文件座標的一個單位是幾個實體像素。位置會對齊實體像素，否則 100% 會變模糊。
    static func constrained(_ origin: CGPoint, visible: CGSize, document: CGSize, pixelsPerUnit: Double) -> CGPoint {
        func axis(_ value: CGFloat, _ visible: CGFloat, _ document: CGFloat) -> CGFloat {
            let position = visible >= document ? (document - visible) / 2 : min(max(value, 0), document - visible)
            guard pixelsPerUnit > 0 else { return position }
            return (position * pixelsPerUnit).rounded() / pixelsPerUnit
        }
        return CGPoint(x: axis(origin.x, visible.width, document.width),
                       y: axis(origin.y, visible.height, document.height))
    }

    // MARK: 圖片與畫布的座標

    /// 整張圖片在畫布上的範圍，單位是點，左下角為原點。
    func imageRect(origin: CGPoint, at scale: Double) -> CGRect {
        CGRect(x: -origin.x * scale, y: -origin.y * scale, width: documentSize.width * scale, height: documentSize.height * scale)
    }

    /// 圖片的一個像素在畫布上是幾點。
    func pointsPerPixel(at scale: Double) -> Double { scale / backingScale }

    /// 畫布上的 `location` 相對於圖片左上角的位置，單位仍是點，y 向下。可以在圖片外面。
    func offset(of location: CGPoint, origin: CGPoint, at scale: Double) -> CGPoint {
        let rect = imageRect(origin: origin, at: scale)
        return CGPoint(x: location.x - rect.minX, y: rect.maxY - location.y)
    }

    /// 圖片順時針轉 `quarterTurns` 個 90 度之後，文件座標的 `point` 移到哪裡。`size` 是轉之前的文件大小。
    static func rotated(_ point: CGPoint, in size: CGSize, quarterTurns: Int) -> CGPoint {
        switch (quarterTurns % 4 + 4) % 4 {
        case 1: CGPoint(x: point.y, y: size.width - point.x)
        case 2: CGPoint(x: size.width - point.x, y: size.height - point.y)
        case 3: CGPoint(x: size.height - point.y, y: point.x)
        default: point
        }
    }

    /// 某個方向的捲動範圍，單位是畫布上的點。圖片比畫布小時只有置中的一個位置。
    static func scrollRange(document: CGFloat, viewport: CGFloat, scale: Double) -> ClosedRange<Double> {
        let extra = document * scale - viewport
        return extra > 0 ? 0...extra : (extra / 2)...(extra / 2)
    }
}

/// 滑鼠拖曳平移放開之後的慣性與邊界回彈，一次算一個方向。單位是點與秒。
struct PanMotion: Equatable, Sendable {
    var position: Double
    var velocity: Double

    /// 拖出邊界時的阻力：超出越多越拉不動。
    static func rubberBand(_ position: Double, in range: ClosedRange<Double>, viewport: Double) -> Double {
        let nearest = min(max(position, range.lowerBound), range.upperBound)
        let distance = abs(position - nearest)
        guard distance > 0, viewport > 0 else { return position }
        let resisted = (1 - 1 / (distance * 0.55 / viewport + 1)) * viewport
        return nearest + (position < nearest ? -resisted : resisted)
    }

    /// 前進 `time` 秒。回傳還要不要繼續。
    mutating func advance(_ time: Double, in range: ClosedRange<Double>) -> Bool {
        let edge = min(max(position, range.lowerBound), range.upperBound)
        if position != edge {
            // 臨界阻尼的彈簧：最快回到邊界而且不會來回晃。
            let stiffness = 16.0
            let offset = position - edge
            let push = (velocity + stiffness * offset) * time
            let decay = exp(-stiffness * time)
            position = edge + (offset + push) * decay
            velocity = (velocity - stiffness * push) * decay
            if abs(position - edge) < 0.5, abs(velocity) < 20 {
                position = edge
                velocity = 0
                return false
            }
            return true
        }
        position += velocity * time
        velocity *= exp(-4 * time)
        if abs(velocity) < 12, range.contains(position) {
            velocity = 0
            return false
        }
        return true
    }
}

/// 把觸控板與滑鼠滾輪的事件變成「切換幾張」，正的是往後。只在圖片沒有超出畫布時使用。
struct ScrollStepper: Equatable, Sendable {
    enum Phase: Sendable {
        /// 手指放上觸控板。
        case began
        case changed
        case ended
        /// 手指離開後的慣性。
        case momentum
        /// 沒有手勢階段的裝置：一般的滑鼠滾輪。
        case wheel
    }

    /// 兩指滑過這個距離才算一次。
    static let swipeDistance = 40.0
    /// 可以細微捲動的滑鼠，累積這個距離算一格。
    static let wheelDistance = 30.0

    private var x = 0.0
    private var y = 0.0
    private var hasStepped = false

    mutating func handle(_ phase: Phase, deltaX: Double, deltaY: Double, isPrecise: Bool) -> Int {
        switch phase {
        case .began, .changed:
            if phase == .began { self = ScrollStepper() }
            x += deltaX
            y += deltaY
            // 一次手勢只切一張；以上下為主的滑動不算。
            guard !hasStepped, abs(x) >= Self.swipeDistance, abs(x) > abs(y) * 1.5 else { return 0 }
            hasStepped = true
            return x < 0 ? 1 : -1
        case .ended, .momentum:
            if phase == .ended { self = ScrollStepper() }
            return 0
        case .wheel:
            let delta = abs(deltaY) >= abs(deltaX) ? deltaY : deltaX
            guard delta != 0 else { return 0 }
            // 一格滾輪送出一個事件；轉得快時 delta 會變大，仍然只算一張。
            guard isPrecise else { return delta < 0 ? 1 : -1 }
            if (y < 0) != (delta < 0) { y = 0 }
            y += delta
            guard abs(y) >= Self.wheelDistance else { return 0 }
            y = 0
            return delta < 0 ? 1 : -1
        }
    }
}
