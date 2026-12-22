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
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(appState.activeModule == .settings ? MacLimparTheme.azulejoBlue.opacity(0.15) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .frame(width: 215)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.65))

            Divider()

            // 2. Center Primary Workspace + Top Sub-Toolbar + Bottom Safe-Trash Bar
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button {
                        appState.showRightMissionControl.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sidebar.right")
                            Text(L.tr(
                                appState.showRightMissionControl ? "收起任务与性能舱" : "展开任务与性能舱 (\(taskCenter.activeOrQueuedJobs.count))",
                                appState.showRightMissionControl ? "收起任務與效能艙" : "展開任務與效能艙 (\(taskCenter.activeOrQueuedJobs.count))",
                                appState.showRightMissionControl ? "Hide Mission Control" : "Tasks & HUD (\(taskCenter.activeOrQueuedJobs.count))"
                            ))
                            .font(.caption.weight(.medium))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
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
                Spacer()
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
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? AnyShapeStyle(MacLimparTheme.heroGradient) : AnyShapeStyle(Color.clear))
            )
        }
        .buttonStyle(.plain)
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

public struct PreviewTrashFooterBar: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    public var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(MacLimparTheme.azulejoBlue.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: "trash.fill")
                    .foregroundColor(MacLimparTheme.azulejoBlue)
            }

            VStack(alignment: .leading, spacing: 2) {
                let count = appState.selectedCandidates.count
                let sizeStr = ByteCountFormatter.string(fromByteCount: appState.estimatedReclaimableBytes, countStyle: .file)
                Text(L.tr("预览勾选池：已选 \(count) 项 · 预计真实释放 \(sizeStr)",
                          "預覽勾選池：已選 \(count) 項 · 預計真實釋放 \(sizeStr)",
                          "Preview Pool: \(count) items checked · Est. physical space freed: \(sizeStr)"))
                    .font(.subheadline.bold())
                if let banner = appState.statusBanner {
                    Text(banner).font(.caption).foregroundColor(MacLimparTheme.azulejoBlue)
                } else {
                    Text(L.tr("安全红线：默认仅移入系统废纸篓（禁止 rm -rf 永久直删；自动解除流氓 chflags 防删锁），可随时一键恢复。",
                              "安全紅線：預設僅移入系統垃圾桶（禁止 rm -rf 永久直刪；自動解除流氓 chflags 防刪鎖），可隨時一鍵恢復。",
                              "Safety Guarantee: Moves items ONLY to macOS Trash (auto-unlocking rogue chflags uchg self-locks); restorable anytime."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }

            Spacer()

            if !appState.previewPool.isEmpty {
                Button(L.tr("清空列表", "清空列表", "Clear")) {
                    appState.previewPool.removeAll()
                }
            }

            Button {
                Task { await appState.executeSafeMoveToTrash() }
            } label: {
                Label(L.tr("移入垃圾桶", "移入垃圾桶", "Move to Trash"), systemImage: "trash")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .tint(MacLimparTheme.coralAlert)
            .disabled(appState.selectedCandidates.isEmpty || appState.isBusy)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(NSColor.windowBackgroundColor))
    }
}
