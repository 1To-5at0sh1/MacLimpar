import Foundation
import AppKit
import Darwin
import ServiceManagement
import MacLimparCore
import DeepUninstaller

public enum StartupChannel: String, Codable {
    case userLaunchAgent = "User LaunchAgent"
    case systemLaunchAgent = "System LaunchAgent"
    case systemLaunchDaemon = "System LaunchDaemon"
    case embeddedLaunchAgent = "Embedded LaunchAgent (SMAppService)"
    case embeddedLaunchDaemon = "Embedded LaunchDaemon (SMAppService)"
    case embeddedLoginItem = "Embedded LoginItem (SMAppService)"
    case userCrontab = "User Crontab"
}

public struct FrozenStartupVaultRecord: Identifiable, Codable, Hashable {
    public var id: String { originalPath }
    public let label: String
    public let channel: StartupChannel
    public let originalPath: String
    public let vaultedPlistPath: String
    public let originalUID: UInt32
    public let originalGID: UInt32
    public let originalMode: UInt16
    public let frozenAt: Date

    public init(
        label: String,
        channel: StartupChannel,
        originalPath: String,
        vaultedPlistPath: String,
        originalUID: UInt32,
        originalGID: UInt32,
        originalMode: UInt16,
        frozenAt: Date = Date()
    ) {
        self.label = label
        self.channel = channel
        self.originalPath = originalPath
        self.vaultedPlistPath = vaultedPlistPath
        self.originalUID = originalUID
        self.originalGID = originalGID
        self.originalMode = originalMode
        self.frozenAt = frozenAt
    }
}

public struct StartupServiceItem: Identifiable, Hashable, Codable {
    public var id: String { "\(channel.rawValue)|\(label)|\(originalPlistPath)" }
    public let label: String
    public let vendorGroupTitle: String
    public let channel: StartupChannel
    /// Current path on disk (points inside `FrozenStartupVault/` while vaulted so Shopping Cart can trash it cleanly!)
    public let plistOrSourcePath: String
    /// Original canonical path (e.g. `/Library/LaunchDaemons/net.pulsesecure.AccessService.plist`)
    public let originalPlistPath: String
    public let executablePath: String?
    public let hostAppPath: String?
    public let teamID: String?
    public let runAtLoad: Bool
    public let keepAlive: Bool
    public var isFrozenByMacLimpar: Bool
    public var isVaultedFromLoginItems: Bool
    public var runningPID: Int32?
    public let aliases: [String]
    public let humanSummary: String
    public let hoverFreezeExplanation: String
    public var isNewlyAddedSinceLastScan: Bool

    public init(
        label: String,
        vendorGroupTitle: String,
        channel: StartupChannel,
        plistOrSourcePath: String,
        originalPlistPath: String? = nil,
        executablePath: String?,
        hostAppPath: String?,
        teamID: String?,
        runAtLoad: Bool,
        keepAlive: Bool,
        isFrozenByMacLimpar: Bool,
        isVaultedFromLoginItems: Bool = false,
        runningPID: Int32?,
        aliases: [String],
        humanSummary: String,
        hoverFreezeExplanation: String,
        isNewlyAddedSinceLastScan: Bool = false
    ) {
        self.label = label
        self.vendorGroupTitle = vendorGroupTitle
        self.channel = channel
        self.plistOrSourcePath = plistOrSourcePath
        self.originalPlistPath = originalPlistPath ?? plistOrSourcePath
        self.executablePath = executablePath
        self.hostAppPath = hostAppPath
        self.teamID = teamID
        self.runAtLoad = runAtLoad
        self.keepAlive = keepAlive
        self.isFrozenByMacLimpar = isFrozenByMacLimpar
        self.isVaultedFromLoginItems = isVaultedFromLoginItems
        self.runningPID = runningPID
        self.aliases = aliases
        self.humanSummary = humanSummary
        self.hoverFreezeExplanation = hoverFreezeExplanation
        self.isNewlyAddedSinceLastScan = isNewlyAddedSinceLastScan
    }

    /// True ONLY for standalone `.plist` files outside `.app` bundles (including vaulted `.plist`s inside `FrozenStartupVault`).
    public var hasStandaloneTrashablePlist: Bool {
        switch channel {
        case .userLaunchAgent, .systemLaunchAgent, .systemLaunchDaemon:
            return !originalPlistPath.contains(".app/Contents/")
        case .embeddedLaunchAgent, .embeddedLaunchDaemon, .embeddedLoginItem, .userCrontab:
            return false
        }
    }

    public func matchesSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if label.lowercased().contains(q) || vendorGroupTitle.lowercased().contains(q) { return true }
        if plistOrSourcePath.lowercased().contains(q) || originalPlistPath.lowercased().contains(q) { return true }
        if let exe = executablePath?.lowercased(), exe.contains(q) { return true }
        if let team = teamID?.lowercased(), team.contains(q) { return true }
        if isNewlyAddedSinceLastScan && (q == "new" || q.contains("新增")) { return true }
        return aliases.contains { $0.lowercased().contains(q) }
    }
}

public struct RunningBackgroundProcess: Identifiable, Hashable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let ppid: Int32
    public let name: String
    public let executablePath: String
    public let vendorGroupTitle: String
    public let cpuPercent: Double
    public let memoryMB: Double
    public let linkedLaunchdLabel: String?
    public let hasKeepAliveLock: Bool
    public let isSystemExtension: Bool
    public let systemExtensionBundleID: String?
    public let aliases: [String]

    public init(
        pid: Int32,
        ppid: Int32,
        name: String,
        executablePath: String,
        vendorGroupTitle: String,
        cpuPercent: Double,
        memoryMB: Double,
        linkedLaunchdLabel: String?,
        hasKeepAliveLock: Bool,
        isSystemExtension: Bool = false,
        systemExtensionBundleID: String? = nil,
        aliases: [String]
    ) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.executablePath = executablePath
        self.vendorGroupTitle = vendorGroupTitle
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.linkedLaunchdLabel = linkedLaunchdLabel
        self.hasKeepAliveLock = hasKeepAliveLock
        self.isSystemExtension = isSystemExtension
        self.systemExtensionBundleID = systemExtensionBundleID
        self.aliases = aliases
    }

    public func matchesSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if name.lowercased().contains(q) || executablePath.lowercased().contains(q) || vendorGroupTitle.lowercased().contains(q) {
            return true
        }
        if let sbid = systemExtensionBundleID?.lowercased(), sbid.contains(q) { return true }
        if String(pid) == q { return true }
        return aliases.contains { $0.lowercased().contains(q) }
    }
}

/// Module 7: Full-Spectrum Autostart Penetration, `FrozenStartupVault` (auto-clears System Settings -> Login Items switches!),
/// App-Embedded `SMAppService` Scanner, System Extension Detector & TCC Auditor.
public final class StartupAndBackgroundService: ObservableObject {
    public static let shared = StartupAndBackgroundService()

    @Published public private(set) var startupItems: [StartupServiceItem] = []
    @Published public private(set) var backgroundProcesses: [RunningBackgroundProcess] = []
    @Published public private(set) var protectionAuditEntries: [ProtectionAuditEntry] = []
    @Published public private(set) var tccDatabaseReadable: Bool = false
    @Published public private(set) var lastScannedAt: Date? = nil
    @Published public private(set) var startupDeltaCount: Int? = nil
    @Published public private(set) var newStartupItemsCount: Int = 0
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var busyActionIDs: Set<String> = []
    @Published public private(set) var isBatchPurgingGhosts: Bool = false
    @Published public var activeGhostGuideModal: UnresolvedGhostGuideContext? = nil
    @Published public var ghostModalAutoCloseBanner: String? = nil

    private static let legacyMutedGhostsDefaultsKey = "maclimpar.pref.muted_sip_ghosts"
    private var ghostLivePollTask: Task<Void, Never>? = nil
    private let frozenLedgerURL: URL
    private let vaultDirURL: URL
    private let vaultRecordsURL: URL
    private var frozenLabels: Set<String> = []
    private var vaultRecords: [String: FrozenStartupVaultRecord] = [:]

    private static let startupSnapshotKey = "v10.startup_items"
    private static let protectionSnapshotKey = "v10.protection_audit"

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacLimpar", isDirectory: true)
        let vaultDir = dir.appendingPathComponent("FrozenStartupVault", isDirectory: true)
        try? FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        self.frozenLedgerURL = dir.appendingPathComponent("frozen_startup_services.json")
        self.vaultDirURL = vaultDir
        self.vaultRecordsURL = dir.appendingPathComponent("frozen_startup_vault.json")

        if let data = try? Data(contentsOf: frozenLedgerURL),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            self.frozenLabels = Set(saved)
        }
        if let vData = try? Data(contentsOf: vaultRecordsURL),
           let decoded = try? JSONDecoder().decode([FrozenStartupVaultRecord].self, from: vData) {
            var map: [String: FrozenStartupVaultRecord] = [:]
            for rec in decoded {
                map[rec.originalPath] = rec
            }
            self.vaultRecords = map
        }
        // Clear any legacy fake-hide preference and clean up any previous crash stub leftovers
        UserDefaults.standard.removeObject(forKey: Self.legacyMutedGhostsDefaultsKey)
        GhostTCCPurgeEngine.cleanupStaleStubsFromPreviousSession()
    }

    public var visibleProtectionAuditEntries: [ProtectionAuditEntry] {
        protectionAuditEntries
    }

    public var actionableProtectionRisksCount: Int {
        protectionAuditEntries.filter { $0.isActionableRisk }.count
    }

    public var visibleOrphanGhostCount: Int {
        protectionAuditEntries.filter { $0.riskKind == .orphanedGhostGrant }.count
    }

    @MainActor
    public func presentGhostGuideModalWithLiveWatcher(_ context: UnresolvedGhostGuideContext) {
        ghostModalAutoCloseBanner = nil
        activeGhostGuideModal = context
        ghostLivePollTask?.cancel()

        ghostLivePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self = self, var currentCtx = self.activeGhostGuideModal else { break }

                var anyChanged = false
                for entry in currentCtx.entries {
                    let prevStatus = currentCtx.liveStatusesByClient[entry.clientIdentifier] ?? .waitingForMinusClick
                    if prevStatus == .physicallyDeleted { continue }

                    let liveRows = ProtectionAndTCCAuditor.queryLiveTCCAuthValues(
                        client: entry.clientIdentifier,
                        rawServiceKeys: entry.rawServiceKeys
                    )
                    let nextStatus: GhostRowLiveStatus
                    if liveRows.isEmpty {
                        nextStatus = .physicallyDeleted
                        // Immediately destroy this item's materialized stub the instant TCC.db drops to 0 rows!
                        GhostTCCPurgeEngine.destroyStub(forClient: entry.clientIdentifier)
                    } else if liveRows.values.contains(where: { $0 >= 2 }) {
                        nextStatus = .waitingForMinusClick
                    } else {
                        nextStatus = .switchedOffNeedsMinusClick
                    }

                    if nextStatus != prevStatus {
                        currentCtx.liveStatusesByClient[entry.clientIdentifier] = nextStatus
                        anyChanged = true
                    }
                }

                if anyChanged {
                    self.activeGhostGuideModal = currentCtx
                    if currentCtx.allPhysicallyDeleted {
                        GhostTCCPurgeEngine.synchronousCleanupAllStubsOnExit()
                        await self.refreshAll(waitIfBusy: true)
                        try? await Task.sleep(nanoseconds: 850_000_000)
                        if self.activeGhostGuideModal?.id == currentCtx.id {
                            let L = LocalizationManager.shared
                            self.ghostModalAutoCloseBanner = L.tr(
                                "🎉 已从系统底层 TCC.db 100% 物理抹除全部残留（0 残留，临时替身已自动销毁，恢复至未安装前状态）！",
                                "🎉 已從系統底層 TCC.db 100% 物理抹除全部殘留（0 殘留，臨時替身已自動銷毀，恢復至未安裝前狀態）！",
                                "🎉 100% physically wiped from TCC.db (0 leftover rows; temporary stubs auto-destroyed)!"
                            )
                            self.dismissGhostGuideModalAndCleanupStubs(refreshAfterDismiss: false)
                        }
                        break
                    }
                }
            }
        }
    }

    @MainActor
    public func dismissGhostGuideModalAndCleanupStubs(refreshAfterDismiss: Bool = true) {
        ghostLivePollTask?.cancel()
        ghostLivePollTask = nil
        activeGhostGuideModal = nil
        GhostTCCPurgeEngine.synchronousCleanupAllStubsOnExit()
        if refreshAfterDismiss {
            Task { @MainActor in
                await self.refreshAll(waitIfBusy: true)
            }
        }
    }

    private func saveFrozenLedgerAndVault() {
        if let data = try? JSONEncoder().encode(Array(frozenLabels)) {
            try? data.write(to: frozenLedgerURL)
        }
        let activeList = Array(vaultRecords.values).sorted { $0.originalPath < $1.originalPath }
        if let vData = try? JSONEncoder().encode(activeList) {
            try? vData.write(to: vaultRecordsURL)
        }
    }

    @MainActor
    public func hydratePersistedSnapshot() async {
        let decoder = JSONDecoder()
        if let snap = await DatabaseActor.shared.loadGenericSnapshotJSON(key: Self.startupSnapshotKey),
           let data = snap.json.data(using: .utf8),
           let decoded = try? decoder.decode([StartupServiceItem].self, from: data) {
            let live = decoded.filter {
                $0.channel == .userCrontab || FileManager.default.fileExists(atPath: $0.plistOrSourcePath)
            }
            self.startupItems = live
            self.lastScannedAt = snap.scannedAt
        }

        if let pSnap = await DatabaseActor.shared.loadGenericSnapshotJSON(key: Self.protectionSnapshotKey),
           let pData = pSnap.json.data(using: .utf8),
           let pDecoded = try? decoder.decode([ProtectionAuditEntry].self, from: pData) {
            self.protectionAuditEntries = pDecoded
            self.tccDatabaseReadable = FullDiskAccessDetector.checkIsGranted()
        }
    }

    @MainActor
    public func refreshAll(reporter: JobProgressReporter? = nil, waitIfBusy: Bool = false) async {
        if isScanning {
            if !waitIfBusy { return }
            for _ in 0..<60 where isScanning {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if isScanning { return }
        }
        isScanning = true
        defer { isScanning = false }
        let L = LocalizationManager.shared

        // Prune vault records whose vaulted file was trashed by the user via Shopping Cart, or superseded by a fresh reinstall
        var vaultChanged = false
        for (origPath, rec) in vaultRecords {
            if !FileManager.default.fileExists(atPath: rec.vaultedPlistPath) {
                vaultRecords.removeValue(forKey: origPath)
                frozenLabels.remove(rec.label)
                vaultChanged = true
            } else if FileManager.default.fileExists(atPath: origPath) && !AntiResurrectionStore.isMacLimparTombstoneFile(path: origPath) {
                try? FileManager.default.removeItem(atPath: rec.vaultedPlistPath)
                vaultRecords.removeValue(forKey: origPath)
                frozenLabels.remove(rec.label)
                vaultChanged = true
            }
        }
        if vaultChanged {
            saveFrozenLedgerAndVault()
        }

        let previousIDs = Set(self.startupItems.map { $0.id })
        let hadPreviousBaseline = (self.lastScannedAt != nil)
        let previousCount = self.startupItems.count
        let frozenSnapshot = self.frozenLabels
        let vaultSnapshot = Array(self.vaultRecords.values)
        let tombstonePaths = Set(AntiResurrectionStore.shared.entries.map { $0.targetPath })

        reporter?.report(0.12, L.tr("正在关联本机应用与开发者签名证书...", "正在關聯本機應用與開發者簽章憑證...", "Correlating installed apps & Team IDs..."), force: true)
        let installedApps = await DeepUninstallerService.shared.discoverInstalledApps(reporter: reporter)
        if reporter?.isCancelled == true { return }

        reporter?.report(0.45, L.tr("正在穿透扫描 Launchd 目录、休眠保险箱与 App 内嵌守护服务...", "正在穿透掃描 Launchd 目錄、休眠保險箱與 App 內嵌守護服務...", "Scanning Launchd, Frozen Vault & embedded SMAppService daemons..."), force: true)
        let launchctlRunningMap = (try? await ConcurrencyLimiter.shared.runUtility {
            Self.queryActiveLaunchctlPIDs()
        }) ?? [:]

        let rawStartups = (try? await ConcurrencyLimiter.shared.runUtility {
            Self.scanAllStartupChannels(
                installedApps: installedApps,
                activePIDs: launchctlRunningMap,
                frozenLabels: frozenSnapshot,
                vaultRecords: vaultSnapshot
            )
        }) ?? []

        reporter?.report(0.72, L.tr("正在采集后台驻留进程与 SystemExtensions 状态...", "正在採集背景駐留行程與 SystemExtensions 狀態...", "Inspecting live background processes & SystemExtensions..."), force: true)
        let discoveredProcs = (try? await ConcurrencyLimiter.shared.runUtility {
            Self.scanNonAppleBackgroundProcesses(startupItems: rawStartups, installedApps: installedApps)
        }) ?? []

        var newAdded = 0
        let annotatedStartups: [StartupServiceItem] = rawStartups.map { item in
            var copy = item
            if !copy.isVaultedFromLoginItems, copy.runningPID == nil, let exe = copy.executablePath {
                if let matchedProc = discoveredProcs.first(where: { $0.executablePath == exe }) {
                    copy.runningPID = matchedProc.pid
                }
            }
            if copy.runningPID != nil && copy.isFrozenByMacLimpar && !copy.isVaultedFromLoginItems {
                copy.isFrozenByMacLimpar = false
            }
            if hadPreviousBaseline && !previousIDs.contains(item.id) {
                copy.isNewlyAddedSinceLastScan = true
                newAdded += 1
            } else {
                copy.isNewlyAddedSinceLastScan = false
            }
            return copy
        }

        reporter?.report(0.88, L.tr("正在审计 System & App Protection Override 与 TCC 权限库...", "正在審計 System & App Protection Override 與 TCC 權限庫...", "Auditing System & App Protection Override & TCC grants..."), force: true)
        let auditOutcome = (try? await ConcurrencyLimiter.shared.runUtility {
            ProtectionAndTCCAuditor.auditAll(
                installedApps: installedApps,
                startupItems: annotatedStartups,
                backgroundProcesses: discoveredProcs,
                userTombstonePaths: tombstonePaths
            )
        }) ?? ProtectionAuditResult(entries: [], tccDatabaseReadable: false)

        let now = Date()
        self.startupItems = annotatedStartups
        self.backgroundProcesses = discoveredProcs
        self.protectionAuditEntries = auditOutcome.entries
        self.tccDatabaseReadable = auditOutcome.tccDatabaseReadable
        self.lastScannedAt = now
        self.newStartupItemsCount = newAdded
        self.startupDeltaCount = hadPreviousBaseline ? (annotatedStartups.count - previousCount) : nil

        let encoder = JSONEncoder()
        if let sData = try? encoder.encode(annotatedStartups),
           let sJSON = String(data: sData, encoding: .utf8) {
            await DatabaseActor.shared.saveGenericSnapshotJSON(key: Self.startupSnapshotKey, json: sJSON, scannedAt: now)
        }
        if let pData = try? encoder.encode(auditOutcome.entries),
           let pJSON = String(data: pData, encoding: .utf8) {
            await DatabaseActor.shared.saveGenericSnapshotJSON(key: Self.protectionSnapshotKey, json: pJSON, scannedAt: now)
        }
    }

    private static func scanAllStartupChannels(
        installedApps: [InstalledAppBundle],
        activePIDs: [String: Int32],
        frozenLabels: Set<String>,
        vaultRecords: [FrozenStartupVaultRecord]
    ) -> [StartupServiceItem] {
        let L = LocalizationManager.shared
        var items: [StartupServiceItem] = []

        // 1. Scan all 3 live Launchd directories
        let dirs: [(String, StartupChannel)] = [
            ("\(NSHomeDirectory())/Library/LaunchAgents", .userLaunchAgent),
            ("/Library/LaunchAgents", .systemLaunchAgent),
            ("/Library/LaunchDaemons", .systemLaunchDaemon)
        ]

        for (dirPath, channel) in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else { continue }
            for file in files where file.hasSuffix(".plist") && !file.hasPrefix("com.apple.") && !file.contains("maclimpar") {
                let fullPath = "\(dirPath)/\(file)"
                if AntiResurrectionStore.isMacLimparTombstoneFile(path: fullPath) { continue }
                guard let dict = NSDictionary(contentsOfFile: fullPath) else { continue }
                let label = (dict["Label"] as? String) ?? (file as NSString).deletingPathExtension
                if label.hasPrefix("org.maclimpar.tombstone.") { continue }
                let prog = (dict["Program"] as? String) ?? ((dict["ProgramArguments"] as? [String])?.first)
                let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
                let keepAlive: Bool = {
                    if let b = dict["KeepAlive"] as? Bool { return b }
                    if let d = dict["KeepAlive"] as? NSDictionary { return d.count > 0 }
                    return false
                }()

                let team = prog.flatMap { DeepUninstallerService.extractCodesignTeamID(for: $0) }
                let resolved = Self.resolveVendorIdentity(
                    label: label,
                    executablePath: prog,
                    teamID: team,
                    installedApps: installedApps
                )

                let summary: String = {
                    var tags: [String] = []
                    if runAtLoad { tags.append(L.tr("开机自动拉起", "開機自動拉起", "Runs at boot/login")) }
                    if keepAlive { tags.append(L.tr("强杀后自动复活 (KeepAlive)", "強殺後自動復活 (KeepAlive)", "Auto-respawns if killed (KeepAlive)")) }
                    if tags.isEmpty { tags.append(L.tr("按需或定时唤醒后台服务", "按需或定時喚醒背景服務", "On-demand / scheduled background helper")) }
                    return tags.joined(separator: " · ")
                }()

                let tooltip = L.tr(
                    "【停止并休眠】会自动停止服务并将 .plist 移入 MacLimpar 休眠保险箱，使其从系统设置“登录项与后台”中同步消失关闭；点【唤醒恢复】即可原样还原。",
                    "【停止並休眠】會自動停止服務並將 .plist 移入 MacLimpar 休眠保險箱，使其從系統設定「登入項目與背景」中同步消失關閉；點【喚醒恢復】即可原樣還原。",
                    "Stop & Freeze unloads this plist and vaults it so macOS Login Items turns OFF automatically; click Wake anytime to restore."
                )

                items.append(StartupServiceItem(
                    label: label,
                    vendorGroupTitle: resolved.vendorTitle,
                    channel: channel,
                    plistOrSourcePath: fullPath,
                    originalPlistPath: fullPath,
                    executablePath: prog,
                    hostAppPath: resolved.hostAppPath,
                    teamID: team,
                    runAtLoad: runAtLoad,
                    keepAlive: keepAlive,
                    isFrozenByMacLimpar: frozenLabels.contains(label),
                    isVaultedFromLoginItems: false,
                    runningPID: activePIDs[label],
                    aliases: resolved.aliases,
                    humanSummary: summary,
                    hoverFreezeExplanation: tooltip
                ))
            }
        }

        // 1B. Include vaulted (deep-frozen) standalone `.plist` items from `FrozenStartupVault/` so users can Wake or Trash them anytime!
        for rec in vaultRecords where FileManager.default.fileExists(atPath: rec.vaultedPlistPath) && !FileManager.default.fileExists(atPath: rec.originalPath) {
            let dict = NSDictionary(contentsOfFile: rec.vaultedPlistPath)
            let prog = (dict?["Program"] as? String) ?? ((dict?["ProgramArguments"] as? [String])?.first)
            let runAtLoad = (dict?["RunAtLoad"] as? Bool) ?? false
            let keepAlive: Bool = {
                if let b = dict?["KeepAlive"] as? Bool { return b }
                if let d = dict?["KeepAlive"] as? NSDictionary { return d.count > 0 }
                return false
            }()
            let team = prog.flatMap { DeepUninstallerService.extractCodesignTeamID(for: $0) }
            let resolved = Self.resolveVendorIdentity(
                label: rec.label,
                executablePath: prog,
                teamID: team,
                installedApps: installedApps
            )

            items.append(StartupServiceItem(
                label: rec.label,
                vendorGroupTitle: resolved.vendorTitle,
                channel: rec.channel,
                plistOrSourcePath: rec.vaultedPlistPath,
                originalPlistPath: rec.originalPath,
                executablePath: prog,
                hostAppPath: resolved.hostAppPath,
                teamID: team,
                runAtLoad: runAtLoad,
                keepAlive: keepAlive,
                isFrozenByMacLimpar: true,
                isVaultedFromLoginItems: true,
                runningPID: nil,
                aliases: resolved.aliases + ["frozen", "vault", "休眠"],
                humanSummary: L.tr("❄️ 已移入休眠保险箱（系统设置“登录项”开关已同步移除）",
                                   "❄️ 已移入休眠保險箱（系統設定「登入項目」開關已同步移除）",
                                   "❄️ Vaulted in Sleep Safe (removed from macOS Login Items)"),
                hoverFreezeExplanation: L.tr(
                    "该启动项已被移入 MacLimpar 休眠保险箱，彻底断绝后台运行且不再占用系统登录项列表；点右侧【唤醒恢复】即可放回原处恢复运行，或左侧打勾彻底移入废纸篓。",
                    "該啟動項已被移入 MacLimpar 休眠保險箱，徹底斷絕背景執行且不再佔用系統登入項目清單；點右側【喚醒恢復】即可放回原處恢復執行，或左側打勾徹底移入垃圾桶。",
                    "Safely parked in FrozenStartupVault so macOS Login Items stays clean; click Wake to restore or check left box to move to Trash."
                )
            ))
        }

        // 2. Scan modern `SMAppService` embedded `Contents/Library/LaunchAgents` & `Contents/Library/LaunchDaemons`
        for app in installedApps {
            let embeddedLaunchDirs: [(subpath: String, channel: StartupChannel)] = [
                ("Contents/Library/LaunchAgents", .embeddedLaunchAgent),
                ("Contents/Library/LaunchDaemons", .embeddedLaunchDaemon)
            ]
            for (sub, channel) in embeddedLaunchDirs {
                let dirURL = app.appURL.appendingPathComponent(sub)
                guard let files = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path) else { continue }
                for file in files where file.hasSuffix(".plist") && !file.hasPrefix("com.apple.") {
                    let fullPath = dirURL.appendingPathComponent(file).path
                    guard let dict = NSDictionary(contentsOfFile: fullPath) else { continue }
                    let label = (dict["Label"] as? String) ?? (file as NSString).deletingPathExtension
                    let resolvedExe: String? = {
                        if let bundleProg = dict["BundleProgram"] as? String, !bundleProg.isEmpty {
                            return app.appURL.appendingPathComponent(bundleProg).path
                        }
                        if let prog = dict["Program"] as? String, !prog.isEmpty {
                            return prog
                        }
                        return (dict["ProgramArguments"] as? [String])?.first
                    }()
                    let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? true
                    let keepAlive: Bool = {
                        if let b = dict["KeepAlive"] as? Bool { return b }
                        if let d = dict["KeepAlive"] as? NSDictionary { return d.count > 0 }
                        return false
                    }()
                    let vendor = HumanKnowledgeBase.matchVendor(identifierOrPath: label)

                    items.append(StartupServiceItem(
                        label: label,
                        vendorGroupTitle: vendor?.app ?? app.name,
                        channel: channel,
                        plistOrSourcePath: fullPath,
                        originalPlistPath: fullPath,
                        executablePath: resolvedExe,
                        hostAppPath: app.appURL.path,
                        teamID: app.teamID,
                        runAtLoad: runAtLoad,
                        keepAlive: keepAlive,
                        isFrozenByMacLimpar: frozenLabels.contains(label),
                        isVaultedFromLoginItems: false,
                        runningPID: activePIDs[label],
                        aliases: [app.name, app.bundleID, label] + (vendor?.aliases ?? []),
                        humanSummary: channel == .embeddedLaunchDaemon
                            ? L.tr("内嵌于 \(app.name).app 的系统守护服务 (SMAppService)", "內嵌於 \(app.name).app 的系統守護服務 (SMAppService)", "App-embedded SMAppService Daemon inside \(app.name).app")
                            : L.tr("内嵌于 \(app.name).app 的后台服务 (SMAppService)", "內嵌於 \(app.name).app 的背景服務 (SMAppService)", "App-embedded SMAppService Agent inside \(app.name).app"),
                        hoverFreezeExplanation: L.tr(
                            "嵌于 .app 主程序包内部（受 Apple 签名与 SIP BTM 库保护）；点【停止并休眠】可立即停止运行，若想整套连根清除请点组标题栏【一键全套清理】。",
                            "嵌於 .app 主程式包內部（受 Apple 簽章與 SIP BTM 庫保護）；點【停止並休眠】可立即停止執行，若想整套連根清除請點組標題列【一鍵全套清理】。",
                            "Bundled inside .app; click Stop & Freeze to halt, or One-Click Full Purge on the group header to uninstall completely."
                        )
                    ))
                }
            }

            // 3. Scan embedded `.app/Contents/Library/LoginItems/*.app`
            let embeddedDir = app.appURL.appendingPathComponent("Contents/Library/LoginItems")
            if let helpers = try? FileManager.default.contentsOfDirectory(at: embeddedDir, includingPropertiesForKeys: nil) {
                for helper in helpers where helper.pathExtension == "app" {
                    let hPlist = NSDictionary(contentsOf: helper.appendingPathComponent("Contents/Info.plist"))
                    let hBID = (hPlist?["CFBundleIdentifier"] as? String) ?? helper.deletingPathExtension().lastPathComponent
                    let hExeName = (hPlist?["CFBundleExecutable"] as? String) ?? helper.deletingPathExtension().lastPathComponent
                    let hExePath = helper.appendingPathComponent("Contents/MacOS/\(hExeName)").path
                    let vendor = HumanKnowledgeBase.matchVendor(identifierOrPath: hBID)
                    items.append(StartupServiceItem(
                        label: hBID,
                        vendorGroupTitle: vendor?.app ?? app.name,
                        channel: .embeddedLoginItem,
                        plistOrSourcePath: helper.path,
                        originalPlistPath: helper.path,
                        executablePath: hExePath,
                        hostAppPath: app.appURL.path,
                        teamID: app.teamID,
                        runAtLoad: true,
                        keepAlive: false,
                        isFrozenByMacLimpar: frozenLabels.contains(hBID),
                        isVaultedFromLoginItems: false,
                        runningPID: activePIDs[hBID],
                        aliases: [app.name, app.bundleID, hBID] + (vendor?.aliases ?? []),
                        humanSummary: L.tr("内嵌于 \(app.name).app 包内的登录自启助手", "內嵌於 \(app.name).app 套件內的登入自啟助手", "Login helper embedded inside \(app.name).app"),
                        hoverFreezeExplanation: L.tr("内嵌登录项位于主程序包内；可点【停止并休眠】终止当前后台运行，或点【一键全套清理】整套卸载。", "內嵌登入項目位於主程式包內；可點【停止並休眠】終止目前背景執行，或點【一鍵全套清理】整套移除。", "Embedded login item; click Stop & Freeze or One-Click Full Purge.")
                    ))
                }
            }
        }

        // 4. Scan user `crontab -l`
        if let cronText = SafeSubprocessRunner.run(executable: "/usr/bin/crontab", arguments: ["-l"], timeoutSeconds: 2.0) {
            for (idx, rawLine) in cronText.components(separatedBy: .newlines).enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.lowercased().contains("no crontab") { continue }
                items.append(StartupServiceItem(
                    label: "crontab.line.\(idx + 1)",
                    vendorGroupTitle: "User Scheduled Cron Tasks",
                    channel: .userCrontab,
                    plistOrSourcePath: trimmed,
                    originalPlistPath: trimmed,
                    executablePath: nil,
                    hostAppPath: nil,
                    teamID: nil,
                    runAtLoad: false,
                    keepAlive: true,
                    isFrozenByMacLimpar: false,
                    isVaultedFromLoginItems: false,
                    runningPID: nil,
                    aliases: ["cron", "crontab", "schedule", trimmed],
                    humanSummary: L.tr("用户定时任务：\(trimmed)", "使用者排程任務：\(trimmed)", "Cron job: \(trimmed)"),
                    hoverFreezeExplanation: L.tr("通过终端 crontab -e 设置的隐藏周期执行命令。", "透過終端機 crontab -e 設定的隱藏週期執行指令。", "Periodic shell command configured in user crontab.")
                ))
            }
        }

        return items.sorted {
            if $0.keepAlive != $1.keepAlive { return $0.keepAlive && !$1.keepAlive }
            return $0.vendorGroupTitle.localizedCaseInsensitiveCompare($1.vendorGroupTitle) == .orderedAscending
        }
    }

    private static func resolveVendorIdentity(
        label: String,
        executablePath: String?,
        teamID: String?,
        installedApps: [InstalledAppBundle]
    ) -> (vendorTitle: String, hostAppPath: String?, aliases: [String]) {
        let combinedProbe = "\(label) \(executablePath ?? "")"
        if let known = HumanKnowledgeBase.matchVendor(identifierOrPath: combinedProbe) {
            let matchingHost = installedApps.first { app in
                known.aliases.contains { app.name.lowercased().contains($0) || app.bundleID.lowercased().contains($0) }
            }
            return (known.app, matchingHost?.appURL.path, known.aliases + [label])
        }

        if let exe = executablePath,
           let host = installedApps.first(where: { exe.hasPrefix($0.appURL.path + "/") }) {
            return (host.name, host.appURL.path, [host.name, host.bundleID, label])
        }

        if let t = teamID, !t.isEmpty,
           let host = installedApps.first(where: { $0.teamID == t }) {
            return ("\(host.name) (Team \(t))", host.appURL.path, [host.name, host.bundleID, t, label])
        }

        if let host = installedApps.first(where: { label.lowercased().hasPrefix($0.bundleID.lowercased()) }) {
            return (host.name, host.appURL.path, [host.name, host.bundleID, label])
        }

        return (label, nil, [label])
    }

    private static func queryActiveLaunchctlPIDs() -> [String: Int32] {
        guard let out = SafeSubprocessRunner.run(executable: "/bin/launchctl", arguments: ["list"], timeoutSeconds: 3.0) else {
            return [:]
        }
        var map: [String: Int32] = [:]
        for line in out.components(separatedBy: .newlines).dropFirst() {
            let cols = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            if cols.count >= 3, let pid = Int32(cols[0]), pid > 0 {
                let label = String(cols[2])
                map[label] = pid
            }
        }
        return map
    }

    private struct SystemExtensionBundleMeta {
        let bundleID: String?
        let vendorTitle: String?
    }

    private static func inspectSystemExtensionBundle(forExecutable commPath: String, installedApps: [InstalledAppBundle]) -> SystemExtensionBundleMeta {
        guard commPath.hasPrefix("/Library/SystemExtensions/"),
              let range = commPath.range(of: ".systemextension/") else {
            return SystemExtensionBundleMeta(bundleID: nil, vendorTitle: nil)
        }
        let extBundlePath = String(commPath[..<range.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let infoPlistPath = "/\(extBundlePath)/Contents/Info.plist"
        let dict = NSDictionary(contentsOfFile: infoPlistPath)
        let bid = (dict?["CFBundleIdentifier"] as? String) ?? URL(fileURLWithPath: extBundlePath).deletingPathExtension().lastPathComponent
        let displayName = (dict?["CFBundleDisplayName"] as? String) ?? (dict?["CFBundleName"] as? String)

        let lowerBID = bid.lowercased()
        let matchedHost = installedApps.first {
            let appBID = $0.bundleID.lowercased()
            if lowerBID.hasPrefix(appBID + ".") || appBID == lowerBID { return true }
            let p1 = appBID.split(separator: ".")
            let p2 = lowerBID.split(separator: ".")
            return p1.count >= 3 && p2.count >= 3 && p1.prefix(3) == p2.prefix(3)
        }

        if let host = matchedHost {
            return SystemExtensionBundleMeta(bundleID: bid, vendorTitle: "\(host.name) — System Extension")
        }
        return SystemExtensionBundleMeta(bundleID: bid, vendorTitle: displayName ?? bid)
    }

    private static func scanNonAppleBackgroundProcesses(
        startupItems: [StartupServiceItem],
        installedApps: [InstalledAppBundle]
    ) -> [RunningBackgroundProcess] {
        guard let out = SafeSubprocessRunner.run(executable: "/bin/ps", arguments: ["-axo", "pid=,ppid=,pcpu=,rss=,comm="], timeoutSeconds: 3.0) else {
            return []
        }

        let foregroundPIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .map { $0.processIdentifier }
        )

        var list: [RunningBackgroundProcess] = []
        for rawLine in out.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let tokens = trimmed.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard tokens.count == 5,
                  let pid = Int32(tokens[0]),
                  let ppid = Int32(tokens[1]),
                  let cpu = Double(tokens[2]),
                  let rssKB = Double(tokens[3]) else { continue }
            if foregroundPIDs.contains(pid) || pid == ProcessInfo.processInfo.processIdentifier { continue }

            let commPath = String(tokens[4])
            if commPath.hasPrefix("/System/") || commPath.hasPrefix("/usr/libexec/") || commPath.hasPrefix("/usr/sbin/") || commPath.hasPrefix("/sbin/") || commPath.hasPrefix("/bin/") {
                continue
            }
            let baseName = URL(fileURLWithPath: commPath).lastPathComponent
            if baseName.hasPrefix("com.apple.") { continue }

            let isSysExt = commPath.hasPrefix("/Library/SystemExtensions/")
            let sysExtMeta = isSysExt ? inspectSystemExtensionBundle(forExecutable: commPath, installedApps: installedApps) : SystemExtensionBundleMeta(bundleID: nil, vendorTitle: nil)

            let linked = startupItems.first { item in
                item.runningPID == pid || (item.executablePath != nil && item.executablePath == commPath)
            }
            let vendorMatch = HumanKnowledgeBase.matchVendor(identifierOrPath: "\(commPath) \(sysExtMeta.bundleID ?? "")")
            let groupTitle = sysExtMeta.vendorTitle ?? linked?.vendorGroupTitle ?? vendorMatch?.app ?? baseName

            list.append(RunningBackgroundProcess(
                pid: pid,
                ppid: ppid,
                name: baseName,
                executablePath: commPath,
                vendorGroupTitle: groupTitle,
                cpuPercent: cpu,
                memoryMB: rssKB / 1024.0,
                linkedLaunchdLabel: linked?.label,
                hasKeepAliveLock: isSysExt || (linked?.keepAlive ?? false),
                isSystemExtension: isSysExt,
                systemExtensionBundleID: sysExtMeta.bundleID,
                aliases: (linked?.aliases ?? []) + (vendorMatch?.aliases ?? []) + [sysExtMeta.bundleID ?? ""].filter { !$0.isEmpty }
            ))
        }

        return list.sorted { ($0.memoryMB + $0.cpuPercent * 10) > ($1.memoryMB + $1.cpuPercent * 10) }
    }

    private func buildVaultDestinationPath(forOriginalPath origPath: String) -> String {
        let base = URL(fileURLWithPath: origPath).lastPathComponent
        var hash: UInt64 = 1469598103934665603
        for b in origPath.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        let hex = String(hash, radix: 16)
        return vaultDirURL.appendingPathComponent("\(hex)_\(base)").path
    }

    // MARK: - Deep Vault Freeze (Auto-Removes from System Settings -> Login Items!) & Wake Restore
    @MainActor
    public func setFrozenState(_ freeze: Bool, for items: [StartupServiceItem], skipRefresh: Bool = false) async -> Bool {
        let uid = getuid()
        let gid = getgid()
        try? FileManager.default.createDirectory(at: vaultDirURL, withIntermediateDirectories: true)

        var userCmds: [String] = []
        var rootCmds: [String] = []
        var pendingVaultInserts: [FrozenStartupVaultRecord] = []
        var pendingVaultRemovals: [String] = []

        for item in items {
            let origPath = item.originalPlistPath
            let qOrig = SafeTrashEngine.shared.shellQuote(origPath)
            let qLabel = SafeTrashEngine.shared.shellQuote(item.label)
            let vaultDest = vaultRecords[origPath]?.vaultedPlistPath ?? buildVaultDestinationPath(forOriginalPath: origPath)
            let qVault = SafeTrashEngine.shared.shellQuote(vaultDest)

            var st = stat()
            let statOK = lstat(origPath, &st) == 0
            let defaultUID: UInt32 = (item.channel == .userLaunchAgent) ? uid : 0
            let defaultGID: UInt32 = (item.channel == .userLaunchAgent) ? gid : 0
            let savedRec = vaultRecords[origPath]
            let oUID = savedRec?.originalUID ?? (statOK ? st.st_uid : defaultUID)
            let oGID = savedRec?.originalGID ?? (statOK ? st.st_gid : defaultGID)
            let oMode = savedRec?.originalMode ?? (statOK ? UInt16(st.st_mode & 0o7777) : 0o644)

            switch item.channel {
            case .userLaunchAgent:
                if freeze {
                    userCmds.append("launchctl bootout gui/\(uid) \(qOrig) >/dev/null 2>&1 || launchctl bootout gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl unload -w \(qOrig) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl disable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    if let pid = item.runningPID, pid > 0 {
                        userCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                    }
                    if !origPath.contains(".app/Contents/") {
                        userCmds.append("if [ -e \(qOrig) ]; then chflags nouchg \(qOrig) >/dev/null 2>&1 || true ; mv -f \(qOrig) \(qVault) ; fi")
                        pendingVaultInserts.append(FrozenStartupVaultRecord(
                            label: item.label, channel: item.channel, originalPath: origPath,
                            vaultedPlistPath: vaultDest, originalUID: oUID, originalGID: oGID, originalMode: oMode
                        ))
                    }
                } else {
                    if FileManager.default.fileExists(atPath: vaultDest) {
                        let parentDir = SafeTrashEngine.shared.shellQuote(URL(fileURLWithPath: origPath).deletingLastPathComponent().path)
                        userCmds.append("mkdir -p \(parentDir) && mv -f \(qVault) \(qOrig) && chmod \(String(oMode, radix: 8)) \(qOrig)")
                        pendingVaultRemovals.append(origPath)
                    }
                    userCmds.append("launchctl enable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl bootstrap gui/\(uid) \(qOrig) >/dev/null 2>&1 || launchctl load -w \(qOrig) >/dev/null 2>&1 || true")
                }

            case .systemLaunchAgent:
                if freeze {
                    rootCmds.append("launchctl bootout gui/\(uid) \(qOrig) >/dev/null 2>&1 || launchctl bootout gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl unload -w \(qOrig) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl disable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    if let pid = item.runningPID, pid > 0 {
                        rootCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                    }
                    if !origPath.contains(".app/Contents/") {
                        rootCmds.append("if [ -e \(qOrig) ]; then chflags nouchg,noschg \(qOrig) >/dev/null 2>&1 || true ; mv -f \(qOrig) \(qVault) && chown \(uid):\(gid) \(qVault) ; fi")
                        pendingVaultInserts.append(FrozenStartupVaultRecord(
                            label: item.label, channel: item.channel, originalPath: origPath,
                            vaultedPlistPath: vaultDest, originalUID: oUID, originalGID: oGID, originalMode: oMode
                        ))
                    }
                } else {
                    if FileManager.default.fileExists(atPath: vaultDest) {
                        let parentDir = SafeTrashEngine.shared.shellQuote(URL(fileURLWithPath: origPath).deletingLastPathComponent().path)
                        rootCmds.append("mkdir -p \(parentDir) && mv -f \(qVault) \(qOrig) && chown \(oUID):\(oGID) \(qOrig) && chmod \(String(oMode, radix: 8)) \(qOrig)")
                        pendingVaultRemovals.append(origPath)
                    }
                    rootCmds.append("launchctl enable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootstrap gui/\(uid) \(qOrig) >/dev/null 2>&1 || true")
                }

            case .systemLaunchDaemon:
                if freeze {
                    rootCmds.append("launchctl bootout system \(qOrig) >/dev/null 2>&1 || launchctl bootout system/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl unload -w \(qOrig) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl disable system/\(qLabel) >/dev/null 2>&1 || true")
                    if let pid = item.runningPID, pid > 0 {
                        rootCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                    }
                    if !origPath.contains(".app/Contents/") {
                        rootCmds.append("if [ -e \(qOrig) ]; then chflags nouchg,noschg \(qOrig) >/dev/null 2>&1 || true ; mv -f \(qOrig) \(qVault) && chown \(uid):\(gid) \(qVault) ; fi")
                        pendingVaultInserts.append(FrozenStartupVaultRecord(
                            label: item.label, channel: item.channel, originalPath: origPath,
                            vaultedPlistPath: vaultDest, originalUID: oUID, originalGID: oGID, originalMode: oMode
                        ))
                    }
                } else {
                    if FileManager.default.fileExists(atPath: vaultDest) {
                        let parentDir = SafeTrashEngine.shared.shellQuote(URL(fileURLWithPath: origPath).deletingLastPathComponent().path)
                        rootCmds.append("mkdir -p \(parentDir) && mv -f \(qVault) \(qOrig) && chown \(oUID):\(oGID) \(qOrig) && chmod \(String(oMode, radix: 8)) \(qOrig)")
                        pendingVaultRemovals.append(origPath)
                    }
                    rootCmds.append("launchctl enable system/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootstrap system \(qOrig) >/dev/null 2>&1 || launchctl load -w \(qOrig) >/dev/null 2>&1 || true")
                }

            case .embeddedLaunchAgent:
                if freeze {
                    userCmds.append("launchctl disable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl bootout gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    if let pid = item.runningPID, pid > 0 {
                        userCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                    }
                } else {
                    userCmds.append("launchctl enable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl bootstrap gui/\(uid) \(qOrig) >/dev/null 2>&1 || true")
                }

            case .embeddedLaunchDaemon:
                if freeze {
                    rootCmds.append("launchctl disable system/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootout system/\(qLabel) >/dev/null 2>&1 || true")
                    if let pid = item.runningPID, pid > 0 {
                        rootCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                    }
                } else {
                    rootCmds.append("launchctl enable system/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootstrap system \(qOrig) >/dev/null 2>&1 || true")
                }

            case .embeddedLoginItem:
                if freeze {
                    userCmds.append("launchctl disable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl bootout gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    if let pid = item.runningPID, pid > 0 {
                        userCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                    }
                } else {
                    userCmds.append("launchctl enable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                }

            case .userCrontab:
                break
            }
        }

        if !userCmds.isEmpty {
            let joinedUser = userCmds.joined(separator: "\n")
            _ = try? await ConcurrencyLimiter.shared.runUtility {
                SafeSubprocessRunner.run(executable: "/bin/sh", arguments: ["-c", joinedUser], timeoutSeconds: 6.0)
            }
        }

        var adminOK = true
        if !rootCmds.isEmpty {
            adminOK = await SafeTrashEngine.runAdminShellCommandOnce(rootCmds.joined(separator: "\n"))
        }

        if adminOK {
            for rec in pendingVaultInserts where FileManager.default.fileExists(atPath: rec.vaultedPlistPath) {
                vaultRecords[rec.originalPath] = rec
            }
            for orig in pendingVaultRemovals where !FileManager.default.fileExists(atPath: vaultRecords[orig]?.vaultedPlistPath ?? "/nonexistent") {
                vaultRecords.removeValue(forKey: orig)
            }
            for item in items {
                if freeze { frozenLabels.insert(item.label) } else { frozenLabels.remove(item.label) }
            }
            saveFrozenLedgerAndVault()
            if !skipRefresh {
                try? await Task.sleep(nanoseconds: 280_000_000)
                await refreshAll(waitIfBusy: true)
            }
        }
        return adminOK
    }

    @MainActor
    public func stopAndFreezeAuditEntry(_ auditEntry: ProtectionAuditEntry) async -> String {
        let L = LocalizationManager.shared
        busyActionIDs.insert(auditEntry.id)
        defer { busyActionIDs.remove(auditEntry.id) }

        let labelSet = Set(auditEntry.linkedStartupLabels)
        let targets = startupItems.filter { labelSet.contains($0.label) }
        var ok = true
        if !targets.isEmpty {
            ok = await setFrozenState(true, for: targets, skipRefresh: true)
        }

        var needAdminPIDs: [Int32] = []
        for pid in auditEntry.nonSysExtBackgroundPIDs where pid > 0 {
            if Darwin.kill(pid, SIGTERM) != 0 && errno == EPERM {
                needAdminPIDs.append(pid)
            }
        }

        try? await Task.sleep(nanoseconds: 250_000_000)

        for pid in auditEntry.nonSysExtBackgroundPIDs where pid > 0 {
            if Darwin.kill(pid, 0) == 0 {
                _ = Darwin.kill(pid, SIGKILL)
            } else if errno == EPERM && !needAdminPIDs.contains(pid) {
                needAdminPIDs.append(pid)
            }
        }

        if !needAdminPIDs.isEmpty {
            let pidArgs = needAdminPIDs.map(String.init).joined(separator: " ")
            let killScript = "kill -TERM \(pidArgs) >/dev/null 2>&1 || true ; sleep 0.25 ; kill -KILL \(pidArgs) >/dev/null 2>&1 || true"
            ok = await SafeTrashEngine.runAdminShellCommandOnce(killScript) && ok
        }

        try? await Task.sleep(nanoseconds: 300_000_000)
        await refreshAll(waitIfBusy: true)

        if !ok {
            return L.tr("⚠️ 未完成管理员授权，部分系统级守护服务未能休眠。",
                        "⚠️ 未完成管理員授權，部分系統級守護服務未能休眠。",
                        "⚠️ Authorization cancelled; some system daemons remain active.")
        }

        if auditEntry.isSystemExtension {
            return L.tr(
                "已休眠其守护服务并从系统登录项移入保险箱；该软件另有 SIP 保护的系统延伸核心，不想用时点【延伸开关 ↗】关闭，或点【全套清理】整套卸载！",
                "已休眠其守護服務並從系統登入項移入保險箱；該軟體另有 SIP 保護的系統延伸核心，不想用時點【延伸開關 ↗】關閉，或點【全套清理】整套移除！",
                "Vaulted controllable daemons; toggle OFF its SIP System Extension via 'Extensions ↗', or click 'Full Purge' to uninstall completely."
            )
        }

        return L.tr(
            "✅ 已停止 \(auditEntry.displayTitle) 并将其启动项移入休眠保险箱（系统设置“登录项”已同步关闭）！",
            "✅ 已停止 \(auditEntry.displayTitle) 並將其啟動項移入休眠保險箱（系統設定「登入項目」已同步關閉）！",
            "✅ Stopped \(auditEntry.displayTitle) & vaulted startup plists (macOS Login Items automatically cleared)!"
        )
    }

    @MainActor
    public func resetTCCPermissions(for auditEntry: ProtectionAuditEntry) async -> String {
        let L = LocalizationManager.shared
        busyActionIDs.insert(auditEntry.id)
        defer { busyActionIDs.remove(auditEntry.id) }

        if !auditEntry.hasTCCDatabaseGrants && auditEntry.isSystemExtension {
            SMAppService.openSystemSettingsLoginItems()
            return L.tr(
                "🧩 该项为 macOS 系统延伸核心，已为您打开【登录项与延伸功能】，关闭对应开关即可彻底停用！",
                "🧩 該項為 macOS 系統延伸核心，已為您打開【登入項目與延伸功能】，關閉對應開關即可徹底停用！",
                "🧩 System Extensions are managed in Login Items & Extensions (opened for you) — toggle OFF there!"
            )
        }

        let outcome = await GhostTCCPurgeEngine.purgeOrMaterializeGhosts(entries: [auditEntry])
        await refreshAll(waitIfBusy: true)

        if let unresolved = outcome.unresolvedContext {
            presentGhostGuideModalWithLiveWatcher(unresolved)
            return L.tr(
                "🎯 已生成置顶显形替身！按弹窗打开对应子页面，选中第 1 行替身点「−」减号即可从底层 TCC.db 彻底物理抹除（删完替身自动自毁）！",
                "🎯 已生成置頂顯形替身！按彈窗打開對應子頁面，選中第 1 行替身點「−」減號即可從底層 TCC.db 徹底物理抹除（刪完替身自動自毀）！",
                "🎯 Materialized top-row stub! Click '−' in System Settings to physically delete from TCC.db (stub auto-destructs)!"
            )
        } else {
            return L.tr(
                "✅ 已从系统底层 TCC.db 彻底物理抹除「\(auditEntry.displayTitle)」的权限记录（0 残留）！",
                "✅ 已從系統底層 TCC.db 徹底物理抹除「\(auditEntry.displayTitle)」的權限紀錄（0 殘留）！",
                "✅ Physically deleted TCC.db permission records for \(auditEntry.displayTitle) (0 leftover rows)!"
            )
        }
    }

    /// 1-Click Batch Physical Ghost Record Wiper ("一键物理真删卸载残留记录 · 零假隐藏")
    @MainActor
    public func purgeAllOrphanedGhosts() async -> String {
        let L = LocalizationManager.shared
        let ghosts = protectionAuditEntries.filter { $0.riskKind == .orphanedGhostGrant }
        guard !ghosts.isEmpty, !isBatchPurgingGhosts else {
            return L.tr("当前没有待清理的卸载残留记录。", "目前沒有待清理的卸載殘留紀錄。", "No ghost records to purge.")
        }

        isBatchPurgingGhosts = true
        defer { isBatchPurgingGhosts = false }

        let outcome = await GhostTCCPurgeEngine.purgeOrMaterializeGhosts(entries: ghosts)
        await refreshAll(waitIfBusy: true)

        if let unresolved = outcome.unresolvedContext {
            presentGhostGuideModalWithLiveWatcher(unresolved)
            return L.tr(
                "已静默物理抹除 \(outcome.clearedCount) 项；剩余 \(unresolved.entries.count) 项已为您生成置顶显形替身，在设置点「−」减号即可 100% 物理真删！",
                "已靜默物理抹除 \(outcome.clearedCount) 項；剩餘 \(unresolved.entries.count) 項已為您生成置頂顯形替身，在設定點「−」減號即可 100% 物理真刪！",
                "Physically wiped \(outcome.clearedCount); materialized top-row stubs for \(unresolved.entries.count) remaining item(s)!"
            )
        } else {
            return L.tr(
                "🎉 已从系统底层 TCC.db 100% 物理抹除全部 \(outcome.clearedCount) 项卸载残留（与未安装前完全一致）！",
                "🎉 已從系統底層 TCC.db 100% 物理抹除全部 \(outcome.clearedCount) 項卸載殘留（與未安裝前完全一致）！",
                "🎉 100% physically deleted all \(outcome.clearedCount) ghost records from TCC.db!"
            )
        }
    }

    @MainActor
    public func unlockRogueImmutableLocks(for auditEntry: ProtectionAuditEntry) async -> Bool {
        busyActionIDs.insert(auditEntry.id)
        defer { busyActionIDs.remove(auditEntry.id) }

        let paths = auditEntry.lockedImmutablePaths.filter { !SafeTrashEngine.shared.isProtectedSystemPath($0) }
        guard !paths.isEmpty else { return false }

        var needsAdmin = false
        let userMask = UInt32(UF_IMMUTABLE | UF_APPEND)
        let sysMask  = UInt32(SF_IMMUTABLE | SF_APPEND)

        for p in paths {
            var st = stat()
            if lstat(p, &st) == 0 {
                if (st.st_flags & sysMask) != 0 || p.hasPrefix("/Library/") || st.st_uid != getuid() {
                    needsAdmin = true
                } else if chflags(p, st.st_flags & ~userMask) != 0 {
                    needsAdmin = true
                }
            }
        }

        var ok = true
        if needsAdmin {
            let cmds = paths.map { "chflags -R nouchg,noschg,nouappnd,nosappnd \(SafeTrashEngine.shared.shellQuote($0))" }
            ok = await SafeTrashEngine.runAdminShellCommandOnce(cmds.joined(separator: "\n"))
        }
        await refreshAll(waitIfBusy: true)
        return ok
    }

    @MainActor
    public func terminateBackgroundProcess(_ procItem: RunningBackgroundProcess) async {
        if procItem.isSystemExtension {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        if let label = procItem.linkedLaunchdLabel,
           let matched = startupItems.first(where: { $0.label == label }) {
            _ = await setFrozenState(true, for: [matched])
            return
        }
        if Darwin.kill(procItem.pid, SIGTERM) != 0 {
            _ = await SafeTrashEngine.runAdminShellCommandOnce("kill -TERM \(procItem.pid) >/dev/null 2>&1 || true ; sleep 0.2 ; kill -KILL \(procItem.pid) >/dev/null 2>&1 || true")
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        await refreshAll(waitIfBusy: true)
    }
}
