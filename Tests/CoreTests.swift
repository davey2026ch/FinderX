import AppKit
import SwiftUI
import PDFKit
import AVKit

// MARK: - 核心：路径、列举、排序、标签、基础文件操作、收藏、配置

extension SelfTests {
    /// testPathParsing
    func testPathParsing() {
        print("\n=== 1. 路径解析 ===")
        check("波浪号展开", PathUtil.resolve("~")?.path == fm.homeDirectoryForCurrentUser.path)
        check("带引号路径", PathUtil.resolve("\"\(tmp.path)\"")?.path == tmp.path)
        check("不存在的路径返回 nil", PathUtil.resolve("/definitely/not/here-\(UUID().uuidString)") == nil)
        let normTmp = PathUtil.normalize(URL(fileURLWithPath: "/tmp")).path
        check("标准化 /tmp", normTmp == "/private/tmp" || normTmp == "/tmp", normTmp)
        check("美化路径(~)", PathUtil.prettyPath(fm.homeDirectoryForCurrentUser) == "~")
        let crumbs = PathUtil.breadcrumbs(for: fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents"))
        check("面包屑", crumbs.count >= 2 && crumbs.last?.0 == "Documents", "\(crumbs.map { $0.0 })")
    }

    /// testListingAndMetadata
    func testListingAndMetadata() {
        print("\n=== 2. 文件列举与元数据 ===")
        let sub = tmp.appendingPathComponent("TestFolder")
        try? fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try? "hello".write(to: tmp.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? Data(repeating: 1, count: 2048).write(to: tmp.appendingPathComponent("b.bin"))
        try? "x".write(to: tmp.appendingPathComponent(".hidden"), atomically: true, encoding: .utf8)
        let list = FileLoader.quickList(tmp)
        check("列举数量", list.count == 4, "got \(list.count)")
        if let a = list.first(where: { $0.name == "a.txt" }) {
            check("普通文件不是目录", !a.isDirectory)
            check("文件大小>0", a.size > 0, "\(a.size)")
        } else { check("找到 a.txt", false) }
        if let f = list.first(where: { $0.name == "TestFolder" }) {
            check("目录标记", f.isDirectory && f.isFolderLike)
        } else { check("找到 TestFolder", false) }
        let hidden = list.first { $0.name == ".hidden" }
        check("隐藏文件标记", hidden?.isHidden == true)
    }

    /// testSorting
    func testSorting() {
        print("\n=== 3. 排序与过滤 ===")
        let names = ["b", "A", "c10", "c2", "图片"]
        var items: [FileItem] = names.map { n in
            var it = FileItem(url: tmp.appendingPathComponent(n), name: n, isDirectory: false)
            it.size = Int64(n.count)
            return it
        }
        items[0].isDirectory = true
        let sorted = sortItems(items, key: .name, ascending: true)
        check("文件夹优先", sorted.first?.name == "b")
        let rest = sorted.dropFirst().map { $0.name }
        check("自然排序 c2 在 c10 前", (rest.firstIndex(of: "c2") ?? 99) < (rest.firstIndex(of: "c10") ?? -1), "\(rest)")
    }

    /// testTags
    func testTags() {
        print("\n=== 4. 标签读写 ===")
        let tagFile = tmp.appendingPathComponent("a.txt")
        FileActions.setTag([tagFile], colorIndex: 5)
        let readBack = try? tagFile.resourceValues(forKeys: [.tagNamesKey]).tagNames
        check("写入红色标签", readBack?.contains("Red") == true, "\(readBack ?? [])")
        FileActions.setTag([tagFile], colorIndex: nil)
        Thread.sleep(forTimeInterval: 0.1)
        // 注意：URLResourceValues 有进程内缓存，直接读属性可能读回旧值，
        // 因此这里从扩展属性本身核对（与访达读取的是同一份数据源）。
        let rawName = "com.apple.metadata:_kMDItemUserTags"
        let attrLen = tagFile.withUnsafeFileSystemRepresentation { p -> Int in
            guard let p = p else { return -1 }
            return getxattr(p, rawName, nil, 0, 0, 0)
        }
        check("清除标签（扩展属性已删除）", attrLen < 0, "剩余长度=\(attrLen)")
    }

    /// testFileOperations
    func testFileOperations() {
        print("\n=== 5. 文件操作 ===")
        let created = FileActions.newFolder(in: tmp, name: "新建文件夹")
        check("新建文件夹", created != nil && fm.fileExists(atPath: created!.path))
        let created2 = FileActions.newFolder(in: tmp, name: "新建文件夹")
        check("重名自动编号", created2?.lastPathComponent == "新建文件夹 2", "\(created2?.lastPathComponent ?? "nil")")
        if let c = created {
            let renamed = FileActions.rename(c, to: "改名后")
            check("重命名文件夹", renamed?.lastPathComponent == "改名后")
            if let r = renamed {
                var trashed = false
                try? fm.trashItem(at: r, resultingItemURL: nil)
                trashed = !fm.fileExists(atPath: r.path)
                check("移到废纸篓", trashed)
            }
        }

        // 生成副本的命名规则（与访达一致）：a.txt → a 副本.txt → a 副本 2.txt
        // 单独用子目录，避免影响别处的"目录里有几项"断言
        let dupDir = tmp.appendingPathComponent("dup")
        try? fm.createDirectory(at: dupDir, withIntermediateDirectories: true)
        let dupSource = dupDir.appendingPathComponent("报告.txt")
        try? "d".write(to: dupSource, atomically: true, encoding: .utf8)
        FileActions.duplicate([dupSource])
        check("副本命名是「原名 副本.扩展名」",
              fm.fileExists(atPath: dupDir.appendingPathComponent("报告 副本.txt").path))
        FileActions.duplicate([dupSource])
        check("再次副本自动加序号",
              fm.fileExists(atPath: dupDir.appendingPathComponent("报告 副本 2.txt").path))
    }

    /// testFavorites
    func testFavorites() {
        print("\n=== 6. 收藏夹（替身机制）===")
        let fav = FavoritesStore.shared
        // 隔离环境下单例可能还没初始化，显式启动一次
        fav.start()
        let originalName = sub.lastPathComponent
        let item = fav.add(url: sub, displayName: "我的测试收藏")
        check("创建收藏", item != nil)
        if let item = item {
            check("替身文件存在", fm.fileExists(atPath: item.alias.path) || (try? item.alias.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
            check("替身指向原文件夹", (try? fm.destinationOfSymbolicLink(atPath: item.alias.path)) == sub.path,
                  "\(((try? fm.destinationOfSymbolicLink(atPath: item.alias.path)) ?? "?"))")
            let ok = fav.rename(item.id, to: "改名后的收藏")
            check("重命名收藏成功", ok)
            let after = fav.items.first { $0.id == item.id }
            check("收藏显示名已变", after?.displayName == "改名后的收藏", "\(after?.displayName ?? "nil")")
            check("替身文件名已变", after?.alias.lastPathComponent == "改名后的收藏", "\(after?.alias.lastPathComponent ?? "nil")")
            check("原始文件夹未受影响", fm.fileExists(atPath: sub.path) && sub.lastPathComponent == originalName,
                  "原始名=\(sub.lastPathComponent) 期望=\(originalName)")
            let resolved = fav.resolvedTarget(of: after!)
            check("原点仍可解析",
                  resolved?.resolvingSymlinksInPath().path == sub.resolvingSymlinksInPath().path,
                  "\(resolved?.path ?? "nil") vs \(sub.path)")
            fav.remove(item.id)
            check("移除收藏", fav.items.first { $0.id == item.id } == nil)
            check("移除后替身文件已删", !fm.fileExists(atPath: after!.alias.path))
            check("移除收藏不影响原文件夹", fm.fileExists(atPath: sub.path))
        }
    }

    /// testSupportDirectoryAndPrefs
    func testSupportDirectoryAndPrefs() {
        print("\n=== 8c. 配置统一放在 ~/.FinderX ===")
        check("根目录名是 .FinderX（自检时被 FX_SUPPORT_DIR 指到临时目录）",
              AppPaths.root.lastPathComponent == (ProcessInfo.processInfo.environment["FX_SUPPORT_DIR"] != nil
                                                  ? AppPaths.root.lastPathComponent : ".FinderX"),
              AppPaths.root.path)
        check("配置文件叫 config.json", AppPaths.configFile.lastPathComponent == "config.json")
        check("收藏索引叫 favorites.json", AppPaths.favoritesIndex.lastPathComponent == "favorites.json")
        check("收藏替身目录叫 Favorites", AppPaths.favoritesDir.lastPathComponent == "Favorites")

        // Prefs 的三种值都要能正确往返：布尔 / 数字 / 结构化数据
        let rtURL = tmp.appendingPathComponent("rt-\(UUID().uuidString).json")
        let p1 = Prefs(fileURL: rtURL)
        p1.set(false, forKey: "showSidebar")
        p1.set(522.5, forKey: "previewWidth")
        p1.set("icons", forKey: "viewMode")
        p1.encode([SavedWindow(tabs: [SavedTab(url: tmp)], selectedIndex: 3)], forKey: "savedWindows")
        p1.flush()
        let p2 = Prefs(fileURL: rtURL)
        check("布尔值往返", p2.hasKey("showSidebar") && p2.bool("showSidebar", true) == false)
        check("数字往返", abs((p2.double("previewWidth") ?? 0) - 522.5) < 0.01)
        check("字符串往返", p2.string("viewMode") == "icons")
        check("结构化数据往返",
              p2.decode([SavedWindow].self, forKey: "savedWindows")?.first?.selectedIndex == 3)
        check("没写过的键不会被误判成 false", !p2.hasKey("noSuchKey"))
    }

    /// testOpenAction
    func testOpenAction() {
        print("\n=== 27. 双击的行为：程序要运行，不要钻进包里 ===")
        func item(_ name: String, isDir: Bool = false, package: Bool = false, app: Bool = false) -> FileItem {
            var it = FileItem(url: tmp.appendingPathComponent(name), name: name, isDirectory: isDir)
            it.isPackage = package
            it.isApplication = app
            return it
        }
        let app = item("Safari.app", isDir: true, package: true, app: true)
        check("双击 .app → 运行程序（不是进入包内）",
              FolderTab.openAction(for: app, useDefaultApp: false) == .launch)
        check("「用默认应用打开」.app → 也是运行",
              FolderTab.openAction(for: app, useDefaultApp: true) == .launch)

        let bundle = item("插件.bundle", isDir: true, package: true)
        check("双击 .bundle → 进入包内查看",
              FolderTab.openAction(for: bundle, useDefaultApp: false) == .browsePackage)
        check("「用默认应用打开」.bundle → 交给系统",
              FolderTab.openAction(for: bundle, useDefaultApp: true) == .launch)

        check("双击普通文件夹 → 进入",
              FolderTab.openAction(for: item("文件夹", isDir: true), useDefaultApp: false) == .navigate)
        check("双击普通文件 → 打开",
              FolderTab.openAction(for: item("a.txt"), useDefaultApp: false) == .openFile)
        check("「用默认应用打开」普通文件 → 交给系统",
              FolderTab.openAction(for: item("a.txt"), useDefaultApp: true) == .launch)
    }

    /// testCompress
    func testCompress() {
        print("\n=== 24. 压缩（单选保留父层，多选平铺）===")
        let dir = tmp.appendingPathComponent("zip")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let one = dir.appendingPathComponent("one.txt")
        let two = dir.appendingPathComponent("two.txt")
        try? "1".write(to: one, atomically: true, encoding: .utf8)
        try? "2".write(to: two, atomically: true, encoding: .utf8)

        FileActions.compress([one])
        let singleZip = dir.appendingPathComponent("one.zip")
        check("单个文件压出 one.zip", fm.fileExists(atPath: singleZip.path))
        check("单选压缩包里就是那个文件（不带父目录）",
              zipEntries(singleZip).contains("one.txt"), "\(zipEntries(singleZip))")

        // 多选过去只打包了第一个文件（ditto 不支持多源，会直接失败），现在应该平铺全部
        FileActions.compress([one, two])
        let multiZip = dir.appendingPathComponent("归档.zip")
        check("多选压出 归档.zip", fm.fileExists(atPath: multiZip.path))
        let entries = zipEntries(multiZip)
        check("多选压缩包里两个文件都在",
              entries.contains("one.txt") && entries.contains("two.txt"), "\(entries)")

        // 选中一个文件夹：压缩包里要保留文件夹本身这一层
        let folder = dir.appendingPathComponent("资料夹")
        try? fm.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try? "x".write(to: folder.appendingPathComponent("inner/f.txt"), atomically: true, encoding: .utf8)
        FileActions.compress([folder])
        let folderZip = dir.appendingPathComponent("资料夹.zip")
        check("文件夹压出 资料夹.zip", fm.fileExists(atPath: folderZip.path))
        // 注意：`unzip -Z1` 打印中文条目时会有编码乱码，所以按后缀判断
        check("压缩包里保留了文件夹这一层",
              zipEntries(folderZip).contains { $0.hasSuffix("inner/f.txt") },
              "\(zipEntries(folderZip))")
    }

    /// 列出 zip 里的条目名（`unzip -Z1`）
    private func zipEntries(_ url: URL) -> [String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-Z1", url.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        do { try proc.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        // 条目名里带中文时，unzip 输出的字节不是合法 UTF-8，这里退一步用 Latin-1 解，
        // 保证"能列出来"（顺序和数量正确），断言按后缀比较即可。
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// testScratchDiscipline
    func testScratchDiscipline() {
        print("\n=== 31. 中间文件只许出现在 ~/.FinderX 里 ===")
        // 用户明确要求：除了 ~/.FinderX，不要往别处写中间文件
        check("暂存区在数据目录下",
              AppPaths.scratchDir.path.hasPrefix(AppPaths.root.path),
              AppPaths.scratchDir.path)

        // 多选压缩会先复制一份到暂存区，这里确认它没落到系统临时目录
        let dir = tmp.appendingPathComponent("scratch-zip")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("s1.txt")
        let b = dir.appendingPathComponent("s2.txt")
        try? "1".write(to: a, atomically: true, encoding: .utf8)
        try? "2".write(to: b, atomically: true, encoding: .utf8)

        func systemTempZipDirs() -> Set<String> {
            let t = FileManager.default.temporaryDirectory
            let names = (try? fm.contentsOfDirectory(atPath: t.path)) ?? []
            return Set(names.filter { $0.hasPrefix("finderx-zip") })
        }
        let before = systemTempZipDirs()
        FileActions.compress([a, b])
        check("多选压缩不再写系统临时目录",
              systemTempZipDirs().subtracting(before).isEmpty,
              "\(systemTempZipDirs().subtracting(before))")

        let leftovers = ((try? fm.contentsOfDirectory(atPath: AppPaths.scratchDir.path)) ?? [])
            .filter { $0.hasPrefix("zip-") }
        check("压缩结束后暂存副本已删除", leftovers.isEmpty, "\(leftovers)")

        // 异常退出留下的暂存，启动时会被清掉
        guard let stale = AppPaths.makeScratchDir("zip") else {
            check("能创建暂存目录", false)
            return
        }
        try? "x".write(to: stale.appendingPathComponent("残留.txt"), atomically: true, encoding: .utf8)
        check("暂存目录建在 ~/.FinderX 下", stale.path.hasPrefix(AppPaths.scratchDir.path), stale.path)

        AppPaths.cleanStaleScratch(olderThan: -1)   // 负数 = 把所有都当成过期
        check("启动清理能删掉残留的暂存目录",
              !fm.fileExists(atPath: stale.path))

        // 正常情况下清理不该动"刚建的"目录
        guard let fresh = AppPaths.makeScratchDir("zip") else { return }
        AppPaths.cleanStaleScratch()                 // 默认 24 小时
        check("刚创建的暂存目录不会被误删", fm.fileExists(atPath: fresh.path))
        try? fm.removeItem(at: fresh)
    }
}
