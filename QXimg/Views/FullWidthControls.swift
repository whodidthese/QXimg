import AppKit
import SwiftUI

/// 和上層給的寬度一樣寬、每一段等寬的分段按鈕。
///
/// SwiftUI 的分段 `Picker` 寬度由最長的文字決定：短的不會撐滿，長的會把固定寬度的面板撐開。
/// 大小用 `.controlSize()` 指定：SwiftUI 會用環境的值蓋掉直接設在控制項上的。
struct FullWidthSegments<Value: Hashable>: NSViewRepresentable {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FittingSegmentedControl {
        let view = FittingSegmentedControl()
        view.segmentDistribution = .fillEqually
        view.trackingMode = .selectOne
        view.target = context.coordinator
        view.action = #selector(Coordinator.changed)
        view.setAccessibilityLabel(label)
        return view
    }

    func updateNSView(_ view: FittingSegmentedControl, context: Context) {
        context.coordinator.parent = self
        view.setTitles(options.map(\.title))
        view.isEnabled = context.environment.isEnabled
        view.selectedSegment = options.firstIndex { $0.value == selection } ?? -1
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FittingSegmentedControl, context: Context) -> CGSize? {
        let natural = nsView.intrinsicContentSize
        guard let width = proposal.width, width.isFinite else { return natural }
        return CGSize(width: width, height: natural.height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: FullWidthSegments
        init(_ parent: FullWidthSegments) { self.parent = parent }

        @objc func changed(_ sender: NSSegmentedControl) {
            guard parent.options.indices.contains(sender.selectedSegment) else { return }
            parent.selection = parent.options[sender.selectedSegment].value
        }
    }
}

/// 文字放不下時縮小字級，最小到 9；再放不下由系統截斷。
final class FittingSegmentedControl: NSSegmentedControl {
    private static let minimumFontSize = 9.0
    /// 每一段文字左右合計的留白。
    private static let padding = 20.0

    private var titles: [String] = []

    func setTitles(_ new: [String]) {
        guard titles != new else { return }
        titles = new
        segmentCount = new.count
        for (index, title) in new.enumerated() { setLabel(title, forSegment: index) }
        fitFont()
    }

    override var controlSize: NSControl.ControlSize {
        didSet { fitFont() }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fitFont()
    }

    private func fitFont() {
        guard !titles.isEmpty else { return }
        // 改 `controlSize` 不會改字級。還沒有寬度時也要先設好，上層問需要多大時才是對的。
        let normal = Double(NSFont.systemFontSize(for: controlSize))
        let limit = bounds.width > 0 ? Double(bounds.width) / Double(titles.count) - Self.padding : .infinity
        let widest = titles.map { Double(($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: normal)]).width) }.max() ?? 0
        let size = widest <= limit ? normal : max(Self.minimumFontSize, (normal * limit / widest * 2).rounded(.down) / 2)
        if font.map({ Double($0.pointSize) }) != size { font = .systemFont(ofSize: size) }
    }
}

/// 和上層給的寬度一樣寬的彈出選單。macOS 26 以前，SwiftUI 的 `Picker` 沒有辦法撐滿。
struct FullWidthMenu<Value: Hashable>: NSViewRepresentable {
    let label: String
    /// 每一組之間有分隔線。
    let groups: [[(value: Value, title: String)]]
    @Binding var selection: Value

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let view = NSPopUpButton(frame: .zero, pullsDown: false)
        view.cell?.lineBreakMode = .byTruncatingTail
        view.target = context.coordinator
        view.action = #selector(Coordinator.changed)
        view.setAccessibilityLabel(label)
        return view
    }

    func updateNSView(_ view: NSPopUpButton, context: Context) {
        context.coordinator.update(self, view)
        view.isEnabled = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let natural = nsView.intrinsicContentSize
        guard let width = proposal.width, width.isFinite else { return natural }
        return CGSize(width: width, height: natural.height)
    }

    @MainActor
    final class Coordinator: NSObject {
        private var parent: FullWidthMenu
        private var titles: [[String]] = []
        init(_ parent: FullWidthMenu) { self.parent = parent }

        func update(_ new: FullWidthMenu, _ view: NSPopUpButton) {
            parent = new
            let titles = new.groups.map { $0.map(\.title) }
            if titles != self.titles {
                self.titles = titles
                let menu = NSMenu()
                for (index, group) in titles.enumerated() {
                    if index > 0 { menu.addItem(.separator()) }
                    for title in group { menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: "")) }
                }
                let values = new.groups.flatMap { $0 }
                for (index, item) in menu.items.filter({ !$0.isSeparatorItem }).enumerated() where index < values.count { item.tag = index }
                view.menu = menu
            }
            if let index = new.groups.flatMap({ $0 }).firstIndex(where: { $0.value == new.selection }) { view.selectItem(withTag: index) }
        }

        @objc func changed(_ sender: NSPopUpButton) {
            let values = parent.groups.flatMap { $0 }, tag = sender.selectedTag()
            if values.indices.contains(tag) { parent.selection = values[tag].value }
        }
    }
}
