import SwiftUI
import AppKit
import Combine
import MacLimparCore
import StartupManager
import DocSnapshot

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
        return !keepAliveInMenuBar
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
                                Text(prefs.hasFullDiskAccess
                                     ? L.tr("🟢 磁盘权限已就绪", "🟢 磁碟權限已就緒", "🟢 Disk Access Ready")
                                     : L.tr("🟠 建议开启磁盘权限", "🟠 建議開啟磁碟權限", "🟠 Disk Access Needed"))
                                    .font(.system(size: 10))
                                    .foregroundColor(prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)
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
                    HStack {
                        Spacer()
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
                        } else if !breakdown.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(breakdown, id: \.module) { entry in
                                    Text("\(entry.module.cartCategoryTitle(L)) \(entry.count)")
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                                        .background(Color.primary.opacity(0.06))
                                        .foregroundColor(.secondary)
                                        .clipShape(Capsule())
                                }
                            }
                        } else {
                            Text(L.tr(
                                "在任意功能页打勾文件或软件即自动加入此购物车；点击此处可随时展开核对明细，所有清理只进系统废纸篓。",
                                "在任意功能頁打勾檔案或軟體即自動加入此購物車；點擊此處可隨時展開核對明細，所有清理只進系統垃圾桶。",
                                "Check items across any tab to collect them here; click this bar anytime to inspect your cart before moving to Trash."
                            ))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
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
