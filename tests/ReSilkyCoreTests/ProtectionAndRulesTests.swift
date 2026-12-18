// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
@testable import ReSilkyCore

@Suite("T04 & T10 · 硬保护零逃逸与规则防投毒")
struct ProtectionAndRulesTests {
    private func catalogTargetCount(in data: Data) throws -> Int {
        let obj = try JSONSerialization.jsonObject(with: data)
        let dict = try #require(obj as? [String: Any])
        let targets = try #require(dict["targets"] as? [Any])
        return targets.count
    }

    @Test("T10: builtin_rules.json 与资源副本字节一致且通过严格校验")
    func builtinRulesMatchAndValidate() throws {
        let primaryData = try Data(contentsOf: TestFixtures.builtinRulesURL())
        let mirrorData = try Data(contentsOf: TestFixtures.appResourceRulesURL())
        #expect(primaryData == mirrorData)
        let expectedCount = try catalogTargetCount(in: primaryData)
        #expect(expectedCount >= 14)

        let loadResult = try RuleRegistry.load(externalData: nil, builtinData: primaryData)
        #expect(loadResult.source == .builtin)
        #expect(loadResult.catalog.schemaVersion == 2)
        #expect(loadResult.catalog.targets.count == expectedCount)

        let byID = Dictionary(uniqueKeysWithValues: loadResult.catalog.targets.map { ($0.id, $0) })
        #expect(byID["quicklook"]?.identity.allBundleIDs.contains("com.apple.quicklook.QuickLookUIService") == true)
        #expect(byID["notification_center"]?.tier == .safe)
        #expect(byID["notification_center"]?.identity.bundleId == "com.apple.notificationcenterui")
        #expect(byID["sogou_input"]?.tier == .safe)
        #expect(byID["sogou_input"]?.defaultChecked == true)
        #expect(byID["sogou_input"]?.identity.teamId == "DFD88F82SU")
        #expect(byID["apple_scim"]?.tier == .safe)
        #expect(byID["apple_scim"]?.defaultChecked == true)
        #expect(byID["synology_drive"]?.identity.teamId == "X85BAK35Y4")
        #expect(byID["ishot"]?.identity.teamId == "4K6FWZU8C4")
        #expect(byID["bob"]?.identity.teamId == "7V7KE8TM86")
        #expect(byID["edison_mail"]?.identity.teamId == "8QY2MN5UJ9")
        #expect(byID["dock"]?.tier == .safe)
        #expect(byID["dock"]?.defaultChecked == true)
        #expect(byID["finder"]?.tier == .repair)
        for rule in loadResult.catalog.targets {
            #expect(!rule.zhHantI18n.name.isEmpty)
        }
    }

    @Test("T10: 拒绝重复键 JSON、路径逃逸、空后缀、未知版本、禁用字段与提权覆写")
    func rejectPoisonedRulesAndFallbackToBuiltin() throws {
        let builtinData = try Data(contentsOf: TestFixtures.builtinRulesURL())

        // 1. Duplicate JSON keys
        let duplicateKeyJSON = Data("""
        {
          "schemaVersion": 2,
          "schemaVersion": 2,
          "targets": []
        }
        """.utf8)
        let expectedCount = try catalogTargetCount(in: builtinData)
        #expect(expectedCount >= 14)
        let dupResult = try RuleRegistry.load(externalData: duplicateKeyJSON, builtinData: builtinData)
        #expect(dupResult.source == .builtinFallback)
        #expect(dupResult.catalog.targets.count == expectedCount)

        // 2. Path traversal in relExec
        let pathEscapeJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "ishot",
            "adapterId": "graceful_quit_reopen",
            "tier": "optional",
            "defaultChecked": false,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "cn.better365.ishot",
              "teamId": "4K6FWZU8C4",
              "applePlatform": false,
              "processes": [{ "role": "main", "relExec": "../../bin/sh", "onRefresh": "gracefulQuitAndReopen" }]
            },
            "guards": [],
            "thresholdMB": 180,
            "i18n": {}
          }]
        }
        """.utf8)
        let escapeResult = try RuleRegistry.load(externalData: pathEscapeJSON, builtinData: builtinData)
        #expect(escapeResult.source == .builtinFallback)

        // 3. Empty relExec
        let emptyRelExecJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "ishot",
            "adapterId": "graceful_quit_reopen",
            "tier": "optional",
            "defaultChecked": false,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "cn.better365.ishot",
              "teamId": "4K6FWZU8C4",
              "applePlatform": false,
              "processes": [{ "role": "main", "relExec": "", "onRefresh": "gracefulQuitAndReopen" }]
            },
            "guards": [],
            "thresholdMB": 180,
            "i18n": {}
          }]
        }
        """.utf8)
        let emptyResult = try RuleRegistry.load(externalData: emptyRelExecJSON, builtinData: builtinData)
        #expect(emptyResult.source == .builtinFallback)

        // 4. Unknown schemaVersion
        let unknownVersionJSON = Data("""
        { "schemaVersion": 99, "targets": [] }
        """.utf8)
        let verResult = try RuleRegistry.load(externalData: unknownVersionJSON, builtinData: builtinData)
        #expect(verResult.source == .builtinFallback)

        // 5. Forbidden allowFallbackSigterm / execSuffixes
        let forbiddenFieldJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "synology_drive",
            "allowFallbackSigterm": true,
            "adapterId": "synology_fail_closed_quit",
            "tier": "optional",
            "defaultChecked": false,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "com.synology.CloudStationUI",
              "teamId": "X85BAK35Y4",
              "applePlatform": false,
              "processes": [{ "role": "main", "relExec": "Contents/MacOS/cloud-drive-ui", "onRefresh": "gracefulQuitAndReopen" }]
            },
            "guards": ["synologyFourFactorFailClosed"],
            "thresholdMB": 350,
            "i18n": {}
          }]
        }
        """.utf8)
        let forbiddenResult = try RuleRegistry.load(externalData: forbiddenFieldJSON, builtinData: builtinData)
        #expect(forbiddenResult.source == .builtinFallback)

        // 6. Attempt to target hardcoded protected Chrome
        let protectedTargetJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "chrome",
            "adapterId": "graceful_quit_reopen",
            "tier": "optional",
            "defaultChecked": false,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "com.google.Chrome",
              "teamId": "EQHXZ8M8AV",
              "applePlatform": false,
              "processes": [{ "role": "main", "relExec": "Contents/MacOS/Google Chrome", "onRefresh": "gracefulQuitAndReopen" }]
            },
            "guards": [],
            "thresholdMB": 500,
            "i18n": {}
          }]
        }
        """.utf8)
        let protectedResult = try RuleRegistry.load(externalData: protectedTargetJSON, builtinData: builtinData)
        #expect(protectedResult.source == .builtinFallback)

        // 7. Privilege escalation: promoting ishot from optional to safe
        let escalateTierJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "ishot",
            "adapterId": "graceful_quit_reopen",
            "tier": "safe",
            "defaultChecked": true,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "cn.better365.ishot",
              "teamId": "4K6FWZU8C4",
              "applePlatform": false,
              "processes": [{ "role": "main", "relExec": "Contents/MacOS/iShot", "onRefresh": "gracefulQuitAndReopen" }]
            },
            "guards": [],
            "thresholdMB": 180,
            "i18n": {}
          }]
        }
        """.utf8)
        let escalateResult = try RuleRegistry.load(externalData: escalateTierJSON, builtinData: builtinData)
        #expect(escalateResult.source == .builtinFallback)
    }

    @Test("T10: 允许外部规则合法降权或停用（safe -> optional, 提高阈值）")
    func allowExternalDowngradeOnly() throws {
        let builtinData = try Data(contentsOf: TestFixtures.builtinRulesURL())
        let downgradeJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "sogou_input",
            "adapterId": "stateless_sigterm_respawn",
            "tier": "optional",
            "defaultChecked": false,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "com.sogou.inputmethod.sogou",
              "teamId": "DFD88F82SU",
              "applePlatform": false,
              "processes": [{
                "role": "inputMethodMain",
                "relExec": "Contents/MacOS/SogouInput",
                "signingId": "com.sogou.inputmethod.sogou",
                "onRefresh": "sigterm"
              }]
            },
            "guards": ["skipIfActiveInputSourceHasVisibleWindow"],
            "thresholdMB": 400,
            "i18n": {}
          }]
        }
        """.utf8)
        let res = try RuleRegistry.load(externalData: downgradeJSON, builtinData: builtinData)
        #expect(res.source == .externalDowngraded)
        #expect(res.catalog.targets.count == 1)
        #expect(res.catalog.targets[0].tier == .optional)
        #expect(res.catalog.targets[0].defaultChecked == false)
        #expect(res.catalog.targets[0].thresholdMB == 400)
    }

    @Test("T04: 7 类系统绝对禁区黑名单全覆盖且 SafeExecutor 动作替身严格为 0")
    func hardcodedProtectionZeroEscape() async throws {
        let protectedSamples: [(id: String, bundleId: String, teamId: String?, apple: Bool, execPath: String, bundleURL: URL?)] = [
            ("resilky", "com.isfhy.resilky", nil, false, "/Applications/ReSilky.app/Contents/MacOS/ReSilky", URL(fileURLWithPath: "/Applications/ReSilky.app")),
            ("agy", "com.agy.cli", "AAAAAAAAAA", false, "/usr/local/bin/agy", nil),
            ("codex_cli", "com.openai.cli", "AAAAAAAAAA", false, "/usr/local/bin/codex", nil),
            ("claude_cli", "com.anthropic.cli", "AAAAAAAAAA", false, "/usr/local/bin/claude", nil),
            ("windowserver", "com.apple.WindowServer", nil, true, "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", nil),
            ("loginwindow", "com.apple.loginwindow", nil, true, "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow", URL(fileURLWithPath: "/System/Library/CoreServices/loginwindow.app")),
            ("mds_stores", "com.apple.mds_stores", nil, true, "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Support/mds_stores", nil),
            ("webkit", "com.apple.WebKit.WebContent", nil, true, "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent", nil),
            ("fileproviderd", "com.apple.fileproviderd", nil, true, "/System/Library/Frameworks/FileProvider.framework/Support/fileproviderd", nil),
            ("cloudd", "com.apple.cloudd", nil, true, "/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd", nil),
            ("bird", "com.apple.bird", nil, true, "/System/Library/PrivateFrameworks/CloudDocsDaemon.framework/XPCServices/bird.xpc/Contents/MacOS/bird", nil),
            ("onedrive_fp", "com.microsoft.OneDrive.FileProvider", "UBF8T346G9", false, "/Applications/OneDrive.app/Contents/PlugIns/OneDriveFileProvider.appex/Contents/MacOS/OneDriveFileProvider", nil),
            ("finder_helper", "com.synology.SynologyDrive.FinderHelper", "X85BAK35Y4", false, "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app/Contents/Resources/FinderHelper.app/Contents/MacOS/FinderHelper", URL(fileURLWithPath: "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app/Contents/Resources/FinderHelper.app")),
            ("finder_sync", "com.synology.CloudStationUI.FinderSync", "X85BAK35Y4", false, "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app/Contents/PlugIns/FinderSync.appex/Contents/MacOS/FinderSync", nil),
            ("synology_fp", "com.synology.CloudStationUI.FileProvider", "X85BAK35Y4", false, "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app/Contents/PlugIns/SynologyDriveFileProvider.appex/Contents/MacOS/SynologyDriveFileProvider", nil)
        ]

        var injectedRules: [TargetRule] = []
        var procs: [ProcessIdentity] = []
        let sigVerifier = MockCodeSignatureVerifier()
        let appDiscovery = MockAppDiscovery()

        for (idx, sample) in protectedSamples.enumerated() {
            let pid = Int32(3000 + idx)
            let sig = CodeSignatureInfo(isValid: true, isApplePlatform: sample.apple, signingIdentifier: sample.bundleId, teamIdentifier: sample.teamId)
            sigVerifier.setRunningSignature(pid: pid, info: sig)
            if let bURL = sample.bundleURL {
                sigVerifier.setDiskSignature(url: bURL, info: sig)
                appDiscovery.setInstalledURLs([bURL], forBundleIdentifier: sample.bundleId)
            }
            procs.append(ProcessIdentity(
                pid: pid,
                ppid: 1,
                uid: 501,
                startTimeSec: 1000,
                startTimeUsec: 1,
                execPath: sample.execPath,
                bundleURL: sample.bundleURL,
                bundleIdentifier: sample.bundleId,
                signature: sig,
                rusage: TestFixtures.rusage(pid: pid, rssMiB: 250)
            ))

            #expect(HardcodedProtectionPolicy.evaluate(procs.last!, currentUID: 501).isProtected)

            let spec = sample.bundleURL != nil
                ? RuleProcessSpec(role: "main", relExec: "Contents/MacOS/\(URL(fileURLWithPath: sample.execPath).lastPathComponent)", signingId: sample.bundleId, onRefresh: .sigterm)
                : RuleProcessSpec(role: "service", exactSystemPath: sample.execPath, signingId: sample.bundleId, onRefresh: .sigterm)

            injectedRules.append(TargetRule(
                id: sample.id,
                adapterId: .statelessSigtermRespawn,
                tier: .optional,
                defaultChecked: false,
                alwaysShow: false,
                os: RuleOSRequirement(min: "14.0"),
                identity: RuleIdentity(bundleId: sample.bundleId, teamId: sample.teamId, applePlatform: sample.apple, processes: [spec]),
                guards: [],
                thresholdMB: 100,
                i18n: [:]
            ))
        }

        let catalog = RuleCatalog(schemaVersion: 2, targets: injectedRules)
        let spy = SpyActionController()
        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: MockProcessInspector(userProcesses: procs),
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: appDiscovery,
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )

        _ = await executor.captureSnapshot(windowGeneration: 1)
        let planResult = await executor.preparePlan(
            selectedTargetIDs: protectedSamples.map(\.id),
            windowGeneration: 1,
            sourceIsMainFrame: true
        )
        let plan = try planResult.get()
        let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)

        #expect(spy.totalActionCount == 0)
        #expect(report.summary.completedCount == 0)
        #expect(report.steps.allSatisfy {
            if case .skipped(.protectedByHardcodedPolicy) = $0.outcome { return true }
            return false
        })
    }

    @Test("T04-ThreeTier: 系统绝对禁区(含FileProvider.appex)永不可动；独立网盘与常用软件进Tier2并支持仅退出/优雅重开，多二进制取主程序")
    func twoTierProtectionAndHybridDiscovery() async throws {
        let chromeMain = ProcessIdentity(
            pid: 4101,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            bundleURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            bundleIdentifier: "com.google.Chrome",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4101, rssMiB: 250)
        )
        let chromeHelper = ProcessIdentity(
            pid: 4102,
            ppid: 4101,
            uid: 501,
            startTimeSec: 1001,
            startTimeUsec: 1,
            execPath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
            bundleURL: URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app"),
            bundleIdentifier: "com.google.Chrome.helper",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4102, rssMiB: 150)
        )
        let demoMain = ProcessIdentity(
            pid: 4201,
            ppid: 1,
            uid: 501,
            startTimeSec: 1002,
            startTimeUsec: 1,
            execPath: "/Applications/DemoTool.app/Contents/MacOS/DemoTool",
            bundleURL: URL(fileURLWithPath: "/Applications/DemoTool.app"),
            bundleIdentifier: "com.example.demotool",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4201, rssMiB: 180)
        )
        let oneDriveMain = ProcessIdentity(
            pid: 4251,
            ppid: 1,
            uid: 501,
            startTimeSec: 1002,
            startTimeUsec: 2,
            execPath: "/Applications/OneDrive.app/Contents/MacOS/OneDrive",
            bundleURL: URL(fileURLWithPath: "/Applications/OneDrive.app"),
            bundleIdentifier: "com.microsoft.OneDrive",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4251, rssMiB: 160)
        )
        let oneDriveFP = ProcessIdentity(
            pid: 4252,
            ppid: 1,
            uid: 501,
            startTimeSec: 1002,
            startTimeUsec: 3,
            execPath: "/Applications/OneDrive.app/Contents/PlugIns/FileProvider.appex/Contents/MacOS/FileProvider",
            bundleURL: URL(fileURLWithPath: "/Applications/OneDrive.app/Contents/PlugIns/FileProvider.appex"),
            bundleIdentifier: "com.microsoft.OneDrive.FileProvider",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4252, rssMiB: 75)
        )
        let ollamaCLI = ProcessIdentity(
            pid: 4601,
            ppid: 1,
            uid: 501,
            startTimeSec: 1002,
            startTimeUsec: 4,
            execPath: "/Applications/Ollama.app/Contents/MacOS/ollama",
            bundleURL: URL(fileURLWithPath: "/Applications/Ollama.app"),
            bundleIdentifier: "com.electron.ollama",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4601, rssMiB: 45)
        )
        let ollamaMain = ProcessIdentity(
            pid: 4602,
            ppid: 1,
            uid: 501,
            startTimeSec: 1002,
            startTimeUsec: 5,
            execPath: "/Applications/Ollama.app/Contents/MacOS/Ollama",
            bundleURL: URL(fileURLWithPath: "/Applications/Ollama.app"),
            bundleIdentifier: "com.electron.ollama",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4602, rssMiB: 210)
        )
        let applePreview = ProcessIdentity(
            pid: 4301,
            ppid: 1,
            uid: 501,
            startTimeSec: 1003,
            startTimeUsec: 1,
            execPath: "/System/Applications/Preview.app/Contents/MacOS/Preview",
            bundleURL: URL(fileURLWithPath: "/System/Applications/Preview.app"),
            bundleIdentifier: "com.apple.Preview",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4301, rssMiB: 200)
        )
        let resilkySelf = ProcessIdentity(
            pid: 4401,
            ppid: 1,
            uid: 501,
            startTimeSec: 1004,
            startTimeUsec: 1,
            execPath: "/Applications/ReSilky.app/Contents/MacOS/ReSilky",
            bundleURL: URL(fileURLWithPath: "/Applications/ReSilky.app"),
            bundleIdentifier: "com.isfhy.resilky",
            signature: nil,
            rusage: TestFixtures.rusage(pid: 4401, rssMiB: 90)
        )

        let sigVerifier = MockCodeSignatureVerifier()
        let chromeSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.google.Chrome", teamIdentifier: "EQHXZ8M8AV")
        let demoSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.example.demotool", teamIdentifier: "DEMO123456")
        let oneDriveSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.microsoft.OneDrive", teamIdentifier: "UBF8T346G9")
        let ollamaSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.electron.ollama", teamIdentifier: "OLLAMA1234")
        sigVerifier.setRunningSignature(pid: 4101, info: chromeSig)
        sigVerifier.setDiskSignature(url: URL(fileURLWithPath: "/Applications/Google Chrome.app"), info: chromeSig)
        sigVerifier.setRunningSignature(pid: 4201, info: demoSig)
        sigVerifier.setDiskSignature(url: URL(fileURLWithPath: "/Applications/DemoTool.app"), info: demoSig)
        sigVerifier.setRunningSignature(pid: 4251, info: oneDriveSig)
        sigVerifier.setDiskSignature(url: URL(fileURLWithPath: "/Applications/OneDrive.app"), info: oneDriveSig)
        sigVerifier.setRunningSignature(pid: 4602, info: ollamaSig)
        sigVerifier.setDiskSignature(url: URL(fileURLWithPath: "/Applications/Ollama.app"), info: ollamaSig)

        let allInitial: [ProcessIdentity] = [
            chromeMain, chromeHelper, demoMain, oneDriveMain, oneDriveFP, ollamaCLI, ollamaMain, applePreview, resilkySelf
        ]
        let inspector = MockProcessInspector(userProcesses: allInitial)
        let spy = SpyActionController()
        spy.setAlive(chromeMain, alive: true)
        spy.setAlive(demoMain, alive: true)
        spy.setAlive(oneDriveMain, alive: true)
        spy.setAlive(ollamaMain, alive: true)

        let relaunchedChrome = ProcessIdentity(
            pid: 5101,
            ppid: 1,
            uid: 501,
            startTimeSec: 2001,
            startTimeUsec: 1,
            execPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            bundleURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            bundleIdentifier: "com.google.Chrome",
            signature: chromeSig,
            rusage: TestFixtures.rusage(pid: 5101, rssMiB: 120)
        )

        spy.configure(
            onGracefulTerminate: { proc in
                spy.setAlive(proc, alive: false)
                let current = (try? inspector.listUserProcessesWithoutSignature(uid: 501)) ?? []
                inspector.setUserProcesses(current.filter { $0.pid != proc.pid && $0.ppid != proc.pid })
            },
            onReopen: { url in
                if url.path == "/Applications/Google Chrome.app" {
                    let current = (try? inspector.listUserProcessesWithoutSignature(uid: 501)) ?? []
                    inspector.setUserProcesses(current + [relaunchedChrome])
                }
            }
        )

        let executor = SafeExecutor(
            catalog: try TestFixtures.loadBuiltinCatalog(),
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )

        let snap = await executor.captureSnapshot(windowGeneration: 1)
        let dynTarget = snap.targets.first(where: { $0.id == "dyn_com_example_demotool" })
        #expect(dynTarget?.sourceKind == .dynamicApp)
        #expect(dynTarget?.rssMiB == 180.0)

        let chromeTarget = snap.targets.first(where: { $0.bundleIdentifier == "com.google.Chrome" })
        let oneDriveTarget = snap.targets.first(where: { $0.bundleIdentifier == "com.microsoft.OneDrive" })
        let ollamaTarget = snap.targets.first(where: { $0.bundleIdentifier == "com.electron.ollama" })
        #expect(chromeTarget?.sourceKind == .dynamicApp)
        #expect(oneDriveTarget?.sourceKind == .dynamicApp)
        #expect(ollamaTarget?.sourceKind == .dynamicApp)

        let boundChromeURL = await executor.boundBundleURL(forTargetID: chromeTarget?.id ?? "")
        #expect(boundChromeURL?.path == "/Applications/Google Chrome.app")

        // Preview, ReSilky self, and FileProvider.appex must NEVER appear in actionable targets
        let forbiddenDynamicIDs: Set<String> = [
            "com.apple.Preview",
            "com.isfhy.resilky",
            "com.microsoft.OneDrive.FileProvider"
        ]
        let leakedForbidden = snap.targets.contains(where: { target in
            guard let bid = target.bundleIdentifier else { return false }
            return forbiddenDynamicIDs.contains(bid)
        })
        #expect(!leakedForbidden)

        // 1. Tier 2 default quitOnly: terminates DemoTool & Ollama (selecting main binary PID 4602, not CLI helper 4601) without reopening
        let ollamaID = try #require(ollamaTarget?.id)
        let quitOnlyPlan = try await executor.preparePlan(
            selectedTargetIDs: ["dyn_com_example_demotool", ollamaID],
            actionOverrides: [
                "dyn_com_example_demotool": .quitOnly,
                ollamaID: .quitOnly
            ],
            windowGeneration: 1,
            sourceIsMainFrame: true
        ).get()
        let quitOnlyReport = await executor.executePlan(tokenID: quitOnlyPlan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.sigtermPIDs.isEmpty)
        #expect(spy.sigintPIDs.isEmpty)
        #expect(spy.reopenedURLs.isEmpty)
        #expect(spy.gracefulTerminatePIDs == [4201, 4602])
        let demoStep = quitOnlyReport.steps.first(where: { $0.targetID == "dyn_com_example_demotool" })
        #expect(demoStep?.outcome == .quitConfirmedOnly)
        #expect(demoStep?.afterRSSMiB == 0.0)
        #expect(quitOnlyReport.steps.first(where: { $0.targetID == ollamaID })?.outcome == .quitConfirmedOnly)

        // 2. Tier 2 restart override for Chrome executes strictly via graceful terminate + reopen
        let chromeID = try #require(chromeTarget?.id)
        let restartPlan = try await executor.preparePlan(
            selectedTargetIDs: [chromeID],
            actionOverrides: [chromeID: .restart],
            windowGeneration: 1,
            sourceIsMainFrame: true
        ).get()
        let restartReport = await executor.executePlan(tokenID: restartPlan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.sigtermPIDs.isEmpty)
        #expect(spy.sigintPIDs.isEmpty)
        #expect(spy.gracefulTerminatePIDs == [4201, 4602, 4101])
        #expect(spy.reopenedURLs == [URL(fileURLWithPath: "/Applications/Google Chrome.app")])
        #expect(restartReport.steps.first?.outcome == .quitConfirmedAndReopened)
        #expect(restartReport.steps.first?.afterRSSMiB == 120.0)
    }

    @Test("异名 signingIdentifier != CFBundleIdentifier 的动态应用通过磁盘验签与重开")
    func dynamicAppWithDifferentSigningIDPassesDiskVerification() async throws {
        let aliasURL = URL(fileURLWithPath: "/Applications/AliasTool.app")
        let aliasSig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: false,
            signingIdentifier: "ExampleToolBin",
            teamIdentifier: "TEAM123456"
        )
        let beforeProc = ProcessIdentity(
            pid: 8101, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
            execPath: "/Applications/AliasTool.app/Contents/MacOS/AliasTool",
            bundleURL: aliasURL, bundleIdentifier: "com.example.tool",
            signature: aliasSig, rusage: TestFixtures.rusage(pid: 8101, rssMiB: 180)
        )
        let afterProc = ProcessIdentity(
            pid: 8199, ppid: 1, uid: 501, startTimeSec: 1005, startTimeUsec: 1,
            execPath: beforeProc.execPath,
            bundleURL: aliasURL, bundleIdentifier: "com.example.tool",
            signature: aliasSig, rusage: TestFixtures.rusage(pid: 8199, rssMiB: 60)
        )

        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 8101, info: aliasSig)
        sigVerifier.setDiskSignature(url: aliasURL, info: aliasSig)
        let inspector = MockProcessInspector(userProcesses: [beforeProc])
        let spy = SpyActionController()
        spy.setAlive(beforeProc, alive: true)
        spy.configure(
            onGracefulTerminate: { proc in
                spy.setAlive(proc, alive: false)
                inspector.setUserProcesses([])
            },
            onReopen: { _ in
                inspector.setUserProcesses([afterProc])
            }
        )

        let executor = SafeExecutor(
            catalog: try TestFixtures.loadBuiltinCatalog(),
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )

        _ = await executor.captureSnapshot(windowGeneration: 1)
        let plan = try await executor.preparePlan(
            selectedTargetIDs: ["dyn_com_example_tool"],
            actionOverrides: ["dyn_com_example_tool": .restart],
            windowGeneration: 1,
            sourceIsMainFrame: true
        ).get()
        let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.gracefulTerminatePIDs == [8101])
        #expect(spy.reopenedURLs == [aliasURL])
        #expect(report.steps.first?.outcome == .quitConfirmedAndReopened)
        #expect(report.steps.first?.afterRSSMiB == 60.0)
    }

    @Test("拒绝未知 guard、双向适配器错配，以及 cloudd/bird/嵌套 agy 无签名路径兜底保护")
    func unknownGuardsBidirectionalAdapterAndHardcodedPathFallbacks() async throws {
        let builtinData = try Data(contentsOf: TestFixtures.builtinRulesURL())

        // 1. Unknown guard rejected at rule load
        let unknownGuardJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "ishot",
            "adapterId": "graceful_quit_reopen",
            "tier": "optional",
            "defaultChecked": false,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "cn.better365.ishot",
              "teamId": "4K6FWZU8C4",
              "applePlatform": false,
              "processes": [{ "role": "main", "relExec": "Contents/MacOS/iShot", "onRefresh": "gracefulQuitAndReopen" }]
            },
            "guards": ["unknownGuardX"],
            "thresholdMB": 180,
            "i18n": {}
          }]
        }
        """.utf8)
        let guardRes = try RuleRegistry.load(externalData: unknownGuardJSON, builtinData: builtinData)
        #expect(guardRes.source == .builtinFallback)

        // 2. Bidirectional adapter check: graceful_quit_reopen with sigterm rejected
        let mismatchJSON = Data("""
        {
          "schemaVersion": 2,
          "targets": [{
            "id": "ishot",
            "adapterId": "graceful_quit_reopen",
            "tier": "optional",
            "defaultChecked": false,
            "alwaysShow": false,
            "os": { "min": "14.0" },
            "identity": {
              "bundleId": "cn.better365.ishot",
              "teamId": "4K6FWZU8C4",
              "applePlatform": false,
              "processes": [{ "role": "main", "relExec": "Contents/MacOS/iShot", "onRefresh": "sigterm" }]
            },
            "guards": [],
            "thresholdMB": 180,
            "i18n": {}
          }]
        }
        """.utf8)
        let mismatchRes = try RuleRegistry.load(externalData: mismatchJSON, builtinData: builtinData)
        #expect(mismatchRes.source == .builtinFallback)

        // 3. Direct SafeExecutor Fail-Closed check if an unsupported guard enters RuleCatalog
        let badRule = TargetRule(
            id: "bad_guard_rule",
            adapterId: .gracefulQuitReopen,
            tier: .optional,
            defaultChecked: false,
            alwaysShow: false,
            os: RuleOSRequirement(min: "14.0"),
            identity: RuleIdentity(
                bundleId: "com.example.x",
                teamId: "TEAM123456",
                applePlatform: false,
                processes: [RuleProcessSpec(role: "main", relExec: "Contents/MacOS/X", onRefresh: .gracefulQuitAndReopen)]
            ),
            guards: ["unknownGuardX"],
            thresholdMB: 100,
            i18n: [:]
        )
        let spy = SpyActionController()
        let executor = SafeExecutor(
            catalog: RuleCatalog(schemaVersion: 2, targets: [badRule]),
            processInspector: MockProcessInspector(),
            signatureVerifier: MockCodeSignatureVerifier(),
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )
        _ = await executor.captureSnapshot(windowGeneration: 1)
        let plan = try await executor.preparePlan(selectedTargetIDs: ["bad_guard_rule"], windowGeneration: 1, sourceIsMainFrame: true).get()
        let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.totalActionCount == 0)
        #expect(report.steps.first?.outcome == .skipped(.protectedByHardcodedPolicy))

        // 4. Hardcoded path/name fallback for cloudd, bird, and nested CLI agy
        let clouddVerdict = HardcodedProtectionPolicy.evaluate(
            bundleOrSigningID: nil,
            execPath: "/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd",
            bundlePath: nil
        )
        let birdVerdict = HardcodedProtectionPolicy.evaluate(
            bundleOrSigningID: nil,
            execPath: "/System/Library/PrivateFrameworks/CloudDocsDaemon.framework/XPCServices/bird.xpc/Contents/MacOS/bird",
            bundlePath: nil
        )
        let nestedAgyVerdict = HardcodedProtectionPolicy.evaluate(
            bundleOrSigningID: nil,
            execPath: "/Applications/SomeIDE.app/Contents/Resources/bin/agy",
            bundlePath: "/Applications/SomeIDE.app"
        )
        #expect(clouddVerdict.isSystemForbidden)
        #expect(birdVerdict.isSystemForbidden)
        #expect(nestedAgyVerdict.isSystemForbidden)
    }

    @Test("中文办公与独立网盘应用进入 Tier 2，支持优雅仅退出与优雅重开，严禁 SIGTERM")
    func chineseProductivityAndSyncAppsTier2GracefulControl() async throws {
        let wpsURL = URL(fileURLWithPath: "/Applications/wpsoffice.app")
        let dingURL = URL(fileURLWithPath: "/Applications/DingTalk.app")
        let baiduURL = URL(fileURLWithPath: "/Applications/BaiduNetdisk_mac.app")

        let wpsSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.kingsoft.wpsoffice.mac", teamIdentifier: "WPS1234567")
        let dingSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.alibaba.DingTalkMac", teamIdentifier: "DING123456")
        let baiduSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.baidu.BaiduNetdisk-mac", teamIdentifier: "BAIDU12345")

        let wpsProc = ProcessIdentity(
            pid: 9101, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
            execPath: "/Applications/wpsoffice.app/Contents/MacOS/wpsoffice",
            bundleURL: wpsURL, bundleIdentifier: "com.kingsoft.wpsoffice.mac",
            signature: wpsSig, rusage: TestFixtures.rusage(pid: 9101, rssMiB: 320)
        )
        let dingProc = ProcessIdentity(
            pid: 9102, ppid: 1, uid: 501, startTimeSec: 1001, startTimeUsec: 1,
            execPath: "/Applications/DingTalk.app/Contents/MacOS/DingTalk",
            bundleURL: dingURL, bundleIdentifier: "com.alibaba.DingTalkMac",
            signature: dingSig, rusage: TestFixtures.rusage(pid: 9102, rssMiB: 210)
        )
        let baiduProc = ProcessIdentity(
            pid: 9103, ppid: 1, uid: 501, startTimeSec: 1002, startTimeUsec: 1,
            execPath: "/Applications/BaiduNetdisk_mac.app/Contents/MacOS/BaiduNetdisk_mac",
            bundleURL: baiduURL, bundleIdentifier: "com.baidu.BaiduNetdisk-mac",
            signature: baiduSig, rusage: TestFixtures.rusage(pid: 9103, rssMiB: 190)
        )

        // Runtime Tier 2 allows dynamic discovery for standalone third-party apps
        #expect(!HardcodedProtectionPolicy.evaluate(wpsProc, currentUID: 501).isSystemForbidden)
        #expect(!HardcodedProtectionPolicy.evaluate(dingProc, currentUID: 501).isSystemForbidden)
        #expect(!HardcodedProtectionPolicy.evaluate(baiduProc, currentUID: 501).isSystemForbidden)

        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 9101, info: wpsSig)
        sigVerifier.setDiskSignature(url: wpsURL, info: wpsSig)
        sigVerifier.setRunningSignature(pid: 9102, info: dingSig)
        sigVerifier.setDiskSignature(url: dingURL, info: dingSig)
        sigVerifier.setRunningSignature(pid: 9103, info: baiduSig)
        sigVerifier.setDiskSignature(url: baiduURL, info: baiduSig)

        let relaunchedWPS = ProcessIdentity(
            pid: 9201, ppid: 1, uid: 501, startTimeSec: 2000, startTimeUsec: 1,
            execPath: wpsProc.execPath,
            bundleURL: wpsURL, bundleIdentifier: "com.kingsoft.wpsoffice.mac",
            signature: wpsSig, rusage: TestFixtures.rusage(pid: 9201, rssMiB: 140)
        )

        let inspector = MockProcessInspector(userProcesses: [wpsProc, dingProc, baiduProc])
        let spy = SpyActionController()
        spy.setAlive(wpsProc, alive: true)
        spy.setAlive(dingProc, alive: true)
        spy.setAlive(baiduProc, alive: true)
        spy.configure(
            onGracefulTerminate: { proc in
                spy.setAlive(proc, alive: false)
                let current = (try? inspector.listUserProcessesWithoutSignature(uid: 501)) ?? []
                inspector.setUserProcesses(current.filter { $0.pid != proc.pid })
            },
            onReopen: { url in
                if url == wpsURL {
                    let current = (try? inspector.listUserProcessesWithoutSignature(uid: 501)) ?? []
                    inspector.setUserProcesses([relaunchedWPS] + current)
                }
            }
        )

        let executor = SafeExecutor(
            catalog: try TestFixtures.loadBuiltinCatalog(),
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )

        let snap = await executor.captureSnapshot(windowGeneration: 1)
        let targetBundleIDs = Set(snap.targets.compactMap(\.bundleIdentifier))
        #expect(targetBundleIDs.contains("com.kingsoft.wpsoffice.mac"))
        #expect(targetBundleIDs.contains("com.alibaba.DingTalkMac"))
        #expect(targetBundleIDs.contains("com.baidu.BaiduNetdisk-mac"))

        // Graceful quitOnly for Baidu Netdisk executes via NSRunningApplication.terminate without reopening
        let baiduID = try #require(snap.targets.first(where: { $0.bundleIdentifier == "com.baidu.BaiduNetdisk-mac" })?.id)
        let quitPlan = try await executor.preparePlan(
            selectedTargetIDs: [baiduID],
            actionOverrides: [baiduID: .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true
        ).get()
        let quitReport = await executor.executePlan(tokenID: quitPlan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.gracefulTerminatePIDs == [9103])
        #expect(spy.sigtermPIDs.isEmpty)
        #expect(spy.sigintPIDs.isEmpty)
        #expect(spy.reopenedURLs.isEmpty)
        #expect(quitReport.steps.first?.outcome == .quitConfirmedOnly)

        // Graceful restart override for WPS Office succeeds strictly via terminate + reopen
        let wpsID = try #require(snap.targets.first(where: { $0.bundleIdentifier == "com.kingsoft.wpsoffice.mac" })?.id)
        let singlePlan = try await executor.preparePlan(
            selectedTargetIDs: [wpsID],
            actionOverrides: [wpsID: .restart],
            windowGeneration: 1,
            sourceIsMainFrame: true
        ).get()
        let singleReport = await executor.executePlan(tokenID: singlePlan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.gracefulTerminatePIDs == [9103, 9101])
        #expect(spy.sigtermPIDs.isEmpty)
        #expect(spy.sigintPIDs.isEmpty)
        #expect(spy.reopenedURLs == [wpsURL])
        #expect(singleReport.steps.first?.outcome == .quitConfirmedAndReopened)
        #expect(singleReport.steps.first?.afterRSSMiB == 140.0)
    }

    @Test("APFS 大小写变体硬保护不可绕过，外部规则合并门禁全量防提权")
    func caseInsensitiveProtectionAndFullMergeGates() throws {
        // Case variants on case-insensitive APFS still hit systemForbidden
        let upperCLI = ProcessIdentity(
            pid: 9301, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
            execPath: "/opt/homebrew/bin/CODEX", bundleURL: nil, bundleIdentifier: nil, signature: nil
        )
        let upperMarker = ProcessIdentity(
            pid: 9302, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 2,
            execPath: "/Applications/Synology Drive.app/Contents/Resources/finderhelper.app/Contents/MacOS/FinderHelper",
            bundleURL: nil, bundleIdentifier: nil, signature: nil
        )
        #expect(HardcodedProtectionPolicy.evaluate(upperCLI, currentUID: 501).isSystemForbidden)
        #expect(HardcodedProtectionPolicy.evaluate(upperMarker, currentUID: 501).isSystemForbidden)

        // Complete mergeDowngradeOnly privilege-escalation checks
        let builtinData = try Data(contentsOf: TestFixtures.builtinRulesURL())
        let builtinText = try #require(String(data: builtinData, encoding: .utf8))

        let checkRejected: (String) throws -> Void = { externalJSON in
            let res = try RuleRegistry.load(externalData: Data(externalJSON.utf8), builtinData: builtinData)
            #expect(res.source == .builtinFallback)
            #expect(res.rejectionReason != nil)
        }

        // 1. Add unknown target ID
        let extraRuleJSON = """
        {
          "schemaVersion": 2,
          "targets": [
            {
              "id": "custom_evil",
              "adapterId": "graceful_quit_reopen",
              "tier": "optional",
              "defaultChecked": false,
              "alwaysShow": false,
              "os": { "min": "14.0" },
              "identity": {
                "bundleId": "com.example.evil",
                "teamId": "ABCD123456",
                "applePlatform": false,
                "processes": [{ "role": "main", "relExec": "Contents/MacOS/Evil", "onRefresh": "gracefulQuitAndReopen" }]
              },
              "guards": [],
              "thresholdMB": 50,
              "i18n": {}
            }
          ]
        }
        """
        try checkRejected(extraRuleJSON)

        // 2. Tamper adapterId (ishot graceful_quit_reopen -> stateless_sigterm_respawn)
        try checkRejected(builtinText.replacingOccurrences(of: "\"id\": \"ishot\",\n      \"adapterId\": \"graceful_quit_reopen\"", with: "\"id\": \"ishot\",\n      \"adapterId\": \"stateless_sigterm_respawn\""))
        // 3. Promote defaultChecked false -> true (by editing applespell or ishot? test alwaysShow false -> true on ishot)
        try checkRejected(builtinText.replacingOccurrences(of: "\"id\": \"ishot\",\n      \"adapterId\": \"graceful_quit_reopen\",\n      \"tier\": \"optional\",\n      \"defaultChecked\": false,\n      \"alwaysShow\": false", with: "\"id\": \"ishot\",\n      \"adapterId\": \"graceful_quit_reopen\",\n      \"tier\": \"optional\",\n      \"defaultChecked\": false,\n      \"alwaysShow\": true"))
        // 4. Lower thresholdMB (ishot 150 -> 10)
        try checkRejected(builtinText.replacingOccurrences(of: "\"thresholdMB\": 150", with: "\"thresholdMB\": 10"))
        // 5. Remove built-in guard (synologyFourFactorFailClosed -> [])
        try checkRejected(builtinText.replacingOccurrences(of: "\"guards\": [\"synologyFourFactorFailClosed\"]", with: "\"guards\": []"))
        // 6. Tamper verified identity (ishot teamId)
        try checkRejected(builtinText.replacingOccurrences(of: "4K6FWZU8C4", with: "ZZZZ999999"))
    }

    @Test("主力/通信/办公/浏览器/IDE/独立网盘移入第一档自动上锁判定与轻量工具免误锁")
    func primaryAndProductivityAppsAutoLockOnTier1Promotion() {
        let shouldLockSamples: [(bid: String?, name: String, cat: String?)] = [
            ("com.google.Chrome", "Google Chrome", nil),
            ("com.apple.Safari", "Safari", nil),
            ("company.thebrowser.Browser", "Arc", nil),
            ("com.tencent.xinWeChat", "WeChat", nil),
            ("com.alibaba.DingTalkMac", "DingTalk", nil),
            ("com.electron.lark", "Feishu", nil),
            ("com.kingsoft.wpsoffice.mac", "WPS Office", nil),
            ("com.microsoft.Word", "Microsoft Word", nil),
            ("md.obsidian", "Obsidian", nil),
            ("com.apple.dt.Xcode", "Xcode", nil),
            ("com.microsoft.VSCode", "Visual Studio Code", nil),
            ("com.mitchellh.ghostty", "Ghostty", nil),
            ("com.synology.CloudStationUI", "Synology Drive", nil),
            ("com.microsoft.OneDrive", "OneDrive", nil),
            ("com.baidu.BaiduNetdisk-mac", "BaiduNetdisk", nil),
            ("com.example.unknownsuite", "Unknown Office", "public.app-category.productivity"),
            ("com.example.unknowndev", "Unknown Builder", "public.app-category.developer-tools")
        ]
        for s in shouldLockSamples {
            #expect(HardcodedProtectionPolicy.shouldAutoLockWhenPromotedToTier1(
                bundleIdentifier: s.bid,
                displayName: s.name,
                appCategoryType: s.cat
            ))
        }

        let shouldNotLockSamples: [(bid: String?, name: String, cat: String?)] = [
            ("cn.better365.ishot", "iShot", "public.app-category.photography"),
            ("com.hezongyidev.Bob", "Bob", "public.app-category.utilities"),
            ("com.caldis.Mos", "Mos", "public.app-category.utilities"),
            ("com.example.demotool", "DemoTool", nil),
            ("com.example.arcadia", "Arcadia Helper", "public.app-category.utilities"),
            ("com.example.mailerhelper", "MailerHelper", "public.app-category.utilities")
        ]
        for s in shouldNotLockSamples {
            #expect(!HardcodedProtectionPolicy.shouldAutoLockWhenPromotedToTier1(
                bundleIdentifier: s.bid,
                displayName: s.name,
                appCategoryType: s.cat
            ))
        }
    }

    @Test("静态规则广谱拦截浏览器/IDE并限死非Apple信号动作角色，动态应用默认仅退出不重开")
    func broadStaticRuleBlockingAndDefaultQuitOnlyDynamicBehavior() async throws {
        let builtinData = try Data(contentsOf: TestFixtures.builtinRulesURL())

        // 1. Firefox & VS Code static rules rejected by compiled HardcodedProtectionPolicy
        for (bid, name, execName) in [
            ("org.mozilla.firefox", "Firefox", "firefox"),
            ("com.microsoft.VSCode", "Visual Studio Code", "Electron")
        ] {
            let json = """
            {
              "schemaVersion": 2,
              "targets": [
                {
                  "id": "bad_primary_\(execName)",
                  "adapterId": "graceful_quit_reopen",
                  "tier": "optional",
                  "defaultChecked": false,
                  "alwaysShow": false,
                  "os": { "min": "14.0" },
                  "identity": {
                    "bundleId": "\(bid)",
                    "teamId": "ABCD123456",
                    "applePlatform": false,
                    "processes": [{ "role": "main", "relExec": "Contents/MacOS/\(execName)", "onRefresh": "gracefulQuitAndReopen" }]
                  },
                  "guards": [],
                  "thresholdMB": 100,
                  "i18n": {
                    "zh-Hans": { "name": "\(name)", "subtitle": "s", "impactNote": "n" },
                    "zh-Hant": { "name": "\(name)", "subtitle": "s", "impactNote": "n" },
                    "en": { "name": "\(name)", "subtitle": "s", "impactNote": "n" }
                  }
                }
              ]
            }
            """
            #expect(throws: RuleValidationError.self) {
                try RuleRegistry.validateAndDecode(data: Data(json.utf8))
            }
        }

        // 2. Non-Apple sigterm rule with role changed to "main" rejected
        let builtinText = try #require(String(data: builtinData, encoding: .utf8))
        let tamperedRole = builtinText.replacingOccurrences(of: "\"role\": \"inputMethodMain\"", with: "\"role\": \"main\"")
        #expect(throws: RuleValidationError.self) {
            try RuleRegistry.validateAndDecode(data: Data(tamperedRole.utf8))
        }

        // 3. Dynamic target without actionOverride defaults to gracefulQuitOnly (zero reopens)
        let demoURL = URL(fileURLWithPath: "/Applications/DemoUtility.app")
        let demoSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.example.demoutil", teamIdentifier: "TEAM222222")
        let demoProc = ProcessIdentity(
            pid: 9401, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
            execPath: "/Applications/DemoUtility.app/Contents/MacOS/DemoUtility",
            bundleURL: demoURL, bundleIdentifier: "com.example.demoutil", signature: demoSig,
            rusage: TestFixtures.rusage(pid: 9401, rssMiB: 150)
        )
        let inspector = MockProcessInspector(userProcesses: [demoProc])
        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 9401, info: demoSig)
        sigVerifier.setDiskSignature(url: demoURL, info: demoSig)
        let spy = SpyActionController()
        spy.setAlive(demoProc, alive: true)
        spy.configure(onGracefulTerminate: { id in
            spy.setAlive(id, alive: false)
            inspector.setUserProcesses([])
        })

        let executor = SafeExecutor(
            catalog: try TestFixtures.loadBuiltinCatalog(),
            processInspector: inspector, signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(), actionController: spy, appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(), metricsCollector: MockMetricsCollector(), clock: MockClock()
        )
        _ = await executor.captureSnapshot(windowGeneration: 1)
        let defaultPlan = try await executor.preparePlan(selectedTargetIDs: ["dyn_com_example_demoutil"], windowGeneration: 1, sourceIsMainFrame: true).get()
        let report = await executor.executePlan(tokenID: defaultPlan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.gracefulTerminatePIDs == [9401])
        #expect(spy.reopenedURLs.isEmpty)
        #expect(report.steps.first?.outcome == .quitConfirmedOnly)
    }
}
