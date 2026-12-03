import Foundation

/// 生成「不和已有文件撞名」的目标路径。
///
/// 以前这段逻辑在新建文件夹 / 重命名副本 / 粘贴 / 拖拽四处各写了一遍，
/// 拼出来的名字还不完全一致（有的变成 `a.txt 副本`，有的变成 `a 副本.txt`）。
/// 现在统一走这里，规则与访达一致：
///
/// - 同名时往后加序号：`a.txt` → `a 2.txt` → `a 3.txt`
/// - 副本：`a.txt` → `a 副本.txt` → `a 副本 2.txt`
/// - 没有扩展名的目录：`新建文件夹` → `新建文件夹 2`
enum FileNaming {
    /// 把一个文件名拆成「主干 + 扩展名」（扩展名不带点；没有扩展名时为空串）
    static func split(_ name: String) -> (base: String, ext: String) {
        let url = URL(fileURLWithPath: name)
        let ext = url.pathExtension
        guard !ext.isEmpty else { return (name, "") }
        let base = (name as NSString).deletingPathExtension
        // 像 `.hidden` 这种以点开头的名字，整个都是文件名，不算扩展名
        return base.isEmpty ? (name, "") : (base, ext)
    }

    /// 在 `dir` 里给 `base`（可带扩展名）找一个没被占用的路径。
    static func uniqueURL(in dir: URL, base: String, ext: String = "") -> URL {
        let fm = FileManager.default
        func compose(_ suffix: String) -> String {
            let tail = suffix.isEmpty ? "" : " \(suffix)"
            return ext.isEmpty ? "\(base)\(tail)" : "\(base)\(tail).\(ext)"
        }
        var url = dir.appendingPathComponent(compose(""))
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(compose("\(n)"))
            n += 1
        }
        return url
    }

    /// 在 `dir` 里给「和 source 同名」的文件找一个落点（粘贴 / 拖放都用这个）
    static func availableURL(for source: URL, in dir: URL) -> URL {
        let (base, ext) = split(source.lastPathComponent)
        return uniqueURL(in: dir, base: base, ext: ext)
    }

    /// 副本路径（与访达一致：`a.txt` → `a 副本.txt`）
    static func duplicateURL(for source: URL) -> URL {
        let (base, ext) = split(source.lastPathComponent)
        return uniqueURL(in: source.deletingLastPathComponent(), base: base + " 副本", ext: ext)
    }
}
