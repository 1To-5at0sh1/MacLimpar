import SwiftUI
import AppKit
import Combine
import MacLimparCore
import StartupManager
import DocSnapshot
import DiskAndSecurity

public final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let icon = MacLimparTheme.cachedBrandIcon {
            NSApp.applicationIconImage = icon
        }
        NSApp.activate(ignoringOtherApps: true)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { _ in
                Task { @MainActor in
                    AppPreferencesStore.shared.refreshSystemStates()
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(
            AppPreferencesStore.shared.$keepResidentInMenuBar,
            DocSnapshotService.shared.$isMonitoringEnabled
        )
        .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
        .receive(on: RunLoop.main)
        .sink { [weak self] keepInBar, snapshotOn in
            self?.updateMenuBarStatusItem(visible: keepInBar || snapshotOn)
        }
        .store(in: &cancellables)
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        let keepAliveInMenuBar = AppPreferencesStore.shared.keepResidentInMenuBar || DocSnapshotService.shared.isMonitoringEnabled
        if keepAliveInMenuBar {
            // Even if hiding to menu bar on window close, immediately surrender ephemeral root privileges when main window closes!
            Task { @MainActor in
                EphemeralRootSessionManager.shared.surrenderRootSession()
            }
        }
        return !keepAliveInMenuBar
    }

    public func applicationWillTerminate(_ notification: Notification) {
        EphemeralRootSessionManager.synchronousSurrenderOnExit()
    }

    private func updateMenuBarStatusItem(visible: Bool) {
        if visible {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "MacLimpar")
                let menu = NSMenu()
                let openItem = NSMenuItem(title: "打开 MacLimpar 主界面 / Open Window", action: #selector(reopenMainWindow), keyEquivalent: "o")
                openItem.target = self
                menu.addItem(openItem)

                let checkupItem = NSMenuItem(title: "一键开始全景体检 / Smart Checkup", action: #selector(triggerQuickCheckup), keyEquivalent: "")
                checkupItem.target = self
                menu.addItem(checkupItem)

                menu.addItem(NSMenuItem.separator())
                let quitItem = NSMenuItem(title: "彻底退出 MacLimpar / Quit", action: #selector(quitApp), keyEquivalent: "q")
                quitItem.target = self
                menu.addItem(quitItem)
                item.menu = menu
                statusItem = item
            }
        } else if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }
    }

    @objc private func reopenMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { $0.canBecomeKey }) {
            win.makeKeyAndOrderFront(nil)
        } else {
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    @objc private func triggerQuickCheckup() {
        reopenMainWindow()
        Task { @MainActor in
            AppState.shared.selectModule(.smartCheckup)
            AppState.shared.runOneClickSmartCheckup()
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

@main
public struct MacLimparMainApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) var appDelegate

    public init() {}

    public var body: some Scene {
        WindowGroup("MacLimpar") {
            MainWorkspaceRootView()
                .frame(minWidth: 1180, minHeight: 730)
        }
    }
}

public struct MainWorkspaceRootView: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var startupService = StartupAndBackgroundService.shared
    @ObservedObject var prefs = AppPreferencesStore.shared
    @ObservedObject var rootSession = EphemeralRootSessionManager.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    public var body: some View {
        ZStack {
            HStack(spacing: 0) {
                // 1. Left Brand & Navigation Sidebar
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        AppBrandLogoView(size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("MacLimpar")
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                            Text("v\(AppPreferencesStore.currentVersion)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 8)

                    sidebarButton(.smartCheckup, L.tr("智能全景体检", "智慧全景體檢", "Smart Checkup"))

                    Text(L.tr("深度清理与管控", "深度清理與管控", "CLEAN & CONTROL"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)

                    sidebarButton(.moleCleaner, L.tr("系统垃圾与缓存", "系統垃圾與快取", "System & Dev Caches"))
                    sidebarButton(.deepUninstaller, L.tr("增强卸载与残留", "增強移除與殘留", "Deep Uninstaller"))
                    sidebarButton(.startupAndBg, L.tr("自启、后台与越权", "自啟、背景與越權", "Startup & Override"))

                    Text(L.tr("整理、快照与空间", "整理、快照與空間", "ORGANIZE & INSIGHT"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)

                    sidebarButton(.dedupAndSimilar, L.tr("去重与近似资料", "去重與近似資料", "Dedup & SimHash"))
                    sidebarButton(.docSnapshots, L.tr("文档快照与对比", "文件快照與對比", "Doc Snapshots & Diff"))
                    sidebarButton(.diskAnalyzer, L.tr("空间洞察与还原", "空間洞察與還原", "Disk, ClamAV & Undo"))

                    Spacer()
                    Divider().padding(.horizontal, 10)

                    Button {
                        appState.selectModule(.settings)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "gearshape.fill")
                                .foregroundColor(appState.activeModule == .settings ? MacLimparTheme.azulejoBlue : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(L.tr("设置与权限中心", "設定與權限中心", "Settings & Access"))
                                    .font(.system(size: 13, weight: appState.activeModule == .settings ? .semibold : .regular))
                                Text(rootSession.isElevated
                                     ? L.tr("⚡ 最高权限生效中", "⚡ 最高權限生效中", "⚡ Root Session ON")
                                     : (prefs.hasFullDiskAccess
                                        ? L.tr("🟢 磁盘权限已就绪", "🟢 磁碟權限已就緒", "🟢 Disk Access Ready")
                                        : L.tr("🟠 建议开启磁盘权限", "🟠 建議開啟磁碟權限", "🟠 Disk Access Needed")))
                                    .font(.system(size: 10, weight: rootSession.isElevated ? .bold : .regular))
                                    .foregroundColor(
                                        rootSession.isElevated
                                            ? Color(red: 0.88, green: 0.45, blue: 0.06)
                                            : (prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)
                                    )
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(
                                    appState.activeModule == .settings
                                        ? MacLimparTheme.azulejoBlue.opacity(0.16)
                                        : (appState.hoveredSidebarModule == .settings ? Color.primary.opacity(0.07) : Color.clear)
                                )
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside {
                            appState.hoveredSidebarModule = .settings
                        } else if appState.hoveredSidebarModule == .settings {
                            appState.hoveredSidebarModule = nil
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                .frame(width: 215)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.65))

                Divider()

                // 2. Center Primary Workspace + Top Sub-Toolbar + Bottom Expandable Shopping Cart Bar
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Spacer()

                        Button {
                            Task { await rootSession.toggleRootSession() }
                        } label: {
                            HStack(spacing: 5) {
                                if rootSession.isTransitioning {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: rootSession.isElevated ? "bolt.shield.fill" : "key.fill")
                                }
                                Text(rootSession.isElevated
                                     ? L.tr("⚡ 最高权限生效中（点此立即交还）", "⚡ 最高權限生效中（點此立即交還）", "⚡ Root ON (Click to Surrender)")
                                     : L.tr("单次授权免输密码", "單次授權免輸密碼", "One-Time Root"))
                                    .font(.caption.weight(rootSession.isElevated ? .bold : .medium))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(
                                rootSession.isElevated
                                    ? Color(red: 0.90, green: 0.48, blue: 0.08)
                                    : Color.primary.opacity(0.06)
                            )
                            .foregroundColor(rootSession.isElevated ? .white : .primary)
                            .clipShape(Capsule())
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(rootSession.isTransitioning)
                        .help(L.tr("开启后仅输一次密码，本次运行清理与防复活锁免重复授权；关闭窗口或退出必自动交还",
                                   "開啟後僅輸一次密碼，本次運行清理與防復活鎖免重複授權；關閉視窗或退出必自動交還",
                                   "Prompt once for root during this session; auto-surrendered when window closes or app quits"))

                        Button {
                            appState.showRightMissionControl.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sidebar.right")
                                Text(L.tr(
                                    appState.showRightMissionControl ? "收起性能舱" : "性能与任务 (\(taskCenter.activeOrQueuedJobs.count))",
                                    appState.showRightMissionControl ? "收起效能艙" : "效能與任務 (\(taskCenter.activeOrQueuedJobs.count))",
                                    appState.showRightMissionControl ? "Hide HUD" : "Tasks & HUD (\(taskCenter.activeOrQueuedJobs.count))"
                                ))
                                .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)

                    Group {
                        switch appState.activeModule {
                        case .smartCheckup:
                            SmartCheckupView()
                        case .moleCleaner:
                            MoleCleanerView()
                        case .deepUninstaller:
                            DeepUninstallerView()
                        case .startupAndBg:
                            StartupBackgroundView()
                        case .dedupAndSimilar:
                            DedupAndSimHashView()
                        case .docSnapshots:
                            DocSnapshotView()
                        case .diskAnalyzer, .clamAVScanner:
                            DiskAndClamAVView()
                        case .settings:
                            SettingsCenterView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    HoverDecisionInspectorBar()
                    Divider()
                    PreviewTrashFooterBar()
                }

                // 3. Right-Hand Mission Control & Live Mac Performance HUD
                if appState.showRightMissionControl {
                    Divider()
                    MissionControlRightPanel()
                }
            }

            if appState.showTrashCartDrawer {
                TrashCartDrawerModal()
            }

            if let summary = appState.lastTrashSummaryModal {
                TrashCompletionSummaryModal(summary: summary)
            }

            if prefs.showFDAGuideModal {
                FullDiskAccessWizardModal()
            }
        }
        .task {
            await appState.hydrateAllPersistedStateOnLaunch()
        }
    }

    private func sidebarBadgeCount(for mod: ModuleIdentifier) -> Int {
        switch mod {
        case .moleCleaner, .deepUninstaller, .dedupAndSimilar, .diskAnalyzer:
            return appState.countForModule(mod)
        case .startupAndBg:
            return startupService.actionableProtectionRisksCount
        default:
            return 0
        }
    }

    private func sidebarButton(_ mod: ModuleIdentifier, _ title: String) -> some View {
        let isSelected = (appState.activeModule == mod)
        let isHovered = (appState.hoveredSidebarModule == mod)
        let hasRunningJob = (taskCenter.runningOrQueuedJob(for: mod) != nil)
        let badgeCount = sidebarBadgeCount(for: mod)

        return Button {
            appState.selectModule(mod)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: mod.sfSymbol)
                    .frame(width: 18)
                    .foregroundColor(isSelected ? .white : MacLimparTheme.azulejoBlue)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : .primary)
                Spacer(minLength: 0)
                if hasRunningJob {
                    Circle()
                        .fill(isSelected ? .white : MacLimparTheme.amberGold)
                        .frame(width: 7, height: 7)
                } else if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(
                            isSelected
                                ? Color.white.opacity(0.24)
                                : (mod == .startupAndBg ? MacLimparTheme.coralAlert.opacity(0.16) : Color.primary.opacity(0.08))
                        )
                        .foregroundColor(
                            isSelected
                                ? .white
                                : (mod == .startupAndBg ? MacLimparTheme.coralAlert : .secondary)
                        )
                        .clipShape(Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? AnyShapeStyle(MacLimparTheme.heroGradient)
                            : (isHovered ? AnyShapeStyle(Color.primary.opacity(0.07)) : AnyShapeStyle(Color.clear))
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                appState.hoveredSidebarModule = mod
            } else if appState.hoveredSidebarModule == mod {
                appState.hoveredSidebarModule = nil
            }
        }
        .padding(.horizontal, 8)
    }
}

public struct HoverDecisionInspectorBar: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundColor(MacLimparTheme.azulejoBlue)
            if appState.hoveredDetail.isEmpty {
                Text(L.tr("悬停决策提示：将鼠标移到任意扫描结果、标签或按钮上，此处会实时显示通俗解释与操作影响。",
                          "懸停決策提示：將滑鼠移到任意掃描結果、標籤或按鈕上，此處會即時顯示白話解釋與操作影響。",
                          "Hover Inspector: Move your cursor over any item or badge to see a plain-language explanation and impact."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text("\(appState.hoveredTitle)：")
                    .font(.caption.bold())
                Text(appState.hoveredDetail)
                    .font(.caption)
                    .foregroundColor(.primary.opacity(0.86))
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(MacLimparTheme.azulejoBlue.opacity(0.05))
    }
}

// MARK: - Interactive Bottom Shopping Cart Bar ("待清理購物車")
public struct PreviewTrashFooterBar: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    public var body: some View {
        let count = appState.selectedCandidates.count
        let sizeStr = ByteCountFormatter.string(fromByteCount: appState.estimatedReclaimableBytes, countStyle: .file)
        let breakdown = appState.selectedCartModuleBreakdown

        return HStack(spacing: 12) {
            // Entire left & middle area acts like an interactive Shopping Cart trigger!
            Button {
                appState.showTrashCartDrawer.toggle()
            } label: {
                HStack(spacing: 12) {
                    ZStack(alignment: .topTrailing) {
                        Circle()
                            .fill(count > 0 ? MacLimparTheme.azulejoBlue.opacity(0.16) : Color.primary.opacity(0.06))
                            .frame(width: 38, height: 38)
                        Image(systemName: count > 0 ? "cart.fill" : "cart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(count > 0 ? MacLimparTheme.azulejoBlue : .secondary)

                        if count > 0 {
                            Text("\(min(999, count))")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(MacLimparTheme.coralAlert))
                                .offset(x: 5, y: -3)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(L.tr(
                                "待清理购物车：已勾选 \(count) 项 · 预计释放 \(sizeStr)",
                                "待清理購物車：已勾選 \(count) 項 · 預計釋放 \(sizeStr)",
                                "Cleanup Cart: \(count) checked · Est. freed: \(sizeStr)"
                            ))
                            .font(.subheadline.bold())

                            HStack(spacing: 3) {
                                Text(appState.showTrashCartDrawer
                                     ? L.tr("收起明细", "收起明細", "Hide Cart")
                                     : L.tr("查看清单", "查看清單", "View Cart"))
                                Image(systemName: appState.showTrashCartDrawer ? "chevron.down" : "chevron.up")
                            }
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(MacLimparTheme.azulejoBlue.opacity(0.14))
                            .foregroundColor(MacLimparTheme.azulejoBlue)
                            .clipShape(Capsule())
                        }

                        if let banner = appState.statusBanner {
                            Text(banner)
                                .font(.caption)
                                .foregroundColor(MacLimparTheme.azulejoBlue)
                                .lineLimit(1)
                        } else {
                            HStack(spacing: 6) {
                                Text(contextualPageCartHint)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)

                                if !breakdown.isEmpty {
                                    ForEach(breakdown.prefix(3), id: \.module) { entry in
                                        Text("\(entry.module.cartCategoryTitle(L)) \(entry.count)")
                                            .font(.system(size: 10, weight: .medium))
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Color.primary.opacity(0.06))
                                            .foregroundColor(.secondary)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            if count > 0 {
                Button(L.tr("清空勾选", "清空勾選", "Uncheck All")) {
                    appState.clearCartSelection()
                }
                .help(L.tr("取消购物车内所有项目的勾选（不会丢失已扫描出的列表）", "取消購物車內所有項目的勾選（不會遺失已掃描出的列表）", "Unchecks all items in cart while keeping your scan results"))
            }

            Button {
                Task { await appState.executeSafeMoveToTrash() }
            } label: {
                Label(count > 0
                      ? L.tr("移入垃圾桶 (\(count))", "移入垃圾桶 (\(count))", "Move to Trash (\(count))")
                      : L.tr("移入垃圾桶", "移入垃圾桶", "Move to Trash"),
                      systemImage: "trash")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .tint(MacLimparTheme.coralAlert)
            .disabled(count == 0 || appState.isBusy)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var contextualPageCartHint: String {
        switch appState.activeModule {
        case .smartCheckup:
            return L.tr("💡 本页提示：点击此购物车栏可查看已选清单，结算仅移入废纸篓。",
                        "💡 本頁提示：點擊此購物車欄可查看已選清單，結算僅移入垃圾桶。",
                        "💡 Tip: Click this bar anytime to inspect checked items before moving to Trash.")
        case .moleCleaner:
            return L.tr("💡 本页提示：勾选缓存仅清理临时文件，不会丢失个人文稿与账号密码。",
                        "💡 本頁提示：勾選快取僅清理暫存檔，不會遺失個人文稿與帳號密碼。",
                        "💡 Tip: Checked caches never delete personal documents or saved passwords.")
        case .deepUninstaller:
            return L.tr("💡 本页提示：左侧打勾可多选多款软件一并卸载；点软件名可在右侧增减关联数据。",
                        "💡 本頁提示：左側打勾可多選多款軟體一併移除；點軟體名可在右側增減關聯資料。",
                        "💡 Tip: Check multiple apps on the left to uninstall together; click a name to tweak files.")
        case .startupAndBg:
            return L.tr("💡 本页提示：打勾结算＝将自启配置文件移入垃圾桶真删除；若软件偶尔还要用，请点右侧【停止并休眠】。",
                        "💡 本頁提示：打勾結算＝將自啟設定檔移入垃圾桶真刪除；若軟體偶爾還要用，請點右側【停止並休眠】。",
                        "💡 Tip: Checking removes the startup .plist to Trash; use 'Stop & Freeze' if you still need the app.")
        case .dedupAndSimilar:
            return L.tr("💡 本页提示：每组请至少保留一份不打勾，勾选的多余副本将在结算时移入垃圾桶。",
                        "💡 本頁提示：每組請至少保留一份不打勾，勾選的多餘副本將在結算時移入垃圾桶。",
                        "💡 Tip: Leave at least one file unchecked per group; checked duplicates move to Trash.")
        case .docSnapshots:
            return L.tr("💡 本页提示：此处用于本地文稿历史段落对比；其他页已勾选项目仍保存在购物车内。",
                        "💡 本頁提示：此處用於本機文稿歷史段落對比；其他頁已勾選項目仍保存在購物車內。",
                        "💡 Tip: Compare local document revisions here; your Cleanup Cart stays intact.")
        case .diskAnalyzer, .clamAVScanner:
            return L.tr("💡 本页提示：勾选闲置 .dmg/.pkg 安装包或大文件加入购物车，移入垃圾桶后可随时还原。",
                        "💡 本頁提示：勾選閒置 .dmg/.pkg 安裝檔或大檔案加入購物車，移入垃圾桶後可隨時還原。",
                        "💡 Tip: Check old .dmg/.pkg installers or large files to move safely to Trash.")
        case .settings:
            return L.tr("💡 本页提示：各功能页勾选的项目均汇总在此购物车，点击可展开核对。",
                        "💡 本頁提示：各功能頁勾選的項目均彙總在此購物車，點擊可展開核對。",
                        "💡 Tip: All checked items across tabs stay collected in this Cleanup Cart.")
        }
    }
}

// MARK: - Expandable Shopping Cart Drawer Modal ("待清理購物車明細抽屜")
public struct TrashCartDrawerModal: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    private var filteredCartItems: [CleanupCandidate] {
        let all = appState.selectedCandidates
        guard let mod = appState.cartModuleFilter else { return all }
        return all.filter { $0.module == mod }
    }

    private var needsSingleAdminPrompt: Bool {
        appState.selectedCandidates.contains { $0.requiresAdmin }
    }

    public var body: some View {
        let allSelected = appState.selectedCandidates
        let totalSizeStr = ByteCountFormatter.string(fromByteCount: appState.estimatedReclaimableBytes, countStyle: .file)
        let breakdown = appState.selectedCartModuleBreakdown

        return ZStack(alignment: .bottom) {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .onTapGesture {
                    appState.showTrashCartDrawer = false
                }

            VStack(alignment: .leading, spacing: 12) {
                // Cart Drawer Header
                HStack(spacing: 10) {
                    Image(systemName: "cart.fill")
                        .font(.title2)
                        .foregroundColor(MacLimparTheme.azulejoBlue)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.tr(
                            "待清理购物车明细（共 \(allSelected.count) 项 · 预计真实释放 \(totalSizeStr)）",
                            "待清理購物車明細（共 \(allSelected.count) 項 · 預計真實釋放 \(totalSizeStr)）",
                            "Cleanup Cart Manifest (\(allSelected.count) items · Est. \(totalSizeStr) freed)"
                        ))
                        .font(.system(size: 16, weight: .bold, design: .rounded))

                        Text(L.tr(
                            "点击左侧蓝勾即可单独移出购物车；结算后 100% 移入系统废纸篓，随时可在【还原账本】一键放回原处。",
                            "點擊左側藍勾即可單獨移出購物車；結算後 100% 移入系統垃圾桶，隨時可在【還原帳本】一鍵放回原處。",
                            "Click any checkmark to remove an item from the cart; checkout moves items strictly to macOS Trash with 1-click Undo."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }

                    Spacer()

                    if needsSingleAdminPrompt {
                        Text(L.tr("🔑 含系统目录项（结算合并单次授权）", "🔑 含系統目錄項（結算合併單次授權）", "🔑 Single Admin Prompt on Checkout"))
                            .font(.caption2.bold())
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(MacLimparTheme.amberGold.opacity(0.16))
                            .foregroundColor(MacLimparTheme.amberGold)
                            .clipShape(Capsule())
                    }

                    Button {
                        appState.showTrashCartDrawer = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                // Category Filter Pills
                if !breakdown.isEmpty {
                    HStack(spacing: 8) {
                        cartFilterPill(
                            title: L.tr("全部 (\(allSelected.count))", "全部 (\(allSelected.count))", "All (\(allSelected.count))"),
                            isActive: appState.cartModuleFilter == nil
                        ) {
                            appState.cartModuleFilter = nil
                        }

                        ForEach(breakdown, id: \.module) { entry in
                            let bStr = ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file)
                            cartFilterPill(
                                title: "\(entry.module.cartCategoryTitle(L)) (\(entry.count) · \(bStr))",
                                isActive: appState.cartModuleFilter == entry.module
                            ) {
                                appState.cartModuleFilter = entry.module
                            }
                        }

                        Spacer()

                        if let mod = appState.cartModuleFilter {
                            Button(L.tr("移出本分类", "移出本分類", "Uncheck Category")) {
                                appState.uncheckModuleInCart(mod)
                                appState.cartModuleFilter = nil
                            }
                            .font(.caption)
                        }
                    }
                }

                Divider()

                // Cart Items Body (Smooth Mouse Wheel Scrolling!)
                if filteredCartItems.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "cart")
                            .font(.system(size: 40))
                            .foregroundColor(.secondary.opacity(0.5))
                        Text(L.tr("购物车当前为空", "購物車目前為空", "Your Cleanup Cart is empty"))
                            .font(.headline)
                        Text(L.tr("在缓存清理、软件卸载、开机自启、去重或空间分析页打勾项目后，都会自动汇总到这里。",
                                  "在快取清理、軟體解除安裝、開機自啟、去重或空間分析頁打勾項目後，都會自動彙總到這裡。",
                                  "Check caches, apps, startup plists, duplicates, or installers across any module to review them here."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    WheelFriendlyScrollList {
                        ForEach(filteredCartItems) { item in
                            cartRow(item)
                        }
                    }
                }

                // Cart Drawer Footer Bar
                HStack(spacing: 12) {
                    if !allSelected.isEmpty {
                        Button(L.tr("清空购物车勾选", "清空購物車勾選", "Empty Cart")) {
                            appState.clearCartSelection()
                        }
                    }

                    Spacer()

                    Button(L.tr("继续浏览", "繼續瀏覽", "Keep Browsing")) {
                        appState.showTrashCartDrawer = false
                    }

                    Button {
                        Task { await appState.executeSafeMoveToTrash() }
                    } label: {
                        Label(L.tr("确认移入垃圾桶 (\(allSelected.count) 项 · \(totalSizeStr))",
                                   "確認移入垃圾桶 (\(allSelected.count) 項 · \(totalSizeStr))",
                                   "Move \(allSelected.count) Items to Trash (\(totalSizeStr))"),
                              systemImage: "trash.fill")
                            .font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MacLimparTheme.coralAlert)
                    .disabled(allSelected.isEmpty || appState.isBusy)
                }
            }
            .padding(20)
            .frame(maxWidth: 960)
            .frame(height: 510)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(NSColor.windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(MacLimparTheme.azulejoBlue.opacity(0.28), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.32), radius: 24, x: 0, y: 10)
            .padding(.horizontal, 28)
            .padding(.bottom, 66)
        }
    }

    private func cartFilterPill(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(isActive ? MacLimparTheme.azulejoBlue : Color.primary.opacity(0.07))
                .foregroundColor(isActive ? .white : .primary)
                .clipShape(Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func cartRow(_ item: CleanupCandidate) -> some View {
        HStack(spacing: 12) {
            Button {
                appState.toggleCandidate(item.id)
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundColor(MacLimparTheme.azulejoBlue)
            }
            .buttonStyle(.plain)
            .help(L.tr("点击取消勾选并移出购物车", "點擊取消勾選並移出購物車", "Uncheck and remove from cart"))

            RealFileIconView(path: item.url.path, hostAppPath: item.hostAppPath, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.humanTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    Text(item.module.cartCategoryTitle(L))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(MacLimparTheme.azulejoBlue.opacity(0.13))
                        .foregroundColor(MacLimparTheme.azulejoBlue)
                        .clipShape(Capsule())

                    if item.requiresAdmin {
                        Text(L.tr("系统目录", "系統目錄", "Admin"))
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(MacLimparTheme.amberGold.opacity(0.16))
                            .foregroundColor(MacLimparTheme.amberGold)
                            .clipShape(Capsule())
                    }
                }

                Text(item.url.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(ByteCountFormatter.string(fromByteCount: item.physicalBytes, countStyle: .file))
                .font(.system(size: 12, weight: .semibold, design: .rounded))

            Button {
                appState.showTrashCartDrawer = false
                appState.selectModule(item.module)
            } label: {
                Image(systemName: "arrow.turn.up.left")
                    .font(.system(size: 13))
                    .foregroundColor(MacLimparTheme.azulejoBlue)
            }
            .buttonStyle(.plain)
            .help(L.tr("跳转到所属功能页", "跳轉到所屬功能頁", "Jump to source module"))

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help(L.tr("在访达中定位", "在 Finder 中定位", "Reveal in Finder"))
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.03)))
    }
}


// MARK: - Post-Cleanup Trash Completion Summary Popup
public struct TrashCompletionSummaryModal: View {
    public let summary: TrashCompletionSummary
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared

    public init(summary: TrashCompletionSummary) {
        self.summary = summary
    }

    public var body: some View {
        let sizeStr = ByteCountFormatter.string(fromByteCount: summary.freedBytes, countStyle: .file)

        return ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture {
                    appState.lastTrashSummaryModal = nil
                }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(MacLimparTheme.emeraldSafe.opacity(0.16))
                            .frame(width: 44, height: 44)
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(MacLimparTheme.emeraldSafe)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.tr(
                            "清理完成：已将 \(summary.movedCount) 项（约 \(sizeStr)）移入废纸篓",
                            "清理完成：已將 \(summary.movedCount) 項（約 \(sizeStr)）移入垃圾桶",
                            "Moved \(summary.movedCount) Items (\(sizeStr)) to macOS Trash"
                        ))
                        .font(.system(size: 16, weight: .bold, design: .rounded))

                        if summary.revokedTCCCount > 0 || summary.flushedPrefsCount > 0 {
                            Text(L.tr(
                                "✨ 深度扫尾：已在移除前自动注销 \(summary.revokedTCCCount) 个组件 TCC 权限，并清空 \(summary.flushedPrefsCount) 项系统偏好缓存 (cfprefsd)",
                                "✨ 深度掃尾：已在移除前自動註銷 \(summary.revokedTCCCount) 個元件 TCC 權限，並清空 \(summary.flushedPrefsCount) 項系統偏好快取 (cfprefsd)",
                                "✨ Pre-Flight Sweep: Revoked \(summary.revokedTCCCount) TCC component grant(s) & flushed \(summary.flushedPrefsCount) cfprefsd preference domain(s)"
                            ))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(MacLimparTheme.emeraldSafe)
                        }

                        if summary.skippedCount > 0 {
                            Text(L.tr("另有 \(summary.skippedCount) 项受 macOS SIP、应用管理权限或运行中系统延伸功能保护未移走：\(summary.skippedPaths.prefix(2).joined(separator: " , "))",
                                      "另有 \(summary.skippedCount) 項受 macOS SIP、應用管理權限或執行中系統延伸功能保護未移走：\(summary.skippedPaths.prefix(2).joined(separator: " , "))",
                                      "\(summary.skippedCount) item(s) blocked by SIP / active System Extension: \(summary.skippedPaths.prefix(2).joined(separator: " , "))"))
                                .font(.caption2)
                                .foregroundColor(MacLimparTheme.amberGold)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .foregroundColor(MacLimparTheme.azulejoBlue)
                        Text(L.tr(
                            "后悔想找回：本次清理的文件目前全部在系统【废纸篓】中，也可在【还原账本】一键放回原处。",
                            "後悔想找回：本次清理的檔案目前全部在系統【垃圾桶】中，也可在【還原帳本】一鍵放回原處。",
                            "Need something back? Everything sits safely in macOS Trash and can also be restored 1-click via Undo Ledger."
                        ))
                        .font(.caption)
                    }

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "trash.circle.fill")
                            .foregroundColor(MacLimparTheme.amberGold)
                        Text(L.tr(
                            "彻底腾出空间：确认软件运行正常后，请打开系统【废纸篓】手动点击“清倒”，即可真正释放磁盘容量。",
                            "徹底騰出空間：確認軟體運作正常後，請打開系統【垃圾桶】手動點擊「清空」，即可真正釋放磁碟容量。",
                            "Free disk space permanently: Once satisfied, empty your macOS Trash manually in Finder."
                        ))
                        .font(.caption)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(NSColor.controlBackgroundColor).opacity(0.85)))

                HStack(spacing: 10) {
                    Button {
                        appState.openSystemTrashInFinder()
                    } label: {
                        Label(L.tr("打开废纸篓", "打開垃圾桶", "Open Trash"), systemImage: "trash")
                    }

                    Button {
                        appState.lastTrashSummaryModal = nil
                        DiskAndClamAVViewModel.shared.tab = 5
                        appState.selectModule(.diskAnalyzer)
                    } label: {
                        Label(L.tr("还原账本", "還原帳本", "Undo Ledger"), systemImage: "clock.arrow.circlepath")
                    }

                    Spacer()

                    Button {
                        appState.lastTrashSummaryModal = nil
                    } label: {
                        Text(L.tr("我知道了", "我知道了", "OK"))
                            .font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MacLimparTheme.emeraldSafe)
                }
            }
            .padding(22)
            .frame(width: 530)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(NSColor.windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(MacLimparTheme.emeraldSafe.opacity(0.28), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.32), radius: 22, x: 0, y: 10)
        }
    }
}
