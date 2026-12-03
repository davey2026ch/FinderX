import Foundation

/// 配置读写：`~/.FinderX/config.json`（一份扁平的 JSON 字典，纯文本）。
///
/// 之前所有开关都放 UserDefaults（`~/Library/Preferences/com.finderx.app.plist`）：
/// 一是卸载工具会把它当残留删掉，二是用户既看不到、也搬不走。
/// 现在统一成一份 JSON：重装还在，拷到另一台机器就能用，出问题也能直接看内容。
///
/// 写入是**合并 + 延迟**的：拖动预览栏会一秒改几十次宽度，
/// 每帧写盘既慢又伤盘；这里标脏后 0.4 秒合并写一次，退出时再强制 flush。
final class Prefs {
    static let shared = Prefs(fileURL: AppPaths.configFile)

    private let fileURL: URL
    private var values: [String: Any] = [:]
    private var saveWork: DispatchWorkItem?
    private var dirty = false

    init(fileURL: URL) {
        self.fileURL = fileURL
        let existed = FileManager.default.fileExists(atPath: fileURL.path)
        load()
        // 只有"应用自己的那份配置"才从老 UserDefaults 导入；
        // 自检用的临时文件、其它自定义路径都不该被真实配置污染。
        let isAppConfig = fileURL.standardizedFileURL.path == AppPaths.configFile.standardizedFileURL.path
        if !existed && isAppConfig { importLegacyDefaults() }
    }

    // MARK: - 读

    func bool(_ key: String, _ fallback: Bool = false) -> Bool {
        if let b = values[key] as? Bool { return b }
        if let n = values[key] as? NSNumber { return n.boolValue }
        return fallback
    }

    /// 区分"没设置过"和"设置成 false" —— 用这个判断，别用 bool(_:false)
    func hasKey(_ key: String) -> Bool { values[key] != nil }

    func double(_ key: String) -> Double? {
        if let d = values[key] as? Double { return d }
        if let n = values[key] as? NSNumber { return n.doubleValue }
        return nil
    }

    func string(_ key: String) -> String? { values[key] as? String }

    /// 存的是 JSON 对象/数组时，按 Codable 解回来
    func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let raw = values[key] else { return nil }
        var data: Data?
        if JSONSerialization.isValidJSONObject(raw) {
            data = try? JSONSerialization.data(withJSONObject: raw)
        } else if let s = raw as? String {
            data = Data(base64Encoded: s)      // 从老 UserDefaults 搬过来的 Data
        }
        guard let d = data else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    // MARK: - 写

    func set(_ value: Any?, forKey key: String) {
        if let v = value {
            values[key] = Self.jsonCompatible(v)
        } else {
            values.removeValue(forKey: key)
        }
        markDirty()
    }

    func encode<T: Encodable>(_ value: T?, forKey key: String) {
        guard let value = value, let data = try? JSONEncoder().encode(value) else {
            set(nil, forKey: key)
            return
        }
        if let obj = try? JSONSerialization.jsonObject(with: data), JSONSerialization.isValidJSONObject(obj) {
            set(obj, forKey: key)
        } else {
            set(data.base64EncodedString(), forKey: key)
        }
    }

    // MARK: - 落盘

    private func markDirty() {
        dirty = true
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    /// 立即写盘（退出前调用一次，避免最后几个改动还挂在延迟里）
    func flush() {
        saveWork?.cancel()
        saveWork = nil
        guard dirty else { return }
        dirty = false
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard JSONSerialization.isValidJSONObject(values),
              let data = try? JSONSerialization.data(withJSONObject: values,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return }
        values = dict
    }

    // MARK: - 从老版本（UserDefaults）搬一次

    private func importLegacyDefaults() {
        let domain = Bundle.main.bundleIdentifier ?? "com.finderx.app"
        if let old = UserDefaults.standard.persistentDomain(forName: domain) {
            for (k, v) in old {
                guard values[k] == nil else { continue }
                // 系统往应用域里塞的键（AVDesktop…、NSWindow…、ApplePersistence…）不是我们的配置，
                // 搬过来只会让人以为它们是可改的设置
                guard !Self.isSystemKey(k) else { continue }
                if let converted = Self.jsonCompatible(v) { values[k] = converted }
            }
        }
        values["_migratedFromUserDefaults"] = true
        dirty = true
        flush()
    }

    private static func isSystemKey(_ key: String) -> Bool {
        let prefixes = ["AV", "NS", "Apple", "com.apple", "MS", "WebKit", "Xcode"]
        return prefixes.contains { key.hasPrefix($0) }
    }

    /// JSON 只认字符串/数字/布尔/数组/字典；Data 尽量解成 JSON，否则存 base64
    private static func jsonCompatible(_ v: Any) -> Any? {
        switch v {
        case let b as Bool: return b
        case let s as String: return s
        case let n as NSNumber: return n
        case let d as Data:
            if let obj = try? JSONSerialization.jsonObject(with: d), JSONSerialization.isValidJSONObject(obj) {
                return obj
            }
            return d.base64EncodedString()
        case let a as [Any]: return a
        case let d as [String: Any]: return d
        default: return nil
        }
    }
}
