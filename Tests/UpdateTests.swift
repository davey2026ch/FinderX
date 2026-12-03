import AppKit
import SwiftUI

// MARK: - 版本与更新检查

extension SelfTests {
    /// testUpdateBasics
    func testUpdateBasics() {
        print("\n=== 28. 版本号与更新信息解析 ===")
        check("应用版本号非空", !AppVersion.version.isEmpty, AppVersion.version)
        check("发布日期是「年-月-日」",
              AppVersion.releaseDate.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              AppVersion.releaseDate)

        let model = AboutModel()
        check("关于窗口显示「版本 + 日期」",
              model.currentSummary == "版本 \(AppVersion.version)（\(AppVersion.releaseDate)）",
              model.currentSummary)

        // 联网不能落盘：默认的 URLSession.shared 会在 ~/Library 下建
        // com.finderx.app 的 HTTP 缓存目录，而应用的数据只应出现在 ~/.FinderX
        check("更新检查用的是不落盘的会话（没有磁盘缓存）",
              UpdateChecker.session !== URLSession.shared
              && UpdateChecker.session.configuration.urlCache == nil,
              "shared=\(UpdateChecker.session === URLSession.shared) "
              + "urlCache=\(String(describing: UpdateChecker.session.configuration.urlCache))")

        // ---- 访问令牌只走配置文件，界面上不该出现 ----
        // 这个应用是要发给别人用的，设置项里出现"令牌"只会让人困惑。
        let saved = Prefs.shared.string("giteeToken")
        Prefs.shared.set(nil, forKey: "giteeToken")
        check("没配置令牌时检查更新不报错（公开仓库可直接用）",
              UpdateChecker.configuredToken == nil)

        Prefs.shared.set("  abc123  ", forKey: "giteeToken")
        check("令牌从 config.json 读取并去掉首尾空白",
              UpdateChecker.configuredToken == "abc123",
              UpdateChecker.configuredToken ?? "nil")

        Prefs.shared.set("   ", forKey: "giteeToken")
        check("空白令牌当成没配置", UpdateChecker.configuredToken == nil)

        // 还原，免得影响后面的用例
        if let saved = saved { Prefs.shared.set(saved, forKey: "giteeToken") }
        else { Prefs.shared.set(nil, forKey: "giteeToken") }

        // 关于窗口是给普通用户看的：报错文案不能出现"令牌/填写"这类开发者术语
        for message in [UpdateError.noRelease.errorDescription ?? "",
                        UpdateError.unauthorized.errorDescription ?? ""] {
            check("更新失败提示不含开发者术语：\(message)",
                  !message.contains("令牌") && !message.contains("填写"))
        }

        check("版本号去掉 v 前缀", UpdateChecker.normalize("v1.2.3") == "1.2.3",
              UpdateChecker.normalize("v1.2.3"))
        check("1.0.1 比 1.0.0 新", UpdateChecker.isNewer("1.0.1", than: "1.0.0"))
        check("1.0.0 不比 1.0.1 新", !UpdateChecker.isNewer("1.0.0", than: "1.0.1"))
        check("1.10.0 比 1.9.9 新", UpdateChecker.isNewer("1.10.0", than: "1.9.9"))
        check("1.0 与 1.0.0 视为同版本", !UpdateChecker.isNewer("1.0", than: "1.0.0"))
        check("相同版本不算更新", !UpdateChecker.isNewer("2.0.0", than: "2.0.0"))

        // Gitee Release 的返回结构
        let json = """
        {
          "tag_name": "v1.2.3",
          "name": "FinderX 1.2.3",
          "body": "修复了框选",
          "created_at": "2026-12-05T10:20:30+08:00",
          "assets": [
            {"name": "FinderX-1.2.3.dmg", "browser_download_url": "https://gitee.com/x/y/releases/download/v1.2.3/FinderX-1.2.3.dmg"}
          ]
        }
        """
        do {
            let release = try UpdateChecker.parseRelease(Data(json.utf8))
            check("解析出版本号", release.version == "1.2.3", release.version)
            check("发布日期只到天", release.date == "2026-12-05", release.date)
            check("解析出 dmg 下载地址",
                  release.downloadURL?.absoluteString.hasSuffix("FinderX-1.2.3.dmg") == true,
                  release.downloadURL?.absoluteString ?? "nil")
            check("解析出更新说明", release.notes.contains("框选"), release.notes)
        } catch {
            check("能解析 Release JSON", false, "\(error)")
        }

        // 没权限时 Gitee 返回 message
        let unauthorized = Data(#"{"message":"401 Unauthorized"}"#.utf8)
        do {
            _ = try UpdateChecker.parseRelease(unauthorized)
            check("无权限的返回要报错", false)
        } catch let error as UpdateError {
            if case .unauthorized = error {
                check("无权限的返回被识别为「需要令牌」", true)
            } else {
                check("无权限的返回被识别为「需要令牌」", false, "\(error)")
            }
        } catch {
            check("无权限的返回被识别为「需要令牌」", false, "\(error)")
        }
    }
}
