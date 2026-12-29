import CoreGraphics
import CoreText
import XCTest

/// 文字輸入的純計算：結束輸入的結果、輸入游標的位置，以及離開前要不要問。
final class MarkupTextInputTests: XCTestCase {
    private let size = PixelSize(width: 1000, height: 800)
    private let style = MarkupStyle(color: .blue, size: .medium)

    private func content(_ markup: Markup?) -> String? {
        guard case .text(let text)? = markup?.shape else { return nil }
        return text.content
    }

    // MARK: 結束輸入

    func testNewText() throws {
        let state = EditState(imageSize: size), input = MarkupTextInput(at: MarkupPoint(x: 100, y: 200), style: style)
        for blank in ["", " ", "\n \n"] { XCTAssertEqual(input.applied(blank, to: state), state) }
        let new = try XCTUnwrap(input.applied("a\nb", to: state).markups.first)
        XCTAssertEqual(content(new), "a\nb")
        XCTAssertEqual(new.style, style)
        XCTAssertEqual(new.frame.origin, CGPoint(x: 100, y: 200))
    }

    func testEditedText() throws {
        let text = try XCTUnwrap(Markup.text("abc", at: CGPoint(x: 10, y: 20), style: style, canvas: size))
        let other = Markup(shape: .rectangle(MarkupRect(CGRect(x: 5, y: 5, width: 50, height: 50))))
        let state = EditState(imageSize: size).adding(text).adding(other)
        var input = try XCTUnwrap(MarkupTextInput(editing: text))
        XCTAssertEqual(input.content, "abc")
        XCTAssertEqual(input.applied("abc", to: state), state, "沒有改變")
        XCTAssertEqual(input.applied(" \n", to: state).markups, [other], "改成空白是刪除")

        let changed = input.applied("abcd", to: state)
        XCTAssertEqual(changed.markups.map(\.id), [text.id, other.id], "順序不變")
        XCTAssertEqual(content(changed.markups[0]), "abcd")
        input.style = MarkupStyle(color: .red, size: .large)
        let styled = try XCTUnwrap(input.applied("abc", to: state).markup(text.id))
        XCTAssertEqual(styled, text.with(color: .red).with(size: .large, in: size))
        XCTAssertNil(MarkupTextInput(editing: other))
    }

    func testCleaned() {
        XCTAssertEqual(MarkupText.cleaned("a\r\nb\rc\u{2028}d\u{0B}e\n"), "a\nb\nc\nd\ne\n")
        XCTAssertEqual(MarkupText.cleaned("a\tb"), "a    b")
        XCTAssertEqual(MarkupText.cleaned("\"標記\" -- 👨‍👩‍👧 ..."), "\"標記\" -- 👨‍👩‍👧 ...")
    }

    // MARK: 輸入游標

    func testCaret() {
        let layout = MarkupTextLayout("ab\n\n標記👍c", fontSize: 40)
        XCTAssertEqual(layout.caret(at: 0), .zero)
        XCTAssertEqual(layout.caret(at: 2).x, layout.lines[0].width, accuracy: 0.01)
        XCTAssertEqual(layout.caret(at: 3), CGPoint(x: 0, y: layout.lineHeight))
        XCTAssertEqual(layout.caret(at: 4), CGPoint(x: 0, y: layout.lineHeight * 2))
        XCTAssertEqual(layout.caret(at: 9).x, layout.lines[2].width, accuracy: 0.01)
        XCTAssertEqual(layout.caret(at: 99).y, layout.lineHeight * 2)
        // 每個字縫都找得回來，不含表情符號的中間。
        for index in [0, 1, 2, 3, 4, 5, 6, 8, 9] {
            let point = layout.caret(at: index)
            XCTAssertEqual(layout.index(at: CGPoint(x: point.x + 0.5, y: point.y + 5)), index)
        }
        XCTAssertEqual(layout.index(at: CGPoint(x: -50, y: -50)), 0)
        XCTAssertEqual(layout.index(at: CGPoint(x: 9999, y: 9999)), 9)
        let empty = MarkupTextLayout("", fontSize: 40)
        XCTAssertEqual(empty.caret(at: 0), .zero)
        XCTAssertEqual(empty.index(at: CGPoint(x: 10, y: 10)), 0)
    }

    // MARK: 離開前要不要問

    func testNeedsSaving() throws {
        let text = try XCTUnwrap(Markup.text("abc", at: CGPoint(x: 10, y: 20), style: style, canvas: size))
        let box = Markup(shape: .rectangle(MarkupRect(CGRect(x: 5, y: 5, width: 50, height: 50))))
        let mosaic = Markup(shape: .mosaic(CropRect(x: 5, y: 5, width: 50, height: 50)))
        XCTAssertFalse([Markup]().needsSaving(since: nil))
        XCTAssertFalse([Markup]().needsSaving(since: [box]), "標記都刪掉了，沒有東西會不見")
        XCTAssertTrue([box].needsSaving(since: nil))
        XCTAssertTrue([box].needsSaving(since: []))
        XCTAssertFalse([box, text].needsSaving(since: [box, text]))
        XCTAssertTrue([box, text].needsSaving(since: [box]))
        XCTAssertTrue([box, text].needsSaving(since: [text, box]), "上下的順序不同")
        XCTAssertFalse([box, mosaic].needsSaving(since: [mosaic, box]), "馬賽克一律在最下面")
        XCTAssertTrue([box.with(color: .green)].needsSaving(since: [box]))
        XCTAssertFalse([Markup(shape: box.shape)].needsSaving(since: [box]), "刪掉再畫一個一樣的")

        var state = EditState(imageSize: size).adding(box).adding(text)
        let saved = state.markups
        state = state.rotatedRight()
        XCTAssertTrue(state.markups.needsSaving(since: saved))
        XCTAssertFalse(state.rotatedLeft().markups.needsSaving(since: saved))
        XCTAssertFalse(state.rotatedRight().rotatedRight().rotatedRight().markups.needsSaving(since: saved))
    }
}
