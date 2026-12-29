import AppKit
import SwiftUI

/// 縮圖列。只替看得到的項目要縮圖，捲出畫面就取消。
struct FilmstripView: NSViewRepresentable {
    static let height = 72.0

    let app: AppState
    let revision: Int
    let index: Int?

    func makeCoordinator() -> Coordinator { Coordinator(app) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(revision: revision, index: index)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let scrollView = FilmstripScrollView()
        private let app: AppState
        private let collection = FilmstripCollectionView()
        private let layout = FilmstripLayout()
        private var revision: Int?
        private var index: Int?
        private var lastMove = Date.distantPast

        init(_ app: AppState) {
            self.app = app
            super.init()
            collection.collectionViewLayout = layout
            collection.app = app
            collection.backgroundColors = [.clear]
            collection.dataSource = self
            collection.delegate = self
            collection.register(FilmstripItem.self, forItemWithIdentifier: FilmstripItem.identifier)
            collection.setAccessibilityLabel(String(localized: "Filmstrip"))
            scrollView.documentView = collection
            scrollView.drawsBackground = false
            scrollView.horizontalScrollElasticity = .allowed
            scrollView.verticalScrollElasticity = .none
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.onResize = { [weak self] in self?.scrollToCurrent(animated: false) }
        }

        func update(revision newRevision: Int, index newIndex: Int?) {
            if newRevision != revision {
                revision = newRevision
                index = newIndex
                collection.reloadData()
                scrollToCurrent(animated: false)
            } else if newIndex != index {
                index = newIndex
                for case let item as FilmstripItem in collection.visibleItems() {
                    item.isCurrent = collection.indexPath(for: item)?.item == newIndex
                }
                // 按住方向鍵連續切換時不要動畫，否則會一直追不上。
                let isRapid = Date().timeIntervalSince(lastMove) < 0.25
                lastMove = Date()
                scrollToCurrent(animated: !isRapid)
            }
        }

        /// 目前這張盡量放在中間。
        private func scrollToCurrent(animated: Bool) {
            guard let index, index < app.items.count, scrollView.bounds.width > 0 else { return }
            collection.fitToContent()
            collection.layoutSubtreeIfNeeded()
            let visible = scrollView.contentView.bounds.width
            let limit = max(0, layout.collectionViewContentSize.width - visible)
            let x = min(max(layout.frame(at: index).midX - visible / 2, 0), limit).rounded()
            let clip = scrollView.contentView
            if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    clip.animator().setBoundsOrigin(CGPoint(x: x, y: 0))
                }
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    clip.animator().setBoundsOrigin(CGPoint(x: x, y: 0))
                }
            }
            scrollView.reflectScrolledClipView(clip)
        }

        func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { app.items.count }

        func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            let item = view.makeItem(withIdentifier: FilmstripItem.identifier, for: path)
            if let item = item as? FilmstripItem, app.items.indices.contains(path.item) {
                item.show(app.items[path.item], app: app)
                item.isCurrent = path.item == index
            }
            return item
        }

        func collectionView(_ view: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                            forRepresentedObjectAt path: IndexPath) {
            (item as? FilmstripItem)?.cancel()
        }
    }
}

final class FilmstripScrollView: NSScrollView {
    var onResize: (() -> Void)?

    // NSCollectionView 會自己打開捲軸，在設定成「永遠顯示捲軸」的 Mac 上右邊會多出一條空白。
    override var hasHorizontalScroller: Bool { get { false } set {} }
    override var hasVerticalScroller: Bool { get { false } set {} }

    override func setFrameSize(_ size: NSSize) {
        let old = frame.size
        super.setFrameSize(size)
        if old != size { onResize?() }
    }

    /// 一般滑鼠只有上下滾輪，換成左右捲動。
    override func scrollWheel(with event: NSEvent) {
        guard event.phase.isEmpty, event.momentumPhase.isEmpty, event.scrollingDeltaX == 0, let documentView else {
            return super.scrollWheel(with: event)
        }
        let distance = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 20
        let limit = max(0, documentView.frame.width - contentView.bounds.width)
        contentView.setBoundsOrigin(CGPoint(x: min(max(contentView.bounds.minX - distance, 0), limit), y: 0))
        reflectScrolledClipView(contentView)
    }
}

private final class FilmstripCollectionView: NSCollectionView {
    weak var app: AppState?

    /// NSCollectionView 用自訂的排列方式時，寬度只會跟畫面一樣寬，後面的項目就捲不到。自己撐到內容的寬度。
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(NSSize(width: max(size.width, collectionViewLayout?.collectionViewContentSize.width ?? 0), height: size.height))
    }

    func fitToContent() {
        guard let width = collectionViewLayout?.collectionViewContentSize.width, width != frame.width else { return }
        super.setFrameSize(NSSize(width: width, height: frame.height))
    }

    private func index(at event: NSEvent) -> Int? {
        indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item
    }

    /// 按下的那一張與位置，用來判斷是不是要往外拖。
    private var pressed: (index: Int, location: CGPoint)?

    override func mouseDown(with event: NSEvent) {
        pressed = index(at: event).map { ($0, event.locationInWindow) }
        if let pressed { app?.show(at: pressed.index) }
        // 還在問要不要放棄標記。
        if pressed?.index != app?.index { pressed = nil }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let app, let pressed, FileDrag.isFarEnough(from: pressed.location, to: event) else { return }
        self.pressed = nil
        guard app.items.indices.contains(pressed.index), let layout = collectionViewLayout as? FilmstripLayout else { return }
        let item = app.items[pressed.index]
        FileDrag.begin([(item.url, layout.frame(at: pressed.index), app.cachedThumbnail(for: item)?.image)], from: self, event: event, app: app)
    }

    /// 先切到按到的那一張，選單的項目都作用在目前這張。
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let app, let index = index(at: event) else { return nil }
        app.show(at: index)
        return app.index == index ? FileMenu.make(app) : nil
    }
}

/// 一列大小相同的方格。只算需要的範圍，1 萬個項目也不用先算完全部的位置。
final class FilmstripLayout: NSCollectionViewLayout {
    private static let side = 56.0
    private static let spacing = 4.0
    private static let margin = 8.0

    private var count: Int { collectionView?.numberOfItems(inSection: 0) ?? 0 }
    private var total: Double { Double(count) * (Self.side + Self.spacing) - Self.spacing }
    private var visibleWidth: Double { Double(collectionView?.enclosingScrollView?.contentView.bounds.width ?? 0) }
    /// 放得下時整列置中。
    private var inset: Double { max(Self.margin, ((visibleWidth - total) / 2).rounded(.down)) }

    override var collectionViewContentSize: NSSize {
        NSSize(width: max(visibleWidth, total + inset * 2), height: FilmstripView.height)
    }

    func frame(at index: Int) -> CGRect {
        CGRect(x: inset + Double(index) * (Self.side + Self.spacing), y: (FilmstripView.height - Self.side) / 2,
               width: Self.side, height: Self.side)
    }

    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: path)
        attributes.frame = frame(at: path.item)
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        let pitch = Self.side + Self.spacing
        let first = max(0, Int(((rect.minX - inset) / pitch).rounded(.down)))
        let last = min(count - 1, Int(((rect.maxX - inset) / pitch).rounded(.up)))
        guard first <= last else { return [] }
        return (first...last).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: NSRect) -> Bool {
        bounds.width != collectionView?.bounds.width
    }
}

final class FilmstripItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FilmstripItem")

    private var thumbnail: ThumbnailView { view as! ThumbnailView }

    var isCurrent = false { didSet { thumbnail.isCurrent = isCurrent } }
    var image: CGImage? { thumbnail.image }

    override func loadView() { view = ThumbnailView(.filmstrip) }

    func show(_ item: FileItem, app: AppState) {
        view.toolTip = item.name
        view.setAccessibilityLabel(item.name)
        thumbnail.load(item, app: app)
    }

    func cancel() { thumbnail.cancel() }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancel()
    }
}
