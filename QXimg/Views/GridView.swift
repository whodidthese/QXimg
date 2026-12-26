import AppKit
import SwiftUI

/// 縮圖網格。只替看得到的項目建立檢視與要求縮圖。
struct GridView: NSViewRepresentable {
    let app: AppState
    let revision: Int
    let index: Int?
    let selection: IndexSet
    let size: GridSize

    func makeCoordinator() -> Coordinator { Coordinator(app) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, ImageGrid, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let scrollView = GridScrollView()
        private let app: AppState
        private let collection = GridCollectionView()
        private let layout = GridLayout()
        private var revision: Int?
        private var index: Int?
        private var size: GridSize?
        /// 還沒有大小、不能捲動之前，記下要捲到哪裡。
        private var isPlaced = false

        init(_ app: AppState) {
            self.app = app
            super.init()
            collection.collectionViewLayout = layout
            collection.app = app
            collection.isSelectable = true
            collection.allowsMultipleSelection = true
            collection.backgroundColors = [.clear]
            collection.dataSource = self
            collection.delegate = self
            collection.register(GridItem.self, forItemWithIdentifier: GridItem.identifier)
            collection.setAccessibilityLabel(String(localized: "Grid"))
            scrollView.documentView = collection
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.willResize = { [weak self] in self?.keepPosition(during: $0) }
            app.grid = self
        }

        func update(_ view: GridView) {
            let isResized = size != nil && size != view.size
            size = view.size
            layout.side = view.size.side
            let needsReload = revision != view.revision || isResized
            revision = view.revision
            index = view.index
            if needsReload {
                collection.reloadData()
                layout.invalidateLayout()
            }
            select(view.selection)
            for case let item as GridItem in collection.visibleItems() {
                item.isCurrent = collection.indexPath(for: item)?.item == view.index
            }
            // 換了大小之後，選取的那一張留在畫面中間。
            if isResized, let lead = app.gridLead ?? view.index { scroll(to: lead, centered: true) }
            if isPlaced, app.gridOffset == nil, needsReload, !isResized, let lead = app.gridLead { reveal(lead) }
        }

        private func select(_ selection: IndexSet) {
            let paths = Set(selection.map { IndexPath(item: $0, section: 0) })
            if collection.selectionIndexPaths != paths { collection.selectionIndexPaths = paths }
        }

        // MARK: 捲動

        var scrollOffset: Double { scrollView.contentView.bounds.minY }
        private var geometry: GridGeometry { layout.geometry }
        private var height: Double { scrollView.contentView.bounds.height }

        func neighbor(of index: Int, _ direction: GridDirection) -> Int { geometry.neighbor(of: index, direction) }

        func reveal(_ index: Int) { scroll(to: index, centered: false) }

        private func scroll(to index: Int, centered: Bool) {
            guard height > 0, index < app.items.count else { return }
            collection.layoutSubtreeIfNeeded()
            move(to: geometry.offset(revealing: index, from: scrollOffset, height: height, centered: centered))
        }

        private func move(to offset: Double) {
            collection.fitToContent()
            scrollView.contentView.setBoundsOrigin(CGPoint(x: 0, y: offset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        /// 第一次有大小時捲到目前這一張（再次進入時從上次的位置開始）；之後改變大小時，最上面那一列維持在畫面裡。
        private func keepPosition(during resize: () -> Void) {
            let first = isPlaced ? geometry.indexes(in: CGRect(x: 0, y: scrollOffset, width: 1, height: 1)).first : nil
            let distance = first.map { scrollOffset - geometry.frame(at: $0).minY } ?? 0
            resize()
            guard height > 0, scrollView.contentView.bounds.width > 0 else { return }
            collection.fitToContent()
            if isPlaced {
                guard let first else { return }
                move(to: min(max(geometry.frame(at: first).minY + distance, 0), geometry.maximumOffset(height: height)))
                return
            }
            isPlaced = true
            if let offset = app.gridOffset { move(to: min(offset, geometry.maximumOffset(height: height))) }
            if let index { scroll(to: index, centered: app.gridOffset == nil) }
        }

        // MARK: 內容

        func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { app.items.count }

        func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            let item = view.makeItem(withIdentifier: GridItem.identifier, for: path)
            if let item = item as? GridItem, app.items.indices.contains(path.item) {
                let pixels = layout.side * Double(scrollView.window?.backingScaleFactor ?? 1)
                // 縮圖列的小圖夠清楚時共用它。
                item.show(app.items[path.item], app: app, level: pixels <= 200 ? .thumbnail : .preview)
                item.isCurrent = path.item == index
            }
            return item
        }

        func collectionView(_ view: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
            (item as? GridItem)?.cancel()
        }

        /// 拖曳框選由系統處理，結果在這裡收回來。單擊由 `GridCollectionView` 自己處理。
        func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { takeSelection() }
        func collectionView(_ view: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { takeSelection() }

        private func takeSelection() {
            let selection = IndexSet(collection.selectionIndexPaths.map(\.item))
            app.setGridSelection(selection, anchor: selection.first, lead: selection.first)
        }
    }
}

final class GridScrollView: NSScrollView {
    /// 改變大小時呼叫，由它執行真正的改變。
    var willResize: ((() -> Void) -> Void)?

    override func setFrameSize(_ size: NSSize) {
        guard size != frame.size, let willResize else { return super.setFrameSize(size) }
        willResize { super.setFrameSize(size) }
    }
}

final class GridCollectionView: NSCollectionView {
    weak var app: AppState?
    private var pressed: (index: Int, location: CGPoint, selectsOnRelease: Bool)?

    /// 用自訂的排列方式時，高度不一定會跟著內容，自己撐到內容的高度。
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(NSSize(width: size.width, height: max(contentHeight, enclosingScrollView?.contentView.bounds.height ?? 0)))
    }

    private var contentHeight: Double { Double(collectionViewLayout?.collectionViewContentSize.height ?? 0) }

    func fitToContent() {
        let width = enclosingScrollView?.contentView.bounds.width ?? frame.width
        let height = max(contentHeight, enclosingScrollView?.contentView.bounds.height ?? 0)
        if frame.size != CGSize(width: width, height: height) { setFrameSize(NSSize(width: width, height: height)) }
    }

    private func index(at event: NSEvent) -> Int? { indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item }

    // MARK: 滑鼠

    override func mouseDown(with event: NSEvent) {
        guard let app, let index = index(at: event), !event.modifierFlags.contains(.control) else {
            // 空白的地方：系統的框選，沒有拖曳就是取消選取。
            pressed = nil
            return super.mouseDown(with: event)
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift])
        if event.clickCount == 2, modifiers.isEmpty {
            pressed = nil
            return app.leaveGrid(showing: index)
        }
        // 按在已選取的其中一張上：可能是要拖曳整批，放開時沒有拖才改成只選這一張。
        let keepsSelection = modifiers.isEmpty && app.gridSelection.contains(index)
        pressed = (index, event.locationInWindow, keepsSelection)
        if !keepsSelection { app.clickInGrid(index, modifiers) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let app, let pressed else { return super.mouseDragged(with: event) }
        guard FileDrag.isFarEnough(from: pressed.location, to: event) else { return }
        self.pressed = nil
        guard app.gridSelection.contains(pressed.index), let layout = collectionViewLayout as? GridLayout else { return }
        // 看不到的項目不必帶縮圖，一次拖很多張時才不會卡。
        let visible = visibleRect
        FileDrag.begin(app.gridSelection.filter(app.items.indices.contains).map { index in
            let frame = layout.geometry.frame(at: index), item = app.items[index]
            return (item.url, frame, frame.intersects(visible) ? app.cachedThumbnail(for: item)?.image : nil)
        }, from: self, event: event, app: app)
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressed else { return super.mouseUp(with: event) }
        self.pressed = nil
        if pressed.selectsOnRelease { app?.clickInGrid(pressed.index, []) }
    }

    /// 按在沒有選取的項目上時先選它，選單作用在所有選取的項目。
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let app, let index = index(at: event) else { return nil }
        if !app.gridSelection.contains(index) { app.clickInGrid(index, []) }
        return FileMenu.make(app)
    }

    // MARK: 視窗是不是主要視窗

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(keyChanged), name: name, object: window) }
        }
    }

    @objc private func keyChanged() {
        for item in visibleItems() { item.view.needsDisplay = true }
    }
}

/// 只算需要的範圍，計算都在 `GridGeometry`。
final class GridLayout: NSCollectionViewLayout {
    /// 縮圖的邊長。
    var side = GridSize.medium.side

    var geometry: GridGeometry {
        GridGeometry(count: collectionView.map { $0.numberOfSections > 0 ? $0.numberOfItems(inSection: 0) : 0 } ?? 0,
                     width: Double(collectionView?.enclosingScrollView?.contentView.bounds.width ?? 0),
                     cell: CGSize(width: side + 16, height: side + 16 + GridItemView.labelHeight),
                     backingScale: Double(collectionView?.window?.backingScaleFactor ?? 1))
    }

    override var collectionViewContentSize: NSSize {
        let geometry = geometry
        return NSSize(width: geometry.width, height: geometry.contentHeight)
    }

    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        attributes(path.item, geometry)
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        let geometry = geometry
        return geometry.indexes(in: rect).map { attributes($0, geometry) }
    }

    private func attributes(_ index: Int, _ geometry: GridGeometry) -> NSCollectionViewLayoutAttributes {
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
        attributes.frame = geometry.frame(at: index)
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: NSRect) -> Bool {
        bounds.width != collectionView?.bounds.width
    }
}

final class GridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("GridItem")

    private var cell: GridItemView { view as! GridItemView }
    var isCurrent: Bool {
        get { cell.thumbnail.isCurrent }
        set { if cell.thumbnail.isCurrent != newValue { cell.thumbnail.isCurrent = newValue } }
    }
    var image: CGImage? { cell.thumbnail.image }

    override func loadView() { view = GridItemView() }

    func show(_ item: FileItem, app: AppState, level: ImageLevel) {
        cell.show(item)
        cell.thumbnail.load(item, app: app, level: level)
    }

    func cancel() { cell.thumbnail.cancel() }

    override var isSelected: Bool { didSet { updateHighlight() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateHighlight() } }

    /// 框選的途中，系統用 `highlightState` 表示放開後會選取或取消選取哪些。
    private func updateHighlight() {
        cell.isSelected = switch highlightState {
        case .forSelection: true
        case .forDeselection: false
        default: isSelected
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancel()
    }
}

/// 縮圖與下面的檔名。選取時和 Finder 一樣：縮圖後面是灰底，檔名是強調色的底。
final class GridItemView: NSView {
    static let labelHeight = 20.0

    let thumbnail = ThumbnailView(.grid)
    private let backdrop = CALayer()
    private let pill = CALayer()
    private let label = NSTextField(labelWithString: "")

    var isSelected = false {
        didSet {
            guard oldValue != isSelected else { return }
            needsDisplay = true
            setAccessibilitySelected(isSelected)
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        backdrop.cornerRadius = 8
        backdrop.cornerCurve = .continuous
        pill.cornerRadius = 4
        pill.cornerCurve = .continuous
        layer?.addSublayer(backdrop)
        layer?.addSublayer(pill)
        label.font = .systemFont(ofSize: 12)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        addSubview(thumbnail)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ item: FileItem) {
        label.stringValue = item.name
        toolTip = item.path
        setAccessibilityLabel(item.name)
        needsLayout = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let isEmphasized = window?.isKeyWindow ?? false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.backgroundColor = isSelected ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor : nil
        pill.backgroundColor = !isSelected ? nil
            : isEmphasized ? NSColor.selectedContentBackgroundColor.cgColor : NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
        CATransaction.commit()
        label.textColor = isSelected && isEmphasized ? .alternateSelectedControlTextColor : .labelColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let side = bounds.width
        let labelWidth = min(side, label.intrinsicContentSize.width.rounded(.up) + 12)
        let labelFrame = CGRect(x: ((side - labelWidth) / 2).rounded(), y: side, width: labelWidth, height: Self.labelHeight - 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.frame = CGRect(x: 0, y: 0, width: side, height: side - 4)
        pill.frame = labelFrame
        CATransaction.commit()
        // 四周留 4，外框才不會碰到選取的灰底邊緣。
        thumbnail.frame = CGRect(x: 4, y: 2, width: side - 8, height: side - 8)
        label.frame = CGRect(x: labelFrame.minX + 4, y: labelFrame.minY + 1, width: labelFrame.width - 8, height: 16)
    }
}
