import AppKit

// MARK: - 主菜单
//
// 菜单项全部指向 AppDelegate 上的 @objc 动作（见 AppCommands.swift）。
// 剪切 / 拷贝 / 粘贴 / 全选走 smartXxx：按当前焦点自动分派给文本框或文件区 ——
// 直接绑 NSText.cut 的话，焦点不在文本框时菜单项会变灰，⌘X 等于没反应。

extension AppDelegate {
    func buildMainMenu() {
        let main = NSMenu()

        // 应用菜单
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于 FinderX", action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 FinderX", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他",
                                         action: #selector(NSApplication.hideOtherApplications(_:)),
                                         keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "显示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 FinderX", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // 文件
        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        fileItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "新建标签页", action: #selector(newTab), keyEquivalent: "t").target = self
        fileMenu.addItem(withTitle: "新建窗口", action: #selector(newWindow), keyEquivalent: "n").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "新建文件夹", action: #selector(newFolder), keyEquivalent: "N").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "重命名…", action: #selector(renameSelectedFile), keyEquivalent: "r").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "打开", action: #selector(openSelection), keyEquivalent: "o").target = self
        fileMenu.addItem(withTitle: "用默认应用打开", action: #selector(openSelectionDefault), keyEquivalent: "").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "清除最近使用记录…", action: #selector(clearRecentUsage), keyEquivalent: "").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "收藏当前文件夹", action: #selector(toggleFavoriteCurrent), keyEquivalent: "d").target = self
        fileMenu.addItem(withTitle: "重命名当前收藏…", action: #selector(renameCurrentFavorite), keyEquivalent: "D").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "关闭标签页", action: #selector(closeTab), keyEquivalent: "w").target = self

        // 编辑
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editItem.submenu = editMenu
        // 撤销：焦点在文本框里时走文本撤销，否则撤销上一步文件操作（见 AppCommands.smartUndo）
        editMenu.addItem(withTitle: "撤销", action: #selector(smartUndo), keyEquivalent: "z").target = self
        editMenu.addItem(withTitle: "重做", action: NSSelectorFromString("redo:"), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        // 焦点在文本框时走文本，在文件区时走文件
        editMenu.addItem(withTitle: "剪切", action: #selector(smartCut), keyEquivalent: "x").target = self
        editMenu.addItem(withTitle: "拷贝", action: #selector(smartCopy), keyEquivalent: "c").target = self
        editMenu.addItem(withTitle: "粘贴", action: #selector(smartPaste), keyEquivalent: "v").target = self
        editMenu.addItem(withTitle: "全选", action: #selector(smartSelectAll), keyEquivalent: "a").target = self
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "拷贝路径", action: #selector(copyPath), keyEquivalent: "C").target = self
        editMenu.addItem(withTitle: "拷贝文件名", action: #selector(copyName), keyEquivalent: "").target = self

        // 显示
        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let viewMenu = NSMenu(title: "显示")
        viewItem.submenu = viewMenu
        viewMenu.addItem(withTitle: "以图标显示", action: #selector(viewIcons), keyEquivalent: "1").target = self
        viewMenu.addItem(withTitle: "以列表显示", action: #selector(viewList), keyEquivalent: "2").target = self
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "显示/隐藏右侧预览面板", action: #selector(togglePreview), keyEquivalent: "P").target = self
        viewMenu.addItem(withTitle: "显示/隐藏左侧导航栏", action: #selector(toggleSidebar), keyEquivalent: "S").target = self
        viewMenu.addItem(withTitle: "显示/隐藏隐藏文件", action: #selector(toggleHiddenFiles), keyEquivalent: "H").target = self
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "排序方式：名称", action: #selector(sortName), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "排序方式：修改日期", action: #selector(sortDate), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "排序方式：大小", action: #selector(sortSize), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "排序方式：种类", action: #selector(sortKind), keyEquivalent: "").target = self
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "前往文件夹…", action: #selector(goToFolder), keyEquivalent: "g").target = self
        viewMenu.addItem(withTitle: "上一级目录", action: #selector(goUp), keyEquivalent: "").target = self
        // 刷新用 F5（用户要求，照顾从 Windows 过来的习惯）。
        // 功能键的 key equivalent 是 0xF708（NSF5FunctionKey），且不带修饰键。
        let f5 = String(UnicodeScalar(0xF708)!)
        let refreshItem = NSMenuItem(title: "刷新", action: #selector(refresh), keyEquivalent: f5)
        refreshItem.keyEquivalentModifierMask = []
        refreshItem.target = self
        viewMenu.addItem(refreshItem)
        viewMenu.addItem(withTitle: "切换标签页", action: nil, keyEquivalent: "")

        // 窗口
        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "窗口")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu

        // 帮助
        let helpItem = NSMenuItem()
        main.addItem(helpItem)
        let helpMenu = NSMenu(title: "帮助")
        helpItem.submenu = helpMenu
        helpMenu.addItem(withTitle: "使用提示", action: #selector(showHelp), keyEquivalent: "?").target = self

        NSApp.mainMenu = main
    }
}
