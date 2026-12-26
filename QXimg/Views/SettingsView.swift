import SwiftUI

/// 設定視窗（⌘,）。
struct SettingsView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Language", selection: Binding(get: { app.language.current }, set: { app.language.choose($0) })) {
                    Text("Follow System").tag(AppLanguage?.none)
                    Divider()
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.nativeName).tag(AppLanguage?.some(language))
                    }
                }
                .fixedSize()
                if app.language.needsRestart {
                    Text("The change takes effect after you restart QXimg.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Restart Now") { app.restart() }
                }
            }
            Toggle("Go to Next Image After Adding to the Workspace", isOn: $settings.advancesAfterAdding)
                .fixedSize(horizontal: false, vertical: true)
        }
        // 寬度固定，文字放不下時換行，各種語言都不會被截斷。
        .frame(width: 400, alignment: .leading)
        .padding(20)
        .background(WindowAccessor { app.settingsWindow = $0 })
        .onAppear { app.language.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if notification.object as? NSWindow === app.settingsWindow { app.language.refresh() }
        }
    }
}
