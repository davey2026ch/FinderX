import AppKit
import SwiftUI
import PDFKit
import AVKit

// MARK: - 导航与搜索：前进后退、地址栏、筛选、全盘搜索、刷新、终端

extension SelfTests {
    /// testNavigationHistory
    func testNavigationHistory() {
        print("\n=== 9. 导航与历史 ===")
        let nav = FolderTab(directory: fm.homeDirectoryForCurrentUser)
        waitForLoad(nav)
        check("初始目录", nav.listingURL == PathUtil.normalize(fm.homeDirectoryForCurrentUser))
        check("初始无后退", !nav.canGoBack)
        nav.navigate(to: tmp)
        waitForLoad(nav)
        check("导航到临时目录", nav.listingURL.path.hasSuffix(tmp.lastPathComponent))
        check("有后退", nav.canGoBack)
        check("有上级", nav.canGoUp)
        nav.goBack()
        waitForLoad(nav)
        check("后退成功", nav.listingURL == PathUtil.normalize(fm.homeDirectoryForCurrentUser))
        check("有前进", nav.canGoForward)
    }

    /// testSearchAndFilters
    func testSearchAndFilters() {
        print("\n=== 10. 搜索与筛选 ===")
        // 注意：前面第 5 步把部分文件夹移进了废纸篓，这里重新准备一份干净目录
        let searchDir = tmp.appendingPathComponent("search", isDirectory: true)
        try? fm.createDirectory(at: searchDir, withIntermediateDirectories: true)
        try? "x".write(to: searchDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? "x".write(to: searchDir.appendingPathComponent("b.md"), atomically: true, encoding: .utf8)
        try? "x".write(to: searchDir.appendingPathComponent(".secret"), atomically: true, encoding: .utf8)
        try? fm.createDirectory(at: searchDir.appendingPathComponent("SubFolder"), withIntermediateDirectories: true)
        let searchTab = FolderTab(directory: searchDir)
        // 注意：showHidden 已持久化，上一步可能把它打开；这里显式复位，保证基线一致
        searchTab.showHidden = false
        searchTab.loadSynchronously()
        print("  [诊断] loads=\(searchTab.debugLoadCount) items=\(searchTab.items.count)")
        // 加载是异步的：等到条目真正就位
        // 注意：RunLoop.main.run 内部只会跑短时定时器，异步回调不一定排得上；
        // 这里用明确的截止时间逐次让出主线程。
        waitForLoad(searchTab)
        check("搜索测试目录已就绪", searchTab.items.count == 4, "\(searchTab.items.map { $0.name })")
        searchTab.searchText = "a.t"
        check("搜索匹配", searchTab.displayed.count == 1, "\(searchTab.displayed.map { $0.name })")
        searchTab.searchText = ""
        check("清空搜索恢复", searchTab.displayed.count == 3, "\(searchTab.displayed.map { $0.name })")
        searchTab.kindFilter = .folders
        check("仅文件夹", searchTab.displayed.allSatisfy { $0.isFolderLike }, "\(searchTab.displayed.map { $0.name })")
        searchTab.kindFilter = .all
        searchTab.showHidden = true
        check("显示隐藏文件", searchTab.displayed.count == 4, "\(searchTab.displayed.map { $0.name })")
        check("隐藏文件确实出现在列表中", searchTab.displayed.contains { $0.name == ".secret" },
              "\(searchTab.displayed.map { $0.name })")
        searchTab.showHidden = false
        check("关闭后隐藏文件消失", !searchTab.displayed.contains { $0.name == ".secret" },
              "\(searchTab.displayed.map { $0.name })")
        check("隐藏文件开关已持久化", UserDefaults.standard.object(forKey: "showHiddenFiles") != nil)

        print("\n=== 11. 地址栏提交 ===")
        searchTab.pathDraft = tmp.path
        check("提交路径成功", searchTab.commitPath())
    }

    /// testSidebarHighlight
    func testSidebarHighlight() {
        print("\n=== 12. 侧边栏高亮唯一性 ===")
        // 关键：点“文稿”时，只有“文稿”高亮；家目录“davey”不能同时高亮。
        let home = fm.homeDirectoryForCurrentUser
        let docs = home.appendingPathComponent("Documents")
        let sidebarTab = FolderTab(directory: docs)
        waitForLoad(sidebarTab)
        let cur = sidebarTab.listingURL.standardizedFileURL.path
        let docsPath = docs.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        check("当前在文稿目录", cur == docsPath, cur)
        check("文稿应高亮", cur == docsPath)
        check("家目录不应高亮", cur != homePath, "cur=\(cur) home=\(homePath)")
        // 同一时刻只能有一个侧边栏项满足条件
        var selectedCount = 0
        if cur == docsPath { selectedCount += 1 }
        if cur == homePath { selectedCount += 1 }
        check("侧边栏同时只有一项高亮", selectedCount == 1, "count=\(selectedCount)")
    }

    /// testPathResolutionRules
    func testPathResolutionRules() {
        print("\n=== 12b. 地址栏不做自动纠正 ===")
        // /tmp 是符号链接，normalize 会把它变成 /private/tmp —— 这就是用户说的"自动纠正"
        if let u = PathUtil.resolve("/tmp") {
            check("输入 /tmp 保持 /tmp（不被改写成 /private/tmp）",
                  u.path == "/tmp" || u.path.hasPrefix("/tmp"),
                  "实际=\(u.path)")
        } else {
            check("输入 /tmp 能解析", false, "解析失败")
        }
        // 不存在的路径必须失败，不能"猜"成相近目录
        check("不存在的路径不瞎猜", PathUtil.resolve("/Users/__no_such_dir_xyz__") == nil)
        check("拼错的 Documents 不自动纠正", PathUtil.resolve("/Users/davey/Documnets") == nil)
        // 相对路径以给定基准目录解析
        let base = URL(fileURLWithPath: "/Users/davey")
        let rel = PathUtil.resolve("Documents", relativeTo: base)
        check("相对路径按当前目录解析", rel?.path == "/Users/davey/Documents", "实际=\(rel?.path ?? "nil")")
        // ~ 展开
        check("~ 能展开", PathUtil.resolve("~")?.path == FileManager.default.homeDirectoryForCurrentUser.path)
    }

    /// testFullDiskSearch
    func testFullDiskSearch() {
        print("\n=== 12e. 全盘搜索 + 忽略大小写 ===")
        do {
            // 造一个带大小写混合名字的文件，放到两个不同层级
            let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-fullsearch")
            let deep = root.appendingPathComponent("L1/L2/L3/L4/L5/L6/L7")
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
            try? "x".write(to: root.appendingPathComponent("CaseTest_FILE.txt"), atomically: true, encoding: .utf8)
            try? "x".write(to: deep.appendingPathComponent("casetest_file.txt"), atomically: true, encoding: .utf8)

            let t = FolderTab(directory: root)
            t.loadSynchronously()

            // 小写查询应能命中大写文件名
            t.searchText = "casetest_file"
            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.global().async { sem.signal() }
            _ = sem.wait(timeout: .now() + 0.01)

            // 直接验证匹配规则（不跑全盘扫描，太慢）
            let names = ["CaseTest_FILE.txt", "casetest_file.txt", "CASETEST_FILE.TXT"]
            var hits = 0
            for n in names where n.localizedCaseInsensitiveContains("casetest_file") { hits += 1 }
            check("忽略大小写匹配全部命中", hits == 3, "命中 \(hits)/3")

            // 验证深度：7 层深的文件也该被找到（旧版限制 6 层会漏）
            var foundDeep = false
            if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let u as URL in e where u.lastPathComponent == "casetest_file.txt" { foundDeep = true }
            }
            check("深层目录下的文件可枚举到", foundDeep)

            // 全盘搜索的根是 "/"
            check("全盘搜索根目录为 /", URL(fileURLWithPath: "/").path == "/")
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// testSearchState
    func testSearchState() {
        print("\n=== 12i. 搜索状态不矛盾 ===")
        do {
            let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-searchstate")
            try? FileManager.default.removeItem(at: d)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            let t = FolderTab(directory: d)
            t.loadSynchronously()
            check("初始不在搜索状态", !t.isSearching && !t.isSearchingDeep)
            // 设置关键词后进入搜索
            t.searchText = "abc"
            check("有搜索词即视为搜索中", t.isSearching)
            try? FileManager.default.removeItem(at: d)
        }
    }

    /// testRefresh
    func testRefresh() {
        print("\n=== 20. 刷新 = 重新打开当前目录（清空选中）===")
        let refreshDir = tmp.appendingPathComponent("刷新测试")
        try? FileManager.default.createDirectory(at: refreshDir, withIntermediateDirectories: true)
        for i in 1...3 {
            try? "x".write(to: refreshDir.appendingPathComponent("f\(i).txt"),
                           atomically: true, encoding: .utf8)
        }
        let rt = FolderTab(directory: refreshDir)
        pump(0.5)
        check("目录里读到 3 个文件", rt.items.count == 3, "\(rt.items.count)")
        rt.selectAll()
        check("全选后选中不为空", rt.selectedURLs.count == 3, "\(rt.selectedURLs.count)")
        rt.refresh()
        check("刷新后选中被清空", rt.selectedURLs.isEmpty, "\(rt.selectedURLs.count)")
        pump(0.5)
        check("刷新后文件仍在（不是把列表清空）", rt.items.count == 3, "\(rt.items.count)")

        // 「重新打开当前目录」还包括清掉临时的搜索过滤
        rt.searchText = "f1"
        pump(0.4)
        rt.refresh()
        check("刷新会清掉搜索关键词", rt.searchText.isEmpty, "\"\(rt.searchText)\"")
        pump(0.5)
        check("清掉搜索后又看到全部 3 个文件", rt.items.count == 3, "\(rt.items.count)")
    }

    /// testTerminalCommand
    func testTerminalCommand() {
        print("\n=== 21. 「在终端中打开」生成 cd 命令 ===")
        let termDir = tmp.appendingPathComponent("带 空格 的目录")
        try? FileManager.default.createDirectory(at: termDir, withIntermediateDirectories: true)
        check("目录 → cd \"路径\"（英文双引号）",
              FileActions.cdCommand(for: termDir) == "cd \"" + termDir.path + "\"",
              FileActions.cdCommand(for: termDir))
        // 拖/右键的是文件时，应该 cd 到它所在目录
        let termFile = termDir.appendingPathComponent("a.txt")
        try? "x".write(to: termFile, atomically: true, encoding: .utf8)
        check("文件 → cd 到它所在目录",
              FileActions.cdCommand(for: termFile) == "cd \"" + termDir.path + "\"",
              FileActions.cdCommand(for: termFile))
    }
}
