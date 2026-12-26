import SwiftUI

/// 資訊彈出視窗。有值的欄位才顯示。
struct InfoView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(Array(app.infoSections.enumerated()), id: \.offset) { offset, rows in
                if offset > 0 {
                    Divider().gridCellUnsizedAxes(.horizontal).padding(.vertical, 2)
                }
                ForEach(rows) { row in
                    GridRow {
                        Text(verbatim: row.label)
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                            .fixedSize()
                        Text(verbatim: row.value)
                            .textSelection(.enabled)
                            .frame(width: 256, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .font(.callout)
        .padding(16)
    }
}
