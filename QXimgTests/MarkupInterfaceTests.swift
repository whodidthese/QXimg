import CoreGraphics
import XCTest

/// 標記在介面上的純計算：工具與按鍵、樣式設定、選取的外框。
final class MarkupInterfaceTests: XCTestCase {
    // MARK: 工具與按鍵

    func testToolsAndKeys() {
        XCTAssertEqual(MarkupToolChoice.allCases.map(\.rawValue), ["select", "arrow", "rectangle", "ellipse", "line", "pen", "highlighter", "text", "mosaic"])
        XCTAssertEqual(MarkupToolChoice.allCases.map(\.keyCode), [9, 0, 15, 31, 37, 35, 4, 17, 46])
        XCTAssertNil(MarkupToolChoice.select.tool)
        XCTAssertEqual(MarkupToolChoice.allCases.compactMap(\.tool).map(\.rawValue).sorted(), MarkupTool.allCases.map(\.rawValue).sorted())
        // 文字還不能輸入：按 T 沒有作用。
        XCTAssertEqual(MarkupToolChoice.available, MarkupToolChoice.allCases.filter { $0 != .text })
        for tool in MarkupToolChoice.allCases {
            XCTAssertEqual(MarkupToolChoice.pressed(tool.keyCode), tool == .text ? nil : tool)
        }
        XCTAssertNil(MarkupToolChoice.pressed(5), "G 是網格")
    }

    // MARK: 樣式設定

    @MainActor func testSettings() throws {
        let name = "qximg-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        let settings = MarkupSettings(defaults: defaults)
        XCTAssertEqual(settings.style(for: nil), MarkupStyle(color: .red, size: .medium))
        XCTAssertEqual(settings.style(for: .highlighter), MarkupStyle(color: .yellow, size: .medium))
        settings.setColor(.blue, for: .arrow)
        XCTAssertEqual(settings.style(for: .text).color, .blue)
        XCTAssertEqual(settings.style(for: .highlighter).color, .yellow)
        settings.setColor(.green, for: .highlighter)
        settings.size = .large

        let restored = MarkupSettings(defaults: defaults)
        XCTAssertEqual(restored.style(for: .pen), MarkupStyle(color: .blue, size: .large))
        XCTAssertEqual(restored.style(for: .highlighter), MarkupStyle(color: .green, size: .large))

        for key in ["markup.color", "markup.highlighterColor", "markup.size"] {
            XCTAssertNotNil(defaults.string(forKey: key))
            defaults.set("unknown", forKey: key)
        }
        let unknown = MarkupSettings(defaults: defaults)
        XCTAssertEqual(unknown.style(for: .line), MarkupStyle(color: .red, size: .medium))
        XCTAssertEqual(unknown.style(for: .highlighter).color, .yellow)
    }

    // MARK: 選取的外框

    private let canvas = PixelSize(width: 1000, height: 500)

    func testSelectionGeometry() {
        // 中的線粗 1000 ÷ 400，取整數；圖片縮小一半，左下角在 (20, 30)。
        let markup = Markup(shape: .rectangle(MarkupRect(CGRect(x: 100, y: 100, width: 400, height: 200))))
        let geometry = MarkupSelectionGeometry(markup, canvas: canvas, imageRect: CGRect(x: 20, y: 30, width: 500, height: 250), backingScale: 2)
        let outer = markup.selectionFrame(in: canvas)
        XCTAssertEqual(geometry.frame.minX, 20 + outer.minX / 2, accuracy: 0.25)
        XCTAssertEqual(geometry.frame.maxY, 280 - outer.minY / 2, accuracy: 0.25)
        XCTAssertEqual(geometry.frame.width, outer.width / 2, accuracy: 0.5)
        XCTAssertEqual(geometry.handles.count, 8)
        XCTAssertTrue(geometry.handles.allSatisfy { $0.width == 10 && $0.height == 10 })
        XCTAssertTrue(geometry.handles.contains { $0.midX == 70 && $0.midY == 230 }, "左上角的控制點")
    }

    func testSmallSelectionHidesSideHandles() {
        let markup = Markup(shape: .rectangle(MarkupRect(CGRect(x: 100, y: 100, width: 400, height: 40))))
        let geometry = MarkupSelectionGeometry(markup, canvas: canvas, imageRect: CGRect(x: 0, y: 0, width: 500, height: 250), backingScale: 1)
        // 高 20 點：左右兩邊中間的不畫。
        XCTAssertEqual(geometry.handles.count, 6)
        let pen = Markup(shape: .pen([MarkupPoint(x: 1, y: 1), MarkupPoint(x: 300, y: 200)]))
        XCTAssertEqual(MarkupSelectionGeometry(pen, canvas: canvas, imageRect: CGRect(x: 0, y: 0, width: 500, height: 250), backingScale: 1).handles, [])
    }

    func testHandleDirections() {
        func direction(_ x: Double, _ y: Double, _ handle: MarkupHandle = .end) -> CropHandle {
            Markup(shape: .line(from: MarkupPoint(x: 100, y: 100), to: MarkupPoint(x: 100 + x, y: 100 + y))).direction(of: handle)
        }
        XCTAssertEqual(direction(50, 5), .right)
        XCTAssertEqual(direction(50, 5, .start), .left)
        XCTAssertEqual(direction(50, 40), .bottomRight)
        XCTAssertEqual(direction(-50, -40), .topLeft)
        XCTAssertEqual(direction(3, -50), .top)
        XCTAssertEqual(direction(3, -50, .start), .bottom)
        let box = Markup(shape: .ellipse(MarkupRect(CGRect(x: 0, y: 0, width: 50, height: 50))))
        XCTAssertEqual(box.direction(of: .box(.topRight)), .topRight)
    }
}
