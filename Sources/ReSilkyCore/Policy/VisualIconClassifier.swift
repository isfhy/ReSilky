// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct FallbackIconDescriptor: Sendable, Equatable {
    public let icon: String
    public let tone: String
    public let monogram: String?

    public init(icon: String, tone: String, monogram: String? = nil) {
        self.icon = icon
        self.tone = tone
        self.monogram = monogram
    }

    public var encodedSpec: String {
        if let monogram, !monogram.isEmpty {
            return "\(icon)|\(tone)|\(monogram)"
        }
        return "\(icon)|\(tone)"
    }
}

public enum VisualIconClassifier {
    public static func shouldAttemptNativeAppIcon(
        targetID: String,
        bundleURL: URL?
    ) -> Bool {
        guard let path = bundleURL?.path, path.hasSuffix(".app") else {
            return false
        }
        switch targetID {
        case "quicklook", "applespell", "notification_center", "apple_scim", "dock",
             "finder", "control_center", "system_ui_server", "pboard":
            return false
        default:
            return true
        }
    }

    public static func classifyTarget(
        id: String,
        bundleIdentifier: String?,
        displayName: String,
        appCategoryType: String?
    ) -> FallbackIconDescriptor {
        switch id {
        case "quicklook": return FallbackIconDescriptor(icon: "image", tone: "blue")
        case "applespell": return FallbackIconDescriptor(icon: "type", tone: "violet")
        case "notification_center": return FallbackIconDescriptor(icon: "bell", tone: "neutral")
        case "sogou_input", "apple_scim": return FallbackIconDescriptor(icon: "keyboard", tone: "teal")
        case "dock": return FallbackIconDescriptor(icon: "dock", tone: "amber")
        case "finder": return FallbackIconDescriptor(icon: "finder", tone: "blue")
        case "control_center": return FallbackIconDescriptor(icon: "sliders", tone: "violet")
        case "system_ui_server": return FallbackIconDescriptor(icon: "menubar", tone: "teal")
        case "pboard": return FallbackIconDescriptor(icon: "clipboard", tone: "amber")
        default:
            return classifyGenericApp(
                bundleIdentifier: bundleIdentifier,
                displayName: displayName,
                appCategoryType: appCategoryType
            )
        }
    }

    public static func classifyProtected(
        id: String
    ) -> FallbackIconDescriptor {
        switch id {
        case "cli_agents": return FallbackIconDescriptor(icon: "bot", tone: "teal")
        case "windowserver", "loginwindow": return FallbackIconDescriptor(icon: "monitor", tone: "slate")
        case "mds_stores": return FallbackIconDescriptor(icon: "search", tone: "slate")
        case "webkit": return FallbackIconDescriptor(icon: "globe", tone: "slate")
        case "fileprovider", "synology_ext": return FallbackIconDescriptor(icon: "cloud", tone: "slate")
        default: return FallbackIconDescriptor(icon: "lock", tone: "slate")
        }
    }

    public static func classifyGenericApp(
        bundleIdentifier: String?,
        displayName: String,
        appCategoryType: String?
    ) -> FallbackIconDescriptor {
        let combined = ((bundleIdentifier ?? "") + " " + displayName).lowercased()

        if containsCSV(combined, "music,spotify,netease,kugou,audio,podcast,foobar") {
            return FallbackIconDescriptor(icon: "music", tone: "rose")
        }
        if containsCSV(combined, "video,vlc,iina,premiere,finalcut,davinci,jianying,capcut,obsproject,quicktime,douyin,bilibili") {
            return FallbackIconDescriptor(icon: "video", tone: "rose")
        }
        if containsCSV(combined, "openai,chatgpt,codex,gemini,anthropic,claude,deepseek,ollama,lmstudio,perplexity,copilot,windsurf,magpie,kimi,qwen,doubao,yuanbao,grok,mistral,chatbox,cherrystudio,cherry-studio,cursor,dify,coze,jan.ai")
            || hasASCIIWord(combined, "ai")
            || hasASCIIWord(combined, "llm")
            || hasASCIIWord(combined, "gpt")
            || hasASCIIWord(combined, "aigc")
            || hasASCIIWord(combined, "poe") {
            return FallbackIconDescriptor(icon: "bot", tone: "teal")
        }
        if containsCSV(combined, "chrome,safari,edge,firefox,brave,thebrowser,vivaldi,opera,orion,zen-browser,browser")
            || hasASCIIWord(combined, "arc") {
            return FallbackIconDescriptor(icon: "globe", tone: "blue")
        }
        if containsCSV(combined, "wechat,weixin,telegram,tencent.qq,discord,slack,lark,feishu,dingtalk,whatsapp,signal,messenger,zoom,teams,wecom,wxwork")
            || hasASCIIWord(combined, "qq") {
            return FallbackIconDescriptor(icon: "chat", tone: "green")
        }
        if containsCSV(combined, "mail,outlook,thunderbird,sparkmail,airmail,mimestream,foxmail") {
            return FallbackIconDescriptor(icon: "mail", tone: "rose")
        }
        if containsCSV(combined, "xcode,vscode,jetbrains,intellij,pycharm,webstorm,goland,clion,terminal,ghostty,iterm,warp,xterminal,tabby,alacritty,kitty,docker,orbstack,postman,insomnia,datagrip,tableplus,sequelace,zed,sublime,neovim,github,sourcetree")
            || hasASCIIWord(combined, "fork") {
            return FallbackIconDescriptor(icon: "code", tone: "amber")
        }
        if containsCSV(combined, "obsidian,notion,logseq,craft,bear,typora,ulysses,evernote,onenote,pages,numbers,keynote,word,excel,powerpoint,wps,yuque,flomo,anki") {
            return FallbackIconDescriptor(icon: "note", tone: "violet")
        }
        if containsCSV(combined, "ishot,cleanshot,shottr,snipaste,camera,photo") {
            return FallbackIconDescriptor(icon: "camera", tone: "green")
        }
        if containsCSV(combined, "photoshop,figma,sketch,pixelmator,affinity,illustrator,lightroom") {
            return FallbackIconDescriptor(icon: "image", tone: "violet")
        }
        if containsCSV(combined, "synology,cloudstation,onedrive,dropbox,drivefs,baidunetdisk,aliyundrive,nextcloud,owncloud,icloud,nas,transmit,filezilla") {
            return FallbackIconDescriptor(icon: "cloud", tone: "blue")
        }
        if containsCSV(combined, "bob,deepl,eudic,youdao,translate,dict") {
            return FallbackIconDescriptor(icon: "globe", tone: "violet")
        }

        if let rawCat = appCategoryType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawCat.isEmpty {
            let prefix = "public.app-category."
            let cat = rawCat.hasPrefix(prefix) ? String(rawCat.dropFirst(prefix.count)) : rawCat
            if let mapped = classifyAppleCategory(cat) {
                return mapped
            }
        }

        let seed = (bundleIdentifier?.isEmpty == false ? bundleIdentifier! : displayName)
        let hash = fnv1a32(seed)
        let tone: String
        switch hash % 6 {
        case 0: tone = "blue"
        case 1: tone = "teal"
        case 2: tone = "violet"
        case 3: tone = "green"
        case 4: tone = "amber"
        default: tone = "rose"
        }
        let glyph = extractMonogramGlyph(from: displayName, fallback: bundleIdentifier)
        return FallbackIconDescriptor(icon: "monogram", tone: tone, monogram: glyph)
    }

    private static func classifyAppleCategory(_ cat: String) -> FallbackIconDescriptor? {
        if cat.range(of: "games", options: .literal) != nil {
            return FallbackIconDescriptor(icon: "gamepad", tone: "violet")
        }
        switch cat {
        case "developer-tools": return FallbackIconDescriptor(icon: "code", tone: "amber")
        case "music": return FallbackIconDescriptor(icon: "music", tone: "rose")
        case "video", "entertainment": return FallbackIconDescriptor(icon: "video", tone: "rose")
        case "photography": return FallbackIconDescriptor(icon: "camera", tone: "green")
        case "graphics-design": return FallbackIconDescriptor(icon: "image", tone: "violet")
        case "social-networking": return FallbackIconDescriptor(icon: "chat", tone: "green")
        case "productivity", "business", "finance", "reference", "education", "books", "news":
            return FallbackIconDescriptor(icon: "note", tone: "blue")
        case "utilities", "weather", "travel", "lifestyle", "healthcare-fitness", "medical", "sports":
            return FallbackIconDescriptor(icon: "sliders", tone: "teal")
        default:
            return nil
        }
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

    private static func fnv1a32(_ text: String) -> UInt32 {
        var hash: UInt32 = 2166136261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash
    }

    private static func extractMonogramGlyph(from displayName: String, fallback: String?) -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        for ch in trimmed where !ch.isWhitespace && !ch.isPunctuation && !ch.isSymbol {
            return ch.isASCII ? String(ch).uppercased() : String(ch)
        }
        if let fb = fallback?.split(separator: ".").last, let first = fb.first {
            return String(first).uppercased()
        }
        return "A"
    }
}
