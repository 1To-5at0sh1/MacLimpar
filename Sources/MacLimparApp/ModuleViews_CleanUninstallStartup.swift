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
                    Text(L.tr("探测核心：\(moleManager.status.sourceLabel) (\(moleManager.status.version)) · 勾选项目将自动汇入底部待清理购物车",
                              "探測核心：\(moleManager.status.sourceLabel) (\(moleManager.status.version)) · 勾選項目將自動匯入底部待清理購物車",
                              "Core: \(moleManager.status.sourceLabel) (\(moleManager.status.version)) · Checked items go into your Cleanup Cart below"))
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
                    VStack(spacing: 10) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 38))
                            .foregroundColor(MacLimparTheme.azulejoBlue)
                        Text(appState.moduleScanMetas[.moleCleaner] != nil
                             ? L.tr("当前无匹配的缓存项（上次扫描结果已全部清理干净）", "目前無符合的快取項（上次掃描結果已全部清理乾淨）", "No matching cache items (previous items cleaned)")
                             : L.tr("点击右上角【扫描缓存】或前往首页【开始体检】", "點擊右上角【掃描快取】或前往首頁【開始體檢】", "Click Scan above or run Smart Checkup from Home"))
                            .font(.headline)
                        Text(L.tr("勾选任意项目都会实时加入底部待清理购物车，点击底部栏即可展开查看所有已选明细。", "勾選任意項目都會即時加入底部待清理購物車，點擊底部欄即可展開查看所有已選明細。", "Checked items collect in the Cleanup Cart at the bottom; click the bottom bar anytime to review."))
                            .font(.caption)
                            .foregroundColor(.secondary)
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

// MARK: - Module 2: Deep Uninstaller (Multi-App Checkbox Cart + Orphaned Leftovers + Tombstone Locks)
@MainActor
public final class DeepUninstallerViewModel: ObservableObject {
    public static let shared = DeepUninstallerViewModel()
    private static let appsSnapshotKey = "v8.installed_apps"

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
            item.module == .deepUninstaller &&
            item.categoryKey != "Orphaned Leftovers" &&
            (item.hostAppPath == selPath || item.url.path == selPath) &&
            (!appState.showSelectedOnly || item.isSelected) &&
            item.matchesSearch(appState.globalSearchText)
        }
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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("增强应用卸载、孤立残留与防复活管控", "增強應用解除安裝、孤立殘留與防復活管控", "Deep Uninstaller, Orphaned Leftovers & Anti-Resurrection"))
                        .font(.title2.bold())
                    Text(L.tr("支持多款软件同时打勾加入底部购物车一并卸载；点击软件名称可在右侧细分勾选其关联配置或缓存。",
                              "支援多款軟體同時打勾加入底部購物車一併解除安裝；點擊軟體名稱可在右側細分勾選其關聯設定或快取。",
                              "Check multiple apps on the left to add them to your Cleanup Cart; click an app row to fine-tune its associated files on the right."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Picker("", selection: $vm.subTab) {
                    Text(L.tr("已装软件 (\(vm.apps.count))", "已裝軟體 (\(vm.apps.count))", "Apps (\(vm.apps.count))")).tag(0)
                    Text(L.tr("孤立残留 (\(orphanCandidates.count))", "孤立殘留 (\(orphanCandidates.count))", "Orphans (\(orphanCandidates.count))")).tag(1)
                    Text(L.tr("防复活锁 (\(antiResStore.entries.count))", "防復活鎖 (\(antiResStore.entries.count))", "Locks (\(antiResStore.entries.count))")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 420)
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

    private var filteredApps: [InstalledAppBundle] {
        let q = appState.globalSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return vm.apps }
        return vm.apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
    }

    private var installedAppsColumns: some View {
        let scanningApps = taskCenter.isKeyActive("scan.installed_apps")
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
                    Text(L.tr("当前选中软件的关联文件（精确匹配项勾选卸载时默认带上；个人数据与 App Group 默认不勾选）",
                              "目前選中軟體的關聯檔案（精確匹配項勾選移除時預設帶上；個人資料與 App Group 預設不勾選）",
                              "Associated Files for Selected App (Exact caches checked when app is checked; Personal Data unchecked)"))
                        .font(.subheadline.bold())

                    if focusedAppCandidates.isEmpty {
                        VStack(spacing: 8) {
                            Spacer()
                            Image(systemName: "cart.badge.plus")
                                .font(.system(size: 30))
                                .foregroundColor(MacLimparTheme.azulejoBlue.opacity(0.75))
                            Text(vm.apps.isEmpty
                                 ? L.tr("先点左侧【刷新列表】加载已安装应用", "先點左側【刷新列表】載入已安裝應用", "Click Refresh on the left to load installed apps")
                                 : L.tr("在左侧直接打勾软件加入待清理购物车，或点击软件名称在此查看其关联文件", "在左側直接打勾軟體加入待清理購物車，或點擊軟體名稱在此查看其關聯檔案", "Check apps on the left to add to cart, or click an app row to inspect its files"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        WheelFriendlyScrollList {
                            ForEach(focusedAppCandidates) { item in
                                HStack(spacing: 8) {
                                    HumanCandidateRow(item: item) {
                                        appState.toggleCandidate(item.id)
                                    }
                                    if item.url.pathExtension == "plist" {
                                        Button(L.tr("防复活锁", "防復活鎖", "Lock")) {
                                            Task {
                                                _ = await antiResStore.lockPathAgainstResurrection(path: item.url.path, vendorNote: item.humanTitle)
                                            }
                                        }
                                        .font(.caption2)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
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
                toggleWholeAppCartSelection(app, currentState: checkState)
            } label: {
                Image(systemName: iconSymbol)
                    .font(.title3)
                    .foregroundColor(checkState == .none ? .secondary.opacity(0.6) : MacLimparTheme.azulejoBlue)
            }
            .buttonStyle(.plain)
            .help(L.tr("打勾即将该软件主程序及精确缓存加入待清理购物车（支持多选）", "打勾即將該軟體主程式及精確快取加入待清理購物車（支援多選）", "Check to stage this app and its exact caches in the Cleanup Cart"))

            HStack(spacing: 9) {
                RealFileIconView(path: app.appURL.path, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(app.bundleID)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: app.appSizeBytes, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                inspectAppWithoutForcingCheck(app)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused ? MacLimparTheme.azulejoBlue.opacity(0.15) : (checkState != .none ? MacLimparTheme.azulejoBlue.opacity(0.07) : Color.clear))
        )
    }

    private func toggleWholeAppCartSelection(_ app: InstalledAppBundle, currentState: AppCartCheckState) {
        vm.selectedAppID = app.id
        vm.selectedAppPath = app.appURL.path
        if currentState != .none {
            appState.uncheckAppFromCart(appPath: app.appURL.path)
            return
        }
        let allSnapshot = vm.apps
        taskCenter.enqueue(
            key: "scan.app_plan.\(app.bundleID)",
            module: .deepUninstaller,
            title: L.tr("加入卸载购物车：\(app.name)", "加入移除購物車：\(app.name)", "Add to Cart: \(app.name)"),
            initialStep: L.tr("正在关联容器、启动项与安装回执...", "正在關聯容器、啟動項與安裝回執...", "Linking containers, plists & receipts...")
        ) { reporter in
            reporter.report(0.3, app.bundleID, force: true)
            let plan = await DeepUninstallerService.shared.buildUninstallPlan(for: app, allInstalled: allSnapshot)
            await MainActor.run {
                AppState.shared.stageAppUninstallPlanPreservingCart(plan, autoCheckExactItems: true)
            }
            return L.tr("\(app.name)：已勾选加入购物车", "\(app.name)：已勾選加入購物車", "\(app.name): staged in cart")
        }
    }

    private func inspectAppWithoutForcingCheck(_ app: InstalledAppBundle) {
        vm.selectedAppID = app.id
        vm.selectedAppPath = app.appURL.path
        let alreadyChecked = (appState.appCartCheckState(appPath: app.appURL.path) != .none)
        let allSnapshot = vm.apps
        taskCenter.enqueue(
            key: "scan.app_plan.\(app.bundleID)",
            module: .deepUninstaller,
            title: L.tr("关联分析：\(app.name)", "關聯分析：\(app.name)", "Inspect: \(app.name)"),
            initialStep: L.tr("正在检索关联容器与配置...", "正在檢索關聯容器與設定...", "Inspecting containers & plists...")
        ) { reporter in
            reporter.report(0.3, app.bundleID, force: true)
            let plan = await DeepUninstallerService.shared.buildUninstallPlan(for: app, allInstalled: allSnapshot)
            await MainActor.run {
                AppState.shared.stageAppUninstallPlanPreservingCart(plan, autoCheckExactItems: alreadyChecked)
            }
            return L.tr("\(app.name)：关联 \(plan.count) 项文件", "\(app.name)：關聯 \(plan.count) 項檔案", "\(app.name): \(plan.count) items")
        }
    }

    private var orphansView: some View {
        let busy = taskCenter.isKeyActive("scan.orphans")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(L.tr("全选安全残留", "全選安全殘留", "Check Safe")) {
                    for idx in appState.previewPool.indices where appState.previewPool[idx].module == .deepUninstaller && appState.previewPool[idx].categoryKey == "Orphaned Leftovers" && appState.previewPool[idx].confidence == .safeExact {
                        appState.previewPool[idx].isSelected = true
                    }
                }
                Button(L.tr("取消孤立项勾选", "取消孤立項勾選", "Uncheck Tab")) {
                    for idx in appState.previewPool.indices where appState.previewPool[idx].module == .deepUninstaller && appState.previewPool[idx].categoryKey == "Orphaned Leftovers" {
                        appState.previewPool[idx].isSelected = false
                    }
                }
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
                    Label(busy ? L.tr("扫描中...", "掃描中...", "Scanning...") : L.tr("扫描残留", "掃描殘留", "Scan Orphans"), systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }

            WheelFriendlyScrollList {
                ForEach(orphanCandidates) { item in
                    HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                }
            }
        }
    }

    private var tombstoneLocksView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.tr("已施加 chflags uchg 防复活占位锁的路径（将来重新安装对应正版软件前，请先在此点【解锁清理】）",
                      "已施加 chflags uchg 防復活佔位鎖的路徑（將來重新安裝對應正版軟體前，請先在此點【解鎖清理】）",
                      "Active `chflags uchg` tombstone locks (click Unlock before reinstalling that vendor's software in the future)"))
                .font(.caption).foregroundColor(MacLimparTheme.amberGold)

            WheelFriendlyScrollList {
                ForEach(antiResStore.entries) { entry in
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
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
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
                    Text(L.tr("左侧打勾可将自启配置文件 (.plist) 加入待清理购物车移除；若软件偶尔还要用（如 VPN），请点右侧【休眠】。",
                              "左側打勾可將自啟設定檔 (.plist) 加入待清理購物車移除；若軟體偶爾還要用（如 VPN），請點右側【休眠】。",
                              "Check on the left to put a startup plist in the Cleanup Cart; click Freeze on the right if you still use the app occasionally."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()

                Picker("", selection: $vm.tab) {
                    Text(L.tr("开机自启 (\(filteredStartups.count))", "開機自啟 (\(filteredStartups.count))", "Startups (\(filteredStartups.count))")).tag(0)
                    Text(L.tr("活跃背景 (\(filteredProcesses.count))", "活躍背景 (\(filteredProcesses.count))", "Processes (\(filteredProcesses.count))")).tag(1)
                    Text(L.tr("越权审计 (\(service.actionableProtectionRisksCount)/\(service.protectionAuditEntries.count))",
                              "越權審計 (\(service.actionableProtectionRisksCount)/\(service.protectionAuditEntries.count))",
                              "Override (\(service.actionableProtectionRisksCount)/\(service.protectionAuditEntries.count))")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 450)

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
                    Label(isJobActive ? L.tr("扫描中...", "掃描中...", "Scanning...") : L.tr("穿透扫描", "穿透掃描", "Scan"), systemImage: "bolt.shield.fill")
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
                    "上次扫描：\(lastDate.formatted(date: .abbreviated, time: .shortened))（已载入 \(service.startupItems.count) 项自启与 \(service.protectionAuditEntries.count) 项权限记录）",
                    "上次掃描：\(lastDate.formatted(date: .abbreviated, time: .shortened))（已載入 \(service.startupItems.count) 項自啟與 \(service.protectionAuditEntries.count) 項權限紀錄）",
                    "Last scan: \(lastDate.formatted(date: .abbreviated, time: .shortened)) (\(service.startupItems.count) startups & \(service.protectionAuditEntries.count) TCC grants)"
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
        WheelFriendlyScrollList(spacing: 10) {
            ForEach(groupedVendors, id: \.vendor) { group in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(group.vendor).font(.headline)
                        Text("(\(group.items.count))").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Button(L.tr("整组休眠", "整組休眠", "Freeze All")) {
                            Task { _ = await service.setFrozenState(true, for: group.items) }
                        }
                        .font(.caption)

                        Button(L.tr("整组唤醒", "整組喚醒", "Wake All")) {
                            Task { _ = await service.setFrozenState(false, for: group.items) }
                        }
                        .font(.caption)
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
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.025)))
            }
        }
    }

    private var protectionAndTCCAuditTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !service.tccDatabaseReadable && !prefs.hasFullDiskAccess {
                BentoCard(padding: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                            .foregroundColor(MacLimparTheme.amberGold)
                        Text(L.tr(
                            "开启【完全磁盘访问权限】后，MacLimpar 即可只读解析 TCC.db 数据库，揪出所有持有 System & App Protection Override 与幽灵残留特权的软件。",
                            "開啟【完全磁碟取用權限】後，MacLimpar 即可唯讀解析 TCC.db 資料庫，揪出所有持有 System & App Protection Override 與幽靈殘留特權的軟體。",
                            "Grant Full Disk Access so MacLimpar can audit TCC.db in read-only mode to expose System & App Protection Override & Ghost TCC records."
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
                    "macOS 27.3 越权覆写 (Protection Override)、防删自保锁 (chflags uchg) 与 TCC 幽灵残留权限只读审计",
                    "macOS 27.3 越權覆寫 (Protection Override)、防刪自保鎖 (chflags uchg) 與 TCC 幽靈殘留權限唯讀審計",
                    "Read-Only Audit of macOS 27.3 System & App Protection Override, Immutable Self-Locks & Orphaned Ghost TCC Grants"
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                Spacer()

                Toggle(isOn: $vm.showHighRiskOnlyInAudit) {
                    Text(L.tr("仅看高危/幽灵 (\(service.actionableProtectionRisksCount))",
                              "僅看高危/幽靈 (\(service.actionableProtectionRisksCount))",
                              "High-Risk (\(service.actionableProtectionRisksCount))"))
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
                             ? L.tr("点击右上角【穿透扫描】即可审计第三方越权与防删自保项", "點擊右上角【穿透掃描】即可審計第三方越權與防刪自保項", "Click Scan above to audit System & App Protection Override & TCC grants")
                             : L.tr("当前未检出匹配的越权自启、防删自锁或幽灵残留权限", "目前未檢出符合的越權自啟、防刪自鎖或幽靈殘留權限", "All clear! No matching override/autostart or ghost TCC risks detected"))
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
        let firstLockedPath = entry.lockedImmutablePaths.first
        let isLockedInCart = firstLockedPath.map { appState.isPathSelectedInCart($0) } ?? false

        return HStack(spacing: 12) {
            if let lockPath = firstLockedPath, !SafeTrashEngine.shared.isProtectedSystemPath(lockPath) {
                Button {
                    let url = URL(fileURLWithPath: lockPath)
                    appState.togglePathInCart {
                        CleanupCandidate(
                            url: url,
                            physicalBytes: PhysicalFileInspector.physicalAllocatedBytes(for: url).bytes,
                            requiresAdmin: lockPath.hasPrefix("/Library/"),
                            confidence: .reviewSuggested,
                            isSelected: true,
                            module: .startupAndBg,
                            categoryKey: "Self-Locked Plist",
                            hostAppName: entry.displayTitle,
                            hostAppPath: entry.hostAppPath,
                            vendorAliases: entry.aliases,
                            humanTitle: "\(entry.displayTitle) (\(url.lastPathComponent))",
                            humanDescription: entry.humanExplanation,
                            hoverImpactNote: entry.hoverActionAdvice
                        )
                    }
                } label: {
                    Image(systemName: isLockedInCart ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(isLockedInCart ? MacLimparTheme.azulejoBlue : .secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
            }

            RealFileIconView(
                path: entry.hostAppPath ?? firstLockedPath ?? "/System/Library/CoreServices/CoreTypes.bundle",
                size: 30
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.displayTitle)
                        .font(.system(size: 13, weight: .bold))
                    protectionRiskBadge(entry)
                }

                // Pure static HStack (ZERO nested ScrollView so vertical mouse scroll wheel NEVER dead-zones!)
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
                    Button(L.tr("解锁自保", "解鎖自保", "Unlock")) {
                        Task {
                            let ok = await service.unlockRogueImmutableLocks(for: entry)
                            appState.statusBanner = ok
                                ? L.tr("已解除 \(entry.displayTitle) 的防删自保锁。", "已解除 \(entry.displayTitle) 的防刪自保鎖。", "Unlocked immutable flags for \(entry.displayTitle).")
                                : L.tr("解除防删锁已取消或失败。", "解除防刪鎖已取消或失敗。", "Unlock cancelled or failed.")
                        }
                    }
                    .font(.caption)
                }

                if entry.hasActiveAutostartOrKeepAlive {
                    Button(L.tr("休眠自启", "休眠自啟", "Freeze")) {
                        Task {
                            let ok = await service.freezeLinkedDaemons(for: entry)
                            if ok {
                                appState.statusBanner = L.tr(
                                    "已休眠 \(entry.displayTitle) 的关联后台自启服务。",
                                    "已休眠 \(entry.displayTitle) 的關聯背景自啟服務。",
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
                    Button(L.tr("重置权限", "重置權限", "Reset TCC")) {
                        Task {
                            let msg = await service.resetTCCPermissions(for: entry)
                            appState.statusBanner = msg
                        }
                    }
                    .controlSize(.small)
                    .help(L.tr("调用苹果官方 /usr/bin/tccutil reset All 撤销此软件的特权与残留记录", "呼叫蘋果官方 /usr/bin/tccutil reset All 撤銷此軟體的特權與殘留紀錄", "Runs official `/usr/bin/tccutil reset All`"))
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isLockedInCart ? MacLimparTheme.azulejoBlue.opacity(0.09) : Color.primary.opacity(0.025)))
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
        let canTrashPlist = FileManager.default.fileExists(atPath: item.plistOrSourcePath)
            && item.channel != .embeddedLoginItem
            && item.channel != .userCrontab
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
                            hoverImpactNote: L.tr("勾选后将在结算购物车时移入废纸篓；若软件偶尔仍需使用，建议取消勾选并改点右侧【休眠】。", "勾選後將在結算購物車時移入垃圾桶；若軟體偶爾仍需使用，建議取消勾選並改點右側【休眠】。", "Checked plist moves to Trash on checkout; prefer Freeze on the right if you still use the app.")
                        )
                    }
                } label: {
                    Image(systemName: isCheckedInCart ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(isCheckedInCart ? MacLimparTheme.azulejoBlue : .secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
                .help(L.tr("勾选加入待清理购物车（移入废纸篓）", "勾選加入待清理購物車（移入垃圾桶）", "Check to add plist to Cleanup Cart"))
            } else {
                Image(systemName: "minus.circle")
                    .font(.title3)
                    .foregroundColor(.secondary.opacity(0.25))
                    .help(L.tr("内嵌于应用包内或 Crontab，请使用右侧休眠或卸载主程序", "內嵌於應用套件內或 Crontab，請使用右側休眠或移除主程式", "Embedded inside .app bundle; use Freeze or uninstall host app"))
            }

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
                            tooltipBody: L.tr("上次扫描时未出现此启动项。", "上次掃描時未出現此啟動項。", "Appeared since your previous startup scan.")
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
                            label: L.tr("已休眠", "已休眠", "Frozen"),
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
                            tooltipBody: L.tr("活动监视器强杀会被系统立刻重启，点右侧【休眠】可彻底关闭。", "活動監視器強殺會被系統立刻重啟，點右側【休眠】可徹底關閉。", "Force Quit cannot stop KeepAlive jobs; click Freeze.")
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
