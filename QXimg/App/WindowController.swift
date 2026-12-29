import AppKit
import SwiftUI

/// 管理主視窗的位置與大小：第一次啟動佔螢幕可用範圍的七成並置中，之後記住使用者最後擺的樣子。
@MainActor
final class WindowController {
    /// 記下的視窗外框（含標題列），格式是 `NSStringFromRect`。
    static let frameKey = "window.frame"

    private(set) weak var window: NSWindow?
    private let defaults = AppEnvironment.defaults
    /// 進出全螢幕的期間不記錄，否則下次啟動會變成螢幕大小的一般視窗。
    private var isFullScreen = false
    /// 視窗為了每個面板各加寬了多少。
    private var expansion = PanelExpansion()
    /// 為了側邊面板加寬了多少。`nil` 是沒有加寬：面板關著，或在全螢幕裡打開的。
    var growth: SidePanelGeometry.Growth? { expansion.growths[.side] }
    private var observers: [any NSObjectProtocol] = []
    private var delegate: WindowDelegate?
    /// 視窗關閉時呼叫。
    var onClose: () -> Void = {}

    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        window.tabbingMode = .disallowed

        // 記住的大小不含面板。
        let frame = expand(initialFrame(for: window))
        window.setFrame(frame, display: false)
        // SwiftUI 在視窗剛建立時還會調整一次大小，等它做完再校正，之後才開始記錄使用者的調整。
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.setFrame(frame, display: true)
            self.observe(window)
        }
    }

    private func observe(_ window: NSWindow) {
        // SwiftUI 的視窗有自己的 delegate，夾在它前面才攔得到關閉。
        if delegate == nil || window.delegate !== delegate {
            delegate = WindowDelegate(window.delegate)
            window.delegate = delegate
        }
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        // 不只聽手動拖拉：按綠色按鈕、點兩下標題列、視窗並排也會改變大小，那些不會有「拖拉結束」的通知。
        observers = [NSWindow.didResizeNotification, NSWindow.didMoveNotification].map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveFrame() }
            }
        }
        observers += [
            center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fullScreenChanged(true) }
            },
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fullScreenChanged(false) }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose() }
            },
        ]
    }

    private func fullScreenChanged(_ value: Bool) {
        isFullScreen = value
        AppState.shared.isFullScreen = value
        // 在全螢幕裡打開或關閉的面板，回到一般視窗時才補上寬度的變化。
        if !value { panelChanged() }
    }

    /// 任何一個面板打開或關閉之後呼叫，讓視窗變寬或恢復，畫布的大小與位置不變。
    func panelChanged() {
        guard let window, !isFullScreen, !window.styleMask.contains(.fullScreen) else { return }
        // 先記下加寬多少再改外框：改外框的當下就會記錄視窗大小。
        let old = expansion, frame = expand(window.frame)
        if expansion != old { window.setFrame(frame, display: true) }
        saveFrame()
    }

    /// 依現在開著哪些面板，算出外框並記下加寬了多少。
    private func expand(_ frame: CGRect) -> CGRect {
        let app = AppState.shared
        var open: [WindowPanel: Double] = [:]
        if app.isPanelVisible { open[.side] = Layout.panelWidth }
        if app.isEditPanelVisible { open[.edit] = Layout.editPanelWidth }
        return expansion.update(frame, in: visibleFrame(around: frame), open: open, baseMinimum: Layout.minContentSize.width,
                                minimumWidth: Layout.minContentWidth(side: app.isPanelVisible, edit: app.isEditPanelVisible))
    }

    /// 和這個外框重疊最多的螢幕。
    private func visibleFrame(around frame: CGRect) -> CGRect {
        func area(_ screen: NSScreen) -> Double { let part = screen.frame.intersection(frame); return part.width * part.height }
        return NSScreen.screens.max { area($0) < area($1) }?.visibleFrame ?? frame
    }

    private func saveFrame() {
        guard !isFullScreen, let window, !window.styleMask.contains(.fullScreen) else { return }
        let frame = expansion.base(of: window.frame, minimumWidth: Layout.minContentSize.width)
        defaults.set(NSStringFromRect(frame), forKey: WindowController.frameKey)
    }

    private func initialFrame(for window: NSWindow) -> CGRect {
        let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: Layout.minContentSize)).size
        if let stored = defaults.string(forKey: WindowController.frameKey).map(NSRectFromString),
           let restored = WindowController.restoredFrame(stored, minimum: minimum,
                                                         screens: NSScreen.screens.map(\.visibleFrame)) {
            return restored
        }
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return WindowController.defaultFrame(in: screen, minimum: minimum)
    }

    static func defaultFrame(in screen: CGRect, minimum: CGSize) -> CGRect {
        let width = max(minimum.width, (screen.width * Layout.initialScreenFraction).rounded())
        let height = max(minimum.height, (screen.height * Layout.initialScreenFraction).rounded())
        return CGRect(x: (screen.midX - width / 2).rounded(), y: (screen.midY - height / 2).rounded(),
                      width: width, height: height)
    }

    /// 上次的外框在目前的螢幕上還能用時回傳它。標題列看不到（例如拔掉外接螢幕）時回傳 nil，改用預設位置。
    static func restoredFrame(_ stored: CGRect, minimum: CGSize, screens: [CGRect]) -> CGRect? {
        guard stored.width >= minimum.width, stored.height >= minimum.height else { return nil }
        let titleBar = CGRect(x: stored.minX, y: stored.maxY - 40, width: stored.width, height: 40)
        // 至少要露出一段抓得到的標題列。
        let isReachable = screens.contains {
            let visible = $0.intersection(titleBar)
            return visible.width >= 80 && visible.height >= 20
        }
        return isReachable ? stored : nil
    }
}

/// 關閉視窗之前先看有沒有還沒輸出的標記，其他的事都轉給原本的 delegate。
///
/// 轉送用的兩個方法不屬於主執行緒，所以整個型別不隔離，只有 delegate 的部分在主執行緒。
nonisolated final class WindowDelegate: NSObject, @MainActor NSWindowDelegate {
    private let original: NSObject?

    @MainActor init(_ original: (any NSWindowDelegate)?) { self.original = original as? NSObject }

    @MainActor func windowShouldClose(_ sender: NSWindow) -> Bool {
        AppState.shared.shouldCloseWindow() && (original as? any NSWindowDelegate)?.windowShouldClose?(sender) ?? true
    }

    override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || original?.responds(to: selector) == true }
    override func forwardingTarget(for selector: Selector!) -> Any? { original }
}

/// 取得 SwiftUI 內容所在的 `NSWindow`。
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
