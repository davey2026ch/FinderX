import AppKit
import Foundation

/// 当前应用的版本信息（来自 Info.plist）
enum AppVersion {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// 发布/构建日期，格式 yyyy-MM-dd（只到天）
    static var releaseDate: String {
        Bundle.main.object(forInfoDictionaryKey: "FXReleaseDate") as? String ?? "--"
    }
}

/// 一次可用的更新
struct AppRelease {
    let version: String        // 归一化后的版本号，例如 1.0.1
    let date: String           // yyyy-MM-dd
    let notes: String          // 更新说明
    let downloadURL: URL?      // dmg 附件
    let pageURL: URL?          // Release 页面
}

enum UpdateError: LocalizedError {
    case badURL
    case network(String)
    case unauthorized
    case noRelease
    case badPayload

    var errorDescription: String? {
        switch self {
        case .badURL: return "更新地址无效"
        case .network(let m): return "网络错误：\(m)"
        case .unauthorized: return "暂时无法检查更新（更新源需要授权）"
        case .noRelease: return "暂时无法检查更新（还没有可用的发布版本）"
        case .badPayload: return "更新信息格式无法识别"
        }
    }
}

/// 从 Gitee 的 Release 获取最新版本。
///
/// 只依赖 Gitee 的公开 API（`/api/v5/repos/{owner}/{repo}/releases/latest`）。
/// 私有仓库需要在设置里填一个令牌；公开仓库不用。
enum UpdateChecker {
    /// 检查更新 / 下载更新包用的会话。
    ///
    /// 刻意用 **ephemeral（不落盘）**：默认的 `URLSession.shared` 会在
    /// `~/Library/Caches/com.finderx.app` 和 `~/Library/HTTPStorages/com.finderx.app`
    /// 里留下缓存数据库 —— 这个应用的数据应该只出现在 `~/.FinderX`。
    /// 更新信息一共几百字节，不缓存也毫无损失。
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        return URLSession(configuration: cfg)
    }()

    /// 更新源（改仓库时只改这里）
    static let owner = "mrpu2020"
    static let repo = "FinderX"

    /// 访问令牌：只从 `~/.FinderX/config.json` 的 `giteeToken` 读取。
    ///
    /// 刻意**不做成界面上的输入框**——这个应用是给普通用户用的，
    /// 设置项里出现"令牌"只会让人困惑。仓库若改成公开，这里读不到也不需要，
    /// 请求不带 access_token 一样能取到 Release。
    static var configuredToken: String? {
        guard let raw = Prefs.shared.string("giteeToken") else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: 版本比较

    /// 把 "v1.2.3" / "1.2.3" 归一成 "1.2.3"
    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        return s
    }

    /// a 是否比 b 新（按数字段比较；段数不同时缺的当 0）
    static func isNewer(_ a: String, than b: String) -> Bool {
        let left = normalize(a).split(separator: ".").map { Int($0) ?? 0 }
        let right = normalize(b).split(separator: ".").map { Int($0) ?? 0 }
        let n = max(left.count, right.count)
        for i in 0..<n {
            let l = i < left.count ? left[i] : 0
            let r = i < right.count ? right[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: 解析

    /// 解析 Gitee Release JSON（抽出来便于自检，不联网也能验）
    static func parseRelease(_ data: Data) throws -> AppRelease {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdateError.badPayload
        }
        // 有些情况接口返回 message（例如没权限）
        if obj["tag_name"] == nil, let msg = obj["message"] as? String {
            throw msg.contains("401") || msg.contains("授权") || msg.lowercased().contains("token")
                ? UpdateError.unauthorized : UpdateError.noRelease
        }
        guard let tag = obj["tag_name"] as? String else { throw UpdateError.badPayload }

        // 日期：Gitee 给的是 created_at（ISO8601），只取到天
        var date = ""
        if let created = obj["created_at"] as? String {
            date = String(created.prefix(10))
        }

        // 附件里优先找 .dmg
        var download: URL?
        if let assets = obj["assets"] as? [[String: Any]] {
            let dmg = assets.first { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".dmg") }
            if let s = dmg?["browser_download_url"] as? String { download = URL(string: s) }
        }

        let page = URL(string: "https://gitee.com/\(owner)/\(repo)/releases/tag/\(tag)")
        return AppRelease(version: normalize(tag),
                          date: date,
                          notes: (obj["body"] as? String) ?? (obj["name"] as? String) ?? "",
                          downloadURL: download,
                          pageURL: page)
    }

    // MARK: 网络

    /// 取最新版本
    static func fetchLatest(token: String?, completion: @escaping (Result<AppRelease, Error>) -> Void) {
        var comps = URLComponents(string: "https://gitee.com/api/v5/repos/\(owner)/\(repo)/releases/latest")
        if let t = token, !t.isEmpty {
            comps?.queryItems = [URLQueryItem(name: "access_token", value: t)]
        }
        guard let url = comps?.url else {
            completion(.failure(UpdateError.badURL))
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        session.dataTask(with: request) { data, response, error in
            let finish: (Result<AppRelease, Error>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            if let error = error {
                finish(.failure(UpdateError.network(error.localizedDescription)))
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
                finish(.failure(UpdateError.unauthorized))
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                finish(.failure(UpdateError.noRelease))
                return
            }
            guard let data = data else {
                finish(.failure(UpdateError.badPayload))
                return
            }
            do {
                finish(.success(try parseRelease(data)))
            } catch {
                finish(.failure(error))
            }
        }.resume()
    }
}
