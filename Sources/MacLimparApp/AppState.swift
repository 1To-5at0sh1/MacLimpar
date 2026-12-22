import Foundation
import SwiftUI
import MacLimparCore
import MoleBridge
import DeepUninstaller
import StartupManager
import DiskAndSecurity

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    @Published public var activeModule: ModuleIdentifier = .smartCheckup
    @Published public var showRightMissionControl: Bool = true
    @Published public var globalSearchText: String = ""
    @Published public var showSelectedOnly: Bool = false

    @Published public private(set) var hoveredTitle: String = ""
    @Published public private(set) var hoveredDetail: String = ""

    @Published public var previewPool: [CleanupCandidate] = []
    @Published public var moduleScanMetas: [ModuleIdentifier: ModuleScanMeta] = [:]
    @Published public var checkupHistory: [CheckupHistoryRecord] = []
    @Published public var isBusy: Bool = false
    @Published public var statusBanner: String? = nil
    @Published public var trashHistory: [TrashAuditRecord] = []

    /// Smart Checkup summary timestamp
    @Published public var lastCheckupDate: Date? = nil

    private var hasHydratedFromSQLite: Bool = false
    private var pendingCheckupPillarKeys: Set<String> = []

    private init() {}

    /// Automatically loads persisted scan results, startup/TCC snapshots, installed apps & checkup history on launch
    /// so NO page is blank when reopening MacLimpar!
    public func hydrateAllPersistedStateOnLaunch() async {
        guard !hasHydratedFromSQLite else { return }
        hasHydratedFromSQLite = true

        let hydrated = await DatabaseActor.shared.loadHydratedScanCandidates()
        self.previewPool = hydrated.candidates
        self.moduleScanMetas = hydrated.metas

        await StartupAndBackgroundService.shared.hydratePersistedSnapshot()
        await DeepUninstallerViewModel.shared.hydratePersistedApps()

        let history = await DatabaseActor.shared.loadCheckupHistory(limit: 20)
        self.checkupHistory = history
        if let latest = history.first {
            self.lastCheckupDate = latest.runAt
        }
        await refreshTrashHistory()
    }

    public func setHoverExplanation(title: String, detail: String) {
        if hoveredTitle != title || hoveredDetail != detail {
            hoveredTitle = title
            hoveredDetail = detail
        }
    }

    public func clearHoverExplanation(matchingTitle title: String) {
        if hoveredTitle == title {
            hoveredTitle = ""
            hoveredDetail = ""
        }
    }

    public func selectModule(_ mod: ModuleIdentifier) {
        if activeModule != mod {
            activeModule = mod
        }
    }

    /// Commits a module's fresh scan results to SQLite, annotates per-item `🆕 新增` / `📈 +XX MB` delta badges,
    /// updates `moduleScanMetas`, and refreshes `previewPool`.
    public func commitModuleScanResults(_ newItems: [CleanupCandidate], for module: ModuleIdentifier) async {
        let outcome = await DatabaseActor.shared.persistModuleScanAndComputeDelta(module: module, freshItems: newItems)
        previewPool.removeAll { $0.module == module }
        let existingPaths = Set(previewPool.map { $0.url.path })
        for item in outcome.annotatedItems where !existingPaths.contains(item.url.path) {
            previewPool.append(item)
        }
        moduleScanMetas[module] = outcome.meta
    }

    public func mergeIntoPreviewPool(_ newItems: [CleanupCandidate], replacingModule module: ModuleIdentifier? = nil) {
        if let mod = module {
            previewPool.removeAll { $0.module == mod }
        }
        let existingPaths = Set(previewPool.map { $0.url.path })
        for item in newItems where !existingPaths.contains(item.url.path) {
            previewPool.append(item)
        }
    }

    public func toggleCandidate(_ id: UUID) {
        guard let idx = previewPool.firstIndex(where: { $0.id == id }) else { return }
        previewPool[idx].isSelected.toggle()
    }

    public func setSelectionForModule(_ module: ModuleIdentifier, tier: ConfidenceTier?, selected: Bool) {
        for idx in previewPool.indices where previewPool[idx].module == module {
            if let t = tier, previewPool[idx].confidence != t { continue }
            previewPool[idx].isSelected = selected
        }
    }

    public var selectedCandidates: [CleanupCandidate] {
        previewPool.filter { $0.isSelected }
    }

    public var estimatedReclaimableBytes: Int64 {
        selectedCandidates.filter { !$0.isAPFSClone }.reduce(0) { $0 + $1.physicalBytes }
    }

    public func bytesForModule(_ mod: ModuleIdentifier) -> Int64 {
        previewPool.filter { $0.module == mod && !$0.isAPFSClone }.reduce(0) { $0 + $1.physicalBytes }
    }

    public func countForModule(_ mod: ModuleIdentifier) -> Int {
        previewPool.filter { $0.module == mod }.count
    }

    /// 1-Click Beginner Smart Health Checkup: queues 4 non-destructive background scans & records Checkup History + Delta!
    public func runOneClickSmartCheckup() {
        let L = LocalizationManager.shared
        let tc = BackgroundTaskCenter.shared
        lastCheckupDate = Date()
        pendingCheckupPillarKeys = [
            "scan.mole_caches",
            "scan.orphans",
            "scan.startup_bg",
            "scan.downloads_installers"
        ]

        // Pillar 1: System & Developer Caches
        tc.enqueue(
            key: "scan.mole_caches",
            module: .moleCleaner,
            title: L.tr("体检 1/4：系统与开发缓存", "體檢 1/4：系統與開發快取", "Checkup 1/4: System & Dev Caches"),
            initialStep: L.tr("准备扫描浏览器与开发工具缓存...", "準備掃描瀏覽器與開發工具快取...", "Preparing cache probe...")
        ) { reporter in
            let found = await MoleScanner.shared.scanSystemAndDevCaches(reporter: reporter)
            if !reporter.isCancelled {
                await AppState.shared.commitModuleScanResults(found, for: .moleCleaner)
                await AppState.shared.markCheckupPillarFinished("scan.mole_caches")
            }
            let total = ByteCountFormatter.string(fromByteCount: found.reduce(0) { $0 + $1.physicalBytes }, countStyle: .file)
            return L.tr("发现 \(found.count) 项缓存 (\(total))", "發現 \(found.count) 項快取 (\(total))", "Found \(found.count) caches (\(total))")
        }

        // Pillar 2: Orphaned App Leftovers
        tc.enqueue(
            key: "scan.orphans",
            module: .deepUninstaller,
            title: L.tr("体检 2/4：无主孤立卸载残留", "體檢 2/4：無主孤立解除安裝殘留", "Checkup 2/4: Orphaned App Leftovers"),
            initialStep: L.tr("等待排期扫描 ~/Library 无主残留...", "等待排期掃描 ~/Library 無主殘留...", "Queued for orphan scan...")
        ) { reporter in
            let orphans = await DeepUninstallerService.shared.scanOrphanedLeftovers(reporter: reporter)
            if !reporter.isCancelled {
                await AppState.shared.commitModuleScanResults(orphans, for: .deepUninstaller)
                await AppState.shared.markCheckupPillarFinished("scan.orphans")
            }
            let total = ByteCountFormatter.string(fromByteCount: orphans.reduce(0) { $0 + $1.physicalBytes }, countStyle: .file)
            return L.tr("发现 \(orphans.count) 项无主残留 (\(total))", "發現 \(orphans.count) 項無主殘留 (\(total))", "Found \(orphans.count) orphans (\(total))")
        }

        // Pillar 3: Stealth Startup, KeepAlive & System Protection Override Audit
        tc.enqueue(
            key: "scan.startup_bg",
            module: .startupAndBg,
            title: L.tr("体检 3/4：开机自启与越权自保审计", "體檢 3/4：開機自啟與越權自保審計", "Checkup 3/4: Startup & Override Audit"),
            initialStep: L.tr("等待穿透扫描 Launchd 与 TCC 越权数据库...", "等待穿透掃描 Launchd 與 TCC 越權資料庫...", "Queued for startup & TCC audit...")
        ) { reporter in
            await StartupAndBackgroundService.shared.refreshAll(reporter: reporter)
            if !reporter.isCancelled {
                await AppState.shared.markCheckupPillarFinished("scan.startup_bg")
            }
            let count = await MainActor.run { StartupAndBackgroundService.shared.startupItems.count }
            let riskCount = await MainActor.run { StartupAndBackgroundService.shared.actionableProtectionRisksCount }
            return L.tr("检出 \(count) 项自启 · \(riskCount) 项越权/幽灵关注项", "檢出 \(count) 項自啟 · \(riskCount) 項越權/幽靈關注項", "\(count) startups · \(riskCount) override/ghost alerts")
        }

        // Pillar 4: Idle DMG / PKG Installers in Downloads
        tc.enqueue(
            key: "scan.downloads_installers",
            module: .diskAnalyzer,
            title: L.tr("体检 4/4：下载目录闲置安装包", "體檢 4/4：下載目錄閒置安裝檔", "Checkup 4/4: Downloaded Installers"),
            initialStep: L.tr("等待扫描下载文件夹中的 .dmg/.pkg...", "等待掃描下載資料夾中的 .dmg/.pkg...", "Queued for installer scan...")
        ) { reporter in
            let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
            let rep = await PhysicalDiskAnalyzer.shared.analyze(root: dl, reporter: reporter)
            let combined = rep.largeFiles + rep.largeFolders + rep.staleFiles + rep.installers
            if !reporter.isCancelled {
                await AppState.shared.commitModuleScanResults(combined, for: .diskAnalyzer)
                await AppState.shared.markCheckupPillarFinished("scan.downloads_installers")
            }
            let instBytes = ByteCountFormatter.string(fromByteCount: rep.installers.reduce(0) { $0 + $1.physicalBytes }, countStyle: .file)
            return L.tr("发现 \(rep.installers.count) 个安装包 (\(instBytes))", "發現 \(rep.installers.count) 個安裝檔 (\(instBytes))", "Found \(rep.installers.count) installers (\(instBytes))")
        }
    }

    public func markCheckupPillarFinished(_ key: String) async {
        guard pendingCheckupPillarKeys.contains(key) else { return }
        pendingCheckupPillarKeys.remove(key)
        guard pendingCheckupPillarKeys.isEmpty else { return }

        let cacheB = bytesForModule(.moleCleaner)
        let orphanB = bytesForModule(.deepUninstaller)
        let instB = previewPool
            .filter { $0.module == .diskAnalyzer && $0.categoryKey == "Installers" && !$0.isAPFSClone }
            .reduce(Int64(0)) { $0 + $1.physicalBytes }
        let totalB = previewPool
            .filter { !$0.isAPFSClone }
            .reduce(Int64(0)) { $0 + $1.physicalBytes }
        let sCount = StartupAndBackgroundService.shared.startupItems.count
        let kaCount = StartupAndBackgroundService.shared.startupItems.filter { $0.keepAlive }.count
        let ovCount = StartupAndBackgroundService.shared.actionableProtectionRisksCount

        let rec = await DatabaseActor.shared.recordCheckupHistoryRun(
            totalReclaimableBytes: totalB,
            cacheBytes: cacheB,
            orphanBytes: orphanB,
            installerBytes: instB,
            startupCount: sCount,
            keepAliveCount: kaCount,
            overrideRiskCount: ovCount
        )
        self.lastCheckupDate = rec.runAt
        self.checkupHistory = await DatabaseActor.shared.loadCheckupHistory(limit: 20)
    }

    public func clearCheckupHistory() async {
        await DatabaseActor.shared.clearCheckupHistory()
        checkupHistory = []
    }

    public func executeSafeMoveToTrash() async {
        let toTrash = selectedCandidates
        guard !toTrash.isEmpty, !isBusy else { return }
        isBusy = true
        let L = LocalizationManager.shared
        statusBanner = L.tr("正在安全移入系统废纸篓（如有防删自保锁将自动解除）...", "正在安全移入系統垃圾桶（如有防刪自保鎖將自動解除）...", "Moving selected items safely to macOS Trash...")
        defer { isBusy = false }

        let result = await SafeTrashEngine.shared.moveCandidatesToTrash(toTrash)
        let trashedSet = Set(toTrash.map { $0.url.path }).subtracting(Set(result.failures.map { $0.path }))
        previewPool.removeAll { trashedSet.contains($0.url.path) }
        if !trashedSet.isEmpty {
            moduleScanMetas = await DatabaseActor.shared.removeTrashedPathsFromPersistence(trashedSet)
        }
        await refreshTrashHistory()

        let sizeStr = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
        let unlockNote = result.unlockedImmutableCount > 0
            ? L.tr("（含自动破除 \(result.unlockedImmutableCount) 项防删自保锁）", "（含自動破除 \(result.unlockedImmutableCount) 項防刪自保鎖）", " (auto-unlocked \(result.unlockedImmutableCount) immutable self-locks)")
            : ""

        if result.failures.isEmpty {
            statusBanner = L.tr(
                "已安全移入废纸篓 \(result.movedCount) 项\(unlockNote)（预计释放 \(sizeStr)），可在废纸篓或【还原账本】随时恢复。",
                "已安全移入垃圾桶 \(result.movedCount) 項\(unlockNote)（預計釋放 \(sizeStr)），可在垃圾桶或【還原帳本】隨時恢復。",
                "Moved \(result.movedCount) items to Trash\(unlockNote) (\(sizeStr) reclaimable). Restorable anytime."
            )
        } else {
            statusBanner = L.tr(
                "已移入废纸篓 \(result.movedCount) 项\(unlockNote)，跳过 \(result.failures.count) 项受保护或取消授权的路径。",
                "已移入垃圾桶 \(result.movedCount) 項\(unlockNote)，跳過 \(result.failures.count) 項受保護或取消授權的路徑。",
                "Moved \(result.movedCount) items to Trash\(unlockNote); \(result.failures.count) items skipped."
            )
        }
    }

    public func refreshTrashHistory() async {
        trashHistory = await DatabaseActor.shared.recentTrashAudits(limit: 100)
    }
}
