import SwiftUI

/// 編輯面板的「標記」區：工具、顏色與大小。
struct MarkupSection: View {
    @Environment(AppState.self) private var app

    var body: some View {
        PanelSection(title: "Markup") {
            MarkupTools(selected: app.markupTool)
            // 只讀樣式，不讀 `edit`：拖曳時這裡不重算。
            VStack(alignment: .leading, spacing: 10) {
                MarkupColors(selected: app.hasMarkupStyle ? app.markupStyle.color : nil)
                FullWidthSegments(label: String(localized: "Markup Size"),
                                  options: [(MarkupSize.small, String(localized: "Small")), (.medium, String(localized: "Medium")),
                                            (.large, String(localized: "Large"))],
                                  selection: Binding(get: { app.markupStyle.size }, set: { app.perform(.setMarkupSize($0)) }))
                    .controlSize(.small)
            }
            .disabled(!app.hasMarkupStyle)
        }
    }
}

/// 一排工具。間距與按鈕的寬度以九個都放得下為準。
private struct MarkupTools: View {
    let selected: MarkupToolChoice
    @Environment(AppState.self) private var app
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MarkupToolChoice.available, id: \.self) { tool in
                let isSelected = tool == selected && isEnabled
                Button { app.perform(.setMarkupTool(tool)) } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .opacity(isEnabled ? 1 : 0.35)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary.opacity(0.5)),
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tool.titleWithKey)
                .accessibilityLabel(tool.title)
                .accessibilityAddTraits(tool == selected ? .isSelected : [])
            }
        }
    }
}

private struct MarkupColors: View {
    /// 馬賽克沒有顏色，是 `nil`。
    let selected: MarkupColor?
    @Environment(AppState.self) private var app
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MarkupColor.allCases, id: \.self) { color in
                Button { app.perform(.setMarkupColor(color)) } label: {
                    Circle()
                        .fill(Color(cgColor: color.cgColor()))
                        // 白色在淺色外觀、黑色在深色外觀也看得出邊界。
                        .overlay { Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 1) }
                        .frame(width: 18, height: 18)
                        .padding(3)
                        .overlay { if color == selected { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                        .opacity(isEnabled ? 1 : 0.35)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(color.title)
                .accessibilityLabel(color.title)
                .accessibilityAddTraits(color == selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Markup Color")
    }
}

extension MarkupToolChoice {
    var title: LocalizedStringKey {
        switch self {
        case .select: "Select"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .text: "Text"
        case .mosaic: "Mosaic"
        }
    }

    /// 選單與工具提示用，後面附上按鍵。
    var titleWithKey: LocalizedStringKey {
        switch self {
        case .select: "Select (V)"
        case .arrow: "Arrow (A)"
        case .rectangle: "Rectangle (R)"
        case .ellipse: "Ellipse (O)"
        case .line: "Line (L)"
        case .pen: "Pen (P)"
        case .highlighter: "Highlighter (H)"
        case .text: "Text (T)"
        case .mosaic: "Mosaic (M)"
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "oval"
        case .line: "line.diagonal"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .mosaic: "checkerboard.rectangle"
        }
    }
}

private extension MarkupColor {
    var title: LocalizedStringKey {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .black: "Black"
        case .white: "White"
        }
    }
}
