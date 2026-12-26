import CoreGraphics

/// 打開時會讓視窗加寬的面板。側邊面板在左，編輯面板在右。
enum WindowPanel: CaseIterable, Sendable {
    case side, edit
}

/// 面板打開與關閉時，視窗外框怎麼變。純計算。
enum SidePanelGeometry {
    /// 視窗為了面板，左右各加寬了多少。
    struct Growth: Equatable, Sendable {
        var left = 0.0
        var right = 0.0
        var total: Double { left + right }
    }

    /// 優先全部往面板所在的那一邊；放不下就全部往另一邊；兩邊各自都不夠時，先用完所在的那一邊。
    /// 加起來還不夠時，剩下的由畫布讓出來。
    ///
    /// - Parameter screen: 視窗所在螢幕的可用範圍。
    static func growth(of frame: CGRect, in screen: CGRect, panelWidth: Double, panel: WindowPanel = .side) -> Growth {
        let left = max(0, frame.minX - screen.minX), right = max(0, screen.maxX - frame.maxX)
        let isLeft = panel == .side
        let (near, far) = isLeft ? (left, right) : (right, left)
        func growth(near: Double, far: Double) -> Growth { isLeft ? Growth(left: near, right: far) : Growth(left: far, right: near) }
        if near >= panelWidth { return growth(near: panelWidth, far: 0) }
        if far >= panelWidth { return growth(near: 0, far: panelWidth) }
        return growth(near: near, far: min(far, panelWidth - near))
    }

    static func expanded(_ frame: CGRect, by growth: Growth) -> CGRect {
        CGRect(x: frame.minX - growth.left, y: frame.minY, width: frame.width + growth.total, height: frame.height)
    }

    /// 拿掉加寬的部分。面板開著時使用者移動過、改過大小，也從現在的外框算起，畫布的位置不動。
    static func shrunk(_ frame: CGRect, by growth: Growth, minimumWidth: Double) -> CGRect {
        CGRect(x: frame.minX + growth.left, y: frame.minY,
               width: max(minimumWidth, frame.width - growth.total), height: frame.height)
    }
}

/// 視窗目前為了每個面板各加寬了多少。各自記，才能以任何順序關閉而回到原本的外框。
struct PanelExpansion: Equatable, Sendable {
    typealias Growth = SidePanelGeometry.Growth

    /// 沒有值的面板是關著的，或在全螢幕裡打開、還沒加寬。
    private(set) var growths: [WindowPanel: Growth] = [:]

    /// 拿掉所有面板之後的外框，也就是要記住的視窗大小。
    func base(of frame: CGRect, minimumWidth: Double) -> CGRect {
        let total = growths.values.reduce(into: Growth()) { $0.left += $1.left; $0.right += $1.right }
        return SidePanelGeometry.shrunk(frame, by: total, minimumWidth: minimumWidth)
    }

    /// 面板打開或關閉之後，算出新的外框並記下加寬了多少。
    ///
    /// - Parameters:
    ///   - open: 現在開著的面板與它們的寬度。
    ///   - baseMinimum: 沒有面板時，視窗的最小寬度。
    ///   - minimumWidth: 這幾個面板開著時，視窗的最小寬度。螢幕放不下時也會加寬到這裡，否則系統會自己加，關閉時就回不到原本的外框。
    mutating func update(_ frame: CGRect, in screen: CGRect, open: [WindowPanel: Double], baseMinimum: Double, minimumWidth: Double) -> CGRect {
        var frame = frame, hasClosed = false
        for panel in WindowPanel.allCases where open[panel] == nil {
            guard let growth = growths.removeValue(forKey: panel) else { continue }
            frame = SidePanelGeometry.shrunk(frame, by: growth, minimumWidth: baseMinimum)
            hasClosed = true
        }
        for panel in WindowPanel.allCases {
            guard let width = open[panel] else { continue }
            var growth = growths[panel] ?? Growth()
            // 另一個面板關掉、讓出螢幕的空間之後，把之前壓縮畫布的部分補回來。
            if growths[panel] == nil || hasClosed, growth.total < width {
                let added = SidePanelGeometry.growth(of: frame, in: screen, panelWidth: width - growth.total, panel: panel)
                frame = SidePanelGeometry.expanded(frame, by: added)
                growth.left += added.left
                growth.right += added.right
            }
            growths[panel] = growth
        }
        if frame.width < minimumWidth, let panel = WindowPanel.allCases.last(where: { open[$0] != nil }) {
            growths[panel]?.right += minimumWidth - frame.width
            frame.size.width = minimumWidth
        }
        return frame
    }
}
