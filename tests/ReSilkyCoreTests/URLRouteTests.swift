// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
@testable import ReSilkyCore

@Suite("resilky:// URL 路由解析与安全防注入门禁")
struct URLRouteTests {
    @Test("合法路由解析：Tab 跳转、安全刷新预选与急救单点定位")
    func validRoutes() throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()

        let openHome = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://open")))
        #expect(openHome.action == .openTab(tab: .home, subtab: nil))
        #expect(openHome.requiresManualConfirmation == true)
        #expect(openHome.strippedUnsafeParams.isEmpty)

        let bareHome = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://")))
        #expect(bareHome.action == .openTab(tab: .home, subtab: nil))

        let statusProtected = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://status?subtab=protected")))
        #expect(statusProtected.action == .openTab(tab: .status, subtab: .protected))

        let cleanupTargets = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://cleanup")))
        #expect(cleanupTargets.action == .openTab(tab: .targets, subtab: nil))

        let settingsRoute = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://settings")))
        #expect(settingsRoute.action == .openTab(tab: .settings, subtab: nil))

        let logsRoute = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://logs")))
        #expect(logsRoute.action == .openTab(tab: .logs, subtab: nil))

        let overviewRoute = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://overview")))
        #expect(overviewRoute.action == .openTab(tab: .overview, subtab: nil))

        let rescueRoute = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://rescue")))
        #expect(rescueRoute.action == .openTab(tab: .rescue, subtab: nil))

        let refreshSafe = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://refresh?preset=safe")))
        #expect(refreshSafe.action == .prepareRefresh(presetSafe: true, requestedTargetIDs: []))
        #expect(refreshSafe.requiresManualConfirmation == true)

        let refreshTargets = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://refresh?targets=quicklook,dock")))
        #expect(refreshTargets.action == .prepareRefresh(presetSafe: false, requestedTargetIDs: ["quicklook", "dock"]))

        let repairFinder = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://repair?target=finder")))
        #expect(repairFinder.action == .prepareRepair(targetID: "finder"))
        #expect(ReSilkyURLRouter.validateRepairTargetID("finder", against: catalog) == "finder")
        #expect(ReSilkyURLRouter.validateRepairTargetID("quicklook", against: catalog) == nil)
    }

    @Test("安全防注入：剥离免确认与强杀参数、拒绝非白名单或主力进程、阻断超长与非法路径")
    func securityAndSanitizationGuards() throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()

        // 1. Wrong scheme & unsupported route
        let wrongScheme = ReSilkyURLRouter.parse(try #require(URL(string: "https://refresh?preset=safe")))
        #expect(wrongScheme.action == .invalid(reason: "invalid_scheme"))

        let unknownHost = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://exec_shell")))
        #expect(unknownHost.action == .invalid(reason: "unsupported_route"))

        // 2. Oversized URL (> 512 bytes)
        let padding = String(repeating: "a", count: 520)
        let oversized = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://refresh?targets=\(padding)")))
        #expect(oversized.action == .invalid(reason: "url_too_long"))

        // 3. Path traversal / XSS characters
        let traversal = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://open/../../etc/passwd")))
        #expect(traversal.action == .invalid(reason: "invalid_path"))

        let xssTargets = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://refresh?targets=%3Cscript%3E,quicklook")))
        #expect(xssTargets.action == .prepareRefresh(presetSafe: false, requestedTargetIDs: ["quicklook"]))

        // 4. Strip auto/force/silent/kill bypass params and enforce manual confirmation
        let bypassAttempt = ReSilkyURLRouter.parse(
            try #require(URL(string: "resilky://refresh?preset=safe&auto=1&force=true&silent=1&kill=yes"))
        )
        #expect(bypassAttempt.action == .prepareRefresh(presetSafe: true, requestedTargetIDs: []))
        #expect(bypassAttempt.strippedUnsafeParams == ["auto", "force", "silent", "kill"])
        #expect(bypassAttempt.requiresManualConfirmation == true)

        // 5. Filter out WindowServer, main_chrome, repair tier (finder), unknown IDs
        let filtered = ReSilkyURLRouter.filterRefreshTargetIDs(
            ["WindowServer", "main_chrome", "finder", "quicklook", "dyn_abc123"],
            against: catalog,
            availableDynamicIDs: ["dyn_abc123"]
        )
        #expect(filtered == ["quicklook", "dyn_abc123"])

        // 6. Reject main_chrome in repair route
        let repairMain = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://repair?target=main_chrome")))
        #expect(repairMain.action == .prepareRepair(targetID: nil))
        #expect(ReSilkyURLRouter.validateRepairTargetID("main_chrome", against: catalog) == nil)

        // 7. Explicit targets= with only invalid targets must NOT fall back to presetSafe=true
        let invalidExplicit = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://refresh?targets=main_chrome,WindowServer")))
        #expect(invalidExplicit.action == .prepareRefresh(presetSafe: false, requestedTargetIDs: ["WindowServer"]))
        #expect(ReSilkyURLRouter.filterRefreshTargetIDs(["WindowServer"], against: catalog).isEmpty)

        let bareRefresh = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://refresh")))
        #expect(bareRefresh.action == .prepareRefresh(presetSafe: true, requestedTargetIDs: []))

        let presetWithBadTarget = ReSilkyURLRouter.parse(try #require(URL(string: "resilky://refresh?preset=safe&targets=WindowServer")))
        #expect(presetWithBadTarget.action == .prepareRefresh(presetSafe: true, requestedTargetIDs: ["WindowServer"]))
    }
}
