import Foundation

/// 「应用程序」这个位置的实际内容。
///
/// 访达的「应用程序」里不只有 `/Applications`：系统自带的那批 App
/// （备忘录、系统设置、日历、计算器……）都在 `/System/Applications`，
/// 访达把它们合成一个列表显示。我们原来只读 `/Applications`，
/// 于是列表里只有 30 个用户自己装的 App，用户对比时觉得"少了一大半"。
///
/// 这里按访达的规则合并。仅在顶层 `/Applications` 生效 ——
/// 进到子目录就只看真实内容。
enum ApplicationsView {
    static let local = URL(fileURLWithPath: "/Applications")
    static let system = URL(fileURLWithPath: "/System/Applications")

    /// 这个目录是不是"应用程序"这个特殊位置
    static func applies(to directory: URL) -> Bool {
        directory.standardizedFileURL.path == local.path
    }

    /// 合并两份列表，同名项只留一个：
    /// - 同名且都是文件夹（`Utilities` / `实用工具`）：留系统那份。
    ///   `/Applications/Utilities` 是个空壳，系统那份才有 18 个实用工具。
    /// - 同名都是 App：留本地那份（自己装的优先，后续操作也指向本地路径）。
    static func merge(local localItems: [FileItem], system systemItems: [FileItem]) -> [FileItem] {
        var byName: [String: FileItem] = [:]
        for item in systemItems { byName[item.name.lowercased()] = item }

        var merged: [FileItem] = []
        merged.reserveCapacity(localItems.count + systemItems.count)
        for item in localItems {
            let key = item.name.lowercased()
            if let sys = byName.removeValue(forKey: key), item.isFolderLike, sys.isFolderLike {
                merged.append(sys)          // 空的 Utilities 换成系统的
                continue
            }
            merged.append(item)
        }
        // 系统独有的一项补在后面（顺序无所谓，界面会统一排序）
        merged.append(contentsOf: byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        return merged
    }
}
