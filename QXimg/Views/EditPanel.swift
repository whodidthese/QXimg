import AppKit
import SwiftUI

/// 右側的面板：裁切、旋轉、標記（`MarkupSection.swift`）、輸出尺寸、格式與匯出。
struct EditPanel: View {
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 0) {
            Divider()
            VStack(spacing: 0) {
                // 視窗很矮時內容放不下，可以捲動；結果與按鈕固定在下面。
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        CropSection()
                        RotateSection()
                        MarkupSection()
                        SizeSection(settings: app.editSettings)
                        FormatSection(settings: app.editSettings)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                Divider()
                ExportSection()
                    .padding(16)
            }
        }
        .frame(width: Layout.editPanelWidth)
        .disabled(app.edit == nil)
        .background(SidebarMaterial())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit Panel")
    }
}

struct PanelSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

// MARK: - 裁切與旋轉

// 拖曳裁切框時 `edit` 每一個滑鼠事件都在變。讀它的檢視越小越好，按鈕只收算好的值，沒變就不用重算。

private struct CropSection: View {
    @Environment(AppState.self) private var app

    var body: some View {
        PanelSection(title: "Crop") {
            RatioButtons(selected: app.edit?.ratio)
            HStack {
                CropSizeText()
                Spacer()
                Button("Reset") { app.perform(.resetCrop) }
                    .help("Use the largest crop for this ratio")
            }
            .padding(.top, 2)
        }
    }
}

private struct CropSizeText: View {
    @Environment(AppState.self) private var app

    var body: some View {
        Text(verbatim: app.edit?.crop.size.text ?? "–")
            .monospacedDigit()
            .accessibilityLabel("Size after cropping")
            .accessibilityValue(app.edit?.crop.size.text ?? "")
    }
}

private struct RatioButtons: View {
    let selected: CropRatio?
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ratio(.free) { Text("Free") }
                ratio(.original) { Text("Original Ratio") }
            }
            HStack(spacing: 6) {
                ForEach([CropRatio.square, .portrait3x4, .landscape4x3, .portrait9x16, .landscape16x9], id: \.self) { value in
                    ratio(value) { Text(verbatim: value.rawValue) }
                }
            }
        }
    }

    private func ratio(_ value: CropRatio, @ViewBuilder label: () -> some View) -> some View {
        Toggle(isOn: Binding(get: { selected == value }, set: { _ in app.perform(.setCropRatio(value)) })) {
            label()
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .toggleStyle(.button)
    }
}

private struct RotateSection: View {
    @Environment(AppState.self) private var app

    var body: some View {
        PanelSection(title: "Rotate") {
            HStack(spacing: 6) {
                button("Left", "rotate.left", label: "Rotate Left", help: "Rotate Left (⌘L)", .rotateLeft)
                button("Right", "rotate.right", label: "Rotate Right", help: "Rotate Right (⌘R)", .rotateRight)
            }
        }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, label: LocalizedStringKey, help: LocalizedStringKey,
                        _ command: AppCommand) -> some View {
        Button { app.perform(command) } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity)
        }
        .help(help)
        .accessibilityLabel(label)
    }
}

// MARK: - 輸出設定

private struct SizeSection: View {
    @Bindable var settings: EditSettings

    var body: some View {
        PanelSection(title: "Output Size") {
            // 一般大小放不下英文的三段，用小的。
            FullWidthSegments(label: String(localized: "Output Size"),
                              options: [(EditSettings.SizeMode.original, String(localized: "Original")), (.longSide, String(localized: "Long Side")),
                                        (.percent, String(localized: "Percent"))],
                              selection: $settings.sizeMode)
                .controlSize(.small)
            switch settings.sizeMode {
            case .original: EmptyView()
            case .longSide:
                field($settings.longSide, EditSettings.longSideRange, label: String(localized: "Long Side")) { Text("pixels") }
            case .percent:
                field($settings.percent, EditSettings.percentRange, label: String(localized: "Percent")) { Text(verbatim: "%") }
            }
        }
    }

    private func field(_ value: Binding<Int>, _ range: ClosedRange<Int>, label: String, @ViewBuilder unit: () -> some View) -> some View {
        HStack(spacing: 6) {
            NumberField(value: value, range: range, label: label)
                .frame(width: 72)
            unit().foregroundStyle(.secondary)
        }
    }
}

private struct FormatSection: View {
    let settings: EditSettings
    @Environment(AppState.self) private var app

    var body: some View {
        FormatControls(settings: settings, original: app.exportPreview?.format)
    }
}

private struct FormatControls: View {
    @Bindable var settings: EditSettings
    /// 「與原檔相同」實際會用的格式。
    let original: OutputFormat?

    var body: some View {
        PanelSection(title: "Format") {
            FullWidthMenu(label: String(localized: "Format"),
                          groups: [[(FormatChoice.original, String(localized: "Same as Original"))], OutputFormat.writable.map { (.format($0), $0.name) }],
                          selection: Binding(get: { choice }, set: { settings.format = $0 }))
            if format?.hasQuality == true {
                HStack(spacing: 8) {
                    Text("Quality")
                    Slider(value: Binding(get: { Double(settings.quality) }, set: { settings.quality = Int($0.rounded()) }),
                           in: Double(EditSettings.qualityRange.lowerBound)...Double(EditSettings.qualityRange.upperBound))
                        .accessibilityLabel("Quality")
                    NumberField(value: $settings.quality, range: EditSettings.qualityRange, label: String(localized: "Quality"))
                        .frame(width: 44)
                }
            }
        }
    }

    /// 記住的格式在這台系統不能寫時，當成「與原檔相同」。
    private var choice: FormatChoice {
        if case .format(let format) = settings.format, !OutputFormat.writable.contains(format) { return .original }
        return settings.format
    }

    /// 實際會用的格式。
    private var format: OutputFormat? {
        if case .format(let format) = choice { return format }
        return original
    }
}

// MARK: - 匯出

private struct ExportSection: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let plan = app.exportPreview
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: plan.map { $0.outputSize.text + " · " + $0.format.name } ?? "–")
                .font(.body.weight(.medium).monospacedDigit())
                .accessibilityLabel("Output")
                .accessibilityValue(plan.map { $0.outputSize.text + " · " + $0.format.name } ?? "")
            if let problem = plan?.problem {
                Text(verbatim: problem.message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button { app.perform(.saveAs) } label: { Text("Save As…").frame(maxWidth: .infinity) }
                    .help("Choose where to save (⇧⌘S)")
                Button { app.perform(.export) } label: { Text("Export").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .help(app.settings.workspace == nil ? "Save next to the original (⌘E)" : "Save in the workspace (⌘E)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: -

/// 只收整數的輸入欄位。按 Return 或離開欄位才套用，超出範圍時夾到範圍內；Esc 放棄。
///
/// 不用 SwiftUI 的 `TextField`：它在 Return 之後仍然停在欄位裡，單鍵快捷鍵就一直不作用。
struct NumberField: NSViewRepresentable {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let label: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: String(value))
        field.delegate = context.coordinator
        field.alignment = .right
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.setAccessibilityLabel(label)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = context.environment.isEnabled
        if field.currentEditor() == nil, field.stringValue != String(value) { field.stringValue = String(value) }
    }

    /// 輸入的文字代表的值。沒有數字時是 `nil`。
    static func number(from text: String, in range: ClosedRange<Int>) -> Int? {
        let digits = digits(in: text)
        guard !digits.isEmpty else { return nil }
        // 位數多到放不進整數，一定比上限大。
        return min(max(Int(digits) ?? range.upperBound, range.lowerBound), range.upperBound)
    }

    /// 只留數字。全形的數字換成半形。
    static func digits(in text: String) -> String {
        String(text.compactMap { character in
            guard character.unicodeScalars.count == 1, let value = character.wholeNumberValue, (0...9).contains(value) else { return nil }
            return Character(String(value))
        })
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NumberField
        init(_ parent: NumberField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            // 輸入法組字的途中不可以改文字。
            guard let field = notification.object as? NSTextField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            let digits = NumberField.digits(in: field.stringValue)
            if field.stringValue != digits { field.stringValue = digits }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if let number = NumberField.number(from: field.stringValue, in: parent.range), number != parent.value { parent.value = number }
            field.stringValue = String(parent.value)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): break
            case #selector(NSResponder.cancelOperation(_:)): (control as? NSTextField)?.stringValue = String(parent.value)
            default: return false
            }
            // 離開欄位，單鍵快捷鍵才會恢復作用。
            control.window?.makeFirstResponder(nil)
            return true
        }
    }
}
