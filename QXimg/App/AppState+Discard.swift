import AppKit

/// 等使用者回答「要不要放棄標記」的操作。
struct PendingLeave {
    /// 按「放棄」之後照原本的樣子做完。
    let proceed: @MainActor () -> Void
    let cancel: @MainActor () -> Void
}

// 離開這張圖之前的詢問。會丟掉標記的入口都先經過 `confirmLeaving`，按「放棄」之前不可以有任何副作用。
extension AppState {
    /// 目前的標記和上次匯出、另存或拷貝時不同，離開就會不見。
    ///
    /// 正在切換到下一張時，畫面上的標記已經決定要丟了，不算。
    var hasUnsavedMarkups: Bool {
        guard let edit, let displayed, displayed.item.path == current?.path else { return false }
        return edit.markups.needsSaving(since: savedMarkups)
    }

    /// 先完成輸入、取消拖曳，再看要不要問。不必問就直接做。
    ///
    /// 已經在問的時候又來一個（例如從 Finder 再開一個檔案），取代原本要做的事，不會有第二個對話框。
    /// - Parameter leaves: 這次的操作會不會離開這張圖。
    func confirmLeaving(if leaves: Bool = true, then proceed: @escaping @MainActor () -> Void, otherwise cancel: @escaping @MainActor () -> Void = {}) {
        guard leaves else { return proceed() }
        let new = PendingLeave(proceed: proceed, cancel: cancel)
        if let old = pendingLeave {
            pendingLeave = new
            return old.cancel()
        }
        endTextInput()
        cancelEditDrag()
        guard hasUnsavedMarkups else { return proceed() }
        pendingLeave = new
        askAboutMarkups()
    }

    private func askAboutMarkups() {
        guard pendingLeave != nil else { return }
        // 改名、另存的對話框開著的時候標記可能輸出過了，圖片也可能不在了。
        guard hasUnsavedMarkups, let window = windowController.window else { return answerLeaving(true) }
        bringToFront(window)
        guard window.attachedSheet == nil else {
            // 等現在的對話框關掉再問，不疊在上面。
            leaveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.leaveObserver.map(NotificationCenter.default.removeObserver)
                    self.leaveObserver = nil
                    // 對話框的收尾做完再問。
                    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self.askAboutMarkups() } }
                }
            }
            return
        }
        askToDiscard(window) { [weak self] in self?.answerLeaving($0) }
    }

    private func answerLeaving(_ discards: Bool) {
        guard let leave = pendingLeave else { return }
        pendingLeave = nil
        if discards { leave.proceed() } else { leave.cancel() }
    }

    /// 匯出、另存或拷貝成功。`number` 是那時候的 `editNumber`：期間換了圖就不算。
    func noteSaved(_ markups: [Markup]?, number: Int) {
        if number == editNumber, let markups { savedMarkups = markups }
    }

    /// 主視窗可不可以關。要問的時候先不關，按「放棄」才關。
    func shouldCloseWindow() -> Bool {
        endTextInput()
        guard hasUnsavedMarkups || pendingLeave != nil else { return true }
        confirmLeaving { [self] in
            // 關掉之後會接著結束 App，不要再問一次。
            savedMarkups = edit?.markups
            windowController.window?.close()
        }
        return false
    }
}

/// 「要放棄這張圖的標記嗎？」對話框。
@MainActor
enum DiscardAlert {
    static func make() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: "Discard the markup on this image?")
        alert.informativeText = String(localized: "The markup hasn’t been exported or copied. You can’t get it back after discarding it.")
        // 第一個按鈕是預設的。要自己指定 Return：按鈕叫「Cancel」時系統只給它 Esc。
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\r"
        alert.addButton(withTitle: String(localized: "Discard")).hasDestructiveAction = true
        return alert
    }

    /// Return 與 Esc 都是取消。一個按鈕只能有一個按鍵，所以自己判斷。
    static func isCancel(_ event: NSEvent) -> Bool {
        [KeyShortcuts.Key.escape, KeyShortcuts.Key.return, KeyShortcuts.Key.keypadEnter].contains(event.keyCode)
            && event.modifierFlags.isDisjoint(with: [.command, .option, .control])
    }

    /// 顯示在視窗上。對話框完全關掉之後才回答：還有 sheet 時系統不讓 App 結束。
    static func ask(on window: NSWindow, _ answer: @escaping @MainActor (Bool) -> Void) {
        let alert = make()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak alert] event in
            let isHandled = MainActor.assumeIsolated {
                guard let alert, event.window === alert.window, isCancel(event) else { return false }
                if !event.isARepeat { alert.buttons.first?.performClick(nil) }
                return true
            }
            return isHandled ? nil : event
        }
        alert.beginSheetModal(for: window) { response in
            monitor.map(NSEvent.removeMonitor)
            alert.window.orderOut(nil)
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { answer(response == .alertSecondButtonReturn) } }
        }
    }
}
