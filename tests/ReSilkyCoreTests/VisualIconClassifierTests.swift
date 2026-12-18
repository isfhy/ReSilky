// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
@testable import ReSilkyCore

@Suite("图标分层决策与通用四级矢量兜底分类")
struct VisualIconClassifierTests {
    @Test("系统组件与系统绝对禁区（含后台 AI CLI 守护进程机器人图标）")
    func systemComponentsAndForbiddenProcesses() {
        #expect(
            VisualIconClassifier.classifyTarget(
                id: "quicklook",
                bundleIdentifier: "com.apple.quicklook.ThumbnailsAgent",
                displayName: "QuickLook",
                appCategoryType: nil
            ) == FallbackIconDescriptor(icon: "image", tone: "blue")
        )
        #expect(
            VisualIconClassifier.classifyTarget(
                id: "dock",
                bundleIdentifier: "com.apple.dock",
                displayName: "Dock",
                appCategoryType: nil
            ) == FallbackIconDescriptor(icon: "dock", tone: "amber")
        )
        #expect(
            VisualIconClassifier.classifyProtected(id: "cli_agents") == FallbackIconDescriptor(icon: "bot", tone: "teal")
        )
        #expect(
            VisualIconClassifier.classifyProtected(id: "windowserver") == FallbackIconDescriptor(icon: "monitor", tone: "slate")
        )
        #expect(
            VisualIconClassifier.classifyTarget(
                id: "notification_center",
                bundleIdentifier: "com.apple.notificationcenterui",
                displayName: "NotificationCenter",
                appCategoryType: nil
            ) == FallbackIconDescriptor(icon: "bell", tone: "neutral")
        )
        #expect(
            VisualIconClassifier.classifyProtected(id: "loginwindow") == FallbackIconDescriptor(icon: "monitor", tone: "slate")
        )
        #expect(
            VisualIconClassifier.classifyProtected(id: "mds_stores") == FallbackIconDescriptor(icon: "search", tone: "slate")
        )
    }

    @Test("AI 领域识别走机器人图标，且不误伤 Mail / Safari / AirDrop / Paint")
    func aiDomainRecognitionAndFalsePositiveGuard() {
        let aiCases: [(String?, String)] = [
            ("com.openai.codex", "Codex"),
            ("com.google.GeminiMacOS", "Gemini"),
            ("com.anthropic.claudefordesktop", "Claude"),
            ("com.openai.chat", "ChatGPT"),
            ("com.deepseek.desktop", "DeepSeek"),
            ("com.electron.ollama", "Ollama"),
            ("com.example.local-helper", "My AI Assistant")
        ]
        for (bid, name) in aiCases {
            let desc = VisualIconClassifier.classifyGenericApp(
                bundleIdentifier: bid,
                displayName: name,
                appCategoryType: nil
            )
            #expect(desc == FallbackIconDescriptor(icon: "bot", tone: "teal"))
        }

        let mailDesc = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "com.edisonmail.edisonmail",
            displayName: "Edison Mail",
            appCategoryType: nil
        )
        #expect(mailDesc == FallbackIconDescriptor(icon: "mail", tone: "rose"))

        let safariDesc = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "com.apple.Safari",
            displayName: "Safari",
            appCategoryType: nil
        )
        #expect(safariDesc == FallbackIconDescriptor(icon: "globe", tone: "blue"))

        let airdropDesc = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "com.apple.sharingd",
            displayName: "AirDrop Helper",
            appCategoryType: nil
        )
        #expect(airdropDesc.icon != "bot")

        let paintDesc = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "com.example.sketchbook",
            displayName: "Simple Paint",
            appCategoryType: "public.app-category.graphics-design"
        )
        #expect(paintDesc == FallbackIconDescriptor(icon: "image", tone: "violet"))
    }

    @Test("通用领域优先顺序与短词边界：音乐优先于聊天、Poetry/ForkLift 不误判")
    func genericDomainPrecedence() {
        let qqMusic = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "com.tencent.QQMusicMac",
            displayName: "QQMusic",
            appCategoryType: nil
        )
        #expect(qqMusic == FallbackIconDescriptor(icon: "music", tone: "rose"))

        let poetry = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "com.example.poetry",
            displayName: "Poetry Reader",
            appCategoryType: "public.app-category.productivity"
        )
        #expect(poetry.icon != "bot")

        let forklift = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "com.binarynights.ForkLift",
            displayName: "ForkLift",
            appCategoryType: "public.app-category.utilities"
        )
        #expect(forklift.icon != "code")

        for (bid, name) in [
            ("com.tinyspeck.slackmacgap", "Slack"),
            ("com.hnc.Discord", "Discord"),
            ("com.bytedance.feishu", "Feishu")
        ] {
            let chat = VisualIconClassifier.classifyGenericApp(
                bundleIdentifier: bid,
                displayName: name,
                appCategoryType: nil
            )
            #expect(chat == FallbackIconDescriptor(icon: "chat", tone: "green"))
        }

        for (bid, name) in [
            ("com.docker.docker", "Docker"),
            ("dev.orbstack.OrbStack", "OrbStack"),
            ("com.jetbrains.goland", "GoLand")
        ] {
            let code = VisualIconClassifier.classifyGenericApp(
                bundleIdentifier: bid,
                displayName: name,
                appCategoryType: nil
            )
            #expect(code == FallbackIconDescriptor(icon: "code", tone: "amber"))
        }
    }

    @Test("未知软件自动回落 Apple LSApplicationCategoryType 与确定性 Monogram")
    func unknownAppCategoryAndDeterministicMonogram() {
        let unknownDev = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "org.unknown.customtool",
            displayName: "CustomInspector",
            appCategoryType: "public.app-category.developer-tools"
        )
        #expect(unknownDev == FallbackIconDescriptor(icon: "code", tone: "amber"))

        let unknownGame = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "org.unknown.indie",
            displayName: "VoxelQuest",
            appCategoryType: "public.app-category.adventure-games"
        )
        #expect(unknownGame == FallbackIconDescriptor(icon: "gamepad", tone: "violet"))

        let monogram1 = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "org.indie.zephyr",
            displayName: "zephyr NoteLess",
            appCategoryType: nil
        )
        let monogram2 = VisualIconClassifier.classifyGenericApp(
            bundleIdentifier: "org.indie.zephyr",
            displayName: "zephyr NoteLess",
            appCategoryType: nil
        )
        #expect(monogram1 == monogram2)
        #expect(monogram1.icon == "monogram")
        #expect(monogram1.monogram == "Z")
        #expect(["blue", "teal", "violet", "green", "amber", "rose"].contains(monogram1.tone))
    }

    @Test("原生真实图标提取资格判定边界")
    func nativeIconEligibilityBoundaries() {
        let dockURL = URL(fileURLWithPath: "/System/Library/CoreServices/Dock.app")
        #expect(
            VisualIconClassifier.shouldAttemptNativeAppIcon(
                targetID: "dock",
                bundleURL: dockURL
            ) == false
        )

        let ncURL = URL(fileURLWithPath: "/System/Library/CoreServices/NotificationCenter.app")
        #expect(
            VisualIconClassifier.shouldAttemptNativeAppIcon(
                targetID: "notification_center",
                bundleURL: ncURL
            ) == false
        )

        let bobURL = URL(fileURLWithPath: "/Applications/Bob.app")
        #expect(
            VisualIconClassifier.shouldAttemptNativeAppIcon(
                targetID: "bob",
                bundleURL: bobURL
            ) == true
        )

        let unknownURL = URL(fileURLWithPath: "/Applications/SomeUnknownTool.app")
        #expect(
            VisualIconClassifier.shouldAttemptNativeAppIcon(
                targetID: "dyn_unknown",
                bundleURL: unknownURL
            ) == true
        )

        let serviceURL = URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service")
        #expect(
            VisualIconClassifier.shouldAttemptNativeAppIcon(
                targetID: "applespell",
                bundleURL: serviceURL
            ) == false
        )
    }
}
