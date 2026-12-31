import AppKit

// MARK: - 菜单动作
//
// 都是"当前窗口 + 当前标签页"上的薄封装，具体行为落在 FolderTab / TabState / FileActions。

extension AppDelegate {
    // MARK: 关于 / 设置 / 帮助

    @objc func showAbout() {
        AboutWindowController.shared.show()
    }

    @objc func showHelp() {
        let alert = NSAlert()
        alert.messageText = "使用提示"
        alert.informativeText = """
        · 多标签页：⌘T 新建；按住某个标签往上或往下拖，它会脱离当前窗口变成一个独立窗口（跟着鼠标走，松手停住）；只有一个标签时也可以这样拖出第二个窗口。
        · 收藏夹：把任意文件夹拖到顶部收藏栏；或用鼠标点一下右上角⭐️按钮收藏当前文件夹。右键收藏可重命名（只改收藏名，不动原文件夹）。
        · 路径：点一下地址栏，粘贴路径后按回车直达；右键地址栏或按 ⌘C 复制当前路径。
        · 搜索：右上角搜索框可搜索当前文件夹内的文件、文件夹和应用程序。
        · 预览：选中文件后右侧显示内容；⌘P 可隐藏/显示预览。
        """
        alert.runModal()
    }

    @objc func openSettings() { AppState.shared.showSettings = true }

    // MARK: 最近使用记录

    /// 清除系统里的「最近使用」痕迹（只清记录，不删除任何文件）
    @objc func clearRecentUsage(_ sender: Any?) { presentClearRecents() }

    func presentClearRecents() {
        let alert = NSAlert()
        alert.messageText = "清除最近使用记录"
        alert.informativeText = """
        · 清除访达「最近使用」里所有文件的“上次打开时间”；
        · 清除苹果菜单 / 程序坞 / 打开与保存对话框里的「最近使用的项目」列表。

        只清除“使用记录”，不会删除、移动或修改任何文件；文件内容与修改日期不变。
        """
        alert.addButton(withTitle: "清除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let r = RecentsPrivacy.clearAll()
        let done = NSAlert()
        done.messageText = "已清除最近使用记录"
        var lines = ["已清除 \(r.filesCleared) 个文件的最近使用记录，清理系统列表文件 \(r.listFilesRemoved) 个。"]
        if r.filesFailed > 0 {
            lines.append("另有 \(r.filesFailed) 个文件因权限或索引限制未能清除。")
        }
        lines.append("如果访达正开着「最近使用」窗口，切到别的文件夹再回来即可看到刷新。")
        done.informativeText = lines.joined(separator: "\n\n")
        done.addButton(withTitle: "好")
        done.runModal()
    }

    /// 右键菜单：只清所选文件的最近使用痕迹
    func clearRecentUsageForSelection() {
        guard let tab = activeWC()?.state.selectedTab else { return }
        let urls = Array(tab.selectedURLs)
        guard !urls.isEmpty else { return }
        let r = RecentsPrivacy.clearLastUsed(for: urls)
        let alert = NSAlert()
        alert.messageText = "已清除最近使用痕迹"
        var text = "已清除 \(r.cleared) 项文件的最近使用记录，文件本身未改动。"
        if r.failed > 0 {
            text = "已清除 \(r.cleared) 项；另有 \(r.failed) 项未能清除（不是普通文件，或索引受限）。"
        }
        alert.informativeText = text
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: 新建 / 打开 / 关闭

    @objc func newTab() {
        _ = activeWC()?.state.addTab(at: AppState.shared.defaultDirectory())
    }

    @objc func newWindow() {
        _ = openWindow(paths: [AppState.shared.defaultDirectory()], selectedIndex: 0)
    }

    @objc func newFolder() { activeWC()?.newFolderAction() }

    /// 重命名选中的文件（⌘R）
    @objc func renameSelectedFile() {
        activeWC()?.state.selectedTab?.beginRenameSelected()
    }

    @objc func openSelection() { activeWC()?.openSelection(useDefaultApp: false) }
    @objc func openSelectionDefault() { activeWC()?.openSelection(useDefaultApp: true) }
    @objc func closeTab() { activeWC()?.state.closeSelectedTab() }

    // MARK: 收藏

    @objc func toggleFavoriteCurrent() {
        guard let dir = activeWC()?.state.selectedTab?.currentDirectory else { return }
        // 网络是虚拟位置，没有可替身的真实目录，不能收藏
        if NetworkView.applies(to: dir) { NSSound.beep(); return }
        let store = FavoritesStore.shared
        if let e = store.favorite(for: dir) {
            store.remove(e.id)
        } else {
            _ = store.add(url: dir)
        }
    }

    @objc func renameCurrentFavorite() {
        guard let dir = activeWC()?.state.selectedTab?.currentDirectory,
              let e = FavoritesStore.shared.favorite(for: dir) else {
            NSSound.beep()
            return
        }
        let alert = NSAlert()
        alert.messageText = "重命名收藏"
        alert.informativeText = "只会修改收藏名（替身文件名），原始文件夹「\(e.target.lastPathComponent)」的名称不会改变。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = e.displayName
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            _ = FavoritesStore.shared.rename(e.id, to: field.stringValue)
        }
    }

    // MARK: 撤销

    /// ⌘Z：文本框里撤销文字，文件区撤销上一步文件操作（重命名 / 移动 / 删除…）
    @objc func smartUndo(_ sender: Any?) {
        if isEditingTextInKeyWindow() {
            // 交给当前文本框自己的撤销栈
            NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: sender)
            return
        }
        if !UndoHistory.shared.undo() {
            NSSound.beep()
        }
    }

    // MARK: 剪切 / 拷贝 / 粘贴（文本 or 文件，自动判断）

    @objc func smartCut(_ sender: Any?) {
        if isEditingTextInKeyWindow() {
            NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: sender)
            return
        }
        guard let tab = activeWC()?.state.selectedTab, !tab.selectedURLs.isEmpty else {
            NSSound.beep(); return
        }
        if NetworkView.applies(to: tab.listingURL) { NSSound.beep(); return }
        FileActions.cutFileURLs(Array(tab.selectedURLs))
        // 刷新让图标变半透明，表示"待移动"
        tab.objectWillChange.send()
        let sel = tab.selectedURLs
        tab.selectedURLs = []
        DispatchQueue.main.async { tab.selectedURLs = sel }
    }

    @objc func smartCopy(_ sender: Any?) {
        if isEditingTextInKeyWindow() {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: sender)
            return
        }
        guard let tab = activeWC()?.state.selectedTab, !tab.selectedURLs.isEmpty else {
            NSSound.beep(); return
        }
        FileActions.copyFileURLs(Array(tab.selectedURLs))
    }

    @objc func smartSelectAll(_ sender: Any?) {
        if isEditingTextInKeyWindow() {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: sender)
            return
        }
        activeWC()?.state.selectedTab?.selectAll()
    }

    @objc func smartPaste(_ sender: Any?) {
        if isEditingTextInKeyWindow() {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender)
            return
        }
        guard let wc = activeWC(), let tab = wc.state.selectedTab else { return }
        // 剪切→移动，否则复制；内部会刷新目标目录和所有受影响的源目录
        wc.state.performPasteInteractive(into: tab.listingURL)
    }

    // MARK: 路径

    @objc func copyPath() { activeWC()?.copyPathAction() }
    @objc func copyName() { activeWC()?.copyNameAction() }

    // MARK: 显示 / 排序 / 导航

    @objc func viewIcons() { activeWC()?.state.selectedTab?.viewMode = .icons }
    @objc func viewList() { activeWC()?.state.selectedTab?.viewMode = .list }
    @objc func togglePreview() { activeWC()?.state.togglePreview() }
    @objc func toggleSidebar() { activeWC()?.state.toggleSidebar() }

    /// 显示 / 隐藏隐藏文件（. 开头的文件与系统隐藏项）
    /// 所有标签页保持一致，避免切换标签时行为不一致
    @objc func toggleHiddenFiles() {
        guard let state = activeWC()?.state else { return }
        let newValue = !(state.selectedTab?.showHidden ?? false)
        for t in state.tabs {
            t.showHidden = newValue
            t.reload(force: true)
        }
    }

    @objc func sortName() { activeWC()?.state.selectedTab?.sortKey = .name }
    @objc func sortDate() { activeWC()?.state.selectedTab?.sortKey = .dateModified }
    @objc func sortSize() { activeWC()?.state.selectedTab?.sortKey = .size }
    @objc func sortKind() { activeWC()?.state.selectedTab?.sortKey = .kind }
    @objc func goToFolder() { activeWC()?.beginEditingPath() }
    @objc func goUp() { activeWC()?.state.selectedTab?.goUp() }
    @objc func refresh() { activeWC()?.state.selectedTab?.refresh() }
}
