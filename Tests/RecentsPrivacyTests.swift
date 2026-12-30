import AppKit
import Darwin

// MARK: - 最近使用记录的防护与清理

extension SelfTests {
    /// testRecentsPrivacy
    func testRecentsPrivacy() {
        print("\n=== 最近使用记录防护 ===")

        // 1. 打开配置：按开关决定要不要加入“最近项目”
        check("防护开启时打开配置关闭 addsToRecentItems",
              RecentsPrivacy.openConfiguration(suppress: true).addsToRecentItems == false)
        check("防护关闭时打开配置保留 addsToRecentItems",
              RecentsPrivacy.openConfiguration(suppress: false).addsToRecentItems == true)

        // 2. 开关默认开启，写入配置后能读回
        let key = RecentsPrivacy.suppressKey
        let hadKey = Prefs.shared.hasKey(key)
        let oldValue = Prefs.shared.bool(key, true)
        Prefs.shared.set(false, forKey: key)
        check("关闭开关后 suppressOnOpen=false", RecentsPrivacy.suppressOnOpen == false)
        Prefs.shared.set(true, forKey: key)
        check("开启开关后 suppressOnOpen=true", RecentsPrivacy.suppressOnOpen == true)
        if hadKey { Prefs.shared.set(oldValue, forKey: key) } else { Prefs.shared.set(nil, forKey: key) }
        check("恢复默认后 suppressOnOpen=true", RecentsPrivacy.suppressOnOpen == true)

        // 3. mdfind 输出筛选：只留存在且是普通文件的路径
        let dir = tmp.appendingPathComponent("RecentsPrivacyTest", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("f.txt")
        try? "hello".write(to: file, atomically: true, encoding: .utf8)
        let raw = "\(file.path)\n\(dir.path)\n/no/such/file-\(UUID().uuidString)\n\n"
        let picked = RecentsPrivacy.candidateFileURLs(fromMdfindOutput: raw)
        check("mdfind 输出只保留普通文件", picked.count == 1 && picked[0].path == file.path,
              "\(picked.map { $0.path })")

        // 4. 痕迹识别与清除：写一个“最后使用”属性 → 认得出；清除后残留属性都删干净
        let ps = RecentsPrivacy.lastUsedXattr
        let ov = RecentsPrivacy.overrideXattr
        let data = Data([1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0])
        let setOnFile = data.withUnsafeBytes { buf in
            setxattr(file.path, ps, buf.baseAddress, data.count, 0, 0)
        }
        check("写入测试用最后使用属性", setOnFile == 0)
        check("hasTrace 认得出被留痕的文件", RecentsPrivacy.hasTrace(file.path))
        _ = RecentsPrivacy.clearLastUsedSync(path: file.path)
        check("清除后最后使用属性已移除", getxattr(file.path, ps, nil, 0, 0, 0) < 0)
        check("清除后覆盖属性已移除", getxattr(file.path, ov, nil, 0, 0, 0) < 0)

        // 5. 批量接口：目录 / 不存在的路径会被跳过，不崩溃
        let batch = RecentsPrivacy.clearLastUsed(for: [file, dir, URL(fileURLWithPath: "/no/such/file")])
        check("批量清除跳过目录与不存在的路径", batch.cleared + batch.failed <= 1, "\(batch)")

        // 6. 系统最近项目列表清理：只删指定的最近列表，收藏夹不动
        let fakeBase = tmp.appendingPathComponent("fakeSFL", isDirectory: true)
        let appDir = fakeBase.appendingPathComponent("com.apple.LSSharedFileList.ApplicationRecentDocuments",
                                                      isDirectory: true)
        try? fm.createDirectory(at: appDir, withIntermediateDirectories: true)
        let recentDoc = "com.apple.LSSharedFileList.RecentDocuments.sfl4"
        let recentApp = "com.apple.LSSharedFileList.RecentApplications.sfl4"
        let favorite = "com.apple.LSSharedFileList.FavoriteItems.sfl4"
        for n in [recentDoc, recentApp, favorite] {
            try? Data("x".utf8).write(to: fakeBase.appendingPathComponent(n))
        }
        try? Data("x".utf8).write(to: appDir.appendingPathComponent("app1.sfl4"))
        try? Data("x".utf8).write(to: appDir.appendingPathComponent("app2.sfl4"))
        let removed = RecentsPrivacy.clearSystemRecentLists(baseDir: fakeBase)
        check("清掉 4 个最近列表文件", removed == 4, "removed=\(removed)")
        check("最近文稿列表已删", !fm.fileExists(atPath: fakeBase.appendingPathComponent(recentDoc).path))
        check("最近应用列表已删", !fm.fileExists(atPath: fakeBase.appendingPathComponent(recentApp).path))
        check("收藏夹列表保留", fm.fileExists(atPath: fakeBase.appendingPathComponent(favorite).path))
        let leftApps = (try? fm.contentsOfDirectory(atPath: appDir.path)) ?? []
        check("应用最近文稿目录已清空", leftApps.isEmpty, "\(leftApps)")
    }
}
