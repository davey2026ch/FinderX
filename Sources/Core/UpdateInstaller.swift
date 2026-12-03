import AppKit
import Foundation

/// 下载并"就地"替换应用，然后重新打开。
///
/// 目标是**让用户感觉不到重装**：
/// 1. 下载 dmg 到临时目录 → 挂载 → 把里面的 FinderX.app 拷出来 → 卸载
/// 2. 起一个后台脚本，等当前进程退出后，把新版本覆盖到原来的位置（失败会回滚）
/// 3. 重新打开同一个路径（配置在 ~/.FinderX，不受影响）
enum UpdateInstaller {
    enum InstallError: LocalizedError {
        case noAppInDMG
        case notWritable(String)
        case command(String)

        var errorDescription: String? {
            switch self {
            case .noAppInDMG: return "下载包里没有 FinderX.app"
            case .notWritable(let p): return "没有权限替换 \(p)，请把应用拖到「应用程序」后重试"
            case .command(let m): return "更新失败：\(m)"
            }
        }
    }

    /// 下载 dmg
    static func download(_ release: AppRelease, completion: @escaping (Result<URL, Error>) -> Void) {
        guard let url = release.downloadURL else {
            completion(.failure(UpdateError.noRelease))
            return
        }
        UpdateChecker.session.downloadTask(with: url) { temp, response, error in
            let finish: (Result<URL, Error>) -> Void = { r in DispatchQueue.main.async { completion(r) } }
            if let error = error {
                finish(.failure(UpdateError.network(error.localizedDescription)))
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                finish(.failure(UpdateError.network("HTTP \(http.statusCode)")))
                return
            }
            guard let temp = temp else {
                finish(.failure(UpdateError.network("下载内容为空")))
                return
            }
            // 挪到带 .dmg 后缀的文件（hdiutil 不看后缀，但便于排查）。
            // 放 `~/.FinderX/cache/tmp`：更新包也是"中间文件"，不该落在系统临时目录。
            let base = AppPaths.makeScratchDir("update") ?? FileManager.default.temporaryDirectory
            let dest = base.appendingPathComponent("FinderX-\(release.version).dmg")
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: temp, to: dest)
                finish(.success(dest))
            } catch {
                finish(.failure(error))
            }
        }.resume()
    }

    /// 把 dmg 里的应用替换到当前安装位置，然后退出并重开
    static func installAndRelaunch(dmg: URL, completion: @escaping (Error?) -> Void) {
        let target = Bundle.main.bundlePath
        let parent = (target as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: parent) else {
            completion(InstallError.notWritable(parent))
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let work = AppPaths.makeScratchDir("update") ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let mount = work.appendingPathComponent("mnt").path
            do {
                try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-noverify",
                                             "-noautoopen", "-mountpoint", mount])
                defer { try? run("/usr/bin/hdiutil", ["detach", mount, "-force"]) }

                let appInDMG = mount + "/FinderX.app"
                guard FileManager.default.fileExists(atPath: appInDMG) else {
                    throw InstallError.noAppInDMG
                }

                // 先拷到可写目录（dmg 是只读卷，不能直接搬过去）
                let staging = work.appendingPathComponent("FinderX.app").path
                try? FileManager.default.removeItem(atPath: staging)
                try run("/usr/bin/ditto", [appInDMG, staging])
                // 下载来的包带隔离属性，去掉才不会弹"来自互联网"的拦截
                _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staging])

                try writeAndLaunchUpdater(target: target, staged: staging, dmg: dmg)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    /// 写一个"等旧进程退出 → 替换 → 重开"的脚本，脱离本进程运行
    private static func writeAndLaunchUpdater(target: String, staged: String, dmg: URL) throws {
        let scriptDir = AppPaths.makeScratchDir("update") ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let scriptPath = scriptDir.appendingPathComponent("update.sh").path
        let script = """
        #!/bin/bash
        TARGET="\(target)"
        NEW="\(staged)"
        BACKUP="${TARGET}.old"
        # 等旧版本退出（最多 30 秒）
        for _ in $(seq 1 150); do
            pgrep -f "$TARGET/Contents/MacOS/FinderX" >/dev/null || break
            sleep 0.2
        done
        rm -rf "$BACKUP"
        mv "$TARGET" "$BACKUP" || exit 1
        if /usr/bin/ditto "$NEW" "$TARGET"; then
            rm -rf "$BACKUP"
            /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
            open "$TARGET"
        else
            rm -rf "$TARGET"
            mv "$BACKUP" "$TARGET"
            open "$TARGET"
        fi
        rm -rf "$NEW"
        rm -f "\(dmg.path)"
        WORK="$(dirname "$0")"
        rm -f "$0"
        rmdir "$WORK/mnt" 2>/dev/null
        rmdir "$WORK" 2>/dev/null
        """
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try run("/bin/chmod", ["+x", scriptPath])

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [scriptPath]
        try proc.run()

        // 让脚本活过本进程：退出应用即可，脚本会等我们消失
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = pipe
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw InstallError.command("\(path) \(msg)")
        }
        return p.terminationStatus
    }
}
