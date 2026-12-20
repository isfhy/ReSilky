// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import ReSilkyCore

private final class FlippedPopoverView: NSView {
    override var isFlipped: Bool { true }
}

private final class PopoverButton: NSButton {
    var bgPair: (NSColor, NSColor) = (.clear, .clear)
    var bdPair: (NSColor, NSColor) = (.clear, .clear)
    var fgPair: (NSColor, NSColor)?
    var hovered = false

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        (!isHidden && isEnabled && bounds.contains(convert(point, from: superview))) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        paint()
    }

    func paint() {
        guard let layer else { return }
        let hi = isEnabled && hovered
        layer.backgroundColor = (hi ? bgPair.1 : bgPair.0).cgColor
        layer.borderColor = (hi ? bdPair.1 : bdPair.0).cgColor
        if let fgPair {
            let color = hi ? fgPair.1 : fgPair.0
            contentTintColor = color
            if !title.isEmpty {
                attributedTitle = NSAttributedString(
                    string: title,
                    attributes: [.font: font ?? .systemFont(ofSize: 12), .foregroundColor: color]
                )
            }
        }
    }
}

struct MenuBarRecoveryItem: Equatable {
    enum Kind: String {
        case recover
        case reopen
    }
    let targetID: String
    let displayName: String
    let kind: Kind
}

struct MenuBarFeedbackBanner {
    let tone: String
    let title: String
    let detail: String
    let items: [MenuBarRecoveryItem]
}

@MainActor
final class MenuBarPopoverController: NSViewController {
    private let snapshot: SystemSnapshot?
    private let preferences: AppPreferencesStore.StoredPreferences
    private let lang: String
    private let isDark: Bool
    private let isRefreshing: Bool
    private let snapshotID: UInt64?
    private let snapshotAnchor: Date?
    private let recentFeedback: MenuBarFeedbackBanner?
    private let resolvedBatchSelection: ResolvedTier1Selection?
    private let isExternalSelectionActive: Bool
    private let isExternalSelectionExpired: Bool
    var onAction: ((String, [String], [String: String], UInt64?, Date?) -> Void)?
    var onDismissFeedback: (() -> Void)?

    private var batchCandidateIDs: [String] = []
    private var batchActionOverrides: [String: String] = [:]

    init(
        snapshot: SystemSnapshot?,
        preferences: AppPreferencesStore.StoredPreferences,
        lang: String,
        isDark: Bool,
        isRefreshing: Bool = false,
        snapshotID: UInt64? = nil,
        snapshotAnchor: Date? = nil,
        recentFeedback: MenuBarFeedbackBanner? = nil,
        resolvedBatchSelection: ResolvedTier1Selection? = nil,
        isExternalSelectionActive: Bool = false,
        isExternalSelectionExpired: Bool = false
    ) {
        self.snapshot = snapshot
        self.preferences = preferences
        self.lang = lang
        self.isDark = isDark
        self.isRefreshing = isRefreshing
        self.snapshotID = snapshotID
        self.snapshotAnchor = snapshotAnchor
        self.recentFeedback = recentFeedback
        self.resolvedBatchSelection = resolvedBatchSelection
        self.isExternalSelectionActive = isExternalSelectionActive
        self.isExternalSelectionExpired = isExternalSelectionExpired
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @inline(never)
    private func L(_ zhHans: String, _ zhHant: String, _ en: String) -> String {
        switch lang {
        case "zh-Hant": return zhHant
        case "en": return en
        default: return zhHans
        }
    }

    private func targetKey(for target: TargetSnapshot) -> String {
        if target.hasMultiCopyConflict { return target.id }
        if let bid = target.bundleIdentifier, !bid.isEmpty { return bid }
        return target.id
    }

    private func displayName(for target: TargetSnapshot) -> String {
        switch lang {
        case "zh-Hant": return target.i18nZhHant.name.isEmpty ? target.i18nZh.name : target.i18nZhHant.name
        case "en": return target.i18nEn.name.isEmpty ? target.i18nZh.name : target.i18nEn.name
        default: return target.i18nZh.name
        }
    }

    private static func fmtMiB(_ mb: Double) -> String {
        mb >= 1024.0 ? String(format: "%.2f GB", mb / 1024.0) : "\(Int(mb.rounded())) MB"
    }

    private static func hex(_ rgb: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: a
        )
    }

    private func styleView(_ v: NSView, bg: NSColor, bd: NSColor = .clear, r: CGFloat = 0, bw: CGFloat = 0) {
        v.wantsLayer = true
        v.layer?.backgroundColor = bg.cgColor
        v.layer?.cornerRadius = r
        v.layer?.borderWidth = bw
        if bw > 0 { v.layer?.borderColor = bd.cgColor }
    }

    private func sym(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    private func addLabel(
        to parent: NSView,
        text: String,
        frame: NSRect,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        color: NSColor,
        align: NSTextAlignment = .left,
        mono: Bool = false
    ) {
        let f = NSTextField(labelWithString: text)
        f.font = mono ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        f.textColor = color
        f.alignment = align
        f.lineBreakMode = .byTruncatingTail
        f.frame = frame
        parent.addSubview(f)
    }

    private func addBtn(
        to parent: NSView,
        frame: NSRect,
        title: String,
        size: CGFloat,
        weight: NSFont.Weight,
        align: NSTextAlignment,
        action: Selector,
        symbol: String? = nil,
        bg: (NSColor, NSColor) = (.clear, .clear),
        bd: (NSColor, NSColor) = (.clear, .clear),
        fg: (NSColor, NSColor)? = nil,
        r: CGFloat = 0,
        bw: CGFloat = 0,
        id: String? = nil,
        enabled: Bool = true
    ) -> PopoverButton {
        let b = PopoverButton(frame: frame)
        b.isBordered = false
        b.setButtonType(.momentaryChange)
        b.isEnabled = enabled
        b.title = (symbol != nil && !title.isEmpty) ? " " + title : title
        b.font = .systemFont(ofSize: size, weight: weight)
        b.alignment = align
        b.target = self
        b.action = action
        if let id { b.identifier = NSUserInterfaceItemIdentifier(id) }
        if let symbol {
            b.image = sym(symbol, size - 0.5, weight == .bold ? .semibold : .medium)
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true
        }
        b.bgPair = bg
        b.bdPair = bd
        b.fgPair = fg
        styleView(b, bg: bg.0, bd: bd.0, r: r, bw: bw)
        b.paint()
        parent.addSubview(b)
        return b
    }

    override func loadView() {
        let width: CGFloat = 344
        let pad: CGFloat = 14
        let innerW = width - pad * 2
        let root = FlippedPopoverView(frame: NSRect(x: 0, y: 0, width: width, height: 360))
        styleView(root, bg: Self.hex(isDark ? 0x1F242C : 0xF8FAFD, isDark ? 0.72 : 0.78))

        let txt1 = Self.hex(isDark ? 0xF4F6FA : 0x0F172A)
        let txt2 = Self.hex(isDark ? 0xB8C2D1 : 0x475569)
        let txt3 = Self.hex(isDark ? 0x8D99AD : 0x64748B)
        let accent = Self.hex(isDark ? 0x34D399 : 0x047857)
        let dotGreen = Self.hex(isDark ? 0x10B981 : 0x059669)

        let cardBg = Self.hex(isDark ? 0x313743 : 0xFFFFFF, isDark ? 0.86 : 0.90)
        let cardHi = Self.hex(isDark ? 0x3C4452 : 0xFFFFFF, isDark ? 0.96 : 1.0)
        let cardBd = Self.hex(isDark ? 0xFFFFFF : 0x0F172A, isDark ? 0.10 : 0.08)
        let cardBdHi = Self.hex(isDark ? 0xFFFFFF : 0x0F172A, isDark ? 0.18 : 0.15)
        let softBg = Self.hex(isDark ? 0xFFFFFF : 0x0F172A, isDark ? 0.085 : 0.055)
        let softHi = Self.hex(isDark ? 0xFFFFFF : 0x0F172A, isDark ? 0.16 : 0.105)
        let softBd = Self.hex(isDark ? 0xFFFFFF : 0x0F172A, isDark ? 0.12 : 0.09)
        let iconBg = Self.hex(isDark ? 0xFFFFFF : 0xF1F5F9, isDark ? 0.075 : 0.95)
        let iconBd = Self.hex(isDark ? 0xFFFFFF : 0x0F172A, isDark ? 0.10 : 0.075)
        let iconFg = Self.hex(isDark ? 0xDCE3EE : 0x334155)

        var y: CGFloat = 14

        // 1. Header Row
        let iconView = NSImageView(frame: NSRect(x: pad, y: y + 2, width: 30, height: 30))
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        styleView(iconView, bg: .clear, r: 7.5)
        iconView.layer?.masksToBounds = true
        root.addSubview(iconView)

        let metrics = isRefreshing ? nil : snapshot?.availability.metrics
        let isAvail = !isRefreshing && (snapshot?.availability.isAvailable == true)
        let isBusy: Bool
        if let m = metrics {
            let cores = max(1, m.cpuCores)
            let loadRatio = Int(((m.load1m / Double(cores)) * 100.0).rounded())
            isBusy = (m.memoryFreePercent < 25 || loadRatio > 80 || m.windowServerCPUPercent > 85.0)
        } else {
            isBusy = false
        }
        let dotColor = isRefreshing ? Self.hex(0x64748B) : ((isAvail && !isBusy) ? dotGreen : Self.hex(0xF59E0B))

        let dotHalo = NSView(frame: NSRect(x: pad + 39, y: y + 4, width: 10, height: 10))
        styleView(dotHalo, bg: dotColor.withAlphaComponent(0.24), r: 5)
        let dotCore = NSView(frame: NSRect(x: 2, y: 2, width: 6, height: 6))
        styleView(dotCore, bg: dotColor, r: 3)
        dotHalo.addSubview(dotCore)
        root.addSubview(dotHalo)

        let statusStr: String
        if isRefreshing {
            statusStr = L("正在读取最新状态…", "正在讀取最新狀態…", "Refreshing status…")
        } else if snapshot == nil {
            statusStr = L("采样初始化中", "取樣初始化中", "Initializing")
        } else if !isAvail {
            statusStr = L("指标不可用", "指標不可用", "Metrics Unavailable")
        } else if isBusy {
            statusStr = L("系统负载略高", "系統負載略高", "Elevated Load")
        } else {
            statusStr = L("系统运行平稳", "系統運行平穩", "System Normal")
        }
        addLabel(to: root, text: statusStr, frame: NSRect(x: pad + 54, y: y, width: 174, height: 18), size: 13, weight: .bold, color: txt1)

        let uptimeStr: String
        if let sec = metrics?.uptimeSeconds {
            let days = sec / 86400
            let hrs = (sec % 86400) / 3600
            if lang == "en" {
                uptimeStr = days > 0 ? "Up \(days)d \(hrs)h" : "Up \(hrs)h"
            } else {
                uptimeStr = days > 0 ? "未重启 \(days)天 \(hrs)小时" : "未重启 \(hrs)小时"
            }
        } else {
            uptimeStr = isRefreshing ? L("同步当前运行实例", "同步目前執行實例", "Syncing live apps") : "--"
        }
        addLabel(to: root, text: uptimeStr, frame: NSRect(x: pad + 39, y: y + 19, width: 188, height: 14), size: 11, color: txt2, mono: true)

        let pctStr = metrics.map { "\($0.memoryFreePercent)%" } ?? "--%"
        addLabel(to: root, text: pctStr, frame: NSRect(x: width - pad - 82, y: y - 1, width: 82, height: 22), size: 17.5, weight: .heavy, color: accent, align: .right, mono: true)
        addLabel(to: root, text: L("可用内存", "可用記憶體", "Free RAM"), frame: NSRect(x: width - pad - 82, y: y + 20, width: 82, height: 13), size: 10, weight: .medium, color: txt3, align: .right)
        y += 46

        // 1.5 Optional Recent Headless Feedback Banner (multi-item independent recovery)
        if let fb = recentFeedback {
            let fbColor: NSColor
            switch fb.tone {
            case "ok": fbColor = dotGreen
            case "err": fbColor = Self.hex(0xEF4444)
            default: fbColor = Self.hex(0xF59E0B)
            }
            let rowH: CGFloat = 26
            let visibleRows = min(fb.items.count, 4)
            let itemsAreaH: CGFloat = fb.items.isEmpty ? 0 : (CGFloat(visibleRows) * rowH + 6)
            let bannerH: CGFloat = 46 + itemsAreaH
            let fbCard = FlippedPopoverView(frame: NSRect(x: pad, y: y, width: innerW, height: bannerH))
            styleView(fbCard, bg: cardBg, bd: fbColor.withAlphaComponent(0.45), r: 10, bw: 1)

            let fbDot = NSView(frame: NSRect(x: 11, y: 14, width: 7, height: 7))
            styleView(fbDot, bg: fbColor, r: 3.5)
            fbCard.addSubview(fbDot)

            addLabel(to: fbCard, text: fb.title, frame: NSRect(x: 24, y: 9, width: innerW - 54, height: 16), size: 11.5, weight: .bold, color: txt1)
            addLabel(to: fbCard, text: fb.detail, frame: NSRect(x: 24, y: 26, width: innerW - 36, height: 16), size: 10.5, color: txt2)

            let closeBtn = addBtn(
                to: fbCard,
                frame: NSRect(x: innerW - 26, y: 6, width: 20, height: 20),
                title: "×",
                size: 13,
                weight: .semibold,
                align: .center,
                action: #selector(handleDismissFeedback),
                fg: (txt3, txt1),
                r: 5
            )
            closeBtn.setAccessibilityLabel(L("关闭执行结果提示", "關閉執行結果提示", "Dismiss result notice"))

            if !fb.items.isEmpty {
                let listW = innerW - 22
                let totalListH = CGFloat(fb.items.count) * rowH
                let container = FlippedPopoverView(frame: NSRect(x: 0, y: 0, width: listW, height: totalListH))
                for (idx, item) in fb.items.enumerated() {
                    let rowY = CGFloat(idx) * rowH
                    let isRecover = (item.kind == .recover)
                    let itemColor = isRecover ? Self.hex(0xEF4444) : accent
                    let dot = NSView(frame: NSRect(x: 4, y: rowY + 9, width: 6, height: 6))
                    styleView(dot, bg: itemColor, r: 3)
                    container.addSubview(dot)

                    let prefix = isRecover ? L("重开失败：", "重開失敗：", "Failed: ") : L("已退出：", "已結束：", "Quit: ")
                    addLabel(
                        to: container,
                        text: prefix + item.displayName,
                        frame: NSRect(x: 15, y: rowY + 4, width: listW - 102, height: 18),
                        size: 10.5,
                        weight: .medium,
                        color: txt1
                    )
                    let btnTitle = isRecover ? L("恢复", "還原", "Recover") : L("重开", "重開", "Reopen")
                    let actionSel = isRecover ? #selector(handleRecoverTarget(_:)) : #selector(handleReopenTarget(_:))
                    let recoveryEnabled = !isRefreshing
                    let actBtn = addBtn(
                        to: container,
                        frame: NSRect(x: listW - 82, y: rowY + 2, width: 78, height: 22),
                        title: btnTitle,
                        size: 10.5,
                        weight: .semibold,
                        align: .center,
                        action: actionSel,
                        bg: isRecover ? (itemColor.withAlphaComponent(0.18), itemColor.withAlphaComponent(0.28)) : (softBg, softHi),
                        bd: isRecover ? (itemColor.withAlphaComponent(0.45), itemColor.withAlphaComponent(0.65)) : (softBd, cardBdHi),
                        fg: (recoveryEnabled ? txt1 : txt3, txt1),
                        r: 6,
                        bw: 1,
                        id: item.targetID,
                        enabled: recoveryEnabled
                    )
                    actBtn.alphaValue = recoveryEnabled ? 1.0 : 0.55
                    actBtn.setAccessibilityLabel(
                        isRecover
                            ? L("手动恢复 ", "手動還原 ", "Recover ") + item.displayName
                            : L("重新打开 ", "重新開啟 ", "Reopen ") + item.displayName
                    )
                }

                if fb.items.count > 4 {
                    let scroll = NSScrollView(frame: NSRect(x: 11, y: 45, width: listW, height: itemsAreaH - 6))
                    scroll.drawsBackground = false
                    scroll.hasVerticalScroller = true
                    scroll.documentView = container
                    fbCard.addSubview(scroll)
                } else {
                    container.frame = NSRect(x: 11, y: 45, width: listW, height: totalListH)
                    fbCard.addSubview(container)
                }
            }

            root.addSubview(fbCard)
            y += bannerH + 10
        }

        // 2. Tier 1 candidates & Tier 2 Top 3 (authoritative session selection passed from host)
        let selectionPrefs = preferences.toSelectionPreferences()
        let resolvedTier1: ResolvedTier1Selection
        if isRefreshing {
            resolvedTier1 = ResolvedTier1Selection(eligibleTargetIDs: [], selectedTargetIDs: [], selectedTotalRSSMiB: 0, batchActionOverrides: [:])
        } else if let injected = resolvedBatchSelection {
            resolvedTier1 = injected
        } else {
            resolvedTier1 = TargetSelectionResolver.resolveTier1Selection(targets: snapshot?.targets ?? [], preferences: selectionPrefs)
        }
        batchCandidateIDs = resolvedTier1.selectedTargetIDs
        batchActionOverrides = resolvedTier1.batchActionOverrides
        let tier1TotalMB = resolvedTier1.selectedTotalRSSMiB

        var thirdPartyRunning: [TargetSnapshot] = []
        if !isRefreshing {
            for t in (snapshot?.targets ?? []) where t.tier != .repair {
                if TargetSelectionResolver.isIgnored(t, preferences: selectionPrefs) { continue }
                if TargetSelectionResolver.isDisabled(t, preferences: selectionPrefs) { continue }
                let isInTier1 = TargetSelectionResolver.isInTier1(t, preferences: selectionPrefs)
                if !isInTier1 && t.running && t.tier != .safe && t.rssMiB >= Double(preferences.dynamicThresholdMB) {
                    thirdPartyRunning.append(t)
                }
            }
            thirdPartyRunning.sort { $0.rssMiB > $1.rssMiB }
        }

        let hasValidAnchor = (snapshotID ?? 0) > 0 && (snapshotAnchor != nil)
        let canBatch = !isRefreshing && !batchCandidateIDs.isEmpty && (snapshot?.canExecute == true) && hasValidAnchor
        let primaryTitle: String
        if isRefreshing {
            primaryTitle = L("正在同步当前状态…", "正在同步目前狀態…", "Syncing live state…")
        } else if isExternalSelectionExpired && batchCandidateIDs.isEmpty {
            primaryTitle = L("预选已过期（已清空）", "預選已過期（已清空）", "Preselection Expired")
        } else if isExternalSelectionActive && batchCandidateIDs.isEmpty {
            primaryTitle = L("临时预选为空", "臨時預選為空", "Preselection Empty")
        } else if batchCandidateIDs.isEmpty {
            primaryTitle = L("当前未选运行项", "目前未選執行項", "No Active Selection")
        } else if isExternalSelectionActive {
            primaryTitle = L("预选轻刷（需确认）· ", "預選輕整理（需確認）· ", "Preselected (Confirm) · ") + Self.fmtMiB(tier1TotalMB)
        } else {
            primaryTitle = L("一键轻刷 · ", "一鍵輕整理 · ", "Quick Refresh · ") + Self.fmtMiB(tier1TotalMB)
        }
        let priBg: (NSColor, NSColor) = canBatch
            ? (Self.hex(isDark ? 0x0E9F6E : 0x059669), Self.hex(isDark ? 0x10B981 : 0x047857))
            : (cardBg, cardBg)
        let priBd: (NSColor, NSColor) = canBatch
            ? (Self.hex(0xFFFFFF, isDark ? 0.16 : 0.22), Self.hex(0xFFFFFF, 0.28))
            : (cardBd, cardBd)
        let priFg: (NSColor, NSColor) = canBatch ? (.white, .white) : (txt3, txt3)
        let batchBtn = addBtn(
            to: root,
            frame: NSRect(x: pad, y: y, width: innerW, height: 36),
            title: primaryTitle,
            size: 13,
            weight: .bold,
            align: .center,
            action: #selector(handleBatchRefresh),
            symbol: canBatch ? "bolt.fill" : (isRefreshing ? "arrow.triangle.2.circlepath" : "checkmark.circle"),
            bg: priBg,
            bd: priBd,
            fg: priFg,
            r: 9.5,
            bw: 1,
            enabled: canBatch
        )
        batchBtn.setAccessibilityLabel(primaryTitle)
        y += 48

        // 3. Top 3 Memory Consumers
        addLabel(to: root, text: L("内存占用 Top 3", "記憶體佔用 Top 3", "Top 3 Memory Apps"), frame: NSRect(x: pad, y: y, width: 200, height: 16), size: 11.5, weight: .semibold, color: txt3)
        _ = addBtn(
            to: root,
            frame: NSRect(x: width - pad - 96, y: y - 1, width: 96, height: 18),
            title: L("查看全部 ›", "查看全部 ›", "See All ›"),
            size: 11.5,
            weight: .semibold,
            align: .right,
            action: #selector(handleSeeAllTargets),
            fg: (accent, txt1)
        )
        y += 22

        let topSlice = Array(thirdPartyRunning.prefix(3))
        if isRefreshing {
            let loadingCard = FlippedPopoverView(frame: NSRect(x: pad, y: y, width: innerW, height: 36))
            styleView(loadingCard, bg: cardBg.withAlphaComponent(isDark ? 0.5 : 0.65), bd: cardBd, r: 9, bw: 1)
            addLabel(to: loadingCard, text: L("正在获取最新运行列表…", "正在取得最新執行清單…", "Fetching live running apps…"), frame: NSRect(x: 10, y: 10, width: innerW - 20, height: 16), size: 11.5, color: txt3, align: .center)
            root.addSubview(loadingCard)
            y += 44
        } else if topSlice.isEmpty {
            let emptyCard = FlippedPopoverView(frame: NSRect(x: pad, y: y, width: innerW, height: 34))
            styleView(emptyCard, bg: cardBg.withAlphaComponent(isDark ? 0.5 : 0.65), bd: cardBd, r: 9, bw: 1)
            addLabel(to: emptyCard, text: L("当前无高占用运行中第三方软件", "目前無高佔用執行中第三方軟體", "No high-memory third-party apps running"), frame: NSRect(x: 10, y: 9, width: innerW - 20, height: 16), size: 11.5, color: txt3, align: .center)
            root.addSubview(emptyCard)
            y += 42
        } else {
            for app in topSlice {
                let rowView = FlippedPopoverView(frame: NSRect(x: pad, y: y, width: innerW, height: 42))
                styleView(rowView, bg: cardBg, bd: cardBd, r: 10, bw: 1)

                let appIcon = NSImageView(frame: NSRect(x: 10, y: 9, width: 24, height: 24))
                appIcon.imageScaling = .scaleProportionallyUpOrDown
                if let url = app.boundBundleURL {
                    appIcon.image = NSWorkspace.shared.icon(forFile: url.path)
                } else {
                    appIcon.image = sym("app.fill", 15)
                    appIcon.contentTintColor = txt2
                }
                rowView.addSubview(appIcon)

                let isLocked = preferences.lockedTargetKeys.contains(targetKey(for: app))
                let nameText = displayName(for: app) + (isLocked ? L(" [锁]", " [鎖]", " [Lock]") : "")
                addLabel(to: rowView, text: nameText, frame: NSRect(x: 41, y: 12, width: 146, height: 18), size: 12.5, weight: .semibold, color: txt1)
                addLabel(to: rowView, text: Self.fmtMiB(app.rssMiB), frame: NSRect(x: 189, y: 13, width: 63, height: 16), size: 11.5, weight: .semibold, color: txt2, align: .right, mono: true)

                let quitEnabled = !isRefreshing && (snapshot?.canExecute == true) && hasValidAnchor && !TargetSelectionResolver.isDisabled(app, preferences: selectionPrefs)
                let quitBtn = addBtn(
                    to: rowView,
                    frame: NSRect(x: innerW - 56, y: 9, width: 46, height: 24),
                    title: L("退出", "結束", "Quit"),
                    size: 11,
                    weight: .semibold,
                    align: .center,
                    action: #selector(handleSingleQuit(_:)),
                    bg: (softBg, softHi),
                    bd: (softBd, cardBdHi),
                    fg: (quitEnabled ? txt1 : txt3, txt1),
                    r: 6.5,
                    bw: 1,
                    id: app.id,
                    enabled: quitEnabled
                )
                quitBtn.setAccessibilityLabel(L("正常退出 ", "正常結束 ", "Quit ") + displayName(for: app))

                root.addSubview(rowView)
                y += 48
            }
        }
        y += 6

        // 4. Quick Rescue 2x2 Grid (Single-layer Bento Tiles)
        addLabel(to: root, text: L("卡顿急救（始终确认）", "卡頓急救（始終確認）", "Quick Rescue (Always Confirm)"), frame: NSRect(x: pad, y: y, width: innerW, height: 16), size: 11.5, weight: .semibold, color: txt3)
        y += 22

        let rescueEnabled = !isRefreshing && (snapshot?.canExecute == true) && hasValidAnchor
        let rescueDefs: [(id: String, title: String, sym: String)] = [
            ("finder", L("访达卡死", "Finder 卡死", "Finder"), "face.smiling"),
            ("control_center", L("控制中心", "控制中心", "Control Ctr"), "slider.horizontal.3"),
            ("system_ui_server", L("菜单栏图标", "選單列圖示", "Menu Bar"), "menubar.rectangle"),
            ("pboard", L("剪贴板复位", "剪貼簿重設", "Pasteboard"), "doc.on.clipboard")
        ]
        let gap: CGFloat = 8
        let cellW = (innerW - gap) / 2
        let cellH: CGFloat = 42
        for idx in 0..<rescueDefs.count {
            let item = rescueDefs[idx]
            let tileEnabled = rescueEnabled && !selectionPrefs.disabledRuleIDs.contains(item.id)
            let tile = addBtn(
                to: root,
                frame: NSRect(x: pad + CGFloat(idx % 2) * (cellW + gap), y: y + CGFloat(idx / 2) * (cellH + gap), width: cellW, height: cellH),
                title: "",
                size: 12,
                weight: .semibold,
                align: .left,
                action: #selector(handleRescue(_:)),
                bg: (cardBg, cardHi),
                bd: (cardBd, cardBdHi),
                r: 10,
                bw: 1,
                id: item.id,
                enabled: tileEnabled
            )
            tile.alphaValue = tileEnabled ? 1.0 : 0.62
            tile.setAccessibilityLabel(L("卡顿急救：", "卡頓急救：", "Rescue: ") + item.title)

            let badge = NSView(frame: NSRect(x: 9, y: 8, width: 26, height: 26))
            styleView(badge, bg: iconBg, bd: iconBd, r: 7, bw: 1)
            let symView = NSImageView(frame: NSRect(x: 5, y: 5, width: 16, height: 16))
            symView.image = sym(item.sym, 12.5)
            symView.contentTintColor = iconFg
            symView.imageScaling = .scaleProportionallyDown
            badge.addSubview(symView)
            tile.addSubview(badge)

            addLabel(to: tile, text: item.title, frame: NSRect(x: 43, y: 12, width: cellW - 51, height: 18), size: 12, weight: .semibold, color: tileEnabled ? txt1 : txt3)
        }
        y += cellH * 2 + gap + 12

        // 5. Footer
        let sep = NSView(frame: NSRect(x: pad, y: y, width: innerW, height: 1))
        styleView(sep, bg: Self.hex(isDark ? 0xFFFFFF : 0x0F172A, isDark ? 0.09 : 0.08))
        root.addSubview(sep)
        y += 9

        _ = addBtn(
            to: root,
            frame: NSRect(x: pad, y: y, width: 150, height: 22),
            title: L("打开主窗口 ›", "開啟主視窗 ›", "Open ReSilky ›"),
            size: 12,
            weight: .semibold,
            align: .left,
            action: #selector(handleOpenHome),
            fg: (txt1, accent)
        )
        _ = addBtn(
            to: root,
            frame: NSRect(x: width - pad - 96, y: y, width: 96, height: 22),
            title: L("设置", "設定", "Settings"),
            size: 12,
            weight: .medium,
            align: .right,
            action: #selector(handleOpenSettings),
            symbol: "gearshape",
            fg: (txt2, txt1)
        )
        y += 32

        root.frame = NSRect(x: 0, y: 0, width: width, height: y)
        let effectView = NSVisualEffectView(frame: root.frame)
        effectView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.addSubview(root)
        self.preferredContentSize = NSSize(width: width, height: y)
        self.view = effectView
    }

    @objc private func handleBatchRefresh() {
        guard !isRefreshing else { return }
        onAction?("batch", batchCandidateIDs, batchActionOverrides, snapshotID, snapshotAnchor)
    }

    @objc private func handleSingleQuit(_ sender: NSButton) {
        guard !isRefreshing, let id = sender.identifier?.rawValue, !id.isEmpty else { return }
        onAction?("singleQuit", [id], [:], snapshotID, snapshotAnchor)
    }

    @objc private func handleRescue(_ sender: NSButton) {
        guard !isRefreshing, let id = sender.identifier?.rawValue, !id.isEmpty else { return }
        onAction?("repair", [id], [:], snapshotID, snapshotAnchor)
    }

    @objc private func handleRecoverTarget(_ sender: NSButton) {
        guard !isRefreshing, let id = sender.identifier?.rawValue, !id.isEmpty else { return }
        onAction?("recover", [id], [:], snapshotID, snapshotAnchor)
    }

    @objc private func handleReopenTarget(_ sender: NSButton) {
        guard !isRefreshing, let id = sender.identifier?.rawValue, !id.isEmpty else { return }
        onAction?("reopen", [id], [:], snapshotID, snapshotAnchor)
    }

    @objc private func handleDismissFeedback() {
        onDismissFeedback?()
    }

    @objc private func handleSeeAllTargets() {
        onAction?("openTab", ["targets"], [:], nil, nil)
    }

    @objc private func handleOpenHome() {
        onAction?("openTab", ["overview"], [:], nil, nil)
    }

    @objc private func handleOpenSettings() {
        onAction?("openTab", ["settings"], [:], nil, nil)
    }
}
