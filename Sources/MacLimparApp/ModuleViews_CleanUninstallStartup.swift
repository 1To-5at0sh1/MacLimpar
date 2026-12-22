import SwiftUI
import AppKit
import MacLimparCore
import MoleBridge
import DeepUninstaller
import StartupManager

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
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("系统垃圾与开发缓存清理", "系統垃圾與開發快取清理", "System Junk & Developer Caches"))
                        .font(.title2.bold())
                    Text(L.tr("探测核心：\(moleManager.status.sourceLabel) (\(moleManager.status.version)) · 自动保存上次结果并对比增减量，清理仅入废纸篓",
                              "探測核心：\(moleManager.status.sourceLabel) (\(moleManager.status.version)) · 自動保存上次結果並對比增減量，清理僅入垃圾桶",
                              "Core: \(moleManager.status.sourceLabel) (\(moleManager.status.version)) · Persists scan results with Delta tracking, Trash-only removal"))
                        .font(.caption)
                        .foregroundColor(.secondary)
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
                        return L.tr("检出 \(found.count) 项缓存，共 \(sz)", "檢出 \(found.count) 項快取，共 \(sz)", "Found \(found.count) caches (\(sz))")
                    }
                } label: {
                    Label(isScanning ? L.tr("后台扫描中...", "背景掃描中...", "Scanning in BG...") : L.tr("重新扫描缓存", "重新掃描快取", "Scan Caches"), systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isScanning)
            }

            ModuleInlineProgressBanner(module: .moleCleaner)
            ModuleScanHistoryBar(module: .moleCleaner)

            UniversalSearchHeader(placeholder: L.tr("搜索缓存名称、软件名（如 Xcode / Chrome / 新增）或路径...", "搜尋快取名稱、軟體名（如 Xcode / Chrome / 新增）或路徑...", "Search cache name, app (Xcode / Chrome / new) or path..."))

            if filteredItems.isEmpty {
                BentoCard(padding: 28) {
                    VStack(spacing: 10) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 38))
                            .foregroundColor(MacLimparTheme.azulejoBlue)
                        Text(appState.moduleScanMetas[.moleCleaner] != nil
                             ? L.tr("当前无匹配的缓存项（上次扫描结果已全部清理干净）", "目前無符合的快取項（上次掃描結果已全部清理乾淨）", "No matching cache items (all previous items were cleaned)")
                             : L.tr("点击右上角【重新扫描缓存】或前往首页【一键全景体检】", "點擊右上角【重新掃描快取】或前往首頁【一鍵全景體檢】", "Click Scan Caches above or run Smart Checkup from Home"))
                            .font(.headline)
                        Text(L.tr("扫描完成后结果会自动保存在本地数据库，下次打开软件直接恢复展示，无需每次重扫。", "掃描完成後結果會自動保存在本機資料庫，下次開啟軟體直接恢復展示，無需每次重掃。", "Scan results are persisted locally in SQLite so they reload immediately next time you launch MacLimpar."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                Spacer()
            } else {
                HStack {
                    Button(L.tr("全选安全项", "全選安全項", "Select Safe Items")) {
                        appState.setSelectionForModule(.moleCleaner, tier: .safeExact, selected: true)
                    }
                    Button(L.tr("全部取消勾选", "全部取消勾選", "Deselect All")) {
                        appState.setSelectionForModule(.moleCleaner, tier: nil, selected: false)
                    }
                    Spacer()
                    Text(L.tr("共 \(filteredItems.count) 项匹配", "共 \(filteredItems.count) 項符合", "\(filteredItems.count) matching items"))
                        .font(.caption).foregroundColor(.secondary)
                }
                List(filteredItems) { item in
                    HumanCandidateRow(item: item) {
                        appState.toggleCandidate(item.id)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(18)
    }
}

// MARK: - Module 2: Deep Uninstaller (Persisted Installed Apps + Orphaned Leftovers + Tombstone Locks)
@MainActor
public final class DeepUninstallerViewModel: ObservableObject {
    public static let shared = DeepUninstallerViewModel()
    private static let appsSnapshotKey = "v8.installed_apps"

    @Published public var subTab: Int = 0
    @Published public var apps: [InstalledAppBundle] = []
    @Published public var selectedAppID: String? = nil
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

    private var moduleCandidates: [CleanupCandidate] {
        appState.previewPool.filter {
            $0.module == .deepUninstaller &&
            (!appState.showSelectedOnly || $0.isSelected) &&
            $0.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("增强应用卸载、孤立残留与防复活管控", "增強應用解除安裝、孤立殘留與防復活管控", "Deep Uninstaller, Orphaned Leftovers & Anti-Resurrection"))
                        .font(.title2.bold())
                    Text(L.tr("提示：macOS 重启后重开旧窗口由系统关机弹窗“重新登录时重新打开窗口”控制，不属于清理器范围。",
                              "提示：macOS 重啟後重開舊視窗由系統關機彈窗「重新登入時重新打開視窗」控制，不屬於清理器範圍。",
                              "Note: Reopening windows after reboot is controlled by macOS shutdown dialog 'Reopen windows when logging back in'."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Picker("", selection: $vm.subTab) {
                    Text(L.tr("已装软件卸载 (\(vm.apps.count))", "已裝軟體解除安裝 (\(vm.apps.count))", "Installed Apps (\(vm.apps.count))")).tag(0)
                    Text(L.tr("孤立无主残留", "孤立無主殘留", "Orphaned Files")).tag(1)
                    Text(L.tr("防复活占位锁 (\(antiResStore.entries.count))", "防復活佔位鎖 (\(antiResStore.entries.count))", "Tombstone Locks (\(antiResStore.entries.count))")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 430)
            }

            ModuleInlineProgressBanner(module: .deepUninstaller)
            ModuleScanHistoryBar(module: .deepUninstaller)

            UniversalSearchHeader(placeholder: L.tr("搜索应用名、Bundle ID、厂商、新增或残留路径...", "搜尋應用名、Bundle ID、廠商、新增或殘留路徑...", "Search app name, Bundle ID, vendor, new, or leftover path..."))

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

    private var installedAppsColumns: some View {
        let scanningApps = taskCenter.isKeyActive("scan.installed_apps")
        return HStack(spacing: 14) {
            BentoCard(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L.tr("已安装软件 (\(vm.apps.count))", "已安裝軟體 (\(vm.apps.count))", "Installed Apps (\(vm.apps.count))"))
                            .font(.subheadline.bold())
                        Spacer()
                        Button {
                            taskCenter.enqueue(
                                key: "scan.installed_apps",
                                module: .deepUninstaller,
                                title: L.tr("枚举已安装应用与签名", "列舉已安裝應用與簽章", "Scan Installed Applications"),
                                initialStep: L.tr("正在扫描 /Applications 与 Spotlight...", "正在掃描 /Applications 與 Spotlight...", "Scanning /Applications & Spotlight...")
                            ) { reporter in
                                let discovered = await DeepUninstallerService.shared.discoverInstalledApps(reporter: reporter)
                                if !reporter.isCancelled {
                                    await DeepUninstallerViewModel.shared.persistInstalledApps(discovered)
                                }
                                return L.tr("共加载 \(discovered.count) 款应用", "共載入 \(discovered.count) 款應用", "Loaded \(discovered.count) apps")
                            }
                        } label: {
                            Label(scanningApps ? L.tr("扫描中", "掃描中", "Busy") : L.tr("刷新应用列表", "重新整理應用列表", "Refresh Apps"), systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(scanningApps)
                    }

                    List(vm.apps.filter {
                        let q = appState.globalSearchText.trimmingCharacters(in: .whitespaces).lowercased()
                        return q.isEmpty || $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
                    }) { app in
                        Button {
                            vm.selectedAppID = app.id
                            let allSnapshot = vm.apps
                            taskCenter.enqueue(
                                key: "scan.app_plan.\(app.bundleID)",
                                module: .deepUninstaller,
                                title: L.tr("关联分析：\(app.name)", "關聯分析：\(app.name)", "Inspect Leftovers: \(app.name)"),
                                initialStep: L.tr("正在检索容器、启动项与 .pkg 安装回执...", "正在檢索容器、啟動項與 .pkg 安裝回執...", "Inspecting containers, plists & pkg receipts...")
                            ) { reporter in
                                reporter.report(0.25, app.bundleID, force: true)
                                let plan = await DeepUninstallerService.shared.buildUninstallPlan(for: app, allInstalled: allSnapshot)
                                await MainActor.run {
                                    AppState.shared.mergeIntoPreviewPool(plan, replacingModule: .deepUninstaller)
                                }
                                return L.tr("\(app.name)：关联 \(plan.count) 项文件", "\(app.name)：關聯 \(plan.count) 項檔案", "\(app.name): \(plan.count) associated items")
                            }
                        } label: {
                            HStack(spacing: 10) {
                                RealFileIconView(path: app.appURL.path, size: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(.system(size: 13, weight: .medium))
                                    Text(app.bundleID).font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: app.appSizeBytes, countStyle: .file))
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(vm.selectedAppID == app.id ? MacLimparTheme.azulejoBlue.opacity(0.15) : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(width: 320)

            BentoCard(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.tr("关联文件预览（精确 Bundle ID 默认勾选；个人数据与 App Group 默认不勾选）",
                              "關聯檔案預覽（精確 Bundle ID 預設勾選；個人資料與 App Group 預設不勾選）",
                              "Associated Files (Exact matches checked; Personal Data & App Groups unchecked)"))
                        .font(.subheadline.bold())

                    List(moduleCandidates) { item in
                        HStack {
                            HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                            if item.url.pathExtension == "plist" {
                                Button(L.tr("防复活锁", "防復活鎖", "Lock Plist")) {
                                    Task {
                                        _ = await antiResStore.lockPathAgainstResurrection(path: item.url.path, vendorNote: item.humanTitle)
                                    }
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
            }
        }
    }

    private var orphansView: some View {
        let busy = taskCenter.isKeyActive("scan.orphans")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L.tr("对比 /Applications、~/Applications 与 Spotlight 已装白名单，后台反查 ~/Library 无主孤立残留",
                          "對比 /Applications、~/Applications 與 Spotlight 已裝白名單，背景反查 ~/Library 無主孤立殘留",
                          "Cross-references installed apps against ~/Library in background to uncover orphaned leftovers"))
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button {
                    taskCenter.enqueue(
                        key: "scan.orphans",
                        module: .deepUninstaller,
                        title: L.tr("扫描无主孤立卸载残留", "掃描無主孤立解除安裝殘留", "Scan Orphaned Leftovers"),
                        initialStep: L.tr("构建全盘已装应用白名单...", "建構全碟已裝應用白名單...", "Building installed app whitelist...")
                    ) { reporter in
                        let orphans = await DeepUninstallerService.shared.scanOrphanedLeftovers(reporter: reporter)
                        if !reporter.isCancelled {
                            await AppState.shared.commitModuleScanResults(orphans, for: .deepUninstaller)
                        }
                        return L.tr("共检出 \(orphans.count) 项无主孤立残留", "共檢出 \(orphans.count) 項無主孤立殘留", "Found \(orphans.count) orphaned items")
                    }
                } label: {
                    Label(busy ? L.tr("后台扫描中...", "背景掃描中...", "Scanning in BG...") : L.tr("重新扫描孤立残留", "重新掃描孤立殘留", "Scan Orphaned Files"), systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }
            List(moduleCandidates) { item in
                HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var tombstoneLocksView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.tr("已施加 chflags uchg 防复活占位锁的路径（将来重新安装对应正版软件前，请先在此点【一键解锁】）",
                      "已施加 chflags uchg 防復活佔位鎖的路徑（將來重新安裝對應正版軟體前，請先在此點【一鍵解鎖】）",
                      "Active `chflags uchg` tombstone locks (click Unlock before reinstalling that vendor's software in the future)"))
                .font(.caption).foregroundColor(MacLimparTheme.amberGold)

            List(antiResStore.entries) { entry in
                HStack {
                    Image(systemName: "lock.shield.fill").foregroundColor(MacLimparTheme.amberGold)
                    VStack(alignment: .leading) {
                        Text(entry.vendorNote).font(.subheadline.bold())
                        Text(entry.targetPath).font(.caption.monospaced()).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(L.tr("解锁清理", "解鎖清理", "Unlock")) {
                        Task { _ = await antiResStore.unlockAndRemoveTombstone(entry) }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        service.protectionAuditEntries.filter { entry in
            (!vm.showHighRiskOnlyInAudit || entry.isActionableRisk) &&
            entry.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("开机自启穿透、后台管理 & 越权自保审计", "開機自啟穿透、背景管理 & 越權自保審計", "Startup Penetration, Background & Protection Override Audit"))
                        .font(.title2.bold())
                    Text(L.tr("穿透 LaunchDaemons 盲区（如 Ivanti VPN）并审计 macOS 27.3 System & App Protection Override、防删自锁与 TCC 幽灵权限。",
                              "穿透 LaunchDaemons 盲區（如 Ivanti VPN）並審計 macOS 27.3 System & App Protection Override、防刪自鎖與 TCC 幽靈權限。",
                              "Unmasks hidden LaunchDaemons, System & App Protection Override, rogue chflags self-locks & orphaned TCC grants."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()

                Picker("", selection: $vm.tab) {
                    Text(L.tr("开机自启 (\(filteredStartups.count))", "開機自啟 (\(filteredStartups.count))", "Startups (\(filteredStartups.count))")).tag(0)
                    Text(L.tr("活跃背景 (\(filteredProcesses.count))", "活躍背景 (\(filteredProcesses.count))", "Processes (\(filteredProcesses.count))")).tag(1)
                    Text(L.tr("越权与自保审计 (\(service.actionableProtectionRisksCount)/\(service.protectionAuditEntries.count))",
                              "越權與自保審計 (\(service.actionableProtectionRisksCount)/\(service.protectionAuditEntries.count))",
                              "Override & TCC (\(service.actionableProtectionRisksCount)/\(service.protectionAuditEntries.count))")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 470)

                Button {
                    taskCenter.enqueue(
                        key: "scan.startup_bg",
                        module: .startupAndBg,
                        title: L.tr("穿透扫描自启、后台与越权审计", "穿透掃描自啟、背景與越權審計", "Scan Startups, Processes & Protection Audit"),
                        initialStep: L.tr("正在扫描三大 Launchd 目录与 TCC 权限库...", "正在掃描三大 Launchd 目錄與 TCC 權限庫...", "Scanning Launchd directories & TCC.db...")
                    ) { reporter in
                        await StartupAndBackgroundService.shared.refreshAll(reporter: reporter)
                        let c = await MainActor.run { StartupAndBackgroundService.shared.startupItems.count }
                        let r = await MainActor.run { StartupAndBackgroundService.shared.actionableProtectionRisksCount }
                        return L.tr("自启 \(c) 项 · 越权/幽灵关注 \(r) 项", "自啟 \(c) 項 · 越權/幽靈關注 \(r) 項", "\(c) startups · \(r) override/ghost alerts")
                    }
                } label: {
                    Label(isJobActive ? L.tr("后台扫描中...", "背景掃描中...", "Scanning...") : L.tr("重新穿透扫描", "重新穿透掃描", "Re-Scan All"), systemImage: "bolt.shield.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isJobActive)
            }

            ModuleInlineProgressBanner(module: .startupAndBg)
            startupHistoryStrip

            UniversalSearchHeader(
                placeholder: L.tr("搜软件名、马甲或权限（试搜 Ivanti / VPN / Override / 越权 / 幽灵 / 新增）...",
                                  "搜軟體名、馬甲或權限（試搜 Ivanti / VPN / Override / 越權 / 幽靈 / 新增）...",
                                  "Search app, alias, or permission (try Ivanti / VPN / Override / Ghost / new)..."),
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
                    "上次扫描：\(lastDate.formatted(date: .abbreviated, time: .shortened))（已自动载入 \(service.startupItems.count) 项自启与 \(service.protectionAuditEntries.count) 项高权限记录）",
                    "上次掃描：\(lastDate.formatted(date: .abbreviated, time: .shortened))（已自動載入 \(service.startupItems.count) 項自啟與 \(service.protectionAuditEntries.count) 項高權限紀錄）",
                    "Last scan: \(lastDate.formatted(date: .abbreviated, time: .shortened)) (\(service.startupItems.count) startups & \(service.protectionAuditEntries.count) TCC grants loaded)"
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                if service.newStartupItemsCount > 0 {
                    Button {
                        vm.tab = 0
                        appState.globalSearchText = L.tr("新增", "新增", "new")
                    } label: {
                        Text(L.tr("🆕 新增 \(service.newStartupItemsCount) 个自启项", "🆕 新增 \(service.newStartupItemsCount) 個自啟項", "🆕 \(service.newStartupItemsCount) new startup(s)"))
                            .font(.caption2.bold())
                            .padding(.horizontal, 8).padding(.vertical, 2.5)
                            .background(MacLimparTheme.coralAlert.opacity(0.14))
                            .foregroundColor(MacLimparTheme.coralAlert)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MacLimparTheme.azulejoBlue.opacity(0.06)))
        }
    }

    private var startupListTab: some View {
        List {
            ForEach(groupedVendors, id: \.vendor) { group in
                Section {
                    ForEach(group.items) { item in
                        startupItemRow(item)
                    }
                } header: {
                    HStack {
                        Text(group.vendor).font(.headline)
                        Text("(\(group.items.count))").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Button(L.tr("整组休眠冻结", "整組休眠凍結", "Freeze All")) {
                            Task { _ = await service.setFrozenState(true, for: group.items) }
                        }
                        .font(.caption)

                        Button(L.tr("整组唤醒恢复", "整組喚醒恢復", "Wake All")) {
                            Task { _ = await service.setFrozenState(false, for: group.items) }
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var backgroundProcessesTab: some View {
        List(filteredProcesses) { proc in
            HStack(spacing: 12) {
                RealFileIconView(path: proc.executablePath, size: 26)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("\(proc.name) — \(proc.vendorGroupTitle)")
                            .font(.system(size: 13, weight: .semibold))
                        if proc.hasKeepAliveLock {
                            HoverExplainBadge(
                                label: L.tr("KeepAlive 保活锁", "KeepAlive 保活鎖", "KeepAlive Respawn"),
                                color: MacLimparTheme.coralAlert,
                                tooltipTitle: L.tr("普通强杀会 1 秒内死灰复燃", "普通強殺會 1 秒內死灰復燃", "Respawns Immediately If Killed"),
                                tooltipBody: L.tr("受 launchd (\(proc.linkedLaunchdLabel ?? "")) KeepAlive 保护；点【连根休眠】将通过 launchctl 彻底停止。", "受 launchd (\(proc.linkedLaunchdLabel ?? "")) KeepAlive 保護；點【連根休眠】將透過 launchctl 徹底停止。", "Protected by launchd KeepAlive; Freeze Root unloads its launchd job.")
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
                Button(proc.hasKeepAliveLock ? L.tr("连根休眠", "連根休眠", "Freeze Root") : L.tr("停止进程", "停止行程", "Stop")) {
                    Task { await service.terminateBackgroundProcess(proc) }
                }
            }
            .padding(.vertical, 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var protectionAndTCCAuditTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !service.tccDatabaseReadable && !prefs.hasFullDiskAccess {
                BentoCard(padding: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                            .foregroundColor(MacLimparTheme.amberGold)
                        Text(L.tr(
                            "开启【完全磁盘访问权限】后，MacLimpar 即可只读解析系统 TCC.db 数据库，揪出所有持有 System & App Protection Override 与幽灵残留特权的软件（零 SIP 修改）。",
                            "開啟【完全磁碟取用權限】後，MacLimpar 即可唯讀解析系統 TCC.db 資料庫，揪出所有持有 System & App Protection Override 與幽靈殘留特權的軟體（零 SIP 修改）。",
                            "Grant Full Disk Access so MacLimpar can audit TCC.db in read-only mode to expose System & App Protection Override & orphaned Ghost TCC records."
                        ))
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

            HStack {
                Text(L.tr(
                    "macOS 27.3 越权覆写 (System & App Protection Override)、应用防删自保锁 (chflags uchg) 与 TCC 幽灵残留权限只读审计",
                    "macOS 27.3 越權覆寫 (System & App Protection Override)、應用防刪自保鎖 (chflags uchg) 與 TCC 幽靈殘留權限唯讀審計",
                    "Read-Only Audit of macOS 27.3 System & App Protection Override, Immutable Self-Locks & Orphaned Ghost TCC Grants"
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                Spacer()

                Toggle(isOn: $vm.showHighRiskOnlyInAudit) {
                    Text(L.tr("仅看高危越权/幽灵项 (\(service.actionableProtectionRisksCount))",
                              "僅看高危越權/幽靈項 (\(service.actionableProtectionRisksCount))",
                              "High-Risk & Ghost Only (\(service.actionableProtectionRisksCount))"))
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)

                Button(L.tr("隐私设置", "隱私設定", "Privacy")) {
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
                             ? L.tr("点击右上角【重新穿透扫描】即可审计第三方越权与防删自保项", "點擊右上角【重新穿透掃描】即可審計第三方越權與防刪自保項", "Click Re-Scan All above to audit System & App Protection Override & TCC grants")
                             : L.tr("太棒了！当前未检出匹配的越权自启、防删自锁或幽灵残留权限", "太棒了！目前未檢出符合的越權自啟、防刪自鎖或幽靈殘留權限", "All clear! No matching override/autostart or ghost TCC risks detected"))
                            .font(.subheadline.bold())
                    }
                    .frame(maxWidth: .infinity)
                }
                Spacer()
            } else {
                List(filteredProtectionAudit) { entry in
                    protectionAuditRow(entry)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func protectionAuditRow(_ entry: ProtectionAuditEntry) -> some View {
        HStack(spacing: 12) {
            RealFileIconView(
                path: entry.hostAppPath ?? entry.lockedImmutablePaths.first ?? "/System/Library/CoreServices/CoreTypes.bundle",
                size: 30
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.displayTitle)
                        .font(.system(size: 13, weight: .bold))
                    protectionRiskBadge(entry)
                }

                // Granted elevated permissions pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(entry.grantedServices, id: \.self) { badgeText in
                            Text(badgeText)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(
                                    (badgeText.contains("🚨") ? MacLimparTheme.coralAlert : MacLimparTheme.azulejoBlue)
                                        .opacity(0.13)
                                )
                                .foregroundColor(badgeText.contains("🚨") ? MacLimparTheme.coralAlert : MacLimparTheme.azulejoBlue)
                                .clipShape(Capsule())
                        }
                    }
                }

                Text(entry.humanExplanation)
                    .font(.caption)
                    .foregroundColor(.primary.opacity(0.82))
                    .lineLimit(2)

                Text(entry.linkedStartupLabels.isEmpty
                     ? entry.clientIdentifier
                     : "\(entry.clientIdentifier) · Launchd: \(entry.linkedStartupLabels.joined(separator: ", "))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            HStack(spacing: 6) {
                if !entry.lockedImmutablePaths.isEmpty {
                    Button(L.tr("破除防删锁", "破除防刪鎖", "Unlock uchg")) {
                        Task {
                            let ok = await service.unlockRogueImmutableLocks(for: entry)
                            appState.statusBanner = ok
                                ? L.tr("已成功解除 \(entry.displayTitle) 的防删自保锁。", "已成功解除 \(entry.displayTitle) 的防刪自保鎖。", "Unlocked immutable self-protection flags for \(entry.displayTitle).")
                                : L.tr("解除防删锁已取消或失败。", "解除防刪鎖已取消或失敗。", "Unlock cancelled or failed.")
                        }
                    }
                    .font(.caption)
                }

                if entry.hasActiveAutostartOrKeepAlive {
                    Button(L.tr("休眠其自启", "休眠其自啟", "Freeze BG")) {
                        Task {
                            let ok = await service.freezeLinkedDaemons(for: entry)
                            if ok {
                                appState.statusBanner = L.tr(
                                    "已休眠 \(entry.displayTitle) 的关联后台自启服务，切断其开机静默接管。",
                                    "已休眠 \(entry.displayTitle) 的關聯背景自啟服務，切斷其開機靜默接管。",
                                    "Froze background daemons for \(entry.displayTitle)."
                                )
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MacLimparTheme.amberGold)
                    .controlSize(.small)
                }

                if entry.isBundleIDClient {
                    Button(L.tr("重置 TCC 权限", "重置 TCC 權限", "Reset TCC")) {
                        Task {
                            let msg = await service.resetTCCPermissions(for: entry)
                            appState.statusBanner = msg
                        }
                    }
                    .controlSize(.small)
                    .help(L.tr("调用苹果官方 /usr/bin/tccutil reset All 撤销此软件的特权与残留记录", "呼叫蘋果官方 /usr/bin/tccutil reset All 撤銷此軟體的特權與殘留紀錄", "Runs official `/usr/bin/tccutil reset All` for this Bundle ID"))
                }
            }
        }
        .padding(.vertical, 5)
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
                    ? L.tr("🚨 保护覆写 + 自启保活", "🚨 保護覆寫 + 自啟保活", "🚨 Override + Autostart")
                    : L.tr("🟠 高阶控制 + 自启保活", "🟠 高階控制 + 自啟保活", "🟠 High-TCC + Autostart"),
                color: entry.hasProtectionOverride ? MacLimparTheme.coralAlert : MacLimparTheme.amberGold,
                tooltipTitle: L.tr("高权限叠加后台常驻自启", "高權限疊加背景常駐自啟", "Elevated Privileges + Background Persistence"),
                tooltipBody: entry.hoverActionAdvice
            )
        case .selfLockedLaunchd:
            HoverExplainBadge(
                label: L.tr("🔒 流氓防删自保锁 (uchg)", "🔒 流氓防刪自保鎖 (uchg)", "🔒 Self-Locked (uchg)"),
                color: MacLimparTheme.coralAlert,
                tooltipTitle: L.tr("检测到第三方自设不可变锁", "偵測到第三方自設不可變鎖", "Third-Party BSD Immutable Lock"),
                tooltipBody: entry.humanExplanation
            )
        case .orphanedGhostGrant:
            HoverExplainBadge(
                label: L.tr("👻 幽灵残留权限", "👻 幽靈殘留權限", "👻 Ghost TCC Grant"),
                color: MacLimparTheme.amberGold,
                tooltipTitle: L.tr("主程序已卸载但权限未注销", "主程式已移除但權限未註銷", "App Removed, Permission Still Active"),
                tooltipBody: entry.humanExplanation
            )
        case .authorizedManualApp:
            HoverExplainBadge(
                label: L.tr("🛡️ 已授权 (无后台保活)", "🛡️ 已授權 (無背景保活)", "🛡️ Manual App Only"),
                color: MacLimparTheme.emeraldSafe,
                tooltipTitle: L.tr("正常受控应用", "正常受控應用", "Normal User-Launched App"),
                tooltipBody: entry.humanExplanation
            )
        }
    }

    private func startupItemRow(_ item: StartupServiceItem) -> some View {
        HStack(spacing: 12) {
            RealFileIconView(path: item.executablePath ?? item.plistOrSourcePath, hostAppPath: item.hostAppPath, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.label).font(.system(size: 13, weight: .semibold))
                    Text(item.channel.rawValue)
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.gray.opacity(0.15)).clipShape(Capsule())
                    if item.isNewlyAddedSinceLastScan {
                        HoverExplainBadge(
                            label: L.tr("🆕 新增", "🆕 新增", "🆕 New"),
                            color: MacLimparTheme.coralAlert,
                            tooltipTitle: L.tr("较上次扫描新出现的自启服务", "較上次掃描新出現的自啟服務", "Newly Added Startup Item"),
                            tooltipBody: L.tr("上次扫描时未出现此启动项，建议核实是否为刚安装的软件后台服务。", "上次掃描時未出現此啟動項，建議核實是否為剛安裝的軟體背景服務。", "Appeared since your previous startup scan.")
                        )
                    }
                    if let pid = item.runningPID {
                        HoverExplainBadge(
                            label: L.tr("运行中 PID \(pid)", "執行中 PID \(pid)", "Running PID \(pid)"),
                            color: MacLimparTheme.emeraldSafe,
                            tooltipTitle: L.tr("当前正在后台驻留", "目前正在背景駐留", "Active in Background"),
                            tooltipBody: item.hoverFreezeExplanation
                        )
                    } else if item.isFrozenByMacLimpar {
                        HoverExplainBadge(
                            label: L.tr("已休眠冻结", "已休眠凍結", "Frozen"),
                            color: MacLimparTheme.azulejoBlue,
                            tooltipTitle: L.tr("已被 MacLimpar 掐断自启", "已被 MacLimpar 掐斷自啟", "Frozen by MacLimpar"),
                            tooltipBody: item.hoverFreezeExplanation
                        )
                    }
                    if item.keepAlive {
                        HoverExplainBadge(
                            label: "KeepAlive",
                            color: MacLimparTheme.coralAlert,
                            tooltipTitle: L.tr("带自动复活保活锁", "帶自動復活保活鎖", "Auto-Respawn Enabled"),
                            tooltipBody: L.tr("活动监视器强杀会被系统立刻重启，点右侧【休眠】可彻底关闭。", "活動監視器強殺會被系統立刻重啟，點右側【休眠】可徹底關閉。", "Force Quit cannot stop KeepAlive jobs; click Freeze on the right.")
                        )
                    }
                }
                Text(item.humanSummary).font(.caption).foregroundColor(.primary.opacity(0.78))
                Text(item.plistOrSourcePath).font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            Button(item.isFrozenByMacLimpar ? L.tr("唤醒", "喚醒", "Wake") : L.tr("休眠", "休眠", "Freeze")) {
                Task { _ = await service.setFrozenState(!item.isFrozenByMacLimpar, for: [item]) }
            }

            if FileManager.default.fileExists(atPath: item.plistOrSourcePath) && item.channel != .embeddedLoginItem && item.channel != .userCrontab {
                Button(L.tr("加入清理", "加入清理", "Stage")) {
                    let url = URL(fileURLWithPath: item.plistOrSourcePath)
                    let cand = CleanupCandidate(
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
                        hoverImpactNote: L.tr("将该自启配置文件移入废纸篓（如带防删自锁将自动解除；若软件仍需偶尔使用请优先点【休眠】）。", "將該自啟設定檔移入垃圾桶（如帶防刪自鎖將自動解除；若軟體仍需偶爾使用請優先點【休眠】）。", "Moves this plist to Trash (auto-unlocks uchg if locked; prefer Freeze if you still use the app).")
                    )
                    appState.mergeIntoPreviewPool([cand])
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
        .onHover { inside in
            if inside {
                AppState.shared.setHoverExplanation(title: "\(item.vendorGroupTitle) (\(item.label))", detail: item.hoverFreezeExplanation)
            }
        }
    }
}
