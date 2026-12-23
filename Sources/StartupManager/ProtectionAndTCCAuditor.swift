import Foundation
import Darwin
import SQLite3
import MacLimparCore
import DeepUninstaller

public enum ProtectionRiskKind: String, Codable, Hashable {
    case overrideWithAutostart = "override_autostart"
    case selfLockedLaunchd = "self_locked_launchd"
    case orphanedGhostGrant = "orphaned_ghost_tcc"
    case authorizedManualApp = "authorized_manual"

    public var severityRank: Int {
        switch self {
        case .overrideWithAutostart: return 0
        case .selfLockedLaunchd: return 1
        case .orphanedGhostGrant: return 2
        case .authorizedManualApp: return 3
        }
    }
}

public struct ProtectionAuditEntry: Identifiable, Hashable, Codable {
    public let id: String
    public let clientIdentifier: String
    public let isBundleIDClient: Bool
    public let displayTitle: String
    public let hostAppPath: String?
    public let riskKind: ProtectionRiskKind
    public let hasProtectionOverride: Bool
    public let isSystemExtension: Bool
    public let grantedServices: [String]
    public let rawServiceKeys: [String]
    public let linkedStartupLabels: [String]
    public let linkedPlistPaths: [String]
    public let activeBackgroundPIDs: [Int32]
    public let nonSysExtBackgroundPIDs: [Int32]
    public let hasActiveAutostartOrKeepAlive: Bool
    public let lockedImmutablePaths: [String]
    public let humanExplanation: String
    public let hoverActionAdvice: String
    public let aliases: [String]

    public init(
        id: String,
        clientIdentifier: String,
        isBundleIDClient: Bool,
        displayTitle: String,
        hostAppPath: String?,
        riskKind: ProtectionRiskKind,
        hasProtectionOverride: Bool,
        isSystemExtension: Bool = false,
        grantedServices: [String],
        rawServiceKeys: [String],
        linkedStartupLabels: [String],
        linkedPlistPaths: [String] = [],
        activeBackgroundPIDs: [Int32] = [],
        nonSysExtBackgroundPIDs: [Int32] = [],
        hasActiveAutostartOrKeepAlive: Bool,
        lockedImmutablePaths: [String],
        humanExplanation: String,
        hoverActionAdvice: String,
        aliases: [String]
    ) {
        self.id = id
        self.clientIdentifier = clientIdentifier
        self.isBundleIDClient = isBundleIDClient
        self.displayTitle = displayTitle
        self.hostAppPath = hostAppPath
        self.riskKind = riskKind
        self.hasProtectionOverride = hasProtectionOverride
        self.isSystemExtension = isSystemExtension
        self.grantedServices = grantedServices
        self.rawServiceKeys = rawServiceKeys
        self.linkedStartupLabels = linkedStartupLabels
        self.linkedPlistPaths = linkedPlistPaths
        self.activeBackgroundPIDs = activeBackgroundPIDs
        self.nonSysExtBackgroundPIDs = nonSysExtBackgroundPIDs
        self.hasActiveAutostartOrKeepAlive = hasActiveAutostartOrKeepAlive
        self.lockedImmutablePaths = lockedImmutablePaths
        self.humanExplanation = humanExplanation
        self.hoverActionAdvice = hoverActionAdvice
        self.aliases = aliases
    }

    public var isActionableRisk: Bool {
        switch riskKind {
        case .overrideWithAutostart, .selfLockedLaunchd, .orphanedGhostGrant:
            return true
        case .authorizedManualApp:
            return hasProtectionOverride || !activeBackgroundPIDs.isEmpty
        }
    }

    /// True when MacLimpar can directly halt Launchd services or kill non-SIP helper processes via `停止並休眠`.
    public var hasDirectFreezableTargets: Bool {
        !linkedStartupLabels.isEmpty || !nonSysExtBackgroundPIDs.isEmpty
    }

    /// True when this entry has actual TCC.db rows (excluding `SystemExtension` pseudo-key).
    public var hasTCCDatabaseGrants: Bool {
        rawServiceKeys.contains { $0 != "SystemExtension" && $0 != "RogueImmutableFlag" }
    }

    public var trashableConfigPaths: [String] {
        var combined = Set<String>()
        for p in linkedPlistPaths where !SafeTrashEngine.shared.isProtectedSystemPath(p) && !p.contains(".app/Contents/") {
            combined.insert(p)
        }
        for p in lockedImmutablePaths where !SafeTrashEngine.shared.isProtectedSystemPath(p) && !p.contains(".app/Contents/") {
            combined.insert(p)
        }
        return Array(combined).sorted()
    }

    public func matchesSearch(_ rawQuery: String) -> Bool {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if displayTitle.lowercased().contains(q) || clientIdentifier.lowercased().contains(q) { return true }
        if humanExplanation.lowercased().contains(q) { return true }
        if grantedServices.contains(where: { $0.lowercased().contains(q) }) { return true }
        if rawServiceKeys.contains(where: { $0.lowercased().contains(q) }) { return true }
        if linkedStartupLabels.contains(where: { $0.lowercased().contains(q) }) { return true }
        return aliases.contains { $0.lowercased().contains(q) }
    }
}

public struct ProtectionAuditResult {
    public let entries: [ProtectionAuditEntry]
    public let tccDatabaseReadable: Bool

    public init(entries: [ProtectionAuditEntry], tccDatabaseReadable: Bool) {
        self.entries = entries
        self.tccDatabaseReadable = tccDatabaseReadable
    }
}

/// Read-Only Auditor for macOS 27.3 `System & App Protection Override`, High-Privilege TCC Grants,
/// Active System Extensions (e.g. OBS Camera Extension & Little Snitch Network Filter), App-Embedded `SMAppService` Daemons,
/// Orphaned Ghost TCC Records, and Rogue `chflags` Self-Locks.
public enum ProtectionAndTCCAuditor {
    private struct RawTCCGrant {
        let service: String
        let client: String
        let clientType: Int
        let authValue: Int
        let scopeLabel: String
    }

    private struct TCCReadBatch {
        let grants: [RawTCCGrant]
        let openedOK: Bool
    }

    private struct ClassifiedServiceMeta {
        let humanBadge: String
        let isProtectionOverride: Bool
    }

    private struct ClientServiceAccumulator {
        var isBundleID: Bool
        var rawServices: Set<String>
        var labels: [String]
        var hasOverride: Bool
        var hasAllowedGrant: Bool
    }

    /// Live physical SQLite check against BOTH System and User `TCC.db` (including `auth_value == 0` disabled rows!).
    /// Returns `[rawServiceKey: maxAuthValue]`:
    /// - Empty dictionary = **0 rows exist in `TCC.db` (100% physically deleted, identical to never having installed the app!)**.
    /// - Value `0` = Switch was turned OFF in System Settings, but the SQLite row still exists (user needs to click `−` minus button to physically delete).
    /// - Value `2` or `3` = Still granted in `TCC.db`.
    public static func queryLiveTCCAuthValues(client: String, rawServiceKeys: [String]) -> [String: Int] {
        let targetKeys = Set(rawServiceKeys.filter { $0 != "SystemExtension" && $0 != "RogueImmutableFlag" })
        guard !targetKeys.isEmpty else { return [:] }

        let home = NSHomeDirectory()
        let sysRows = readTCCDatabaseReadOnly(
            path: "/Library/Application Support/com.apple.TCC/TCC.db",
            scopeLabel: "System",
            includeDeniedRows: true
        ).grants
        let usrRows = readTCCDatabaseReadOnly(
            path: "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
            scopeLabel: "User",
            includeDeniedRows: true
        ).grants

        var found: [String: Int] = [:]
        for row in (sysRows + usrRows) where row.client == client && targetKeys.contains(row.service) {
            if let prev = found[row.service] {
                found[row.service] = max(prev, row.authValue)
            } else {
                found[row.service] = row.authValue
            }
        }
        return found
    }

    public static func auditAll(
        installedApps: [InstalledAppBundle],
        startupItems: [StartupServiceItem],
        backgroundProcesses: [RunningBackgroundProcess],
        userTombstonePaths: Set<String>
    ) -> ProtectionAuditResult {
        let L = LocalizationManager.shared
        let home = NSHomeDirectory()

        let sysTCC = readTCCDatabaseReadOnly(
            path: "/Library/Application Support/com.apple.TCC/TCC.db",
            scopeLabel: "System",
            includeDeniedRows: true
        )
        let usrTCC = readTCCDatabaseReadOnly(
            path: "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
            scopeLabel: "User",
            includeDeniedRows: true
        )
        let tccReadable = sysTCC.openedOK || usrTCC.openedOK

        var clientServices: [String: ClientServiceAccumulator] = [:]

        for grant in (sysTCC.grants + usrTCC.grants) {
            if isIgnoredSystemOrSelfClient(grant.client) { continue }
            guard let classified = classifyHighPrivilegeService(grant.service, L: L) else { continue }

            var cur = clientServices[grant.client] ?? ClientServiceAccumulator(
                isBundleID: grant.clientType == 0,
                rawServices: Set<String>(),
                labels: [],
                hasOverride: false,
                hasAllowedGrant: false
            )
            if grant.authValue >= 2 {
                cur.hasAllowedGrant = true
            }
            if !cur.rawServices.contains(grant.service) {
                cur.rawServices.insert(grant.service)
                cur.labels.append(classified.humanBadge)
            }
            if classified.isProtectionOverride && grant.authValue >= 2 {
                cur.hasOverride = true
            }
            clientServices[grant.client] = cur
        }

        let sysExtBadge = L.tr("🧩 系统延伸核心 (SIP 托管)", "🧩 系統延伸核心 (SIP 託管)", "🧩 System Extension (SIP)")

        // 1. Active System Extensions via `systemextensionsctl list`
        if let sysextOut = SafeSubprocessRunner.run(executable: "/usr/bin/systemextensionsctl", arguments: ["list"], timeoutSeconds: 3.0) {
            for line in sysextOut.components(separatedBy: .newlines) {
                let lower = line.lowercased()
                guard lower.contains("activated") && lower.contains("enabled") else { continue }
                let cols = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                if let bid = cols.first(where: { $0.contains(".") && !$0.hasPrefix("(") && !$0.hasPrefix("com.apple.") }) {
                    if isIgnoredSystemOrSelfClient(bid) { continue }
                    var cur = clientServices[bid] ?? ClientServiceAccumulator(
                        isBundleID: true,
                        rawServices: Set<String>(),
                        labels: [],
                        hasOverride: true,
                        hasAllowedGrant: true
                    )
                    cur.hasAllowedGrant = true
                    if !cur.rawServices.contains("SystemExtension") {
                        cur.rawServices.insert("SystemExtension")
                        cur.labels.insert(sysExtBadge, at: 0)
                    }
                    cur.hasOverride = true
                    clientServices[bid] = cur
                }
            }
        }

        // 2. Correlate live `/Library/SystemExtensions/...` processes from `ps` (catches Camera Extensions like OBS!)
        for proc in backgroundProcesses where proc.isSystemExtension {
            let key = proc.systemExtensionBundleID ?? proc.name
            if isIgnoredSystemOrSelfClient(key) { continue }
            var cur = clientServices[key] ?? ClientServiceAccumulator(
                isBundleID: key.contains("."),
                rawServices: Set<String>(),
                labels: [],
                hasOverride: true,
                hasAllowedGrant: true
            )
            cur.hasAllowedGrant = true
            if !cur.rawServices.contains("SystemExtension") {
                cur.rawServices.insert("SystemExtension")
                cur.labels.insert(sysExtBadge, at: 0)
            }
            cur.hasOverride = true
            clientServices[key] = cur
        }

        // 3. Rogue `chflags uchg / schg` immutable locks
        var immutableByClient: [String: Set<String>] = [:]
        let immutableMask = UInt32(UF_IMMUTABLE | SF_IMMUTABLE)
        for item in startupItems where item.channel != .userCrontab {
            var lockedForThisItem: [String] = []
            for candidatePath in [item.plistOrSourcePath, item.executablePath].compactMap({ $0 }) {
                if userTombstonePaths.contains(candidatePath) || AntiResurrectionStore.isMacLimparTombstoneFile(path: candidatePath) {
                    continue
                }
                var st = stat()
                if lstat(candidatePath, &st) == 0 && (st.st_flags & immutableMask) != 0 {
                    lockedForThisItem.append(candidatePath)
                }
            }
            if !lockedForThisItem.isEmpty {
                let key = matchClientKeyForStartup(item: item, existingKeys: Set(clientServices.keys), installedApps: installedApps)
                var set = immutableByClient[key] ?? Set<String>()
                for p in lockedForThisItem { set.insert(p) }
                immutableByClient[key] = set
                if clientServices[key] == nil {
                    clientServices[key] = ClientServiceAccumulator(
                        isBundleID: !key.hasPrefix("/"),
                        rawServices: Set(["RogueImmutableFlag"]),
                        labels: [L.tr("chflags 防删自保锁", "chflags 防刪自保鎖", "Immutable Self-Lock (uchg/schg)")],
                        hasOverride: false,
                        hasAllowedGrant: true
                    )
                }
            }
        }

        var results: [ProtectionAuditEntry] = []

        for (client, info) in clientServices {
            let lowerClient = client.lowercased()
            let vendorHint = HumanKnowledgeBase.matchVendor(identifierOrPath: client)

            let matchedApp: InstalledAppBundle? = {
                if info.isBundleID {
                    let candidates = installedApps.filter {
                        let bid = $0.bundleID.lowercased()
                        return bid == lowerClient || lowerClient.hasPrefix(bid + ".") || bid.hasPrefix(lowerClient + ".")
                    }
                    return candidates.max(by: { $0.bundleID.count < $1.bundleID.count })
                        ?? installedApps.first {
                            let bidParts = $0.bundleID.lowercased().split(separator: ".")
                            let cliParts = lowerClient.split(separator: ".")
                            return bidParts.count >= 3 && cliParts.count >= 3 && bidParts.prefix(3) == cliParts.prefix(3)
                        }
                } else {
                    return installedApps.first { client.hasPrefix($0.appURL.path + "/") || client == $0.appURL.path }
                }
            }()

            let clientPrefix3: String? = {
                let parts = lowerClient.split(separator: ".")
                guard parts.count >= 3 else { return nil }
                return parts.prefix(3).joined(separator: ".")
            }()

            let linkedStartups: [StartupServiceItem] = startupItems.filter { st in
                let stLabel = st.label.lowercased()
                if stLabel == lowerClient || stLabel.hasPrefix(lowerClient + ".") || lowerClient.hasPrefix(stLabel + ".") {
                    return true
                }
                if let p3 = clientPrefix3, stLabel.hasPrefix(p3 + ".") || stLabel == p3 {
                    return true
                }
                if let app = matchedApp {
                    let appBID = app.bundleID.lowercased()
                    if stLabel.hasPrefix(appBID) { return true }
                    if st.hostAppPath == app.appURL.path { return true }
                    if let t1 = app.teamID, let t2 = st.teamID, !t1.isEmpty, t1 == t2 { return true }
                }
                if let v = vendorHint, st.vendorGroupTitle == v.app {
                    return true
                }
                if !info.isBundleID, let exe = st.executablePath, exe == client {
                    return true
                }
                return false
            }

            let removablePlistPaths: [String] = linkedStartups
                .filter { $0.hasStandaloneTrashablePlist && FileManager.default.fileExists(atPath: $0.plistOrSourcePath) }
                .map { $0.plistOrSourcePath }

            var allPIDSet = Set<Int32>()
            var killablePIDSet = Set<Int32>()
            var hasSysExtProcess = info.rawServices.contains("SystemExtension")

            for st in linkedStartups {
                if let pid = st.runningPID, pid > 0 {
                    allPIDSet.insert(pid)
                    killablePIDSet.insert(pid)
                }
            }

            for proc in backgroundProcesses {
                let procLower = proc.executablePath.lowercased()
                let sysExtBID = proc.systemExtensionBundleID?.lowercased() ?? ""
                let matchesThisEntry: Bool = {
                    if sysExtBID == lowerClient { return true }
                    if let p3 = clientPrefix3, (sysExtBID.hasPrefix(p3 + ".") || procLower.contains(p3)) { return true }
                    if let app = matchedApp, proc.executablePath.hasPrefix(app.appURL.path + "/") { return true }
                    if let v = vendorHint, proc.vendorGroupTitle == v.app { return true }
                    if procLower.contains(lowerClient) { return true }
                    return false
                }()
                if matchesThisEntry {
                    allPIDSet.insert(proc.pid)
                    if proc.isSystemExtension {
                        hasSysExtProcess = true
                    } else {
                        killablePIDSet.insert(proc.pid)
                    }
                }
            }

            let livePIDs = Array(allPIDSet).sorted()
            let nonSysExtPIDs = Array(killablePIDSet).sorted()

            let activeStartups = linkedStartups.filter {
                !$0.isFrozenByMacLimpar && ($0.runAtLoad || $0.keepAlive || $0.runningPID != nil)
            }
            let hasActiveBG = !activeStartups.isEmpty || !livePIDs.isEmpty
            let lockedPaths = Array(immutableByClient[client] ?? []).sorted()

            let existsOnDisk: Bool = {
                if matchedApp != nil || !livePIDs.isEmpty || hasSysExtProcess { return true }
                if !info.isBundleID {
                    // Do NOT treat our own temporary materialized stub binary as a real installed program!
                    if GhostTCCPurgeEngine.isActiveMaterializedStubPath(client) {
                        return false
                    }
                    return FileManager.default.fileExists(atPath: client)
                }
                if linkedStartups.contains(where: {
                    if let exe = $0.executablePath,
                       !GhostTCCPurgeEngine.isActiveMaterializedStubPath(exe),
                       FileManager.default.fileExists(atPath: exe) {
                        return true
                    }
                    return FileManager.default.fileExists(atPath: $0.plistOrSourcePath)
                }) {
                    return true
                }
                return false
            }()

            // If the app IS still installed on disk and ALL its TCC rows are turned OFF/denied (auth_value < 2), skip it;
            // If the app was UNINSTALLED (!existsOnDisk), surface even disabled (auth_value == 0) leftover rows so they can be physically wiped!
            if existsOnDisk && !info.hasAllowedGrant && lockedPaths.isEmpty && !hasSysExtProcess {
                continue
            }

            let displayTitle: String = {
                if let app = matchedApp {
                    if hasSysExtProcess && lowerClient != app.bundleID.lowercased() {
                        return "\(app.name) (\(client))"
                    }
                    return app.name
                }
                if let v = vendorHint {
                    if info.isBundleID {
                        return "\(v.app) (\(client))"
                    }
                    return "\(v.app) (\(URL(fileURLWithPath: client).lastPathComponent))"
                }
                if !info.isBundleID { return URL(fileURLWithPath: client).lastPathComponent }
                return client
            }()

            let risk: ProtectionRiskKind = {
                if !lockedPaths.isEmpty {
                    return .selfLockedLaunchd
                }
                if !existsOnDisk {
                    return .orphanedGhostGrant
                }
                if hasActiveBG && (info.hasOverride || !info.labels.isEmpty) {
                    return .overrideWithAutostart
                }
                return .authorizedManualApp
            }()

            let explanation: String = {
                if hasSysExtProcess {
                    if !linkedStartups.isEmpty || !nonSysExtPIDs.isEmpty {
                        return L.tr(
                            "含 macOS 系统延伸核心（受 SIP 保护，强杀会秒复活）及 \(linkedStartups.count) 个守护服务：点【停止并休眠】可停掉守护服务，再点【延伸开关 ↗】关闭延伸开关即可彻底停驻。",
                            "含 macOS 系統延伸核心（受 SIP 保護，強殺會秒復活）及 \(linkedStartups.count) 個守護服務：點【停止並休眠】可停掉守護服務，再點【延伸開關 ↗】關閉延伸開關即可徹底停駐。",
                            "Includes a SIP-managed System Extension plus \(linkedStartups.count) daemon(s): click Stop & Freeze for daemons, and Extensions ↗ to toggle off the System Extension."
                        )
                    } else {
                        return L.tr(
                            "此为 macOS 系统延伸核心（如 OBS 虚拟摄像头／网络过滤，受 SIP 锁死无独立 plist）；点右侧【延伸开关 ↗】关闭其开关即可永久停止常驻，不影响主软件使用！",
                            "此為 macOS 系統延伸核心（如 OBS 虛擬攝影機／網路過濾，受 SIP 鎖死無獨立 plist）；點右側【延伸開關 ↗】關閉其開關即可永久停止常駐，不影響主軟體使用！",
                            "macOS SIP-managed System Extension (e.g. Virtual Camera / Network Filter); click Extensions ↗ to toggle OFF permanent background residence without deleting the app!"
                        )
                    }
                }

                switch risk {
                case .overrideWithAutostart:
                    if !livePIDs.isEmpty {
                        return L.tr(
                            "持有高阶系统保护/控制权，且当前有 \(livePIDs.count) 个后台进程正在运行；点右侧【停止并休眠】可立即终止运行并禁止自启。",
                            "持有高階系統保護/控制權，且目前有 \(livePIDs.count) 個背景行程正在執行；點右側【停止並休眠】可立即終止執行並禁止自啟。",
                            "Holds elevated privileges with \(livePIDs.count) background process(es) running right now; click Stop & Freeze to halt immediately."
                        )
                    } else {
                        return L.tr(
                            "持有高阶系统保护/控制权并配置了开机自启 (\(activeStartups.count) 项)；点【停止并休眠】可切断自启。",
                            "持有高階系統保護/控制權並配置了開機自啟 (\(activeStartups.count) 項)；點【停止並休眠】可切斷自啟。",
                            "Combines elevated TCC permissions with \(activeStartups.count) autostart daemon(s); click Stop & Freeze to disable."
                        )
                    }
                case .selfLockedLaunchd:
                    return L.tr(
                        "自设 BSD 防删自保锁 (chflags uchg/schg)：\(lockedPaths.first ?? "")",
                        "自設 BSD 防刪自保鎖 (chflags uchg/schg)：\(lockedPaths.first ?? "")",
                        "Placed BSD immutable self-lock (`chflags uchg/schg`) on \(lockedPaths.first ?? "")"
                    )
                case .orphanedGhostGrant:
                    return L.tr(
                        "该旧软件早已卸载（当前无任何后台进程运行，0 内存占用），仅系统 TCC.db 还留着残留记录；点右侧【彻底真删】即可从系统数据库物理抹除。",
                        "該舊軟體早已卸載（目前無任何背景行程執行，0 記憶體佔用），僅系統 TCC.db 還留著殘留紀錄；點右側【徹底真刪】即可從系統資料庫物理抹除。",
                        "Already uninstalled (0 running processes, 0 RAM); stale row lingers in TCC.db — click True Delete to wipe physically."
                    )
                case .authorizedManualApp:
                    return L.tr(
                        "已授权上述权限，当前无后台偷跑进程（不再需要时可点【撤销权限】）。",
                        "已授權上述權限，目前無背景偷跑行程（不再需要時可點【撤銷權限】）。",
                        "Authorized app with zero active background processes."
                    )
                }
            }()

            let advice = hasSysExtProcess
                ? L.tr("macOS 系统延伸功能 (/Library/SystemExtensions) 受内核 SIP 保护，无法打勾直删或用 kill 杀死；点击【延伸开关 ↗】在“登录项与延伸功能”中关掉开关即可彻底停止后台常驻。",
                       "macOS 系統延伸功能 (/Library/SystemExtensions) 受核心 SIP 保護，無法打勾直刪或用 kill 殺死；點擊【延伸開關 ↗】在「登入項目與延伸功能」中關掉開關即可徹底停止背景常駐。",
                       "System Extensions in /Library/SystemExtensions are SIP-protected and auto-respawn if killed; toggle them OFF in System Settings > Login Items & Extensions.")
                : L.tr("【停止并休眠】立即终止后台偷跑进程并禁止开机自启；【彻底真删 / 撤销权限】从系统底层 TCC.db 物理抹除权限记录，恢复至未安装状态。",
                       "【停止並休眠】立即終止背景偷跑行程並禁止開機自啟；【徹底真刪 / 撤銷權限】從系統底層 TCC.db 物理抹除權限紀錄，恢復至未安裝狀態。",
                       "Stop & Freeze halts active daemons/PIDs; True Delete / Revoke physically wipes TCC.db permission rows.")

            let aliases = ([displayTitle, client] + (vendorHint?.aliases ?? []) + ["override", "tcc", "protection", "sysext", "extension", "越权", "越權", "自保", "幽灵", "幽靈"])

            results.append(ProtectionAuditEntry(
                id: client,
                clientIdentifier: client,
                isBundleIDClient: info.isBundleID,
                displayTitle: displayTitle,
                hostAppPath: matchedApp?.appURL.path,
                riskKind: risk,
                hasProtectionOverride: info.hasOverride,
                isSystemExtension: hasSysExtProcess,
                grantedServices: info.labels,
                rawServiceKeys: Array(info.rawServices).sorted(),
                linkedStartupLabels: linkedStartups.map { $0.label },
                linkedPlistPaths: removablePlistPaths,
                activeBackgroundPIDs: livePIDs,
                nonSysExtBackgroundPIDs: nonSysExtPIDs,
                hasActiveAutostartOrKeepAlive: hasActiveBG,
                lockedImmutablePaths: lockedPaths,
                humanExplanation: explanation,
                hoverActionAdvice: advice,
                aliases: aliases
            ))
        }

        let sorted = results.sorted { a, b in
            if a.riskKind.severityRank != b.riskKind.severityRank {
                return a.riskKind.severityRank < b.riskKind.severityRank
            }
            if (!a.activeBackgroundPIDs.isEmpty) != (!b.activeBackgroundPIDs.isEmpty) {
                return !a.activeBackgroundPIDs.isEmpty
            }
            if a.hasProtectionOverride != b.hasProtectionOverride {
                return a.hasProtectionOverride && !b.hasProtectionOverride
            }
            return a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle) == .orderedAscending
        }

        return ProtectionAuditResult(entries: sorted, tccDatabaseReadable: tccReadable)
    }

    private static func readTCCDatabaseReadOnly(path: String, scopeLabel: String, includeDeniedRows: Bool) -> TCCReadBatch {
        let testFD = Darwin.open(path, O_RDONLY)
        guard testFD >= 0 else {
            return TCCReadBatch(grants: [], openedOK: false)
        }
        Darwin.close(testFD)

        var handle: OpaquePointer?
        var stmt: OpaquePointer?
        let query = includeDeniedRows
            ? "SELECT service, client, client_type, auth_value FROM access;"
            : "SELECT service, client, client_type, auth_value FROM access WHERE auth_value IN (2, 3);"

        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
           sqlite3_prepare_v2(handle, query, -1, &stmt, nil) == SQLITE_OK {
            let rows = stepAllGrants(stmt: stmt, scopeLabel: scopeLabel)
            sqlite3_finalize(stmt)
            sqlite3_close(handle)
            return TCCReadBatch(grants: rows, openedOK: true)
        }
        if let st = stmt { sqlite3_finalize(st); stmt = nil }
        if let h = handle { sqlite3_close(h); handle = nil }

        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let immutableURI = "file://\(encodedPath)?immutable=1"
        if sqlite3_open_v2(immutableURI, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
           sqlite3_prepare_v2(handle, query, -1, &stmt, nil) == SQLITE_OK {
            let rows = stepAllGrants(stmt: stmt, scopeLabel: scopeLabel)
            sqlite3_finalize(stmt)
            sqlite3_close(handle)
            return TCCReadBatch(grants: rows, openedOK: true)
        }
        if let st = stmt { sqlite3_finalize(st) }
        if let h = handle { sqlite3_close(h) }
        return TCCReadBatch(grants: [], openedOK: false)
    }

    private static func stepAllGrants(stmt: OpaquePointer?, scopeLabel: String) -> [RawTCCGrant] {
        var list: [RawTCCGrant] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let sC = sqlite3_column_text(stmt, 0),
                  let cC = sqlite3_column_text(stmt, 1) else { continue }
            let service = String(cString: sC)
            let client = String(cString: cC)
            let cType = Int(sqlite3_column_int(stmt, 2))
            let aVal = Int(sqlite3_column_int(stmt, 3))
            list.append(RawTCCGrant(service: service, client: client, clientType: cType, authValue: aVal, scopeLabel: scopeLabel))
        }
        return list
    }

    private static func isIgnoredSystemOrSelfClient(_ client: String) -> Bool {
        let lower = client.lowercased()
        if lower.hasPrefix("com.apple.") || lower == "org.maclimpar.app" { return true }
        if lower.hasPrefix("/system/") || lower.hasPrefix("/usr/libexec/") || lower.hasPrefix("/usr/sbin/") || lower.hasPrefix("/usr/bin/") || lower.hasPrefix("/sbin/") || lower.hasPrefix("/bin/") {
            return true
        }
        return false
    }

    private static func classifyHighPrivilegeService(_ rawService: String, L: LocalizationManager) -> ClassifiedServiceMeta? {
        let lower = rawService.lowercased()

        if lower.contains("override") || lower.contains("protection") || lower.contains("bypass") || lower.contains("devicecontrol") {
            return ClassifiedServiceMeta(humanBadge: L.tr("🚨 系统与应用保护覆写", "🚨 系統與應用保護覆寫", "🚨 Protection Override"), isProtectionOverride: true)
        }
        if lower.contains("endpointsecurity") {
            return ClassifiedServiceMeta(humanBadge: L.tr("🚨 终端安全底层拦截", "🚨 終端安全底層攔截", "🚨 Endpoint Security"), isProtectionOverride: true)
        }
        if lower.contains("sysadminfiles") {
            return ClassifiedServiceMeta(humanBadge: L.tr("🚨 系统管理员配置改写", "🚨 系統管理員設定改寫", "🚨 SysAdmin Override"), isProtectionOverride: true)
        }
        if lower.contains("systempolicyappbundles") || lower.contains("systempolicyappdata") {
            return ClassifiedServiceMeta(humanBadge: L.tr("应用防删/跨应用改写", "應用防刪/跨應用改寫", "App Management"), isProtectionOverride: false)
        }
        if lower.contains("systempolicyallfiles") {
            return ClassifiedServiceMeta(humanBadge: L.tr("完全磁盘访问", "完全磁碟取用", "Full Disk Access"), isProtectionOverride: false)
        }
        if lower.contains("accessibility") {
            return ClassifiedServiceMeta(humanBadge: L.tr("辅助功能全局操控", "輔助使用全域操控", "Accessibility"), isProtectionOverride: false)
        }
        if lower.contains("listenevent") || lower.contains("postevent") {
            return ClassifiedServiceMeta(humanBadge: L.tr("键盘输入监听", "鍵盤輸入監聽", "Input Monitoring"), isProtectionOverride: false)
        }
        if lower.contains("screencapture") {
            return ClassifiedServiceMeta(humanBadge: L.tr("屏幕录制截取", "螢幕錄製擷取", "Screen Recording"), isProtectionOverride: false)
        }
        if lower.contains("developertool") {
            return ClassifiedServiceMeta(humanBadge: L.tr("开发者调试注入", "開發者除錯注入", "Developer Tool"), isProtectionOverride: false)
        }
        return nil
    }

    private static func matchClientKeyForStartup(
        item: StartupServiceItem,
        existingKeys: Set<String>,
        installedApps: [InstalledAppBundle]
    ) -> String {
        if existingKeys.contains(item.label) { return item.label }
        if let hostPath = item.hostAppPath,
           let app = installedApps.first(where: { $0.appURL.path == hostPath }) {
            return app.bundleID
        }
        return item.label
    }
}
