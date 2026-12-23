import SwiftUI
import AppKit
import MacLimparCore
import MoleBridge
import DeepUninstaller
import StartupManager

// MARK: - Unmistakable High-Contrast Physical Sliding Switch for Anti-Resurrection Lock
public struct AntiResurrectionSlidingSwitch: View {
    public let isLocked: Bool
    public let isBusy: Bool
    public let onToggle: () -> Void
    @ObservedObject var L = LocalizationManager.shared

    public init(isLocked: Bool, isBusy: Bool = false, onToggle: @escaping () -> Void) {
        self.isLocked = isLocked
        self.isBusy = isBusy
        self.onToggle = onToggle
    }

    private var activeGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.93, green: 0.52, blue: 0.09),
                Color(red: 0.80, green: 0.37, blue: 0.04)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public var body: some View {
        Button(action: onToggle) {
            Group {
                if isBusy {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(L.tr("处理中...", "處理中...", "Working..."))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(MacLimparTheme.amberGold)
                    }
                    .frame(width: 112, height: 28)
                    .background(
                        Capsule()
                            .fill(MacLimparTheme.amberGold.opacity(0.14))
                    )
                    .overlay(
                        Capsule()
                            .stroke(MacLimparTheme.amberGold.opacity(0.55), lineWidth: 1.2)
                    )
                } else if isLocked {
                    // ON STATE: Vibrant Amber-Orange glowing track, white knob snapped RIGHT with shield lock
                    HStack(spacing: 6) {
                        Text(L.tr("已锁死", "已鎖死", "LOCKED"))
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.leading, 10)

                        Spacer(minLength: 2)

                        ZStack {
                            Circle()
                                .fill(Color.white)
                                .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 1)
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(Color(red: 0.84, green: 0.40, blue: 0.05))
                        }
                        .frame(width: 22, height: 22)
                        .padding(.trailing, 3)
                    }
                    .frame(width: 112, height: 28)
                    .background(
                        Capsule()
                            .fill(activeGradient)
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    )
                    .shadow(color: Color(red: 0.90, green: 0.48, blue: 0.08).opacity(0.38), radius: 5, x: 0, y: 2)
                } else {
                    // OFF STATE: Recessed neutral gray track, white knob snapped LEFT with open lock
                    HStack(spacing: 5) {
                        ZStack {
                            Circle()
                                .fill(Color(NSColor.windowBackgroundColor))
                                .shadow(color: Color.black.opacity(0.14), radius: 1.5, x: 0, y: 1)
                            Image(systemName: "lock.open")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 22, height: 22)
                        .padding(.leading, 3)

                        Spacer(minLength: 2)

                        Text(L.tr("防复活:关", "防復活:關", "Lock: OFF"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.trailing, 9)
                    }
                    .frame(width: 112, height: 28)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.primary.opacity(0.18), lineWidth: 1)
                    )
                }
            }
            .contentShape(Rectangle())
            .animation(.easeInOut(duration: 0.18), value: isLocked)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .help(isLocked
              ? L.tr("防复活锁已开启（原文件已移入垃圾桶并写入只读占位锁）；再次点击即可立即解锁",
                     "防復活鎖已開啟（原檔案已移入垃圾桶並寫入唯讀佔位鎖）；再次點擊即可立即解鎖",
                     "Anti-Resurrection Lock is ON; click again to unlock and remove tombstone")
              : L.tr("点击开启防复活锁：将原配置文件移入垃圾桶并写入 chflags uchg 只读占位锁，阻止流氓软件死灰复燃",
                     "點擊開啟防復活鎖：將原設定檔移入垃圾桶並寫入 chflags uchg 唯讀佔位鎖，阻止流氓軟體死灰復燃",
                     "Turn ON Anti-Resurrection Lock: moves plist to Trash and places a read-only uchg tombstone"))
    }
}

// MARK: - Module 1: System Junk & Dev Cache
public struct MoleCleanerView: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var moleManager = MoleEngineManager.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    private var isScanning: Bool { taskCenter.isKeyActive("scan.mole_caches") }

    private var filteredItems: [CleanupCandidate] {
        appState.previewPool.filter { item in
            item.module == .moleCleaner &&
            (!appState.showSelectedOnly || item.isSelected) &&
            item.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text(L.tr("系统垃圾与开发缓存", "系統垃圾與開發快取", "System & Developer Caches"))
                        .font(.title2.bold())
                    Text("\(moleManager.status.sourceLabel) \(moleManager.status.version)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(MacLimparTheme.azulejoBlue.opacity(0.12))
                        .foregroundColor(MacLimparTheme.azulejoBlue)
                        .clipShape(Capsule())
                }
                Spacer()

                Button {
                    taskCenter.enqueue(
                        key: "scan.mole_caches",
                        module: .moleCleaner,
                        title: L.tr("扫描系统与开发缓存", "掃描系統與開發快取", "Scan System & Dev Caches"),
                        initialStep: L.tr("初始化缓存探测任务...", "初始化快取探測任務...", "Initializing cache probe...")
                    ) { reporter in
                        let found = await MoleScanner.shared.scanSystemAndDevCaches(reporter: reporter)
                        if !reporter.isCancelled {
                            await AppState.shared.commitModuleScanResults(found, for: .moleCleaner)
                        }
                        let sz = ByteCountFormatter.string(fromByteCount: found.reduce(0) { $0 + $1.physicalBytes }, countStyle: .file)
                        return L.tr("检出 \(found.count) 项 (\(sz))", "檢出 \(found.count) 項 (\(sz))", "Found \(found.count) (\(sz))")
                    }
                } label: {
                    Label(isScanning ? L.tr("扫描中...", "掃描中...", "Scanning...") : L.tr("扫描缓存", "掃描快取", "Scan"), systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isScanning)
            }

            ModuleInlineProgressBanner(module: .moleCleaner)
            ModuleScanHistoryBar(module: .moleCleaner)

            UniversalSearchHeader(placeholder: L.tr("搜索缓存名称、软件名（如 Xcode / Chrome / 新增）或路径...", "搜尋快取名稱、軟體名（如 Xcode / Chrome / 新增）或路徑...", "Search cache name, app (Xcode / Chrome / new) or path..."))

            if filteredItems.isEmpty {
                BentoCard(padding: 28) {
                    VStack(spacing: 8) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 36))
                            .foregroundColor(MacLimparTheme.azulejoBlue)
                        Text(appState.moduleScanMetas[.moleCleaner] != nil
                             ? L.tr("当前无匹配的缓存项", "目前無符合的快取項", "No matching cache items")
                             : L.tr("点击右上角【扫描缓存】开始排查", "點擊右上角【掃描快取】開始排查", "Click Scan above to start"))
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                }
                Spacer()
            } else {
                HStack {
                    Button(L.tr("全选安全项", "全選安全項", "Check Safe")) {
                        appState.setSelectionForModule(.moleCleaner, tier: .safeExact, selected: true)
                    }
                    Button(L.tr("取消本页勾选", "取消本頁勾選", "Uncheck Tab")) {
                        appState.setSelectionForModule(.moleCleaner, tier: nil, selected: false)
                    }
                    Spacer()
                    Text(L.tr("共 \(filteredItems.count) 项", "共 \(filteredItems.count) 項", "\(filteredItems.count) items"))
                        .font(.caption).foregroundColor(.secondary)
                }

                WheelFriendlyScrollList {
                    ForEach(filteredItems) { item in
                        HumanCandidateRow(item: item) {
                            appState.toggleCandidate(item.id)
                        }
                    }
                }
            }
        }
        .padding(18)
    }
}

// MARK: - Module 2: Deep Uninstaller (Crash-Free Instant Multi-App Cart + Orphans + High-Contrast Shield Locks)
@MainActor
public final class DeepUninstallerViewModel: ObservableObject {
    public static let shared = DeepUninstallerViewModel()
    private static let appsSnapshotKey = "v9.installed_apps"

    @Published public var subTab: Int = 0
    @Published public var apps: [InstalledAppBundle] = []
    @Published public var selectedAppID: String? = nil
    @Published public var selectedAppPath: String? = nil
    private init() {}

    public func hydratePersistedApps() async {
        guard let snap = await DatabaseActor.shared.loadGenericSnapshotJSON(key: Self.appsSnapshotKey),
              let data = snap.json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([InstalledAppBundle].self, from: data) else { return }
        self.apps = decoded.filter { FileManager.default.fileExists(atPath: $0.appURL.path) }
    }

    public func persistInstalledApps(_ discovered: [InstalledAppBundle]) async {
        self.apps = discovered
        if let data = try? JSONEncoder().encode(discovered),
           let json = String(data: data, encoding: .utf8) {
            await DatabaseActor.shared.saveGenericSnapshotJSON(key: Self.appsSnapshotKey, json: json)
        }
    }
}

public struct DeepUninstallerView: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var antiResStore = AntiResurrectionStore.shared
    @ObservedObject var L = LocalizationManager.shared
    @ObservedObject var vm = DeepUninstallerViewModel.shared

    public init() {}

    private var focusedAppCandidates: [CleanupCandidate] {
        guard let selPath = vm.selectedAppPath else { return [] }
        return appState.previewPool.filter { item in
            item.categoryKey != "Orphaned Leftovers" &&
            (item.hostAppPath == selPath || item.url.path == selPath) &&
            (!appState.showSelectedOnly || item.isSelected) &&
            item.matchesSearch(appState.globalSearchText)
        }
    }

    private var focusedPlistCandidates: [CleanupCandidate] {
        focusedAppCandidates.filter { $0.url.pathExtension == "plist" }
    }

    private var orphanCandidates: [CleanupCandidate] {
        appState.previewPool.filter { item in
            item.module == .deepUninstaller &&
            item.categoryKey == "Orphaned Leftovers" &&
            (!appState.showSelectedOnly || item.isSelected) &&
            item.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        let lockCount = antiResStore.entries.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L.tr("增强应用卸载与残留管控", "增強應用解除安裝與殘留管控", "Deep Uninstaller & Leftovers"))
                    .font(.title2.bold())
                Spacer()
                Picker("", selection: $vm.subTab) {
                    Text(L.tr("已装软件 (\(vm.apps.count))", "已裝軟體 (\(vm.apps.count))", "Apps (\(vm.apps.count))")).tag(0)
                    Text(L.tr("孤立残留 (\(orphanCandidates.count))", "孤立殘留 (\(orphanCandidates.count))", "Orphans (\(orphanCandidates.count))")).tag(1)
                    Text(lockCount > 0
                         ? L.tr("🔒 防复活锁 (\(lockCount))", "🔒 防復活鎖 (\(lockCount))", "🔒 Locks (\(lockCount))")
                         : L.tr("防复活锁 (0)", "防復活鎖 (0)", "Locks (0)")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 430)
            }

            ModuleInlineProgressBanner(module: .deepUninstaller)
            if vm.subTab == 1 {
                ModuleScanHistoryBar(module: .deepUninstaller)
            }

            UniversalSearchHeader(placeholder: L.tr("搜索应用名、Bundle ID 或残留路径...", "搜尋應用名、Bundle ID 或殘留路徑...", "Search app name, Bundle ID, or path..."))

            if vm.subTab == 0 {
                installedAppsColumns
            } else if vm.subTab == 1 {
                orphansView
            } else {
                tombstoneLocksView
            }
        }
        .padding(18)
    }

    private var filteredApps: [InstalledAppBundle] {
        let q = appState.globalSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return vm.apps }
        return vm.apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
    }

    private var installedAppsColumns: some View {
        let scanningApps = taskCenter.isKeyActive("scan.installed_apps")
        let plistItems = focusedPlistCandidates
        let lockedPlistsCount = plistItems.filter { antiResStore.isPathLocked($0.url.path) }.count

        return HStack(spacing: 14) {
            BentoCard(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L.tr("已安装软件 (\(filteredApps.count))", "已安裝軟體 (\(filteredApps.count))", "Installed Apps (\(filteredApps.count))"))
                            .font(.subheadline.bold())
                        Spacer()
                        Button {
                            taskCenter.enqueue(
                                key: "scan.installed_apps",
                                module: .deepUninstaller,
                                title: L.tr("枚举已安装应用", "列舉已安裝應用", "Scan Installed Apps"),
                                initialStep: L.tr("正在扫描 /Applications...", "正在掃描 /Applications...", "Scanning /Applications...")
                            ) { reporter in
                                let discovered = await DeepUninstallerService.shared.discoverInstalledApps(reporter: reporter)
                                if !reporter.isCancelled {
                                    await DeepUninstallerViewModel.shared.persistInstalledApps(discovered)
                                }
                                return L.tr("共 \(discovered.count) 款应用", "共 \(discovered.count) 款應用", "\(discovered.count) apps")
                            }
                        } label: {
                            Label(scanningApps ? L.tr("扫描中", "掃描中", "Busy") : L.tr("刷新列表", "刷新列表", "Refresh"), systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(scanningApps)
                    }

                    WheelFriendlyScrollList(spacing: 4) {
                        ForEach(filteredApps) { app in
                            installedAppRow(app)
                        }
                    }
                }
            }
            .frame(width: 340)

            BentoCard(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(L.tr("关联文件明细", "關聯檔案明細", "Associated Files"))
                            .font(.subheadline.bold())

                        if !focusedAppCandidates.isEmpty {
                            let checkedCnt = focusedAppCandidates.filter { $0.isSelected }.count
                            Text(L.tr("已选 \(checkedCnt)/\(focusedAppCandidates.count) 项",
                                      "已選 \(checkedCnt)/\(focusedAppCandidates.count) 項",
                                      "\(checkedCnt)/\(focusedAppCandidates.count) checked"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if let selID = vm.selectedAppID,
                           let selApp = vm.apps.first(where: { $0.id == selID }) {
                            let gatherKey = AppState.suiteGatherJobKey(for: selApp.appURL.path)
                            let gatheringThis = taskCenter.isKeyActive(gatherKey)

                            Button {
                                appState.setInstalledAppCheckedImmediately(selApp, checked: true)
                                appState.enqueueOneClickGatherFullVendorSuite(
                                    vendorTitle: selApp.name,
                                    hostAppPaths: [selApp.appURL.path],
                                    identifiers: [selApp.bundleID] + selApp.embeddedSubBundleIDs,
                                    startupItems: [],
                                    originModule: .deepUninstaller
                                )
                            } label: {
                                Label(
                                    gatheringThis
                                        ? L.tr("后台归集中...", "背景歸集中...", "Gathering...")
                                        : L.tr("一键全套归集", "一鍵全套歸集", "Full Suite Gather"),
                                    systemImage: "cart.badge.plus"
                                )
                                .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(MacLimparTheme.coralAlert)
                            .controlSize(.small)
                            .disabled(gatheringThis)
                            .help(L.tr("后台深度扫齐该软件的主程序、18 个周边残留目录、自启服务与休眠配置并全部勾选进购物车（右侧显示实时进度条，可随时切页面）",
                                       "背景深度掃齊該軟體的主程式、18 個周邊殘留目錄、自啟服務與休眠設定並全部勾選進購物車（右側顯示即時進度條，可隨時切頁面）",
                                       "Sweeps main .app, all 18 leftover directories & startup plists into Cleanup Cart in the background"))

                            if !focusedAppCandidates.isEmpty {
                                Button(L.tr("全选本页", "全選本頁", "Check All")) {
                                    appState.setAllFocusedAppItemsChecked(appPath: selApp.appURL.path, checked: true)
                                }
                                .font(.caption)
                                .controlSize(.small)

                                Button(L.tr("取消勾选", "取消勾選", "Uncheck")) {
                                    appState.setAllFocusedAppItemsChecked(appPath: selApp.appURL.path, checked: false)
                                }
                                .font(.caption)
                                .controlSize(.small)
                            }
                        }

                        if !plistItems.isEmpty {
                            if lockedPlistsCount > 0 {
                                HStack(spacing: 4) {
                                    Image(systemName: "lock.shield.fill")
                                    Text(L.tr("已锁死 \(lockedPlistsCount)/\(plistItems.count)",
                                              "已鎖死 \(lockedPlistsCount)/\(plistItems.count)",
                                              "Locked \(lockedPlistsCount)/\(plistItems.count)"))
                                }
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Color(red: 0.90, green: 0.48, blue: 0.08))
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                            }

                            Spacer()

                            let allLocked = (lockedPlistsCount == plistItems.count)
                            Button {
                                Task {
                                    if allLocked {
                                        for pItem in plistItems {
                                            if let entry = antiResStore.entry(forPath: pItem.url.path) {
                                                _ = await antiResStore.unlockAndRemoveTombstone(entry)
                                            } else if antiResStore.isPathLocked(pItem.url.path) {
                                                _ = await antiResStore.toggleLock(path: pItem.url.path, vendorNote: pItem.humanTitle)
                                            }
                                        }
                                        appState.statusBanner = L.tr("已解除当前软件全部防复活锁。", "已解除目前軟體全部防復活鎖。", "Unlocked all .plist tombstones for this app.")
                                    } else {
                                        for pItem in plistItems where !antiResStore.isPathLocked(pItem.url.path) {
                                            let ok = await antiResStore.lockPathAgainstResurrection(path: pItem.url.path, vendorNote: pItem.humanTitle)
                                            if ok {
                                                uncheckLockedPathFromCart(pItem.url.path)
                                            }
                                        }
                                        appState.statusBanner = L.tr("🛡️ 已为当前软件全部 .plist 开启防复活锁！", "🛡️ 已為目前軟體全部 .plist 開啟防復活鎖！", "🛡️ Locked all .plist paths against resurrection!")
                                    }
                                }
                            } label: {
                                Label(
                                    allLocked
                                        ? L.tr("全部解锁", "全部解鎖", "Unlock All")
                                        : L.tr("一键全锁 (.plist)", "一鍵全鎖 (.plist)", "Lock All Plists"),
                                    systemImage: allLocked ? "lock.open.fill" : "lock.shield.fill"
                                )
                                .font(.caption)
                            }
                            .tint(allLocked ? .secondary : MacLimparTheme.amberGold)
                        } else {
                            Spacer()
                        }
                    }

                    if focusedAppCandidates.isEmpty {
                        VStack(spacing: 8) {
                            Spacer()
                            Image(systemName: "cart.badge.plus")
                                .font(.system(size: 30))
                                .foregroundColor(MacLimparTheme.azulejoBlue.opacity(0.75))
                            Text(vm.apps.isEmpty
                                 ? L.tr("先点左侧【刷新列表】加载软件", "先點左側【刷新列表】載入軟體", "Click Refresh on the left")
                                 : L.tr("在左侧直接打勾要卸载的软件，或点软件名查看关联文件", "在左側直接打勾要移除的軟體，或點軟體名查看關聯檔案", "Check apps on the left, or click an app row to inspect files"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        if let selID = vm.selectedAppID,
                           let selApp = vm.apps.first(where: { $0.id == selID }) {
                            HStack(spacing: 6) {
                                Image(systemName: selApp.hasSystemExtensions ? "puzzlepiece.extension.fill" : "sparkles")
                                    .font(.caption)
                                    .foregroundColor(selApp.hasSystemExtensions ? MacLimparTheme.amberGold : MacLimparTheme.emeraldSafe)
                                Text(selApp.hasSystemExtensions
                                     ? L.tr("含系统延伸核心（共 \(1 + selApp.embeddedSubBundleIDs.count) 个子组件）：结算时将自动先清 TCC 权限、停守护服务，并调起 Finder 官方卸载系统延伸核心！",
                                            "含系統延伸核心（共 \(1 + selApp.embeddedSubBundleIDs.count) 個子元件）：結算時將自動先清 TCC 權限、停守護服務，並調起 Finder 官方卸載系統延伸核心！",
                                            "Has System Extension (\(1 + selApp.embeddedSubBundleIDs.count) sub-bundles): checkout revokes TCC first, halts daemons & recycles via Finder!")
                                     : L.tr("干净卸载管线就绪：结算时将自动先撤销 \(1 + selApp.embeddedSubBundleIDs.count) 个组件 TCC 权限，移入垃圾桶后自动刷空 cfprefsd 注册偏好缓存。",
                                            "乾淨卸載管線就緒：結算時將自動先撤銷 \(1 + selApp.embeddedSubBundleIDs.count) 個元件 TCC 權限，移入垃圾桶後自動刷空 cfprefsd 註冊偏好快取。",
                                            "Clean pipeline ready: revokes \(1 + selApp.embeddedSubBundleIDs.count) TCC grant IDs before trashing & flushes cfprefsd cache."))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(
                                (selApp.hasSystemExtensions ? MacLimparTheme.amberGold : MacLimparTheme.emeraldSafe).opacity(0.09)
                            ))
                        }

                        WheelFriendlyScrollList {
                            ForEach(focusedAppCandidates) { item in
                                uninstallerCandidateRow(item)
                            }
                        }
                    }
                }
            }
        }
    }

    private func uncheckLockedPathFromCart(_ path: String) {
        for idx in appState.previewPool.indices where appState.previewPool[idx].url.path == path {
            appState.previewPool[idx].isSelected = false
        }
    }

    @ViewBuilder
    private func uninstallerCandidateRow(_ item: CleanupCandidate) -> some View {
        let isPlist = (item.url.pathExtension.lowercased() == "plist")
        let path = item.url.path
        let isLocked = isPlist && antiResStore.isPathLocked(path)
        let isBusy = isPlist && antiResStore.isPathBusy(path)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if isLocked {
                    // Replace cart checkmark with high-contrast shield icon while locked so cart checkout never touches the lock
                    Image(systemName: "lock.shield.fill")
                        .font(.title3)
                        .foregroundColor(Color(red: 0.88, green: 0.45, blue: 0.06))
                        .padding(.leading, 10)
                        .padding(.vertical, 4)
                        .help(L.tr("此路径已写入防复活只读占位锁（原文件已移入垃圾桶）", "此路徑已寫入防復活唯讀佔位鎖（原檔案已移入垃圾桶）", "Protected by read-only tombstone lock"))

                    RealFileIconView(path: path, hostAppPath: item.hostAppPath, size: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.humanTitle)
                                .font(.system(size: 13, weight: .bold))
                                .lineLimit(1)
                            Text(L.tr("🛡️ 防复活已生效", "🛡️ 防復活已生效", "🛡️ Tombstone Active"))
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color(red: 0.90, green: 0.48, blue: 0.08))
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                        }
                        Text(path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()
                } else {
                    HumanCandidateRow(item: item) {
                        appState.toggleCandidate(item.id)
                    }
                }

                if isPlist {
                    AntiResurrectionSlidingSwitch(isLocked: isLocked, isBusy: isBusy) {
                        let note = item.hostAppName.map { "\($0) — \(item.url.lastPathComponent)" } ?? item.humanTitle
                        Task {
                            let outcome = await antiResStore.toggleLock(path: path, vendorNote: note)
                            if outcome.succeeded {
                                if outcome.isNowLocked {
                                    uncheckLockedPathFromCart(path)
                                    appState.statusBanner = L.tr(
                                        "🛡️ 已开启防复活锁：\(item.url.lastPathComponent)（原文件已移入垃圾桶，再点开关可解除）",
                                        "🛡️ 已開啟防復活鎖：\(item.url.lastPathComponent)（原檔案已移入垃圾桶，再點開關可解除）",
                                        "🛡️ Anti-Resurrection Lock ON for \(item.url.lastPathComponent)"
                                    )
                                } else {
                                    appState.statusBanner = L.tr(
                                        "🔓 已解除防复活锁：\(item.url.lastPathComponent)",
                                        "🔓 已解除防復活鎖：\(item.url.lastPathComponent)",
                                        "🔓 Anti-Resurrection Lock OFF for \(item.url.lastPathComponent)"
                                    )
                                }
                            } else {
                                appState.statusBanner = L.tr(
                                    "⚠️ 未完成管理员授权，防复活锁状态未变更（可点右上角【单次授权免输密码】免重复弹窗）",
                                    "⚠️ 未完成管理員授權，防復活鎖狀態未變更（可點右上角【單次授權免輸密碼】免重複彈窗）",
                                    "⚠️ Authorization cancelled or failed (use One-Time Root at top-right to avoid repeated prompts)"
                                )
                            }
                        }
                    }
                    .padding(.trailing, isLocked ? 10 : 4)
                }
            }
            .padding(.vertical, isLocked ? 8 : 0)

            if isLocked {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11))
                    Text(L.tr(
                        "原配置文件已移入垃圾桶，并已在原路径写入只读防复活锁；重装该软件前再点右侧【已锁死】开关即可解锁。",
                        "原設定檔已移入垃圾桶，並已在原路徑寫入唯讀防復活鎖；重裝該軟體前再點右側【已鎖死】開關即可解鎖。",
                        "Original plist moved to Trash & read-only tombstone placed; click LOCKED switch on the right anytime to unlock."
                    ))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    Spacer()
                }
                .foregroundColor(Color(red: 0.76, green: 0.36, blue: 0.04))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(red: 0.92, green: 0.50, blue: 0.08).opacity(0.14))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isLocked ? Color(red: 0.92, green: 0.50, blue: 0.08).opacity(0.09) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    isLocked ? Color(red: 0.90, green: 0.48, blue: 0.08).opacity(0.80) : Color.clear,
                    lineWidth: isLocked ? 1.6 : 0
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .animation(.easeInOut(duration: 0.18), value: isLocked)
    }

    private func installedAppRow(_ app: InstalledAppBundle) -> some View {
        let checkState = appState.appCartCheckState(appPath: app.appURL.path)
        let isFocused = (vm.selectedAppID == app.id)
        let iconSymbol: String = {
            switch checkState {
            case .full: return "checkmark.circle.fill"
            case .partial: return "minus.circle.fill"
            case .none: return "circle"
            }
        }()

        return HStack(spacing: 10) {
            Button {
                let willCheck = (checkState == .none)
                vm.selectedAppID = app.id
                vm.selectedAppPath = app.appURL.path
                appState.setInstalledAppCheckedImmediately(app, checked: willCheck)

                if willCheck {
                    appState.enqueueAppLeftoverDiscovery(for: app, autoCheckIntoCart: true, forceCheckAll: false)
                }
            } label: {
                Image(systemName: iconSymbol)
                    .font(.title3)
                    .foregroundColor(checkState == .none ? .secondary.opacity(0.6) : MacLimparTheme.azulejoBlue)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 9) {
                RealFileIconView(path: app.appURL.path, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        if app.hasSystemExtensions {
                            Text(L.tr("🧩延伸", "🧩延伸", "🧩Ext"))
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(MacLimparTheme.amberGold.opacity(0.18))
                                .foregroundColor(Color(red: 0.80, green: 0.38, blue: 0.05))
                                .clipShape(Capsule())
                        }
                    }
                    Text(app.bundleID)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(ByteCountFormatter.string(fromByteCount: app.appSizeBytes, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                vm.selectedAppID = app.id
                vm.selectedAppPath = app.appURL.path
                appState.enqueueAppLeftoverDiscovery(for: app, autoCheckIntoCart: false, forceCheckAll: false)
            }

            let rowGatherKey = AppState.suiteGatherJobKey(for: app.appURL.path)
            let rowGathering = taskCenter.isKeyActive(rowGatherKey)
            Button {
                vm.selectedAppID = app.id
                vm.selectedAppPath = app.appURL.path
                appState.setInstalledAppCheckedImmediately(app, checked: true)
                appState.enqueueOneClickGatherFullVendorSuite(
                    vendorTitle: app.name,
                    hostAppPaths: [app.appURL.path],
                    identifiers: [app.bundleID] + app.embeddedSubBundleIDs,
                    startupItems: [],
                    originModule: .deepUninstaller
                )
            } label: {
                if rowGathering {
                    ProgressView().controlSize(.mini)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "cart.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(MacLimparTheme.coralAlert)
                        .padding(5)
                        .background(Circle().fill(MacLimparTheme.coralAlert.opacity(0.12)))
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .disabled(rowGathering)
            .help(L.tr("一键全套归集：后台搜齐该软件主程序及全部周边残留、自启配置装入购物车（右侧显示实时进度条）",
                       "一鍵全套歸集：背景搜齊該軟體主程式及全部周邊殘留、自啟設定裝入購物車（右側顯示即時進度條）",
                       "1-Click Full Suite Gather: sweeps main .app, all 18 leftover folders & startup plists into Cleanup Cart"))
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused ? MacLimparTheme.azulejoBlue.opacity(0.15) : (checkState != .none ? MacLimparTheme.azulejoBlue.opacity(0.07) : Color.clear))
        )
    }

    private var orphansView: some View {
        let busy = taskCenter.isKeyActive("scan.orphans")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(L.tr("全选全部残留", "全選全部殘留", "Check All Orphans")) {
                    for idx in appState.previewPool.indices where appState.previewPool[idx].module == .deepUninstaller && appState.previewPool[idx].categoryKey == "Orphaned Leftovers" {
                        let p = appState.previewPool[idx].url.path
                        if !AntiResurrectionStore.shared.isPathLocked(p) {
                            appState.previewPool[idx].isSelected = true
                        }
                    }
                }
                Button(L.tr("仅选纯缓存项", "僅選純快取項", "Caches Only")) {
                    for idx in appState.previewPool.indices where appState.previewPool[idx].module == .deepUninstaller && appState.previewPool[idx].categoryKey == "Orphaned Leftovers" {
                        appState.previewPool[idx].isSelected = (appState.previewPool[idx].confidence == .safeExact)
                    }
                }
                Button(L.tr("取消本栏勾选", "取消本欄勾選", "Uncheck Tab")) {
                    for idx in appState.previewPool.indices where appState.previewPool[idx].module == .deepUninstaller && appState.previewPool[idx].categoryKey == "Orphaned Leftovers" {
                        appState.previewPool[idx].isSelected = false
                    }
                }
                Spacer()
                Button {
                    taskCenter.enqueue(
                        key: "scan.orphans",
                        module: .deepUninstaller,
                        title: L.tr("扫描无主孤立残留", "掃描無主孤立殘留", "Scan Orphaned Leftovers"),
                        initialStep: L.tr("构建已装应用白名单...", "建構已裝應用白名單...", "Building installed app whitelist...")
                    ) { reporter in
                        let orphans = await DeepUninstallerService.shared.scanOrphanedLeftovers(reporter: reporter)
                        if !reporter.isCancelled {
                            await AppState.shared.commitModuleScanResults(orphans, for: .deepUninstaller)
                        }
                        return L.tr("检出 \(orphans.count) 项无主残留", "檢出 \(orphans.count) 項無主殘留", "Found \(orphans.count) orphans")
                    }
                } label: {
                    Label(busy ? L.tr("扫描中...", "掃描中...", "Scanning...") : L.tr("扫描残留", "掃描殘留", "Scan Orphans"), systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }

            WheelFriendlyScrollList {
                ForEach(orphanCandidates) { item in
                    uninstallerCandidateRow(item)
                }
            }
        }
    }

    private var tombstoneLocksView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .foregroundColor(Color(red: 0.88, green: 0.45, blue: 0.06))
                Text(L.tr("重装对应正版软件前，点击右侧橙色【已锁死】开关即可一键解锁恢复正常安装",
                          "重裝對應正版軟體前，點擊右側橙色【已鎖死】開關即可一鍵解鎖恢復正常安裝",
                          "Before reinstalling an app, click its orange LOCKED switch on the right to unlock"))
                    .font(.caption.weight(.medium))
                    .foregroundColor(Color(red: 0.80, green: 0.38, blue: 0.05))
                Spacer()
            }

            if antiResStore.entries.isEmpty {
                BentoCard(padding: 26) {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.open.desktopcomputer")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text(L.tr("当前未开启任何防复活锁", "目前未開啟任何防復活鎖", "No Active Anti-Resurrection Locks"))
                            .font(.subheadline.bold())
                        Text(L.tr("在“已装软件”或“孤立残留”列表中拨动 .plist 右侧的【防复活】开关，即可在此集中管理。",
                                  "在「已裝軟體」或「孤立殘留」列表中撥動 .plist 右側的【防復活】開關，即可在此集中管理。",
                                  "Toggle the Anti-Resurrection switch next to any .plist item to manage active locks here."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                Spacer()
            } else {
                WheelFriendlyScrollList {
                    ForEach(antiResStore.entries) { entry in
                        HStack(spacing: 12) {
                            Image(systemName: "lock.shield.fill")
                                .font(.title2)
                                .foregroundColor(Color(red: 0.88, green: 0.45, blue: 0.06))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(entry.vendorNote)
                                        .font(.subheadline.bold())
                                    Text(L.tr("🛡️ 只读锁生效中", "🛡️ 唯讀鎖生效中", "🛡️ Read-Only Locked"))
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color(red: 0.90, green: 0.48, blue: 0.08))
                                        .foregroundColor(.white)
                                        .clipShape(Capsule())
                                }
                                Text(entry.targetPath)
                                    .font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            AntiResurrectionSlidingSwitch(
                                isLocked: true,
                                isBusy: antiResStore.isPathBusy(entry.targetPath)
                            ) {
                                Task {
                                    let ok = await antiResStore.unlockAndRemoveTombstone(entry)
                                    if ok {
                                        appState.statusBanner = L.tr(
                                            "🔓 已解除防复活锁：\(entry.vendorNote)",
                                            "🔓 已解除防復活鎖：\(entry.vendorNote)",
                                            "🔓 Unlocked \(entry.vendorNote)"
                                        )
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color(red: 0.92, green: 0.50, blue: 0.08).opacity(0.09))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color(red: 0.90, green: 0.48, blue: 0.08).opacity(0.75), lineWidth: 1.5)
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Module 7: Startup, Background Processes & macOS 27.3 Protection/TCC Override Audit
@MainActor
public final class StartupBackgroundViewModel: ObservableObject {
    public static let shared = StartupBackgroundViewModel()
    @Published public var tab: Int = 0
    @Published public var showHighRiskOnlyInAudit: Bool = false
    private init() {}
}

public struct StartupBackgroundView: View {
    @ObservedObject var service = StartupAndBackgroundService.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var prefs = AppPreferencesStore.shared
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared
    @ObservedObject var vm = StartupBackgroundViewModel.shared

    public init() {}

    private var isJobActive: Bool { taskCenter.isKeyActive("scan.startup_bg") }

    private var filteredStartups: [StartupServiceItem] {
        service.startupItems.filter { $0.matchesSearch(appState.globalSearchText) }
    }

    private var groupedVendors: [(vendor: String, items: [StartupServiceItem])] {
        let grouped = Dictionary(grouping: filteredStartups, by: { $0.vendorGroupTitle })
        return grouped.map { ($0.key, $0.value) }.sorted { $0.vendor.localizedCaseInsensitiveCompare($1.vendor) == .orderedAscending }
    }

    private var filteredProcesses: [RunningBackgroundProcess] {
        service.backgroundProcesses.filter { $0.matchesSearch(appState.globalSearchText) }
    }

    private var filteredProtectionAudit: [ProtectionAuditEntry] {
        service.visibleProtectionAuditEntries.filter { entry in
            (!vm.showHighRiskOnlyInAudit || entry.isActionableRisk) &&
            entry.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L.tr("开机自启、后台进程与越权保护管控", "開機自啟、背景行程與越權保護管控", "Startup, Background & Protection Control"))
                    .font(.title2.bold())
                Spacer()

                Picker("", selection: $vm.tab) {
                    Text(L.tr("开机自启 (\(filteredStartups.count))", "開機自啟 (\(filteredStartups.count))", "Startups (\(filteredStartups.count))")).tag(0)
                    Text(L.tr("活跃背景 (\(filteredProcesses.count))", "活躍背景 (\(filteredProcesses.count))", "Processes (\(filteredProcesses.count))")).tag(1)
                    Text(L.tr("越权与自保 (\(service.actionableProtectionRisksCount)/\(service.visibleProtectionAuditEntries.count))",
                              "越權與自保 (\(service.actionableProtectionRisksCount)/\(service.visibleProtectionAuditEntries.count))",
                              "Protection (\(service.actionableProtectionRisksCount)/\(service.visibleProtectionAuditEntries.count))")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 450)

                Button {
                    taskCenter.enqueue(
                        key: "scan.startup_bg",
                        module: .startupAndBg,
                        title: L.tr("穿透扫描自启、后台与越权审计", "穿透掃描自啟、背景與越權審計", "Scan Startups, Processes & Protection"),
                        initialStep: L.tr("正在扫描 Launchd 与 TCC...", "正在掃描 Launchd 與 TCC...", "Scanning Launchd & TCC.db...")
                    ) { reporter in
                        await StartupAndBackgroundService.shared.refreshAll(reporter: reporter)
                        let c = await MainActor.run { StartupAndBackgroundService.shared.startupItems.count }
                        let r = await MainActor.run { StartupAndBackgroundService.shared.actionableProtectionRisksCount }
                        return L.tr("自启 \(c) 项 · 关注 \(r) 项", "自啟 \(c) 項 · 關注 \(r) 項", "\(c) startups · \(r) alerts")
                    }
                } label: {
                    Label(isJobActive ? L.tr("扫描中...", "掃描中...", "Scanning...") : L.tr("重新扫描", "重新掃描", "Scan"), systemImage: "bolt.shield.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isJobActive)
            }

            ModuleInlineProgressBanner(module: .startupAndBg)
            startupHistoryStrip

            UniversalSearchHeader(
                placeholder: L.tr("搜软件名、马甲或权限（如 Ivanti / VPN / Override / 越权 / 幽灵）...",
                                  "搜軟體名、馬甲或權限（如 Ivanti / VPN / Override / 越權 / 幽靈）...",
                                  "Search app, alias, or permission (Ivanti / VPN / Override / Ghost)..."),
                showConfidencePills: false
            )

            if vm.tab == 0 {
                startupListTab
            } else if vm.tab == 1 {
                backgroundProcessesTab
            } else {
                protectionAndTCCAuditTab
            }
        }
        .padding(18)
    }

    @ViewBuilder
    private var startupHistoryStrip: some View {
        if let lastDate = service.lastScannedAt {
            HStack(spacing: 10) {
                Image(systemName: "clock.badge.checkmark")
                    .foregroundColor(MacLimparTheme.azulejoBlue)
                    .font(.caption)
                Text(L.tr(
                    "上次扫描：\(lastDate.formatted(date: .abbreviated, time: .shortened))",
                    "上次掃描：\(lastDate.formatted(date: .abbreviated, time: .shortened))",
                    "Last scan: \(lastDate.formatted(date: .abbreviated, time: .shortened))"
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                if service.newStartupItemsCount > 0 {
                    Button {
                        vm.tab = 0
                        appState.globalSearchText = L.tr("新增", "新增", "new")
                    } label: {
                        Text(L.tr("🆕 新增 \(service.newStartupItemsCount) 项", "🆕 新增 \(service.newStartupItemsCount) 項", "🆕 \(service.newStartupItemsCount) new"))
                            .font(.caption2.bold())
                            .padding(.horizontal, 8).padding(.vertical, 2.5)
                            .background(MacLimparTheme.coralAlert.opacity(0.14))
                            .foregroundColor(MacLimparTheme.coralAlert)
                            .clipShape(Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MacLimparTheme.azulejoBlue.opacity(0.06)))
        }
    }

    private var startupListTab: some View {
        WheelFriendlyScrollList(spacing: 10) {
            ForEach(groupedVendors, id: \.vendor) { group in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(group.vendor).font(.headline)
                        Text("(\(group.items.count))").font(.caption).foregroundColor(.secondary)
                        Spacer()

                        Button {
                            Task {
                                let ok = await service.setFrozenState(true, for: group.items)
                                if ok {
                                    appState.statusBanner = L.tr(
                                        "❄️ 已休眠「\(group.vendor)」并移入保险箱（系统设置“登录项”已同步关闭）！",
                                        "❄️ 已休眠「\(group.vendor)」並移入保險箱（系統設定「登入項目」已同步關閉）！",
                                        "❄️ Froze & vaulted \(group.vendor) (macOS Login Items automatically cleared)!"
                                    )
                                }
                            }
                        } label: {
                            Text(L.tr("整组停止并休眠", "整組停止並休眠", "Stop & Freeze All"))
                                .font(.caption)
                        }
                        .help(L.tr("不删软件，停止后台运行并将启动项移入休眠保险箱（系统设置“登录项”开关会自动消失/关闭）",
                                   "不刪軟體，停止背景執行並將啟動項移入休眠保險箱（系統設定「登入項目」開關會自動消失/關閉）",
                                   "Stops services & vaults plists so macOS Login Items turns OFF automatically without deleting the app"))

                        Button(L.tr("整组唤醒", "整組喚醒", "Wake All")) {
                            Task {
                                let ok = await service.setFrozenState(false, for: group.items)
                                if ok {
                                    appState.statusBanner = L.tr(
                                        "☀️ 已从休眠保险箱恢复「\(group.vendor)」开机服务。",
                                        "☀️ 已從休眠保險箱恢復「\(group.vendor)」開機服務。",
                                        "☀️ Restored \(group.vendor) services from Sleep Vault."
                                    )
                                }
                            }
                        }
                        .font(.caption)

                        if group.vendor != "User Scheduled Cron Tasks" {
                            let hostPaths = group.items.compactMap { $0.hostAppPath }
                            let ids = group.items.map { $0.label } + group.items.flatMap { $0.aliases }
                            let uniqueSeed = ([group.vendor] + hostPaths + ids.prefix(3)).joined(separator: "|")
                            let isGatheringGroup = taskCenter.isKeyActive(AppState.suiteGatherJobKey(for: uniqueSeed))

                            Button {
                                appState.enqueueOneClickGatherFullVendorSuite(
                                    vendorTitle: group.vendor,
                                    hostAppPaths: hostPaths,
                                    identifiers: ids,
                                    startupItems: group.items,
                                    originModule: .startupAndBg
                                )
                            } label: {
                                Label(
                                    isGatheringGroup
                                        ? L.tr("后台归集中...", "背景歸集中...", "Gathering...")
                                        : L.tr("一键全套清理", "一鍵全套清理", "Full Purge"),
                                    systemImage: "cart.badge.plus"
                                )
                                .font(.caption)
                            }
                            .tint(MacLimparTheme.coralAlert)
                            .disabled(isGatheringGroup)
                            .help(L.tr("后台一键归集：自动搜齐该软件的主程序、所有马甲自启服务与周边残留装进购物车（右侧显示实时进度条，可随时切页面）！",
                                       "背景一鍵歸集：自動搜齊該軟體的主程式、所有馬甲自啟服務與周邊殘留裝進購物車（右側顯示即時進度條，可隨時切頁面）！",
                                       "Background 1-Click Full Suite Purge: gathers main .app, daemons & leftovers with live right-panel progress!"))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 4)

                    ForEach(group.items) { item in
                        startupItemRow(item)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.025)))
            }
        }
    }

    private var backgroundProcessesTab: some View {
        WheelFriendlyScrollList {
            ForEach(filteredProcesses) { proc in
                HStack(spacing: 12) {
                    RealFileIconView(path: proc.executablePath, size: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(proc.name) — \(proc.vendorGroupTitle)")
                                .font(.system(size: 13, weight: .semibold))
                            if proc.isSystemExtension {
                                HoverExplainBadge(
                                    label: L.tr("🧩 系统延伸 (SIP)", "🧩 系統延伸 (SIP)", "🧩 System Extension"),
                                    color: MacLimparTheme.amberGold,
                                    tooltipTitle: L.tr("macOS 内核托管的系统延伸功能", "macOS 核心託管的系統延伸功能", "SIP-Managed System Extension"),
                                    tooltipBody: L.tr("如 OBS 虚拟摄像头或 Little Snitch 网络过滤：强杀会 0.1 秒复活，点右侧【延伸开关 ↗】在系统设置中关闭开关即可永久停驻！",
                                                      "如 OBS 虛擬攝影機或 Little Snitch 網路過濾：強殺會 0.1 秒復活，點右側【延伸開關 ↗】在系統設定中關閉開關即可永久停駐！",
                                                      "Managed by sysextd under SIP; click Extensions ↗ to toggle OFF permanently without deleting the app.")
                                )
                            } else if proc.hasKeepAliveLock {
                                HoverExplainBadge(
                                    label: L.tr("KeepAlive 保活锁", "KeepAlive 保活鎖", "KeepAlive"),
                                    color: MacLimparTheme.coralAlert,
                                    tooltipTitle: L.tr("普通强杀会立刻复活", "普通強殺會立刻復活", "Auto-Respawns If Killed"),
                                    tooltipBody: L.tr("点右侧【停止并休眠】将通过 launchctl 连根卸载停止。", "點右側【停止並休眠】將透過 launchctl 連根卸載停止。", "Stop & Freeze unloads its launchd job so it stays stopped.")
                                )
                            }
                        }
                        Text("PID \(proc.pid) · \(proc.executablePath)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text(String(format: "CPU %.1f%% · %.1f MB", proc.cpuPercent, proc.memoryMB))
                        .font(.caption.monospacedDigit())

                    if proc.isSystemExtension {
                        Button(L.tr("延伸开关 ↗", "延伸開關 ↗", "Extensions ↗")) {
                            prefs.openSystemLoginItemsSettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MacLimparTheme.azulejoBlue)
                        .controlSize(.small)
                    } else {
                        Button(proc.hasKeepAliveLock ? L.tr("停止并休眠", "停止並休眠", "Stop & Freeze") : L.tr("立即停止", "立即停止", "Stop Now")) {
                            Task { await service.terminateBackgroundProcess(proc) }
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.025)))
            }
        }
    }

    private var protectionAndTCCAuditTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !service.tccDatabaseReadable && !prefs.hasFullDiskAccess {
                BentoCard(padding: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                            .foregroundColor(MacLimparTheme.amberGold)
                        Text(L.tr("开启磁盘权限后即可审计 TCC.db 中的越权保护与幽灵残留记录。", "開啟磁碟權限後即可審計 TCC.db 中的越權保護與幽靈殘留紀錄。", "Enable Disk Access to audit TCC.db override & ghost records."))
                            .font(.caption)
                        Spacer()
                        Button(L.tr("授权引导", "授權引導", "Setup")) {
                            prefs.presentFDAGuideModal()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                Toggle(isOn: $vm.showHighRiskOnlyInAudit) {
                    Text(L.tr("仅看关注项 (\(service.actionableProtectionRisksCount))",
                              "僅看關注項 (\(service.actionableProtectionRisksCount))",
                              "Alerts Only (\(service.actionableProtectionRisksCount))"))
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)

                if service.visibleOrphanGhostCount > 0 {
                    Button {
                        Task {
                            let msg = await service.purgeAllOrphanedGhosts()
                            appState.statusBanner = msg
                        }
                    } label: {
                        Label(
                            service.isBatchPurgingGhosts
                                ? L.tr("正在物理抹除残留记录...", "正在物理抹除殘留紀錄...", "Wiping TCC.db Ghosts...")
                                : L.tr("一键物理真删卸载残留 (\(service.visibleOrphanGhostCount))",
                                       "一鍵物理真刪卸載殘留 (\(service.visibleOrphanGhostCount))",
                                       "True-Delete Ghost Records (\(service.visibleOrphanGhostCount))"),
                            systemImage: "sparkles"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MacLimparTheme.azulejoBlue)
                    .controlSize(.small)
                    .disabled(service.isBatchPurgingGhosts)
                }

                Spacer()

                Button(L.tr("系统隐私设置", "系統隱私設定", "Privacy Settings")) {
                    prefs.openPrivacyAndSecuritySettings()
                }
                .font(.caption)
            }

            if filteredProtectionAudit.isEmpty {
                BentoCard(padding: 24) {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 34))
                            .foregroundColor(MacLimparTheme.emeraldSafe)
                        Text(service.lastScannedAt == nil
                             ? L.tr("点击右上角【重新扫描】开始审计", "點擊右上角【重新掃描】開始審計", "Click Scan above to start")
                             : L.tr("未检出匹配的越权自启或幽灵权限", "未檢出符合的越權自啟或幽靈權限", "No matching override or ghost risks"))
                            .font(.subheadline.bold())
                    }
                    .frame(maxWidth: .infinity)
                }
                Spacer()
            } else {
                WheelFriendlyScrollList {
                    ForEach(filteredProtectionAudit) { entry in
                        protectionAuditRow(entry)
                    }
                }
            }
        }
    }

    private func protectionAuditRow(_ entry: ProtectionAuditEntry) -> some View {
        let trashPaths = entry.trashableConfigPaths
        let canStageToCart = !trashPaths.isEmpty
        let isAllInCart = canStageToCart && appState.areAllPathsSelectedInCart(trashPaths)

        return HStack(spacing: 12) {
            if canStageToCart {
                Button {
                    let candidates: [CleanupCandidate] = trashPaths.map { p in
                        let url = URL(fileURLWithPath: p)
                        return CleanupCandidate(
                            url: url,
                            physicalBytes: PhysicalFileInspector.physicalAllocatedBytes(for: url).bytes,
                            requiresAdmin: p.hasPrefix("/Library/"),
                            confidence: .reviewSuggested,
                            isSelected: true,
                            module: .startupAndBg,
                            categoryKey: "Protection Startup Plist",
                            hostAppName: entry.displayTitle,
                            hostAppPath: entry.hostAppPath,
                            vendorAliases: entry.aliases,
                            humanTitle: "\(entry.displayTitle) — \(url.lastPathComponent)",
                            humanDescription: entry.humanExplanation,
                            hoverImpactNote: entry.hoverActionAdvice
                        )
                    }
                    appState.toggleMultiplePathsInCart(candidates)
                } label: {
                    Image(systemName: isAllInCart ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(isAllInCart ? MacLimparTheme.azulejoBlue : .secondary.opacity(0.6))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L.tr("打勾将该软件的开机自启配置文件 (.plist) 加入购物车移入废纸篓", "打勾將該軟體的開機自啟設定檔 (.plist) 加入購物車移入垃圾桶", "Check to add this app's startup plist(s) to Cleanup Cart"))
            } else {
                Image(systemName: "minus.circle")
                    .font(.title3)
                    .foregroundColor(.secondary.opacity(0.22))
                    .padding(4)
                    .help(L.tr("该软件无独立 plist 配置文件；请用右侧【停止并休眠】或【撤销权限】管控，或去卸载页移除主程序", "該軟體無獨立 plist 設定檔；請用右側【停止並休眠】或【撤銷權限】管控，或去解除安裝頁移除主程式", "No standalone plist file; use Stop & Freeze or Revoke on the right"))
            }

            RealFileIconView(
                path: entry.hostAppPath ?? trashPaths.first ?? "/System/Library/CoreServices/CoreTypes.bundle",
                size: 30
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.displayTitle)
                        .font(.system(size: 13, weight: .bold))
                    protectionRiskBadge(entry)
                    if !entry.activeBackgroundPIDs.isEmpty {
                        Text(L.tr("🟢 后台运行中 (\(entry.activeBackgroundPIDs.count))",
                                  "🟢 背景執行中 (\(entry.activeBackgroundPIDs.count))",
                                  "🟢 Running (\(entry.activeBackgroundPIDs.count))"))
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(MacLimparTheme.coralAlert.opacity(0.14))
                            .foregroundColor(MacLimparTheme.coralAlert)
                            .clipShape(Capsule())
                    }
                }

                HStack(spacing: 5) {
                    ForEach(Array(entry.grantedServices.prefix(3)), id: \.self) { badgeText in
                        Text(badgeText)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(
                                (badgeText.contains("🚨") ? MacLimparTheme.coralAlert : MacLimparTheme.azulejoBlue)
                                    .opacity(0.13)
                            )
                            .foregroundColor(badgeText.contains("🚨") ? MacLimparTheme.coralAlert : MacLimparTheme.azulejoBlue)
                            .clipShape(Capsule())
                    }
                    if entry.grantedServices.count > 3 {
                        Text("+\(entry.grantedServices.count - 3)")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08))
                            .clipShape(Capsule())
                            .help(entry.grantedServices.joined(separator: " · "))
                    }
                }

                Text(entry.humanExplanation)
                    .font(.caption)
                    .foregroundColor(.primary.opacity(0.82))
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 6) {
                if service.busyActionIDs.contains(entry.id) {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(L.tr("执行中...", "執行中...", "Working..."))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 6)
                } else {
                    if !entry.lockedImmutablePaths.isEmpty {
                        Button(L.tr("解锁自保", "解鎖自保", "Unlock")) {
                            Task {
                                let ok = await service.unlockRogueImmutableLocks(for: entry)
                                appState.statusBanner = ok
                                    ? L.tr("已解除 \(entry.displayTitle) 防删锁。", "已解除 \(entry.displayTitle) 防刪鎖。", "Unlocked \(entry.displayTitle).")
                                    : L.tr("解除已取消。", "解除已取消。", "Cancelled.")
                            }
                        }
                        .controlSize(.small)
                    }

                    if entry.hasDirectFreezableTargets {
                        Button(L.tr("停止并休眠", "停止並休眠", "Stop & Freeze")) {
                            Task {
                                let msg = await service.stopAndFreezeAuditEntry(entry)
                                appState.statusBanner = msg
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MacLimparTheme.amberGold)
                        .controlSize(.small)
                    }

                    if entry.isSystemExtension {
                        Button(L.tr("延伸开关 ↗", "延伸開關 ↗", "Extensions ↗")) {
                            prefs.openSystemLoginItemsSettings()
                            appState.statusBanner = L.tr(
                                "已打开【登录项与延伸功能】：关掉 \(entry.displayTitle) 的延伸/后台开关即可彻底停止常驻（不影响主程序使用）！",
                                "已打開【登入項目與延伸功能】：關掉 \(entry.displayTitle) 的延伸/背景開關即可徹底停止常駐（不影響主程式使用）！",
                                "Opened Login Items & Extensions: toggle OFF \(entry.displayTitle) to stop permanent residence!"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MacLimparTheme.azulejoBlue)
                        .controlSize(.small)
                        .help(L.tr("打开系统设置 -> 通用 -> 登录项与延伸功能，关闭摄像头/网络系统延伸开关",
                                   "打開系統設定 -> 一般 -> 登入項目與延伸功能，關閉攝影機/網路系統延伸開關",
                                   "Open System Settings > General > Login Items & Extensions"))
                    }

                    if entry.hasTCCDatabaseGrants || entry.riskKind == .orphanedGhostGrant {
                        Button(entry.riskKind == .orphanedGhostGrant
                               ? L.tr("彻底真删", "徹底真刪", "True Delete")
                               : L.tr("撤销权限", "撤銷權限", "Revoke")) {
                            Task {
                                let msg = await service.resetTCCPermissions(for: entry)
                                appState.statusBanner = msg
                            }
                        }
                        .controlSize(.small)
                        .help(L.tr("从系统底层 TCC.db 物理抹除此权限记录（若受 Apple CLI 锁死，自动生成置顶显形替身供点「−」减号 100% 物理真删，零假隐藏）",
                                   "從系統底層 TCC.db 物理抹除此權限紀錄（若受 Apple CLI 鎖死，自動生成置頂顯形替身供點「−」減號 100% 物理真刪，零假隱藏）",
                                   "Physically deletes this record from TCC.db (materializes a top-row stub if CLI-locked so '-' removes it completely)"))
                    }

                    if entry.hostAppPath != nil || !entry.linkedStartupLabels.isEmpty {
                        let hostPaths = [entry.hostAppPath].compactMap { $0 }
                        let ids = [entry.clientIdentifier] + entry.linkedStartupLabels + entry.aliases
                        let uniqueSeed = ([entry.displayTitle] + hostPaths + ids.prefix(3)).joined(separator: "|")
                        let isGatheringAudit = taskCenter.isKeyActive(AppState.suiteGatherJobKey(for: uniqueSeed))

                        Button(isGatheringAudit ? L.tr("归集中...", "歸集中...", "Gathering...") : L.tr("全套清理", "全套清理", "Full Purge")) {
                            let labelSet = Set(entry.linkedStartupLabels)
                            let matchedStartups = service.startupItems.filter { labelSet.contains($0.label) }
                            appState.enqueueOneClickGatherFullVendorSuite(
                                vendorTitle: entry.displayTitle,
                                hostAppPaths: hostPaths,
                                identifiers: ids,
                                startupItems: matchedStartups,
                                originModule: .startupAndBg
                            )
                        }
                        .controlSize(.small)
                        .tint(MacLimparTheme.coralAlert)
                        .disabled(isGatheringAudit)
                        .help(L.tr("后台一键搜齐该软件的主程序、后台服务与全盘残留放进购物车（右侧实时显示进度条，不影响切页）",
                                   "背景一鍵搜齊該軟體的主程式、背景服務與全盤殘留放進購物車（右側即時顯示進度條，不影響切頁）",
                                   "Background-gather main .app, daemons & leftovers into Cleanup Cart with live progress"))
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isAllInCart ? MacLimparTheme.azulejoBlue.opacity(0.09) : Color.primary.opacity(0.025)))
        .onHover { inside in
            if inside {
                AppState.shared.setHoverExplanation(title: entry.displayTitle, detail: entry.hoverActionAdvice)
            }
        }
    }

    @ViewBuilder
    private func protectionRiskBadge(_ entry: ProtectionAuditEntry) -> some View {
        switch entry.riskKind {
        case .overrideWithAutostart:
            HoverExplainBadge(
                label: entry.hasProtectionOverride
                    ? L.tr("🚨 保护覆写+自启", "🚨 保護覆寫+自啟", "🚨 Override+BG")
                    : L.tr("🟠 高权限+后台", "🟠 高權限+背景", "🟠 High-TCC+BG"),
                color: entry.hasProtectionOverride ? MacLimparTheme.coralAlert : MacLimparTheme.amberGold,
                tooltipTitle: L.tr("高权限叠加后台运行", "高權限疊加背景執行", "Privileged Background Activity"),
                tooltipBody: entry.hoverActionAdvice
            )
        case .selfLockedLaunchd:
            HoverExplainBadge(
                label: L.tr("🔒 防删自锁", "🔒 防刪自鎖", "🔒 Self-Locked"),
                color: MacLimparTheme.coralAlert,
                tooltipTitle: L.tr("第三方自设不可变锁", "第三方自設不可變鎖", "BSD Immutable Lock"),
                tooltipBody: entry.humanExplanation
            )
        case .orphanedGhostGrant:
            HoverExplainBadge(
                label: L.tr("👻 卸载残留记录(无进程)", "👻 卸載殘留紀錄(無進程)", "👻 Stale Record (0 PID)"),
                color: MacLimparTheme.amberGold,
                tooltipTitle: L.tr("并非正在运行的进程（0 CPU / 0 内存）", "並非正在執行的行程（0 CPU / 0 記憶體）", "Dead SQLite Row — Zero Running Process"),
                tooltipBody: entry.humanExplanation
            )
        case .authorizedManualApp:
            HoverExplainBadge(
                label: L.tr("🛡️ 无后台自启", "🛡️ 無背景自啟", "🛡️ Manual Only"),
                color: MacLimparTheme.emeraldSafe,
                tooltipTitle: L.tr("无后台常驻守护", "無背景常駐守護", "No Background Daemons"),
                tooltipBody: entry.humanExplanation
            )
        }
    }

    private func startupItemRow(_ item: StartupServiceItem) -> some View {
        let canTrashPlist = item.hasStandaloneTrashablePlist && FileManager.default.fileExists(atPath: item.plistOrSourcePath)
        let isCheckedInCart = canTrashPlist && appState.isPathSelectedInCart(item.plistOrSourcePath)

        return HStack(spacing: 12) {
            if canTrashPlist {
                Button {
                    let url = URL(fileURLWithPath: item.plistOrSourcePath)
                    appState.togglePathInCart {
                        CleanupCandidate(
                            url: url,
                            physicalBytes: PhysicalFileInspector.physicalAllocatedBytes(for: url).bytes,
                            requiresAdmin: item.plistOrSourcePath.hasPrefix("/Library/"),
                            confidence: .reviewSuggested,
                            isSelected: true,
                            module: .startupAndBg,
                            categoryKey: "Startup Plist",
                            hostAppName: item.vendorGroupTitle,
                            hostAppPath: item.hostAppPath,
                            vendorAliases: item.aliases,
                            humanTitle: "\(item.vendorGroupTitle) — \(item.label)",
                            humanDescription: item.humanSummary,
                            hoverImpactNote: L.tr("结算时会自动停止服务并将该 .plist 启动配置文件移入垃圾桶。", "結算時會自動停止服務並將該 .plist 啟動設定檔移入垃圾桶。", "Unloads service and moves this .plist file to Trash on checkout.")
                        )
                    }
                } label: {
                    Image(systemName: isCheckedInCart ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(isCheckedInCart ? MacLimparTheme.azulejoBlue : .secondary.opacity(0.6))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L.tr("打勾＝将该启动配置文件加入购物车移入垃圾桶（彻底拔除自启）", "打勾＝將該啟動設定檔加入購物車移入垃圾桶（徹底拔除自啟）", "Check to move this startup .plist to Trash"))
            } else {
                Image(systemName: "cube.box")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary.opacity(0.45))
                    .padding(6)
                    .help(L.tr("内嵌于 .app 主程序包内部（不可单删文件以免破坏签名；请用右侧【停止并休眠】停用，或到卸载页整套移除主程序）",
                               "內嵌於 .app 主程式包內部（不可單刪檔案以免破壞簽章；請用右側【停止並休眠】停用，或到移除頁整套移除主程式）",
                               "Bundled inside .app (cannot delete single plist; use Stop & Freeze on the right or uninstall the whole .app)"))
            }

            RealFileIconView(path: item.executablePath ?? item.plistOrSourcePath, hostAppPath: item.hostAppPath, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.label).font(.system(size: 13, weight: .semibold))
                    if let pid = item.runningPID {
                        HoverExplainBadge(
                            label: L.tr("运行中 PID \(pid)", "執行中 PID \(pid)", "Running PID \(pid)"),
                            color: MacLimparTheme.emeraldSafe,
                            tooltipTitle: L.tr("正在后台运行", "正在背景執行", "Currently Running"),
                            tooltipBody: item.hoverFreezeExplanation
                        )
                    } else if item.isVaultedFromLoginItems {
                        HoverExplainBadge(
                            label: L.tr("❄️ 已休眠(系统登录项已关)", "❄️ 已休眠(系統登入項已關)", "❄️ Vaulted (Login Item Off)"),
                            color: MacLimparTheme.azulejoBlue,
                            tooltipTitle: L.tr("已移入休眠保险箱，系统设置开关已同步移除", "已移入休眠保險箱，系統設定開關已同步移除", "Vaulted out of Launchd & macOS Login Items"),
                            tooltipBody: item.hoverFreezeExplanation
                        )
                    } else if item.isFrozenByMacLimpar {
                        HoverExplainBadge(
                            label: L.tr("已停止并休眠", "已停止並休眠", "Stopped & Frozen"),
                            color: MacLimparTheme.azulejoBlue,
                            tooltipTitle: L.tr("已停止运行并禁用自启", "已停止執行並停用自啟", "Stopped & Disabled"),
                            tooltipBody: item.hoverFreezeExplanation
                        )
                    }
                    if item.keepAlive {
                        HoverExplainBadge(
                            label: "KeepAlive",
                            color: MacLimparTheme.coralAlert,
                            tooltipTitle: L.tr("带自动复活锁", "帶自動復活鎖", "Auto-Respawn"),
                            tooltipBody: L.tr("点右侧【停止并休眠】即可彻底停掉，不会复活。", "點右側【停止並休眠】即可徹底停掉，不會復活。", "Click Stop & Freeze to halt without respawning.")
                        )
                    }
                }
                Text(item.originalPlistPath).font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            Button(item.isFrozenByMacLimpar ? L.tr("唤醒恢复", "喚醒恢復", "Wake") : L.tr("停止并休眠", "停止並休眠", "Stop & Freeze")) {
                Task { _ = await service.setFrozenState(!item.isFrozenByMacLimpar, for: [item]) }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isCheckedInCart ? MacLimparTheme.azulejoBlue.opacity(0.09) : Color.clear)
        )
        .onHover { inside in
            if inside {
                AppState.shared.setHoverExplanation(title: "\(item.vendorGroupTitle) (\(item.label))", detail: item.hoverFreezeExplanation)
            }
        }
    }
}
