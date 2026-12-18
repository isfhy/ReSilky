// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum ProtectionLevel: String, Sendable, Equatable {
    case systemForbidden
}

public enum ProtectionVerdict: Sendable, Equatable {
    case allowed
    case protected(level: ProtectionLevel, reason: String)

    public var isProtected: Bool {
        if case .protected = self { return true }
        return false
    }

    public var isSystemForbidden: Bool {
        if case .protected(.systemForbidden, _) = self { return true }
        return false
    }

    public var level: ProtectionLevel? {
        if case .protected(let level, _) = self { return level }
        return nil
    }

    public var reason: String? {
        if case .protected(_, let reason) = self { return reason }
        return nil
    }
}

public struct ProtectedDisplayEntry: Sendable, Equatable {
    public let id: String
    public let level: ProtectionLevel
    public let name: String
    public let reason: String
    public let bundleIDs: Set<String>
    public let execPathMarkers: [String]

    public init(
        id: String = "",
        level: ProtectionLevel = .systemForbidden,
        name: String,
        reason: String,
        bundleIDs: Set<String>,
        execPathMarkers: [String]
    ) {
        self.id = id.isEmpty ? name : id
        self.level = level
        self.name = name
        self.reason = reason
        self.bundleIDs = bundleIDs
        self.execPathMarkers = execPathMarkers
    }
}

public enum HardcodedProtectionPolicy {
    private static func decodePairs(_ raw: String) -> [(String, String)] {
        var list: [(String, String)] = []
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let reason = String(parts[1])
            for key in parts[0].split(separator: ",") {
                list.append((String(key), reason))
            }
        }
        return list
    }

    private static func decodeMap(_ raw: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let reason = String(parts[1])
            for key in parts[0].split(separator: ",") {
                map[String(key)] = reason
            }
        }
        return map
    }

    private static func decodeLowercasedMap(_ raw: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let reason = String(parts[1])
            for key in parts[0].split(separator: ",") {
                map[String(key).lowercased()] = reason
            }
        }
        return map
    }

    // MARK: - Layer 1: System Forbidden (Compiled-in, Never Unlockable)

    public static let systemForbiddenBundleIDs: [String: String] = decodeMap("""
    com.isfhy.resilky=ReSilky 自身受系统保护
    com.apple.WindowServer=系统显示合成核心不可终止
    com.apple.mds_stores=Spotlight 索引核心受硬保护
    com.apple.loginwindow=系统登录会话核心不可终止
    com.apple.fileproviderd=系统 File Provider 核心受硬保护
    com.apple.cloudd=iCloud 核心守护进程受硬保护
    com.apple.bird=iCloud Drive 同步核心受硬保护
    com.synology.SynologyDrive.FinderHelper=群晖访达扩展严禁触碰
    com.synology.CloudStationUI.FileProvider=群晖 FileProvider 扩展严禁触碰
    """)

    public static let systemForbiddenBundleIDPrefixes: [(prefix: String, reason: String)] = [
        ("com.apple.WebKit.", "WebKit 网页引擎进程受硬保护"),
        ("com.synology.SynologyDrive.Finder", "群晖访达扩展严禁触碰"),
        ("com.synology.CloudStationUI.FileProvider", "群晖 FileProvider 扩展严禁触碰")
    ]

    public static let systemForbiddenExecMarkers: [(marker: String, reason: String)] = decodePairs("""
    /ReSilky.app/=ReSilky 自身受系统保护
    /WindowServer=系统显示合成核心不可终止
    /mds_stores=Spotlight 索引核心受硬保护
    /loginwindow=系统登录会话核心不可终止
    /fileproviderd=系统 File Provider 核心受硬保护
    /cloudd=iCloud 核心守护进程受硬保护
    /bird=iCloud Drive 同步核心受硬保护
    com.apple.WebKit.=WebKit 网页引擎进程受硬保护
    /FinderHelper.app/,/FinderHelper,FinderSync=群晖访达扩展严禁触碰
    SynologyDriveFileProvider,FileProvider.appex=File Provider 系统扩展严禁触碰
    """)

    public static let systemForbiddenExecutableNames: [String: String] = decodeLowercasedMap("""
    ReSilky=ReSilky 自身受系统保护
    WindowServer=系统显示合成核心不可终止
    mds_stores=Spotlight 索引核心受硬保护
    loginwindow=系统登录会话核心不可终止
    fileproviderd=系统 File Provider 核心受硬保护
    cloudd=iCloud 核心守护进程受硬保护
    bird=iCloud Drive 同步核心受硬保护
    FinderHelper=群晖访达扩展严禁触碰
    """)

    public static let cliAgentExecutableNames: [String: String] = decodeLowercasedMap("""
    agy,codex,claude=AI Agent 守护任务受硬保护
    """)

    // MARK: - Rule Poisoning Guard (Prevent external/builtin JSON rules from targeting core main apps)

    private static let ruleRestrictedBundleIDs: [String: String] = decodeMap("""
    com.google.Chrome,com.apple.Safari,com.tencent.xinWeChat,ru.keepcoder.Telegram,md.obsidian,com.mitchellh.ghostty,com.openai.codex,com.openai.chat,com.google.GeminiMacOS,com.yetone.magpie,com.tencent.QQMusicMac=主力软件禁止写入静态执行规则，仅可在运行态手动单点优雅处理
    """)

    public static var mainAppBundleIDs: Set<String> {
        Set(ruleRestrictedBundleIDs.keys)
    }

    public static func shouldAutoLockWhenPromotedToTier1(
        bundleIdentifier: String?,
        displayName: String,
        appCategoryType: String? = nil
    ) -> Bool {
        if let bid = bundleIdentifier, !bid.isEmpty, ruleRestrictedBundleIDs[bid] != nil {
            return true
        }
        let combined = ((bundleIdentifier ?? "") + " " + displayName).lowercased()
        let autoLockCSV =
            "chrome,safari,edge,firefox,brave,thebrowser,vivaldi,opera,orion,zen-browser,browser," +
            "wechat,weixin,telegram,tencent.qq,discord,slack,lark,feishu,dingtalk,whatsapp,signal,messenger,zoom,teams,wecom,wxwork,wemeet,tencentmeeting,outlook,thunderbird,sparkmail,airmail,mimestream,foxmail,edisonmail,com.apple.mail," +
            "wpsoffice,kingsoft.wps,microsoft.word,microsoft.excel,microsoft.powerpoint,microsoft.onenote,apple.iwork,obsidian,notion,logseq,craft,typora,ulysses,evernote,yuque,flomo,figma,sketch,photoshop,illustrator,lightroom,premiere,finalcut,davinci,jianying,capcut," +
            "xcode,vscode,jetbrains,intellij,pycharm,webstorm,goland,clion,cursor,windsurf,sublime,neovim,terminal,ghostty,iterm,warp,xterminal,tabby,alacritty,kitty,docker,orbstack,postman,insomnia,datagrip,tableplus,sequelace,openai,chatgpt,claude,anthropic,gemini,deepseek,ollama,lmstudio,cherrystudio,cherry-studio,antigravity," +
            "synology,cloudstation,onedrive,dropbox,drivefs,googledrive,baidunetdisk,aliyundrive,nextcloud,owncloud,nutstore,jianguoyun,transmit,filezilla"
        if containsCSV(combined, autoLockCSV) {
            return true
        }
        for word in ["arc", "qq", "mail", "wps", "word", "excel", "powerpoint", "pages", "numbers", "keynote", "zed"] {
            if hasASCIIWord(combined, word) {
                return true
            }
        }
        if let rawCat = appCategoryType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawCat.isEmpty {
            let prefix = "public.app-category."
            let cat = rawCat.hasPrefix(prefix) ? String(rawCat.dropFirst(prefix.count)) : rawCat
            switch cat {
            case "developer-tools", "productivity", "business", "social-networking", "graphics-design":
                return true
            default:
                break
            }
        }
        return false
    }

    private static func containsCSV(_ text: String, _ csv: String) -> Bool {
        var start = csv.startIndex
        var idx = start
        while idx < csv.endIndex {
            if csv[idx] == "," {
                if start < idx && text.range(of: csv[start..<idx], options: .literal) != nil {
                    return true
                }
                start = csv.index(after: idx)
            }
            idx = csv.index(after: idx)
        }
        return start < csv.endIndex && text.range(of: csv[start..<csv.endIndex], options: .literal) != nil
    }

    private static func hasASCIIWord(_ text: String, _ word: String) -> Bool {
        let hay = Array(text.utf8)
        let needle = Array(word.utf8)
        guard !needle.isEmpty, hay.count >= needle.count else { return false }
        let limit = hay.count - needle.count
        for i in 0...limit {
            var matched = true
            for j in 0..<needle.count {
                if hay[i + j] != needle[j] {
                    matched = false
                    break
                }
            }
            if !matched { continue }
            let leftOK = (i == 0) || !isASCIIAlnum(hay[i - 1])
            let rightIdx = i + needle.count
            let rightOK = (rightIdx == hay.count) || !isASCIIAlnum(hay[rightIdx])
            if leftOK && rightOK {
                return true
            }
        }
        return false
    }

    private static func isASCIIAlnum(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
    }

    // MARK: - Display Definitions (7 System Forbidden Core Categories)

    public static let displayDefinitions: [ProtectedDisplayEntry] = [
        ProtectedDisplayEntry(
            id: "windowserver",
            level: .systemForbidden,
            name: "WindowServer",
            reason: "显示合成核心，重启会直接注销当前登录会话",
            bundleIDs: ["com.apple.WindowServer"],
            execPathMarkers: ["/WindowServer"]
        ),
        ProtectedDisplayEntry(
            id: "loginwindow",
            level: .systemForbidden,
            name: "loginwindow",
            reason: "系统图形登录会话守护进程",
            bundleIDs: ["com.apple.loginwindow"],
            execPathMarkers: ["/loginwindow"]
        ),
        ProtectedDisplayEntry(
            id: "mds_stores",
            level: .systemForbidden,
            name: "Spotlight 索引 (mds_stores)",
            reason: "终止会触发全盘重索引导致持续发热卡顿",
            bundleIDs: ["com.apple.mds_stores"],
            execPathMarkers: ["/mds_stores"]
        ),
        ProtectedDisplayEntry(
            id: "fileprovider",
            level: .systemForbidden,
            name: "iCloud / File Provider 核心",
            reason: "cloudd / bird / fileproviderd 系统云盘挂载总线",
            bundleIDs: ["com.apple.fileproviderd", "com.apple.cloudd", "com.apple.bird"],
            execPathMarkers: ["/fileproviderd", "/cloudd", "/bird", "FileProvider.appex"]
        ),
        ProtectedDisplayEntry(
            id: "synology_ext",
            level: .systemForbidden,
            name: "群晖访达扩展",
            reason: "FinderHelper / SynologyDriveFileProvider 绝不触碰",
            bundleIDs: ["com.synology.SynologyDrive.FinderHelper", "com.synology.CloudStationUI.FileProvider"],
            execPathMarkers: ["FinderHelper", "FinderSync", "SynologyDriveFileProvider"]
        ),
        ProtectedDisplayEntry(
            id: "webkit",
            level: .systemForbidden,
            name: "WebKit 网页引擎",
            reason: "保护各应用内嵌网页与编辑草稿不白屏",
            bundleIDs: [],
            execPathMarkers: ["com.apple.WebKit."]
        ),
        ProtectedDisplayEntry(
            id: "cli_agents",
            level: .systemForbidden,
            name: "后台 AI CLI 守护",
            reason: "agy / codex / claude 无窗后台任务永不中断",
            bundleIDs: ["com.agy.cli"],
            execPathMarkers: ["/bin/agy", "/bin/codex", "/bin/claude"]
        )
    ]

    // MARK: - Evaluation

    public static func evaluate(bundleOrSigningID: String?, execPath: String, bundlePath: String?) -> ProtectionVerdict {
        if let id = bundleOrSigningID, !id.isEmpty {
            if let reason = systemForbiddenBundleIDs[id] {
                return .protected(level: .systemForbidden, reason: reason)
            }
            for item in systemForbiddenBundleIDPrefixes where id.hasPrefix(item.prefix) {
                return .protected(level: .systemForbidden, reason: item.reason)
            }
        }

        let candidates = [execPath, bundlePath ?? ""]
        for candidate in candidates where !candidate.isEmpty {
            for item in systemForbiddenExecMarkers where candidate.range(of: item.marker, options: .caseInsensitive) != nil {
                return .protected(level: .systemForbidden, reason: item.reason)
            }
        }

        let execName = (execPath.split(separator: "/").last.map(String.init) ?? execPath).lowercased()
        if let reason = systemForbiddenExecutableNames[execName] {
            return .protected(level: .systemForbidden, reason: reason)
        }
        if (bundlePath == nil || bundlePath?.isEmpty == true || !execPath.lowercased().contains(".app/contents/macos/")),
           let reason = cliAgentExecutableNames[execName] {
            return .protected(level: .systemForbidden, reason: reason)
        }

        return .allowed
    }

    public static func evaluate(_ process: ProcessIdentity, currentUID: UInt32) -> ProtectionVerdict {
        if process.pid <= 1 {
            return .protected(level: .systemForbidden, reason: "系统 PID <= 1 核心进程受硬保护")
        }
        if process.uid == 0 || currentUID == 0 {
            return .protected(level: .systemForbidden, reason: "禁止操作 root/UID 0 进程")
        }
        if process.uid != currentUID {
            return .protected(level: .systemForbidden, reason: "跨 UID 进程隔离保护")
        }

        if let bid = process.bundleIdentifier {
            let verdict = evaluate(bundleOrSigningID: bid, execPath: process.execPath, bundlePath: process.bundleURL?.path)
            if verdict.isSystemForbidden { return verdict }
        }
        if let sid = process.signature?.signingIdentifier {
            let verdict = evaluate(bundleOrSigningID: sid, execPath: process.execPath, bundlePath: process.bundleURL?.path)
            if verdict.isSystemForbidden { return verdict }
        }

        return evaluate(bundleOrSigningID: nil, execPath: process.execPath, bundlePath: process.bundleURL?.path)
    }

    private static let approvedPrimaryRuleExceptions: [String: String] = decodeMap("""
    com.synology.CloudStationUI=X85BAK35Y4
    com.synology.CloudStation=X85BAK35Y4
    com.edisonmail.edisonmail=8QY2MN5UJ9
    """)

    public static func isApprovedNonAppleSigtermRule(_ rule: TargetRule, process: RuleProcessSpec) -> Bool {
        guard !rule.identity.isApplePlatform else { return true }
        return rule.identity.bundleId == "com.sogou.inputmethod.sogou"
            && (rule.identity.altBundleIds ?? []).isEmpty
            && rule.identity.teamId == "DFD88F82SU"
            && process.role == "inputMethodMain"
            && process.relExec == "Contents/MacOS/SogouInput"
            && process.onRefresh == .sigterm
            && rule.guards.contains("skipIfActiveInputSourceHasVisibleWindow")
    }

    public static func isRuleTargetProtected(_ rule: TargetRule) -> String? {
        let allBundleIDs = [rule.identity.bundleId] + (rule.identity.altBundleIds ?? [])
        for bid in allBundleIDs {
            if let restricted = ruleRestrictedBundleIDs[bid] {
                return restricted
            }
            let verdict = evaluate(bundleOrSigningID: bid, execPath: "", bundlePath: nil)
            if case .protected(_, let reason) = verdict {
                return reason
            }
        }
        if !rule.identity.isApplePlatform {
            let team = rule.identity.teamId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isApprovedException = allBundleIDs.allSatisfy { approvedPrimaryRuleExceptions[$0] == team && !team.isEmpty }
            if !isApprovedException {
                let displayNames = [rule.zhI18n.name, rule.zhHantI18n.name, rule.enI18n.name]
                    .joined(separator: " ")
                for bid in allBundleIDs {
                    if shouldAutoLockWhenPromotedToTier1(bundleIdentifier: bid, displayName: displayNames) {
                        return "主力/工作软件禁止写入静态执行规则，仅可在运行态手动单点优雅处理"
                    }
                }
            }
        }
        for proc in rule.identity.processes where proc.onRefresh != .neverTouch && proc.onRefresh != .observeOnly {
            let path = proc.exactSystemPath ?? proc.relExec ?? ""
            let verdict = evaluate(bundleOrSigningID: proc.signingId, execPath: path, bundlePath: nil)
            if case .protected(_, let reason) = verdict {
                return reason
            }
        }
        return nil
    }
}
