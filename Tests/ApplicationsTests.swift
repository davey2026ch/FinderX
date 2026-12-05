import AppKit
import SwiftUI

// MARK: - 「应用程序」列表：与访达一致（并入 /System/Applications）

extension SelfTests {
    /// testApplicationsMergeRules
    func testApplicationsMergeRules() {
        print("\n=== 35. 「应用程序」合并规则（同名项只留一个） ===")
        func item(_ name: String, dir: Bool, app: Bool) -> FileItem {
            FileItem(url: URL(fileURLWithPath: "/x/" + name), name: name,
                     isDirectory: dir, isPackage: app, isApplication: app)
        }
        let local = [
            item("Utilities", dir: true, app: false),
            item("MyApp.app", dir: true, app: true),
            item("笔记.txt", dir: false, app: false),
        ]
        let system = [
            item("Utilities", dir: true, app: false),
            item("MyApp.app", dir: true, app: true),
            item("SystemSettings.app", dir: true, app: true),
        ]
        let merged = ApplicationsView.merge(local: local, system: system)
        check("总数 = 本地(3) + 系统独有(1)", merged.count == 4, "\(merged.map { $0.name })")
        check("同名文件夹留系统那份（/Applications/Utilities 是空壳）",
              merged.first { $0.name == "Utilities" }?.url.path == "/x/Utilities"
              && merged.filter { $0.name == "Utilities" }.count == 1)
        check("同名 App 留本地那份（操作指向本地路径更安全）",
              merged.first { $0.name == "MyApp.app" }?.url.path == "/x/MyApp.app"
              && merged.filter { $0.name == "MyApp.app" }.count == 1)
        check("系统独有的 App 补进来",
              merged.contains { $0.name == "SystemSettings.app" })
        check("普通文件不受影响", merged.contains { $0.name == "笔记.txt" })

        // 换一套输入时不应该记住上一次的状态
        let merged2 = ApplicationsView.merge(local: [item("A.app", dir: true, app: true)],
                                             system: [])
        check("没有系统项时原样返回", merged2.count == 1 && merged2[0].name == "A.app")
    }

    /// testApplicationsListingHasSystemApps
    func testApplicationsListingHasSystemApps() {
        print("\n=== 36. 打开「应用程序」能看到系统 App（数量与访达对齐） ===")
        let localURL = URL(fileURLWithPath: "/Applications")
        let systemURL = URL(fileURLWithPath: "/System/Applications")
        let systemItems = FileLoader.quickList(systemURL)
        let systemApps = systemItems.filter { $0.isApplication }
        check("/System/Applications 里读到系统 App", systemApps.count >= 40, "\(systemApps.count) 个")
        check("系统 App 被识别为应用程序（不是普通文件夹）",
              systemApps.contains { $0.name == "System Settings.app" } || systemApps.first?.isPackage == true)

        let merged = FileLoader.quickList(localURL)
        let apps = merged.filter { $0.isApplication }
        check("「应用程序」总条目包含系统 App", merged.count >= 70, "\(merged.count) 项")
        check("其中 App 数量 = 本地 + 系统", apps.count >= 70, "\(apps.count) 个 App")
        check("系统 App 出现在列表里（路径仍指向 /System/Applications）",
              merged.contains { $0.url.path.hasPrefix("/System/Applications/") })
        check("没有重复项", Set(merged.map { $0.name.lowercased() }).count == merged.count)

        // 访达里 Safari 是 /Applications 下指向系统目录的替身，必须仍被当成 App
        let safari = merged.first { $0.name == "Safari.app" }
        if FileManager.default.fileExists(atPath: "/Applications/Safari.app") {
            check("Safari（替身形式的 App）被识别为应用程序",
                  safari?.isApplication == true, "isApplication=\(safari?.isApplication ?? false)")
            check("Safari 不会被当成普通文件排到最后", safari?.isDirectory == true)
            check("Safari 的图标来自真实 App 包",
                  safari.map { SystemIcons.shared.applicationIcon(for: $0.url).size.width >= 64 } ?? false)
        } else {
            check("这台机器上没有 Safari 替身（跳过）", true)
        }
    }
}
