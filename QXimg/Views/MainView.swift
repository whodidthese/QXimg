import SwiftUI
import UniformTypeIdentifiers

/// 主視窗的內容：畫布在上，縮圖列在下，側邊面板在左，編輯面板在右。網格蓋在畫布與縮圖列上面，畫布的大小與內容都不變。
struct MainView: View {
    @Environment(AppState.self) private var app
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var app = app
        HStack(spacing: 0) {
            if app.isPanelVisible { SidePanel() }
            VStack(spacing: 0) {
                CanvasArea()
                if app.isFilmstripVisible {
                    Divider()
                    FilmstripView(app: app, revision: app.listRevision, index: app.index)
                        .frame(height: FilmstripView.height)
                        .background(.bar)
                }
            }
            .accessibilityHidden(app.isGridVisible)
            .overlay { if app.isGridVisible { GridArea() } }
            if app.isEditPanelVisible { EditPanel() }
        }
        .frame(minWidth: Layout.minContentWidth(side: app.isPanelVisible, edit: app.isEditPanelVisible), maxWidth: .infinity,
               minHeight: Layout.minContentSize.height, maxHeight: .infinity)
        // 整個內容區都要能接受拖放，不只有文字的部分。
        .contentShape(Rectangle())
        .overlay {
            if dropTargeted, !app.isDraggingOut {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        // 不用 .dropDestination(for: URL.self)：一次拖多個檔案時，它交出來的順序每次都不一樣。
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            // 自己拖出去的圖又放回視窗裡，不是要重新開檔。
            guard !providers.isEmpty, !app.isDraggingOut else { return false }
            Task { app.open(urls: await fileURLs(from: providers)) }
            return true
        }
        .background(WindowAccessor { window in
            app.windowController.attach(window)
        })
        .navigationTitle(Text(verbatim: app.title))
        .navigationSubtitle(Text(verbatim: app.subtitle))
        .toolbar { MainToolbar(app: app) }
        .windowToolbarFullScreenVisibility(.onHover)
        .sheet(item: $app.renameDraft) { _ in RenameSheet().environment(app) }
    }
}

/// 依拖進來的順序取出檔案路徑，讀不出來的略過。
@MainActor
func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
    var urls: [URL] = []
    for provider in providers {
        let url: URL? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
        if let url { urls.append(url) }
    }
    return urls
}

private struct MainToolbar: ToolbarContent {
    let app: AppState

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Toggle(isOn: Binding(get: { app.isPanelVisible }, set: { _ in app.perform(.togglePanel) })) {
                Label("Side Panel", systemImage: "sidebar.left")
            }
            .help("Show or hide the side panel (⌘2, ⌘3, ⌘4)")
        }
        ToolbarItemGroup(placement: .navigation) {
            button("Previous Image", "chevron.left", help: "Previous Image (←)", .previous)
                .disabled(app.index == nil || (app.index == 0 && !app.isGridVisible))
            button("Next Image", "chevron.right", help: "Next Image (→)", .next)
                .disabled(app.index == nil || (app.index == app.items.count - 1 && !app.isGridVisible))
        }
        ToolbarItem(placement: .primaryAction) {
            Button { app.perform(.addToWorkspace) } label: {
                if app.isInWorkspace {
                    Label("In the Workspace", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                } else {
                    Label("Add to Workspace", systemImage: "tray.and.arrow.down")
                }
            }
            .help(app.isInWorkspace ? "This image is in the workspace" : "Add a copy to the workspace (⌘D)")
            .disabled(app.selectedItems.isEmpty)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
                Group {
                    button("Zoom to Fit", "arrow.up.left.and.arrow.down.right", help: "Zoom to Fit (0)", .fit)
                    button("Actual Size", "1.magnifyingglass", help: "Actual Size (1)", .actualSize)
                }
                .disabled(app.isGridVisible)
                button("Zoom Out", "minus.magnifyingglass", help: "Zoom Out (-)", .zoomOut)
                button("Zoom In", "plus.magnifyingglass", help: "Zoom In (=)", .zoomIn)
            }
            .disabled(app.displayed == nil && !app.isGridVisible)
        }
        ToolbarItem(placement: .primaryAction) {
            Text(verbatim: app.scaleText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                // 寬度固定，縮放時旁邊的按鈕才不會跟著移動。
                .frame(width: 48)
                .help("Current zoom level")
                .accessibilityLabel("Current zoom level")
                .accessibilityValue(app.scaleText)
                .accessibilityHidden(app.scaleText.isEmpty)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: Binding(get: { app.isGridVisible }, set: { _ in app.perform(.toggleGrid) })) {
                Label("Grid", systemImage: "square.grid.2x2")
            }
            .help("Switch between the grid and a single image (G)")
            .disabled(app.items.isEmpty && !app.isGridVisible)
            Toggle(isOn: Binding(get: { app.isFilmstripEnabled }, set: { _ in app.perform(.toggleFilmstrip) })) {
                Label("Filmstrip", systemImage: "rectangle.bottomthird.inset.filled")
            }
            .help("Show or hide the filmstrip (⌥⌘T)")
            button("Image Info", "info.circle", help: "Image Info (⌘I)", .toggleInfo)
                .disabled(app.current == nil || app.isGridVisible)
        }
        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: Binding(get: { app.isEditPanelVisible }, set: { _ in app.perform(.toggleEditPanel) })) {
                Label("Edit Panel", systemImage: "slider.horizontal.3")
            }
            .help("Show or hide the edit panel (⌘1)")
        }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, help: LocalizedStringKey,
                        _ command: AppCommand) -> some View {
        Button { app.perform(command) } label: { Label(title, systemImage: symbol) }
            .help(help)
    }
}

/// 畫布與浮在上面的東西。
private struct CanvasArea: View {
    @Environment(AppState.self) private var app

    var body: some View {
        CanvasRepresentable(app: app, isFullScreen: app.isFullScreen)
            .overlay {
                if let failure = app.failure {
                    FailureView(failure: failure)
                } else if let kind = app.emptyKind {
                    EmptyStateView(kind: kind)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if !app.isGridVisible { ForEach(app.toasts) { ToastView(toast: $0) } }
                    if let animation = app.animation, animation.frameCount > 1 { AnimationBar(animation: animation) }
                }
                .padding(16)
                .animation(.easeOut(duration: 0.2), value: app.toasts)
            }
            .overlay(alignment: .topTrailing) {
                if app.isLoadingSlowly || app.isExportingSlowly { ProgressBadge(isExporting: !app.isLoadingSlowly) }
            }
            // 固定在畫布右上角，也就是工具列「資訊」按鈕的下方。視窗很窄、按鈕被收進溢出選單時，⌘I 仍然有地方可以出現。
            .overlay(alignment: .topTrailing) {
                Color.clear
                    .frame(width: 1, height: 1)
                    .padding(.trailing, 28)
                    .popover(isPresented: Binding(get: { app.isInfoVisible }, set: { app.setInfoVisible($0) }), arrowEdge: .bottom) {
                        InfoView().environment(app)
                    }
            }
    }
}

/// 右上角的進度指示。
private struct ProgressBadge: View {
    let isExporting: Bool

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .padding(8)
            .background(.regularMaterial, in: Circle())
            .padding(12)
            .accessibilityLabel(isExporting ? "Exporting" : "Loading")
    }
}

/// 蓋在單張畫面上的網格。
private struct GridArea: View {
    @Environment(AppState.self) private var app

    var body: some View {
        GridView(app: app, revision: app.listRevision, index: app.index, selection: app.gridSelection, size: app.gridSize)
            .background(app.isFullScreen ? Color.black : Color(nsColor: .windowBackgroundColor))
            .overlay { if let kind = app.emptyKind { EmptyStateView(kind: kind) } }
            .overlay(alignment: .topTrailing) { if app.isExportingSlowly { ProgressBadge(isExporting: true) } }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) { ForEach(app.toasts) { ToastView(toast: $0) } }
                    .padding(16)
                    .animation(.easeOut(duration: 0.2), value: app.toasts)
            }
    }
}

/// 置中的圖示加兩行文字，用在沒有圖片可以顯示的時候。
private struct Placeholder: View {
    let systemImage: String
    let title: Text
    let detail: Text

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            title
                .font(.title2)
            detail
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}

private struct EmptyStateView: View {
    let kind: AppState.EmptyKind

    var body: some View {
        switch kind {
        case .nothingOpened:
            Placeholder(systemImage: "photo.on.rectangle.angled", title: Text("Drop images or a folder here"),
                        detail: Text("Or press ⌘O to open"))
        case .noImages(let folder):
            Placeholder(systemImage: "folder", title: Text("No images in this folder"), detail: Text(verbatim: folder))
        case .unreadable(let folder):
            Placeholder(systemImage: "lock", title: Text("Can’t read this folder"), detail: Text(verbatim: folder))
        }
    }
}

private struct FailureView: View {
    let failure: AppState.Failure

    var body: some View {
        Placeholder(systemImage: "photo.badge.exclamationmark", title: Text("This file can’t be displayed"),
                    detail: Text(verbatim: failure.item.name + "\n" + failure.error.message))
    }
}

/// 播放／暫停與「目前格 / 總格數」。
private struct AnimationBar: View {
    @Environment(AppState.self) private var app
    let animation: AnimationPlayer

    var body: some View {
        HStack(spacing: 8) {
            Button { app.perform(.togglePlayback) } label: {
                Image(systemName: animation.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Play or pause (Space)")
            .accessibilityLabel(animation.isPlaying ? "Pause" : "Play")
            // 以最寬的內容撐開，播放時寬度不變。
            Text(verbatim: "\(animation.frameCount) / \(animation.frameCount)")
                .hidden()
                .overlay(alignment: .trailing) {
                    Text(verbatim: "\(animation.frame + 1) / \(animation.frameCount)").fixedSize()
                }
                .font(.callout.monospacedDigit())
                .accessibilityLabel("Frame \(animation.frame + 1) of \(animation.frameCount)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 4)
        .capsulePanel()
    }
}

private struct ToastView: View {
    @Environment(AppState.self) private var app
    let toast: Toast

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Color.orange : Color.green)
            Text(verbatim: toast.message)
                .font(.callout)
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            if toast.offersUndo {
                Button("Undo") {
                    // 正在輸入文字時，還原的也是訊息說的那件事。剛打的字算新的一步時，這則訊息已經過時。
                    app.endTextInput()
                    if app.toasts.contains(toast) { app.perform(.undo) }
                }
                    .buttonStyle(.link)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .capsulePanel()
        .transition(.opacity)
    }
}

private extension View {
    func capsulePanel() -> some View {
        background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
    }
}
