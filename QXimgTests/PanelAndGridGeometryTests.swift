import CoreGraphics
import XCTest

final class PanelAndGridGeometryTests: XCTestCase {
    // MARK: 側邊面板

    private let screen = CGRect(x: 100, y: 50, width: 1920, height: 1000)
    private func growth(_ x: Double, _ width: Double) -> SidePanelGeometry.Growth {
        SidePanelGeometry.growth(of: CGRect(x: x, y: 60, width: width, height: 500), in: screen, panelWidth: 300)
    }

    func testPanelGrowth() {
        XCTAssertEqual(growth(400, 700), .init(left: 300, right: 0), "左邊剛好放得下")
        XCTAssertEqual(growth(399, 700), .init(left: 0, right: 300), "左邊不夠，全部往右")
        XCTAssertEqual(growth(100, 700), .init(left: 0, right: 300), "貼著螢幕左邊")
        XCTAssertEqual(growth(300, 1520), .init(left: 200, right: 100), "兩邊各自不夠，加起來夠")
        XCTAssertEqual(growth(150, 1800), .init(left: 50, right: 70), "加起來也不夠")
        XCTAssertEqual(growth(100, 1920), .init(), "和螢幕一樣寬")
        XCTAssertEqual(growth(0, 700), .init(left: 0, right: 300), "有一部分在螢幕外")
        XCTAssertEqual(growth(0, 2200), .init(), "比螢幕寬")
    }

    func testPanelExpandsAndShrinksBack() {
        for (x, width) in [(400.0, 700.0), (100, 700), (300, 1520), (150, 1800), (100, 1920)] {
            let frame = CGRect(x: x, y: 60, width: width, height: 500)
            let growth = growth(x, width)
            let expanded = SidePanelGeometry.expanded(frame, by: growth)
            XCTAssertTrue(screen.contains(expanded), "\(expanded)")
            XCTAssertEqual(SidePanelGeometry.shrunk(expanded, by: growth, minimumWidth: 480), frame)
        }
        // 開著時縮到很窄，關閉後不小於視窗的最小寬度。
        XCTAssertEqual(SidePanelGeometry.shrunk(CGRect(x: 0, y: 0, width: 600, height: 400), by: .init(left: 300), minimumWidth: 480),
                       CGRect(x: 300, y: 0, width: 480, height: 400))
    }

    // MARK: 兩個面板

    private static let widths: [WindowPanel: Double] = [.side: 300, .edit: 280]

    /// 依序開關面板，回傳每一步之後的外框與畫布在螢幕上的水平範圍。
    private func toggle(_ order: [WindowPanel], from start: CGRect, in screen: CGRect, minimumWidth: Double = 480)
        -> (steps: [(open: Set<WindowPanel>, frame: CGRect, canvas: ClosedRange<Double>)], expansion: PanelExpansion) {
        var expansion = PanelExpansion(), frame = start, open: Set<WindowPanel> = []
        var steps: [(open: Set<WindowPanel>, frame: CGRect, canvas: ClosedRange<Double>)] = []
        for panel in order {
            if open.remove(panel) == nil { open.insert(panel) }
            frame = expansion.update(frame, in: screen, open: Self.widths.filter { open.contains($0.key) }, baseMinimum: 480,
                                     minimumWidth: open.isEmpty ? 480 : minimumWidth)
            let left = frame.minX + (open.contains(.side) ? 300 : 0), right = frame.maxX - (open.contains(.edit) ? 280 : 0)
            steps.append((open, frame, left...right))
        }
        return (steps, expansion)
    }

    /// 每一種開關順序，最後都關閉。
    private static let orders: [[WindowPanel]] = [
        [.side, .side], [.edit, .edit], [.side, .edit, .side, .edit], [.side, .edit, .edit, .side], [.edit, .side, .side, .edit],
        [.edit, .side, .edit, .side], [.side, .edit, .side, .side, .side, .edit], [.edit, .side, .edit, .edit, .side, .edit],
    ]

    func testEditPanelGrowsToTheRightFirst() {
        func growth(_ x: Double, _ width: Double) -> SidePanelGeometry.Growth {
            SidePanelGeometry.growth(of: CGRect(x: x, y: 60, width: width, height: 500), in: screen, panelWidth: 280, panel: .edit)
        }
        XCTAssertEqual(growth(1040, 700), .init(left: 0, right: 280), "右邊剛好放得下")
        XCTAssertEqual(growth(1041, 700), .init(left: 280, right: 0), "右邊不夠，全部往左")
        XCTAssertEqual(growth(100, 700), .init(left: 0, right: 280), "貼著螢幕左邊")
        XCTAssertEqual(growth(300, 1520), .init(left: 80, right: 200), "兩邊各自不夠，加起來夠，先用完右邊")
        XCTAssertEqual(growth(150, 1800), .init(left: 50, right: 70), "加起來也不夠")
    }

    func testEveryOrderReturnsToTheOriginalFrame() {
        // 一般、貼著左邊、貼著右邊、只夠一個面板、不夠一個面板、和螢幕一樣寬、比螢幕寬。
        for (x, width) in [(600.0, 700.0), (100, 700), (1320, 700), (300, 1500), (150, 1800), (100, 1920), (0, 2200)] {
            let start = CGRect(x: x, y: 60, width: width, height: 500)
            for order in Self.orders {
                let (steps, expansion) = toggle(order, from: start, in: screen)
                XCTAssertEqual(steps.last?.frame, start, "\(start) \(order)")
                XCTAssertEqual(expansion, PanelExpansion())
                for step in steps where screen.contains(start) { XCTAssertTrue(screen.contains(step.frame), "\(start) \(order) \(step)") }
            }
        }
    }

    func testCanvasStaysTheSameWhileThereIsRoom() {
        for (x, width) in [(600.0, 700.0), (100, 700), (1320, 700), (400, 1300)] {
            let start = CGRect(x: x, y: 60, width: width, height: 500)
            for order in Self.orders {
                for step in toggle(order, from: start, in: screen).steps {
                    XCTAssertEqual(step.canvas.upperBound - step.canvas.lowerBound, width, "\(start) \(order) \(step)")
                }
            }
        }
        // 兩邊都有空間時，畫布在螢幕上的位置也不動。
        for order in Self.orders {
            for step in toggle(order, from: CGRect(x: 600, y: 60, width: 700, height: 500), in: screen).steps {
                XCTAssertEqual(step.canvas, 600...1300)
            }
        }
    }

    func testCanvasGivesUpOnlyWhatTheScreenLacks() {
        // 螢幕只多出 420 點：側邊面板放得下，編輯面板只有 120 點。
        let start = CGRect(x: 300, y: 60, width: 1500, height: 500)
        let steps = toggle([.side, .edit, .side, .edit], from: start, in: screen).steps
        XCTAssertEqual(steps.map(\.frame.width), [1800, 1920, 1780, 1500])
        XCTAssertEqual(steps.map { $0.canvas.upperBound - $0.canvas.lowerBound }, [1500, 1340, 1500, 1500], "側邊面板關掉之後，畫布恢復原本的大小")
    }

    func testScreenNarrowerThanBothPanelsAndTheCanvas() {
        let narrow = CGRect(x: 0, y: 0, width: 800, height: 600)
        for order in Self.orders {
            let start = CGRect(x: 100, y: 60, width: 600, height: 500)
            let steps = toggle(order, from: start, in: narrow, minimumWidth: 900).steps
            XCTAssertEqual(steps.last?.frame, start, "\(order)")
            for step in steps where !step.open.isEmpty { XCTAssertGreaterThanOrEqual(step.frame.width, 900, "不小於視窗的最小寬度") }
        }
    }

    func testRememberedFrameHasNoPanels() {
        let start = CGRect(x: 600, y: 60, width: 700, height: 500)
        let (steps, expansion) = toggle([.edit, .side], from: start, in: screen)
        XCTAssertEqual(expansion.base(of: steps[1].frame, minimumWidth: 480), start)
        // 開著時改過大小，記住的是現在的畫布大小。
        let resized = steps[1].frame.insetBy(dx: -50, dy: 0)
        XCTAssertEqual(expansion.base(of: resized, minimumWidth: 480), start.insetBy(dx: -50, dy: 0))
    }

    // MARK: 網格

    private func grid(_ count: Int, width: Double = 640, scale: Double = 1) -> GridGeometry {
        GridGeometry(count: count, width: width, cell: CGSize(width: 100, height: 130), backingScale: scale)
    }

    func testColumnsAndHeight() {
        let grid = grid(12)
        XCTAssertEqual(grid.columns, 5)          // 16 + 5 × 100 + 4 × 8 + 16 = 564；六欄要 672
        XCTAssertEqual(grid.rows, 3)
        XCTAssertEqual(grid.contentHeight, 16 + 3 * 130 + 2 * 8 + 16)
        XCTAssertEqual(self.grid(1, width: 672).columns, 6)
        XCTAssertEqual(self.grid(1, width: 671).columns, 5)
        XCTAssertEqual(self.grid(3, width: 60).columns, 1)
        XCTAssertEqual(self.grid(0).contentHeight, 0)
    }

    func testFramesFillTheWidthOnPixelBoundaries() {
        for scale in [1.0, 2.0] {
            for width in stride(from: 480.0, through: 1000, by: 37) {
                let grid = grid(40, width: width, scale: scale)
                XCTAssertEqual(grid.frame(at: 0).minX, 16)
                XCTAssertEqual(grid.frame(at: grid.columns - 1).maxX, width - 16, accuracy: 1)
                for index in 0..<40 {
                    let frame = grid.frame(at: index)
                    XCTAssertEqual((frame.minX * scale).rounded(), frame.minX * scale)
                    if index % grid.columns > 0 { XCTAssertGreaterThanOrEqual(frame.minX, grid.frame(at: index - 1).maxX + 7) }
                }
            }
        }
        XCTAssertEqual(grid(1, width: 121, scale: 1).frame(at: 0).minX, 10)
        XCTAssertEqual(grid(1, width: 121, scale: 2).frame(at: 0).minX, 10.5)
    }

    func testOnlyVisibleRowsAreComputed() {
        let grid = grid(10_000)
        for rect in [CGRect(x: 0, y: 0, width: 640, height: 600), CGRect(x: 0, y: 50_000, width: 640, height: 600),
                     CGRect(x: 0, y: -100, width: 640, height: 200), CGRect(x: 0, y: grid.contentHeight - 300, width: 640, height: 900)] {
            let found = grid.indexes(in: rect)
            XCTAssertLessThan(found.count, 40)
            let expected = (0..<10_000).filter { grid.frame(at: $0).intersects(rect) }
            XCTAssertTrue(expected.allSatisfy(found.contains), "\(rect)")
            XCTAssertFalse(expected.isEmpty)
        }
        XCTAssertTrue(grid.indexes(in: CGRect(x: 0, y: grid.contentHeight + 500, width: 640, height: 100)).isEmpty)
        XCTAssertTrue(self.grid(0).indexes(in: CGRect(x: 0, y: 0, width: 640, height: 600)).isEmpty)
    }

    func testNeighbors() {
        let grid = grid(12)                      // 5、5、2
        func move(_ index: Int, _ direction: GridDirection) -> Int { grid.neighbor(of: index, direction) }
        XCTAssertEqual([move(0, .left), move(0, .up), move(4, .right), move(5, .left)], [0, 0, 5, 4])
        XCTAssertEqual([move(1, .down), move(6, .down), move(9, .down)], [6, 11, 11], "最後一列比較短時走到最後一個")
        XCTAssertEqual([move(10, .down), move(11, .down), move(11, .right), move(7, .up)], [10, 11, 11, 2])
        XCTAssertEqual([move(7, .first), move(7, .last)], [0, 11])
        XCTAssertEqual(self.grid(0).neighbor(of: 0, .right), 0)
    }

    func testRevealing() {
        let grid = grid(100)                     // 20 列，每列 138
        XCTAssertEqual(grid.offset(revealing: 52, from: 0, height: 400, centered: true), 16 + 10 * 138 + 65 - 200)
        XCTAssertEqual(grid.offset(revealing: 0, from: 500, height: 400, centered: true), 0)
        XCTAssertEqual(grid.offset(revealing: 99, from: 0, height: 400, centered: true), grid.contentHeight - 400)
        XCTAssertEqual(grid.offset(revealing: 7, from: 100, height: 400, centered: false), 100, "已經看得到就不捲")
        for index in [0, 7, 50, 99] {
            for start in [0.0, 700, 2000] {
                let offset = grid.offset(revealing: index, from: start, height: 400, centered: false)
                XCTAssertTrue(CGRect(x: 0, y: offset, width: 640, height: 400).contains(grid.frame(at: index)), "\(index) \(start)")
            }
        }
        XCTAssertEqual(self.grid(3).offset(revealing: 2, from: 0, height: 400, centered: true), 0, "內容比畫面短")
    }

    func testFitKeepsProportionsAndDoesNotEnlarge() {
        let area = CGRect(x: 10, y: 20, width: 144, height: 144)
        XCTAssertEqual(GridGeometry.fit(CGSize(width: 512, height: 256), in: area, backingScale: 1), CGRect(x: 10, y: 56, width: 144, height: 72))
        XCTAssertEqual(GridGeometry.fit(CGSize(width: 64, height: 48), in: area, backingScale: 1), CGRect(x: 50, y: 68, width: 64, height: 48))
        XCTAssertEqual(GridGeometry.fit(CGSize(width: 64, height: 48), in: area, backingScale: 2), CGRect(x: 66, y: 80, width: 32, height: 24))
        XCTAssertEqual(GridGeometry.fit(CGSize(width: 10_000, height: 1), in: area, backingScale: 1).height, 1, "極端的比例至少看得到")
    }
}
