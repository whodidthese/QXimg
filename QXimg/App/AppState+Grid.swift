import AppKit

/// 網格縮圖的大小。
enum GridSize: Int, CaseIterable {
    case small = 1, medium, large

    /// 縮圖的邊長。
    var side: Double {
        switch self {
        case .small: 96
        case .medium: 144
        case .large: 224
        }
    }
}

extension AppState {
    /// 檔案操作的對象：單張時是目前這一張，網格裡是所有選取的。
    var selectedItems: [FileItem] {
        isGridVisible ? gridSelection.filter(items.indices.contains).map { items[$0] } : current.map { [$0] } ?? []
    }

    // MARK: 進出

    func enterGrid() {
        guard !isGridVisible, !items.isEmpty else { return }
        confirmLeaving { self.switchToGrid() }
    }

    private func switchToGrid() {
        guard !isGridVisible, !items.isEmpty else { return }
        setInfoVisible(false)
        switchEditPanel(false)
        pauseAnimationForGrid()
        setGridSelection(index.map { [$0] } ?? [], anchor: index, lead: index)
        isGridVisible = true
        updateInWorkspace()
    }

    /// 回到單張。沒有指定時，選取一張就顯示那一張，否則顯示原本那一張。
    func leaveGrid(showing target: Int? = nil) {
        guard isGridVisible else { return }
        let target = target ?? (gridSelection.count == 1 ? gridSelection.first : nil)
        gridOffset = grid?.scrollOffset
        isGridVisible = false
        if gridPausedAnimation, let animation, !animation.isPlaying { animation.toggle() }
        gridPausedAnimation = false
        if let target, items.indices.contains(target) { move(to: target) }
        updateInWorkspace()
    }

    /// 被網格蓋住的動畫不必繼續解碼。
    func pauseAnimationForGrid() {
        guard let animation, animation.isPlaying else { return }
        animation.toggle()
        gridPausedAnimation = true
    }

    // MARK: 選取

    func setGridSelection(_ selection: IndexSet, anchor: Int?, lead: Int?) {
        gridAnchor = anchor
        gridLead = lead
        guard gridSelection != selection else { return }
        gridSelection = selection
        updateInWorkspace()
    }

    /// 單擊選一張，⇧ 選範圍，⌘ 增減。
    func clickInGrid(_ index: Int, _ modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            var selection = gridSelection
            if selection.contains(index) { selection.remove(index) } else { selection.insert(index) }
            setGridSelection(selection, anchor: index, lead: index)
        } else if modifiers.contains(.shift) {
            selectRange(to: index)
        } else {
            setGridSelection([index], anchor: index, lead: index)
        }
    }

    private func selectRange(to index: Int) {
        let anchor = gridAnchor ?? gridSelection.first ?? index
        setGridSelection(IndexSet(integersIn: min(anchor, index)...max(anchor, index)), anchor: anchor, lead: index)
    }

    private func moveGridSelection(_ direction: GridDirection, extends: Bool) {
        guard !items.isEmpty, let grid else { return }
        // 沒有選取時，方向鍵的第一下先選目前這一張。
        guard let lead = gridLead ?? gridSelection.first else {
            let start = switch direction {
            case .first: 0
            case .last: items.count - 1
            default: index ?? 0
            }
            setGridSelection([start], anchor: start, lead: start)
            return grid.reveal(start)
        }
        let target = grid.neighbor(of: lead, direction)
        if extends { selectRange(to: target) } else { setGridSelection([target], anchor: target, lead: target) }
        grid.reveal(target)
    }

    /// 清單改變時，選取跟著同一批檔案。
    func remapGridSelection(from old: [FileItem], to new: [FileItem], current: Int?, isSameSource: Bool) {
        if !isSameSource { gridOffset = nil }
        guard isGridVisible else { return }
        guard isSameSource else { return setGridSelection(current.map { [$0] } ?? [], anchor: current, lead: current) }
        let paths = Set(gridSelection.filter(old.indices.contains).map { old[$0].path })
        guard !paths.isEmpty else { return setGridSelection([], anchor: nil, lead: nil) }
        let selection = IndexSet(new.indices.filter { paths.contains(new[$0].path) })
        setGridSelection(selection, anchor: selection.first, lead: selection.first)
    }

    // MARK: 指令

    /// 網格裡意思不同的指令。回傳 `false` 時照平常的方式處理。
    func performInGrid(_ command: AppCommand) -> Bool {
        switch command {
        case .toggleGrid: leaveGrid()
        case .previous: moveGridSelection(.left, extends: false)
        case .next: moveGridSelection(.right, extends: false)
        case .first: moveGridSelection(.first, extends: false)
        case .last: moveGridSelection(.last, extends: false)
        case .moveSelection(let direction, let extends): moveGridSelection(direction, extends: extends)
        case .selectAll: setGridSelection(IndexSet(items.indices), anchor: 0, lead: gridLead ?? 0)
        case .clearSelection: setGridSelection([], anchor: nil, lead: nil)
        case .zoomIn: if let larger = GridSize(rawValue: gridSize.rawValue + 1) { gridSize = larger }
        case .zoomOut: if let smaller = GridSize(rawValue: gridSize.rawValue - 1) { gridSize = smaller }
        // 只作用在單張畫面。
        case .fit, .actualSize, .doubleSize, .togglePlayback, .previousFrame, .nextFrame, .toggleInfo,
             .export, .saveAs, .setCropRatio, .resetCrop,
             .setMarkupTool, .deleteMarkup, .setMarkupColor, .setMarkupSize: break
        default: return false
        }
        return true
    }
}
