import AppKit
import SwiftUI

/// 側邊面板清單的一列。
struct PanelRow: Hashable {
    enum Kind: Hashable {
        case item
        /// 一節的標題。
        case header
        /// 清單裡的說明文字。
        case note
    }

    enum Icon: Hashable {
        case none
        case image(FileItem)
        case symbol(String)
    }

    var kind = Kind.item
    var icon = Icon.none
    var title: String
    var detail = ""
    /// 這一列代表的檔案或資料夾，用來標示目前這一張、顯示完整路徑。
    var path: String?
    /// 檔案已經不在了。
    var isMissing = false
}

/// 側邊面板的清單。用 `NSTableView` 重複使用看得到的列；縮圖出現時才要求。
///
/// 點一列不改變鍵盤焦點，← → 仍然切換圖片。
struct PanelList: NSViewRepresentable {
    let app: AppState
    let label: String
    let count: Int
    /// 內容的版本。改變時才重新載入。
    let revision: AnyHashable
    /// 畫布目前顯示的項目。
    let currentPath: String?
    let row: (Int) -> PanelRow
    let onClick: (Int) -> Void
    let menu: (Int) -> [PanelMenuItem]
    /// 往外拖的檔案。
    let dragURL: (Int) -> URL?

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        let scrollView = NSScrollView()
        private let table = PanelTableView()
        private var list: PanelList
        private var revision: AnyHashable?
        private var currentPath: String?

        init(_ list: PanelList) {
            self.list = list
            super.init()
            table.addTableColumn(NSTableColumn(identifier: .init("main")))
            table.headerView = nil
            table.style = .plain
            table.backgroundColor = .clear
            table.intercellSpacing = .zero
            table.selectionHighlightStyle = .none
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            table.dataSource = self
            table.delegate = self
            table.onClick = { [weak self] in self?.clicked($0) }
            table.onDrag = { [weak self] in self?.drag($0, $1) }
            table.menu = NSMenu()
            table.menu?.delegate = self
            table.menu?.autoenablesItems = false
            table.setAccessibilityLabel(list.label)
            scrollView.documentView = table
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.scrollerStyle = .overlay
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        }

        func update(_ new: PanelList) {
            list = new
            if revision != new.revision {
                revision = new.revision
                currentPath = new.currentPath
                table.reloadData()
            } else if currentPath != new.currentPath {
                currentPath = new.currentPath
                table.enumerateAvailableRowViews { view, index in
                    (view as? PanelRowView)?.isCurrent = self.isCurrent(index)
                }
                scrollToCurrent()
            }
        }

        private func isCurrent(_ index: Int) -> Bool {
            guard let currentPath, index < list.count else { return false }
            return list.row(index).path == currentPath
        }

        /// 用 ← → 在工作空間裡切換時，面板跟著捲。
        private func scrollToCurrent() {
            guard case .workspace = list.app.source, let index = list.app.index, isCurrent(index) else { return }
            table.scrollRowToVisible(index)
        }

        private func clicked(_ index: Int) {
            if index >= 0, index < list.count, list.row(index).kind == .item { list.onClick(index) }
        }

        // MARK: 內容

        func numberOfRows(in table: NSTableView) -> Int { list.count }

        func tableView(_ table: NSTableView, heightOfRow index: Int) -> CGFloat {
            guard index < list.count else { return PanelRowView.height }
            return list.row(index).kind == .item ? PanelRowView.height : 28
        }

        func tableView(_ table: NSTableView, rowViewForRow index: Int) -> NSTableRowView? {
            let view = table.makeView(withIdentifier: PanelRowView.identifier, owner: nil) as? PanelRowView ?? PanelRowView()
            view.identifier = PanelRowView.identifier
            view.isCurrent = isCurrent(index)
            view.isItem = index < list.count && list.row(index).kind == .item
            return view
        }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
            guard index < list.count else { return nil }
            let row = list.row(index)
            if row.kind != .item {
                let view = table.makeView(withIdentifier: PanelTextCell.identifier, owner: nil) as? PanelTextCell ?? PanelTextCell()
                view.show(row)
                return view
            }
            let view = table.makeView(withIdentifier: PanelCell.identifier, owner: nil) as? PanelCell ?? PanelCell()
            view.show(row, app: list.app)
            return view
        }

        func tableView(_ table: NSTableView, didRemove view: NSTableRowView, forRow index: Int) {
            // 捲出畫面就不必再等它的縮圖。
            if view.numberOfColumns > 0 { (view.view(atColumn: 0) as? PanelCell)?.cancel() }
        }

        func tableView(_ table: NSTableView, shouldSelectRow index: Int) -> Bool { false }

        // MARK: 拖曳與右鍵選單

        private func drag(_ index: Int, _ event: NSEvent) {
            guard index < list.count, let url = list.dragURL(index) else { return }
            let picture = (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? PanelCell)?.picture
            let row = table.rect(ofRow: index)
            let frame = CGRect(x: row.minX + 16, y: row.midY - 20, width: 40, height: 40)
            FileDrag.begin([(url, frame, picture)], from: table, event: event, app: list.app)
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let index = table.clickedRow
            guard index >= 0, index < list.count else { return }
            for entry in list.menu(index) { menu.addItem(entry.item()) }
        }
    }
}

/// 右鍵選單的一項。
struct PanelMenuItem {
    /// 空字串是分隔線。
    var title = ""
    var symbol = ""
    var action: @MainActor () -> Void = {}

    static let separator = PanelMenuItem()

    @MainActor func item() -> NSMenuItem {
        guard !title.isEmpty else { return .separator() }
        let item = ActionItem(title: title, run: action)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    private final class ActionItem: NSMenuItem {
        private let run: @MainActor () -> Void

        init(title: String, run: @escaping @MainActor () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(runAction), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
        @MainActor @objc private func runAction() { run() }
    }
}

/// 不接受鍵盤焦點：點了之後 ← → 仍然屬於畫布。
///
/// 單擊與拖曳自己判斷，和縮圖列、網格同一套；清單沒有「選取」，不需要系統那一段。
final class PanelTableView: NSTableView {
    fileprivate var onClick: (Int) -> Void = { _ in }
    fileprivate var onDrag: (Int, NSEvent) -> Void = { _, _ in }
    private var pressed: (row: Int, location: CGPoint)?

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        pressed = nil
        // ⌃ 加單擊是右鍵選單。
        guard !event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 { pressed = (row, event.locationInWindow) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, FileDrag.isFarEnough(from: pressed.location, to: event) else { return }
        self.pressed = nil
        onDrag(pressed.row, event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressed else { return }
        self.pressed = nil
        if row(at: convert(event.locationInWindow, from: nil)) == pressed.row { onClick(pressed.row) }
    }
}

/// 目前這一張是強調色的底；滑鼠停留是淡淡的灰底。右鍵按到的那一列由系統畫外框。
final class PanelRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("PanelRow")
    static let height = 48.0

    var isItem = true
    var isCurrent = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(isCurrent)
        }
    }
    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isItem, isCurrent || isHovered else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 0), xRadius: 6, yRadius: 6)
        (isCurrent ? NSColor.controlAccentColor.withAlphaComponent(0.24) : NSColor.labelColor.withAlphaComponent(0.06)).setFill()
        shape.fill()
        guard isCurrent else { return }
        // 左邊一條實色，深色與淺色下都看得出是目前這一張。
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: CGRect(x: 8, y: bounds.midY - 12, width: 3, height: 24), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// 縮圖或圖示、名稱、次要資訊。
final class PanelCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PanelCell")

    private let thumbnail = ThumbnailView(.row)
    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    var picture: CGImage? { thumbnail.isHidden ? nil : thumbnail.image }
    var text: (title: String, detail: String) { (title.stringValue, detail.stringValue) }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.font = .systemFont(ofSize: 13)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for label in [title, detail] {
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
        }
        symbol.symbolConfiguration = .init(pointSize: 20, weight: .regular)
        symbol.unregisterDraggedTypes()
        for view in [thumbnail, symbol, title, detail] as [NSView] { addSubview(view) }
        textField = title
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ row: PanelRow, app: AppState) {
        cancel()
        title.stringValue = row.title
        detail.stringValue = row.detail
        detail.isHidden = row.detail.isEmpty
        toolTip = row.path
        alphaValue = row.isMissing ? 0.45 : 1
        if case .image(let item) = row.icon {
            thumbnail.isHidden = false
            symbol.isHidden = true
            thumbnail.load(item, app: app)
        } else {
            thumbnail.isHidden = true
            symbol.isHidden = false
            if case .symbol(let name) = row.icon {
                symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
                symbol.contentTintColor = name.hasPrefix("folder") ? .controlAccentColor : .secondaryLabelColor
            } else {
                symbol.image = nil
            }
        }
        needsLayout = true
    }

    func cancel() { thumbnail.cancel() }

    override func layout() {
        super.layout()
        let icon = CGRect(x: 16, y: (bounds.height - 40) / 2, width: 40, height: 40)
        thumbnail.frame = icon
        symbol.frame = icon
        let left = icon.maxX + 8, width = max(0, bounds.width - left - 16)
        let titleHeight = 17.0, detailHeight = 14.0
        if detail.isHidden {
            title.frame = CGRect(x: left, y: ((bounds.height - titleHeight) / 2).rounded(), width: width, height: titleHeight)
        } else {
            // 兩行合起來置中。
            let bottom = ((bounds.height - titleHeight - detailHeight - 2) / 2).rounded()
            detail.frame = CGRect(x: left, y: bottom, width: width, height: detailHeight)
            title.frame = CGRect(x: left, y: bottom + detailHeight + 2, width: width, height: titleHeight)
        }
    }
}

/// 一節的標題，或清單裡的說明文字。
private final class PanelTextCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PanelText")
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ row: PanelRow) {
        label.stringValue = row.title
        label.font = .systemFont(ofSize: 11, weight: row.kind == .header ? .semibold : .regular)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 16, y: 4, width: max(0, bounds.width - 32), height: 16)
    }
}
