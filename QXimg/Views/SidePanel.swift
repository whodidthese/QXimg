import SwiftUI
import UniformTypeIdentifiers

/// 左側的面板：工作空間、資料夾、歷史三個分頁。
struct SidePanel: View {
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                FullWidthSegments(label: String(localized: "Side Panel"),
                                  options: [(PanelTab.workspace, String(localized: "Workspace")), (.folders, String(localized: "Folders")),
                                            (.history, String(localized: "History"))],
                                  selection: Binding(get: { app.panelTab }, set: { app.setPanel($0) }))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                switch app.panelTab {
                case .workspace: WorkspaceTab()
                case .folders: FoldersTab()
                case .history: HistoryTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
        }
        .frame(width: Layout.panelWidth)
        .background(SidebarMaterial())
    }
}

/// 系統的側邊欄材質。
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// 沒有內容時的說明。
private struct PanelMessage<Actions: View>: View {
    let systemImage: String
    let title: LocalizedStringKey
    let detail: Text
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            Text(title)
                .font(.headline)
            detail
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            actions
                .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 分頁上方的名稱，點開是選單。
private struct HeaderMenu<Items: View>: View {
    let title: String
    let path: String
    let systemImage: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu { items } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .font(.body.weight(.medium))
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        // 一般的按鈕樣式會把標籤變淡，也不顯示箭頭，看不出可以點開。
        .buttonStyle(.plain)
        .help(Text(verbatim: path))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }
}

@MainActor
private enum PanelMenu {
    static func file(_ path: String, app: AppState, trash: Bool = true) -> [PanelMenuItem] {
        let url = URL(fileURLWithPath: path)
        var items = [
            PanelMenuItem(title: String(localized: "Copy Path"), symbol: "link") { app.copyPaths([path]) },
            PanelMenuItem(title: String(localized: "Show in Finder"), symbol: "folder") { app.showInFinder([url]) },
        ]
        if trash {
            items += [.separator, PanelMenuItem(title: String(localized: "Move to Trash"), symbol: "trash") { app.trashPanelItem(at: path) }]
        }
        return items
    }
}

// MARK: - 工作空間

private struct WorkspaceTab: View {
    @Environment(AppState.self) private var app
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if let folder = app.settings.workspace {
                header(folder)
                Divider()
                content(folder)
            } else {
                PanelMessage(systemImage: "tray", title: "No workspace yet",
                             detail: Text("Choose a folder to collect images in. Press ⌘D to add a copy of the current image.")) {
                    VStack(spacing: 12) {
                        Button("Choose Folder…") { app.chooseWorkspace() }
                        if !app.settings.recentWorkspaces.isEmpty {
                            Menu("Recent Workspaces") { recents }
                                .fixedSize()
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard !providers.isEmpty else { return false }
            Task { app.addDropped(await fileURLs(from: providers)) }
            return true
        }
    }

    @ViewBuilder private var recents: some View {
        ForEach(app.settings.recentWorkspaces, id: \.path) { folder in
            Button { app.setWorkspace(folder) } label: { Text(verbatim: folder.lastPathComponent) }
                .help(Text(verbatim: folder.path))
        }
    }

    private func header(_ folder: URL) -> some View {
        HeaderMenu(title: folder.lastPathComponent, path: folder.path, systemImage: "tray") {
            if !app.settings.recentWorkspaces.isEmpty {
                Section("Recent Workspaces") { recents }
            }
            Button("Choose Another Folder…") { app.chooseWorkspace() }
            Button("Show in Finder") { app.showInFinder([folder]) }
            Divider()
            Toggle("Go to Next Image After Adding", isOn: Binding(
                get: { app.settings.advancesAfterAdding }, set: { app.settings.advancesAfterAdding = $0 }))
            Divider()
            Button("Close Workspace") { app.setWorkspace(nil) }
        }
    }

    @ViewBuilder private func content(_ folder: URL) -> some View {
        switch app.workspace.status {
        case .loading:
            Color.clear
        case .missing:
            PanelMessage(systemImage: "questionmark.folder", title: "Can’t find this folder",
                         detail: Text(verbatim: folder.path)) {
                Button("Choose Folder…") { app.chooseWorkspace() }
            }
        case .unreadable:
            PanelMessage(systemImage: "lock", title: "Can’t read this folder", detail: Text(verbatim: folder.path)) {
                Button("Choose Folder…") { app.chooseWorkspace() }
            }
        case .ready where app.workspace.items.isEmpty:
            PanelMessage(systemImage: "tray", title: "The workspace is empty",
                         detail: Text("Press ⌘D to add the current image, or drag images here.")) {}
        case .ready:
            let items = app.workspace.items
            PanelList(app: app, label: String(localized: "Workspace"), count: items.count, revision: app.workspace.revision,
                      currentPath: app.current?.path) { index in
                let item = items[index].item
                return PanelRow(icon: .image(item), title: item.name, detail: AppState.bytes(item.fileSize), path: item.path)
            } onClick: { app.openWorkspaceItem(at: $0) }
                menu: { PanelMenu.file(items[$0].item.path, app: app) }
                dragURL: { items[$0].item.url }
        }
    }
}

// MARK: - 資料夾

private struct FoldersTab: View {
    @Environment(AppState.self) private var app

    private struct Request: Equatable {
        let folder: String?
        let changes: Int
    }

    private struct Entry {
        let row: PanelRow
        var folder: URL?
    }

    var body: some View {
        let model = app.folderBrowser
        let entries = entries(model)
        VStack(spacing: 0) {
            if let folder = model.folder {
                HeaderMenu(title: model.ancestors.first?.name ?? folder.lastPathComponent, path: folder.path, systemImage: "folder") {
                    ForEach(model.ancestors.dropFirst()) { entry in
                        Button { app.browse(entry.url) } label: { Text(verbatim: entry.name) }
                    }
                    Divider()
                    Button("Show in Finder") { app.showInFinder([folder]) }
                }
                Divider()
            }
            if entries.isEmpty {
                PanelMessage(systemImage: "folder", title: "No folder yet",
                             detail: Text("Open an image to see the folder it is in, and move to other folders from here.")) {}
            } else {
                PanelList(app: app, label: String(localized: "Folders"), count: entries.count, revision: entries.map(\.row),
                          currentPath: model.folder?.path) { entries[$0].row }
                    onClick: { if let folder = entries[$0].folder { app.browse(folder) } }
                    menu: { entries[$0].folder.map { PanelMenu.file($0.path, app: app, trash: false) } ?? [] }
                    dragURL: { _ in nil }
            }
        }
        .task(id: Request(folder: app.browsedFolder?.path, changes: model.changeCount)) {
            await model.load(app.browsedFolder)
        }
    }

    private func entries(_ model: FolderPanelModel) -> [Entry] {
        var entries: [Entry] = []
        if model.folder != nil {
            if let parent = model.parent {
                entries.append(Entry(row: PanelRow(icon: .symbol("arrow.up"), title: String(localized: "Enclosing Folder"),
                                                   detail: parent.name, path: parent.path), folder: parent.url))
            }
            entries += model.subfolders.map {
                Entry(row: PanelRow(icon: .symbol("folder"), title: $0.name, path: $0.path), folder: $0.url)
            }
            if model.isUnreadable {
                entries.append(Entry(row: PanelRow(kind: .note, title: String(localized: "Can’t read this folder"))))
            } else if model.subfolders.isEmpty {
                entries.append(Entry(row: PanelRow(kind: .note, title: String(localized: "No folders in here"))))
            }
        }
        let recents = app.settings.recentFolders
        if !recents.isEmpty {
            entries.append(Entry(row: PanelRow(kind: .header, title: String(localized: "Recent Folders"))))
            entries += recents.map {
                Entry(row: PanelRow(icon: .symbol("folder"), title: $0.lastPathComponent,
                                    detail: $0.deletingLastPathComponent().path, path: $0.path), folder: $0)
            }
        }
        return entries
    }
}

// MARK: - 歷史

private struct HistoryTab: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let entries = app.history.entries
        VStack(spacing: 0) {
            if entries.isEmpty {
                if app.history.isLoaded {
                    PanelMessage(systemImage: "clock", title: "No history yet",
                                 detail: Text("Images and folders you open are listed here.")) {}
                } else {
                    Color.clear
                }
            } else {
                Divider()
                PanelList(app: app, label: String(localized: "History"), count: entries.count, revision: entries.map(row),
                          currentPath: app.current?.path) { row(entries[$0]) }
                    onClick: { app.openHistory(entries[$0]) }
                    menu: { index in
                        let entry = entries[index]
                        return (app.historyDetails.missing.contains(entry.path) ? []
                            : PanelMenu.file(entry.path, app: app, trash: !entry.isFolder) + [.separator])
                            + [PanelMenuItem(title: String(localized: "Remove from History"), symbol: "minus.circle") { app.history.remove(entry) }]
                    }
                    dragURL: { entries[$0].isFolder || app.historyDetails.missing.contains(entries[$0].path) ? nil : entries[$0].url }
                Divider()
                Button("Clear History") { app.history.clear() }
                    .buttonStyle(.accessoryBar)
                    .help("Clears the list. The files themselves aren’t changed.")
                    .padding(.vertical, 4)
            }
        }
        .task(id: entries) { await app.historyDetails.load(entries) }
    }

    private func row(_ entry: HistoryEntry) -> PanelRow {
        let isMissing = app.historyDetails.missing.contains(entry.path)
        let icon: PanelRow.Icon = if entry.isFolder { .symbol("folder") }
            else if isMissing { .symbol("questionmark") }
            else if let file = app.historyDetails.files[entry.path] { .image(file) }
            else { .symbol("photo") }
        let folder = (entry.path as NSString).deletingLastPathComponent
        return PanelRow(icon: icon, title: entry.name, detail: folder == "/" ? "/" : (folder as NSString).lastPathComponent,
                        path: entry.path, isMissing: isMissing)
    }
}
