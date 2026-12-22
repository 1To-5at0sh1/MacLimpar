import Foundation
import AppKit
import Darwin
import MacLimparCore
import MoleBridge
import DeepUninstaller
import StartupManager
import DiskAndSecurity

public struct TrashCompletionSummary: Equatable {
    public let movedCount: Int
    public let freedBytes: Int64
    public let skippedCount: Int
    public let unlockedCount: Int
    public let revokedTCCCount: Int
    public let flushedPrefsCount: Int
    public let skippedPaths: [String]

    public init(
        movedCount: Int,
        freedBytes: Int64,
        skippedCount: Int,
        unlockedCount: Int,
        revokedTCCCount: Int = 0,
        flushedPrefsCount: Int = 0,
        skippedPaths: [String] = []
    ) {
        self.movedCount = movedCount
        self.freedBytes = freedBytes
        self.skippedCount = skippedCount
        self.unlockedCount = unlockedCount
        self.revokedTCCCount = revokedTCCCount
        self.flushedPrefsCount = flushedPrefsCount
        self.skippedPaths = skippedPaths
    }
}

public enum AppCartCheckState {
    case none
    case partial
    case full
}

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    @Published public var activeModule: ModuleIdentifier = .smartCheckup
    @Published public var hoveredSidebarModule: ModuleIdentifier? = nil
    @Published public var showRightMissionControl: Bool = true
    @Published public var globalSearchText: String = ""
    @Published public var showSelectedOnly: Bool = false

    /// Expandable Shopping Cart ("待清理購物車") Drawer & Post-Trash Completion Popup
    @Published public var showTrashCartDrawer: Bool = false
    @Published public var cartModuleFilter: ModuleIdentifier? = nil
    @Published public var lastTrashSummaryModal: TrashCompletionSummary? = nil

    @Published public private(set) var hoveredTitle: String = ""
    @Published public private(set) var hoveredDetail: String = ""

    @Published public var previewPool: [CleanupCandidate] = []
    @Published public var moduleScanMetas: [ModuleIdentifier: ModuleScanMeta] = [:]
    @Published public var checkupHistory: [CheckupHistoryRecord] = []
    @Published public var isBusy: Bool = false
    @Published public var statusBanner: String? = nil
    @Published public var trashHistory: [TrashAuditRecord] = []
    @Published public var lastCheckupDate: Date? = nil

    private var hasHydratedFromSQLite: Bool = false
    private var pendingCheckupPillarKeys: Set<String> = []

    private init() {}

    public func hydrateAllPersistedStateOnLaunch() async {
        guard !hasHydratedFromSQLite else { return }
        hasHydratedFromSQLite = true

        let hydrated = await DatabaseActor.shared.loadHydratedScanCandidates()
        self.previewPool = Self.deduplicateByPath(hydrated.candidates)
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

    private static func deduplicateByPath(_ list: [CleanupCandidate]) -> [CleanupCandidate] {
        var seen = Set<String>()
        var out: [CleanupCandidate] = []
        out.reserveCapacity(list.count)
        for item in list {
            if seen.insert(item.url.path).inserted {
                out.append(item)
            }
        }
        return out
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

    public func commitModuleScanResults(_ newItems: [CleanupCandidate], for module: ModuleIdentifier) async {
        let dedupedInput = Self.deduplicateByPath(newItems)
        let outcome = await DatabaseActor.shared.persistModuleScanAndComputeDelta(module: module, freshItems: dedupedInput)
        if module == .deepUninstaller {
            previewPool.removeAll {
                $0.module == .deepUninstaller && ($0.categoryKey == "Orphaned Leftovers" || !$0.isSelected)
            }
        } else {
            previewPool.removeAll { $0.module == module }
        }
        var existingPaths = Set(previewPool.map { $0.url.path })
        for item in outcome.annotatedItems {
            if existingPaths.insert(item.url.path).inserted {
                previewPool.append(item)
            }
        }
        moduleScanMetas[module] = outcome.meta
    }

    public func mergeIntoPreviewPool(_ newItems: [CleanupCandidate], replacingModule module: ModuleIdentifier? = nil) {
        if let mod = module {
            previewPool.removeAll { $0.module == mod }
        }
        var existingPaths = Set(previewPool.map { $0.url.path })
        for item in newItems {
            if existingPaths.insert(item.url.path).inserted {
                previewPool.append(item)
            }
        }
    }

    // MARK: - Crash-Free Instant Multi-App Uninstall Cart Operations

    /// Synchronous 0ms toggle so clicking an installed app's checkbox lights up immediately without waiting on async scans!
    public func setInstalledAppCheckedImmediately(_ app: InstalledAppBundle, checked: Bool) {
        let appPath = app.appURL.path
        let L = LocalizationManager.shared

        if !checked {
            for idx in previewPool.indices {
                if previewPool[idx].hostAppPath == appPath || previewPool[idx].url.path == appPath {
                    previewPool[idx].isSelected = false
                }
            }
            return
        }

        // 1. Ensure the main .app bundle is in previewPool and selected right away (0ms!)
        if let mainIdx = previewPool.firstIndex(where: { $0.url.path == appPath }) {
            previewPool[mainIdx].isSelected = true
        } else {
            let mainCandidate = CleanupCandidate(
                url: app.appURL,
                physicalBytes: app.appSizeBytes,
                requiresAdmin: !FileManager.default.isDeletableFile(atPath: appPath),
                confidence: .safeExact,
                isSelected: true,
                module: .deepUninstaller,
                categoryKey: "Application Bundle",
                hostAppName: app.name,
                hostAppPath: appPath,
                vendorAliases: [app.bundleID, app.teamID ?? ""].filter { !$0.isEmpty },
                humanTitle: "\(app.name) (.app)",
                humanDescription: L.tr("应用程序主程序包 (\(app.bundleID))", "應用程式主程式包 (\(app.bundleID))", "Main Application Bundle (\(app.bundleID))"),
                hoverImpactNote: L.tr("移入废纸篓即可卸载主程序；未清空废纸篓前可随时拖回还原。", "移入垃圾桶即可解除安裝主程式；未清空垃圾桶前可隨時拖回還原。", "Moves main .app bundle to Trash; restorable while in Trash.")
            )
            previewPool.append(mainCandidate)
        }

        // 2. Also mark any already-discovered exact caches/plists for this app as checked
        for idx in previewPool.indices {
            if previewPool[idx].hostAppPath == appPath &&
               previewPool[idx].confidence == .safeExact &&
               !previewPool[idx].isAPFSClone {
                previewPool[idx].isSelected = true
            }
        }
    }

    /// Safely merges async-discovered associated files for `appPath` WITHOUT `Dictionary(uniqueKeysWithValues:)` duplicate-key traps!
    public func mergeDiscoveredAppPlan(_ plan: [CleanupCandidate], forAppPath appPath: String, autoCheckExactItems: Bool) {
        let incomingPaths = Set(plan.map { $0.url.path })

        // Prune only UNCHECKED non-orphan items belonging to OTHER previously browsed apps
        previewPool.removeAll { item in
            item.module == .deepUninstaller &&
            item.categoryKey != "Orphaned Leftovers" &&
            !item.isSelected &&
            item.hostAppPath != appPath &&
            item.url.path != appPath &&
            !incomingPaths.contains(item.url.path)
        }

        for raw in plan {
            let p = raw.url.path
            if let existingIdx = previewPool.firstIndex(where: { $0.url.path == p }) {
                if autoCheckExactItems && raw.confidence == .safeExact && !raw.isAPFSClone {
                    previewPool[existingIdx].isSelected = true
                }
            } else {
                var copy = raw
                if autoCheckExactItems {
                    copy.isSelected = (raw.confidence == .safeExact && !raw.isAPFSClone)
                } else {
                    copy.isSelected = false
                }
                previewPool.append(copy)
            }
        }
    }

    public func appCartCheckState(appPath: String) -> AppCartCheckState {
        let related = previewPool.filter {
            $0.hostAppPath == appPath || $0.url.path == appPath
        }
        let checked = related.filter { $0.isSelected }
        if checked.isEmpty { return .none }
        let mainChecked = checked.contains { $0.url.path == appPath }
        let exactTotal = related.filter { $0.confidence == .safeExact }.count
        if mainChecked && checked.count >= max(1, exactTotal) {
            return .full
        }
        return .partial
    }

    public func isPathSelectedInCart(_ path: String) -> Bool {
        return previewPool.contains { $0.url.path == path && $0.isSelected }
    }

    public func areAllPathsSelectedInCart(_ paths: [String]) -> Bool {
        guard !paths.isEmpty else { return false }
        return paths.allSatisfy { p in isPathSelectedInCart(p) }
    }

    public func togglePathInCart(buildingCandidate makeCandidate: () -> CleanupCandidate) {
        let probe = makeCandidate()
        let path = probe.url.path
        if let idx = previewPool.firstIndex(where: { $0.url.path == path }) {
            previewPool[idx].isSelected.toggle()
        } else {
            var inserted = probe
            inserted.isSelected = true
            previewPool.append(inserted)
        }
    }

    public func toggleMultiplePathsInCart(_ candidates: [CleanupCandidate]) {
        let paths = candidates.map { $0.url.path }
        let currentlyAllChecked = areAllPathsSelectedInCart(paths)
        for cand in candidates {
            let p = cand.url.path
            if let idx = previewPool.firstIndex(where: { $0.url.path == p }) {
                previewPool[idx].isSelected = !currentlyAllChecked
            } else if !currentlyAllChecked {
                var copy = cand
                copy.isSelected = true
                previewPool.append(copy)
            }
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

    public func clearCartSelection() {
        for idx in previewPool.indices where previewPool[idx].isSelected {
            previewPool[idx].isSelected = false
        }
        showTrashCartDrawer = false
        cartModuleFilter = nil
    }

    public func uncheckModuleInCart(_ module: ModuleIdentifier) {
        for idx in previewPool.indices where previewPool[idx].module == module && previewPool[idx].isSelected {
            previewPool[idx].isSelected = false
        }
    }

    public var selectedCandidates: [CleanupCandidate] {
        previewPool.filter { $0.isSelected }
    }

    public var selectedCartModuleBreakdown: [(module: ModuleIdentifier, count: Int, bytes: Int64)] {
        let grouped = Dictionary(grouping: selectedCandidates, by: { $0.module })
        let order: [ModuleIdentifier] = [.moleCleaner, .deepUninstaller, .startupAndBg, .dedupAndSimilar, .diskAnalyzer, .clamAVScanner]
        var result: [(module: ModuleIdentifier, count: Int, bytes: Int64)] = []
        for mod in order {
            if let items = grouped[mod], !items.isEmpty {
                let b = items.filter { !$0.isAPFSClone }.reduce(Int64(0)) { $0 + $1.physicalBytes }
                result.append((mod, items.count, b))
            }
        }
        return result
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

    public func openSystemTrashInFinder() {
        let trashURL = URL(fileURLWithPath: "\(NSHomeDirectory())/.Trash")
        NSWorkspace.shared.open(trashURL)
    }

    /// Beginner 1-Click All-In-One Vendor Suite Collector ("一键全套清理"):
    /// Sweeps matching `.app` bundle(s), all 18 user/system leftover directories, orphaned files, and live/vaulted startup `.plist`s
    /// into the Cleanup Shopping Cart in one click, and opens the Cart Drawer immediately!
    public func oneClickGatherFullVendorSuiteToCart(
        vendorTitle: String,
        hostAppPaths: [String],
        identifiers: [String],
        startupItems: [StartupServiceItem]
    ) async {
        guard !isBusy else { return }
        isBusy = true
        let L = LocalizationManager.shared
        statusBanner = L.tr(
            "正在一键归集「\(vendorTitle)」的主程序、后台服务与全盘残留...",
            "正在一鍵歸集「\(vendorTitle)」的主程式、背景服務與全盤殘留...",
            "Gathering full app, background services & leftovers for \(vendorTitle)..."
        )
        defer { isBusy = false }

        let allInstalled = await DeepUninstallerService.shared.discoverInstalledApps()
        let hostSet = Set(hostAppPaths.filter { !$0.isEmpty })
        let lowerIDs = Set(identifiers.map { $0.lowercased() }.filter { !$0.isEmpty })
        let reversePrefixes: Set<String> = Set(
            lowerIDs.compactMap { raw -> String? in
                let parts = raw.split(separator: ".")
                guard parts.count >= 3 else { return nil }
                return parts.prefix(3).joined(separator: ".")
            }
        )
        let vendorCompact = vendorTitle.lowercased().replacingOccurrences(of: " ", with: "")

        let matchedApps = allInstalled.filter { app in
            if hostSet.contains(app.appURL.path) { return true }
            let bid = app.bundleID.lowercased()
            if lowerIDs.contains(bid) { return true }
            if reversePrefixes.contains(where: { bid.hasPrefix($0) }) { return true }
            if let known = HumanKnowledgeBase.matchVendor(identifierOrPath: app.bundleID),
               known.app.lowercased() == vendorTitle.lowercased() {
                return true
            }
            let appNameCompact = app.name.lowercased().replacingOccurrences(of: " ", with: "")
            if vendorCompact.count >= 4 && appNameCompact.count >= 4 &&
               (vendorCompact.contains(appNameCompact) || appNameCompact.contains(vendorCompact)) {
                return true
            }
            return false
        }

        var gathered: [CleanupCandidate] = []

        // 1. Gather full 18-directory uninstall plans for all matching installed .app bundles
        for app in matchedApps {
            let plan = await DeepUninstallerService.shared.buildUninstallPlan(for: app, allInstalled: allInstalled)
            for var cand in plan {
                if !cand.isAPFSClone {
                    cand.isSelected = true
                }
                gathered.append(cand)
            }
        }

        // 2. Include all standalone & vaulted startup `.plist`s belonging to this vendor
        for st in startupItems where st.hasStandaloneTrashablePlist && FileManager.default.fileExists(atPath: st.plistOrSourcePath) {
            let url = URL(fileURLWithPath: st.plistOrSourcePath)
            gathered.append(CleanupCandidate(
                url: url,
                physicalBytes: max(512, PhysicalFileInspector.physicalAllocatedBytes(for: url).bytes),
                requiresAdmin: st.plistOrSourcePath.hasPrefix("/Library/") || !FileManager.default.isDeletableFile(atPath: st.plistOrSourcePath),
                confidence: .safeExact,
                isSelected: true,
                module: .startupAndBg,
                categoryKey: "Startup Plist",
                hostAppName: vendorTitle,
                hostAppPath: st.hostAppPath,
                vendorAliases: st.aliases,
                humanTitle: "\(vendorTitle) — \(st.label) (.plist)",
                humanDescription: st.humanSummary,
                hoverImpactNote: st.hoverFreezeExplanation
            ))
        }

        // 3. If main `.app` was already uninstalled earlier, also sweep orphaned leftovers matching this vendor!
        if matchedApps.isEmpty {
            let allOrphans = await DeepUninstallerService.shared.scanOrphanedLeftovers()
            for var orph in allOrphans {
                let pLower = orph.url.path.lowercased()
                let hitsPrefix = reversePrefixes.contains { pLower.contains($0) }
                let hitsID = lowerIDs.contains { $0.count >= 4 && pLower.contains($0) }
                let hitsVendor = (orph.hostAppName?.lowercased() == vendorTitle.lowercased())
                if hitsPrefix || hitsID || hitsVendor {
                    orph.isSelected = true
                    gathered.append(orph)
                }
            }
        }

        // Merge & check all gathered candidates into previewPool without duplicates
        var addedOrChecked = 0
        for item in gathered {
            let p = item.url.path
            if SafeTrashEngine.shared.isProtectedSystemPath(p) { continue }
            if let idx = previewPool.firstIndex(where: { $0.url.path == p }) {
                if !previewPool[idx].isAPFSClone {
                    previewPool[idx].isSelected = true
                    addedOrChecked += 1
                }
            } else {
                previewPool.append(item)
                addedOrChecked += 1
            }
        }

        if addedOrChecked > 0 {
            cartModuleFilter = nil
            showTrashCartDrawer = true
            statusBanner = L.tr(
                "🎯 已一键归集「\(vendorTitle)」共 \(addedOrChecked) 项组件与残留！确认无误后点右下角【移入垃圾桶】即可一次彻底清干净。",
                "🎯 已一鍵歸集「\(vendorTitle)」共 \(addedOrChecked) 項元件與殘留！確認無誤後點右下角【移入垃圾桶】即可一次徹底清乾淨。",
                "🎯 Gathered \(addedOrChecked) component(s) & leftovers for \(vendorTitle) into Cleanup Cart!"
            )
        } else {
            statusBanner = L.tr(
                "未在磁盘上找到「\(vendorTitle)」可移入垃圾桶的主程序或独立配置文件（若属系统延伸核心，请点【延伸开关 ↗】关闭）。",
                "未在磁碟上找到「\(vendorTitle)」可移入垃圾桶的主程式或獨立設定檔（若屬系統延伸核心，請點【延伸開關 ↗】關閉）。",
                "No standalone app or plist files found on disk for \(vendorTitle)."
            )
        }
    }

    /// 1-Click Beginner Smart Health Checkup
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

        tc.enqueue(
            key: "scan.mole_caches",
            module: .moleCleaner,
            title: L.tr("体检 1/4：系统与开发缓存", "體檢 1/4：系統與開發快取", "Checkup 1/4: System & Dev Caches"),
            initialStep: L.tr("准备扫描缓存...", "準備掃描快取...", "Preparing cache probe...")
        ) { reporter in
            let found = await MoleScanner.shared.scanSystemAndDevCaches(reporter: reporter)
            if !reporter.isCancelled {
                await AppState.shared.commitModuleScanResults(found, for: .moleCleaner)
                await AppState.shared.markCheckupPillarFinished("scan.mole_caches")
            }
            let total = ByteCountFormatter.string(fromByteCount: found.reduce(0) { $0 + $1.physicalBytes }, countStyle: .file)
            return L.tr("发现 \(found.count) 项 (\(total))", "發現 \(found.count) 項 (\(total))", "Found \(found.count) (\(total))")
        }

        tc.enqueue(
            key: "scan.orphans",
            module: .deepUninstaller,
            title: L.tr("体检 2/4：无主孤立残留", "體檢 2/4：無主孤立殘留", "Checkup 2/4: Orphaned Leftovers"),
            initialStep: L.tr("等待扫描无主残留...", "等待掃描無主殘留...", "Queued for orphan scan...")
        ) { reporter in
            let orphans = await DeepUninstallerService.shared.scanOrphanedLeftovers(reporter: reporter)
            if !reporter.isCancelled {
                await AppState.shared.commitModuleScanResults(orphans, for: .deepUninstaller)
                await AppState.shared.markCheckupPillarFinished("scan.orphans")
            }
            let total = ByteCountFormatter.string(fromByteCount: orphans.reduce(0) { $0 + $1.physicalBytes }, countStyle: .file)
            return L.tr("发现 \(orphans.count) 项 (\(total))", "發現 \(orphans.count) 項 (\(total))", "Found \(orphans.count) (\(total))")
        }

        tc.enqueue(
            key: "scan.startup_bg",
            module: .startupAndBg,
            title: L.tr("体检 3/4：开机自启与越权审计", "體檢 3/4：開機自啟與越權審計", "Checkup 3/4: Startup & Override"),
            initialStep: L.tr("等待扫描自启与 TCC...", "等待掃描自啟與 TCC...", "Queued for startup & TCC audit...")
        ) { reporter in
            await StartupAndBackgroundService.shared.refreshAll(reporter: reporter)
            if !reporter.isCancelled {
                await AppState.shared.markCheckupPillarFinished("scan.startup_bg")
            }
            let count = await MainActor.run { StartupAndBackgroundService.shared.startupItems.count }
            let riskCount = await MainActor.run { StartupAndBackgroundService.shared.actionableProtectionRisksCount }
            return L.tr("自启 \(count) · 关注 \(riskCount)", "自啟 \(count) · 關注 \(riskCount)", "\(count) startups · \(riskCount) alerts")
        }

        tc.enqueue(
            key: "scan.downloads_installers",
            module: .diskAnalyzer,
            title: L.tr("体检 4/4：闲置安装包", "體檢 4/4：閒置安裝檔", "Checkup 4/4: Old Installers"),
            initialStep: L.tr("等待扫描下载文件夹...", "等待掃描下載資料夾...", "Queued for installer scan...")
        ) { reporter in
            let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
            let rep = await PhysicalDiskAnalyzer.shared.analyze(root: dl, reporter: reporter)
            let combined = rep.largeFiles + rep.largeFolders + rep.staleFiles + rep.installers
            if !reporter.isCancelled {
                await AppState.shared.commitModuleScanResults(combined, for: .diskAnalyzer)
                await AppState.shared.markCheckupPillarFinished("scan.downloads_installers")
            }
            let instBytes = ByteCountFormatter.string(fromByteCount: rep.installers.reduce(0) { $0 + $1.physicalBytes }, countStyle: .file)
            return L.tr("安装包 \(rep.installers.count) 个 (\(instBytes))", "安裝檔 \(rep.installers.count) 個 (\(instBytes))", "\(rep.installers.count) installers (\(instBytes))")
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
        showTrashCartDrawer = false
        let L = LocalizationManager.shared
        statusBanner = L.tr("正在移入废纸篓...", "正在移入垃圾桶...", "Moving checked items to Trash...")
        defer { isBusy = false }

        let result = await SafeTrashEngine.shared.moveCandidatesToTrash(toTrash)
        let trashedSet = Set(toTrash.map { $0.url.path }).subtracting(Set(result.failures.map { $0.path }))
        previewPool.removeAll { trashedSet.contains($0.url.path) }
        if !trashedSet.isEmpty {
            moduleScanMetas = await DatabaseActor.shared.removeTrashedPathsFromPersistence(trashedSet)
            DeepUninstallerViewModel.shared.apps.removeAll { trashedSet.contains($0.appURL.path) }
            if toTrash.contains(where: { $0.module == .startupAndBg || $0.url.pathExtension == "plist" || $0.url.pathExtension == "app" }) {
                Task { await StartupAndBackgroundService.shared.refreshAll(waitIfBusy: true) }
            }
        }
        await refreshTrashHistory()

        statusBanner = nil
        if result.movedCount > 0 || !result.failures.isEmpty {
            lastTrashSummaryModal = TrashCompletionSummary(
                movedCount: result.movedCount,
                freedBytes: result.freedBytes,
                skippedCount: result.failures.count,
                unlockedCount: result.unlockedImmutableCount,
                revokedTCCCount: result.revokedTCCBundleCount,
                flushedPrefsCount: result.flushedPrefDomainsCount,
                skippedPaths: result.failures.map { $0.path }
            )
        }
    }

    public func refreshTrashHistory() async {
        trashHistory = await DatabaseActor.shared.recentTrashAudits(limit: 100)
    }
}
