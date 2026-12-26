import AppKit
import SwiftUI

/// 改名輸入框。
struct RenameSheet: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename")
                .font(.headline)
            NameField(name: app.renameDraft?.name ?? "") { app.renameDraft?.edit($0) }
                onSubmit: { app.submitRename() }
                onCancel: { app.renameDraft = nil }
            // 固定留兩行的高度，原因出現時視窗不會跳動。
            Text(verbatim: app.renameDraft?.message ?? "")
                .font(.callout)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .topLeading)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { app.renameDraft = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") { app.submitRename() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(app.renameDraft?.problem != nil)
            }
        }
        .frame(width: 360)
        .padding(20)
    }
}

extension RenameDraft {
    mutating func edit(_ text: String) {
        guard text != name else { return }
        name = text
        failure = nil
    }
}

/// 出現時選取副檔名以外的部分。SwiftUI 的 `TextField` 不能指定選取範圍。
private struct NameField: NSViewRepresentable {
    let name: String
    let onChange: (String) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    init(name: String, onChange: @escaping (String) -> Void, onSubmit: @escaping () -> Void, onCancel: @escaping () -> Void) {
        (self.name, self.onChange, self.onSubmit, self.onCancel) = (name, onChange, onSubmit, onCancel)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = Field(string: name)
        field.delegate = context.coordinator
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(String(localized: "Name"))
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        // 注音等輸入法組字的途中不可以覆寫文字。
        if field.currentEditor() == nil, field.stringValue != name { field.stringValue = name }
    }

    private final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [self] in
                window?.makeFirstResponder(self)
                let base = (stringValue as NSString).deletingPathExtension
                currentEditor()?.selectedRange = NSRange(location: 0, length: (base as NSString).length)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NameField
        init(_ parent: NameField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.onChange(field.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
