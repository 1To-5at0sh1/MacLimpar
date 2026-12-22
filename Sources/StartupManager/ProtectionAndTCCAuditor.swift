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
    public let grantedServices: [String]
    public let rawServiceKeys: [String]
    public let linkedStartupLabels: [String]
    public let linkedPlistPaths: [String]
    public let activeBackgroundPIDs: [Int32]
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
        grantedServices: [String],
        rawServiceKeys: [String],
        linkedStartupLabels: [String],
        linkedPlistPaths: [String] = [],
        activeBackgroundPIDs: [Int32] = [],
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
        self.grantedServices = grantedServices
        self.rawServiceKeys = rawServiceKeys
        self.linkedStartupLabels = linkedStartupLabels
        self.linkedPlistPaths = linkedPlistPaths
        self.activeBackgroundPIDs = activeBackgroundPIDs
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

    public var trashableConfigPaths: [String] {
        var combined = Set<String>()
        for p in linkedPlistPaths where !SafeTrashEngine.shared.isProtectedSystemPath(p) {
            combined.insert(p)
        }
        for p in lockedImmutablePaths where !SafeTrashEngine.shared.isProtectedSystemPath(p) {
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
/// Active System Extensions, Live Stealth Background Processes, Orphaned Ghost TCC Records, and Rogue `chflags` Self-Locks.
public enum ProtectionAndTCCAuditor {
    private struct RawTCCGrant {
        let service: String
        let client: String
        let clientType: Int
        let scopeLabel: String
    }

    public static func auditAll(
        installedApps: [InstalledAppBundle],
        startupItems: [StartupServiceItem],
        backgroundProcesses: [RunningBackgroundProcess],
        userTombstonePaths: Set<String>
    ) -> ProtectionAuditResult {
        let L = LocalizationManager.shared
        let home = NSHomeDirectory()

        let sysTCC = readTCCDatabaseReadOnly(path: "/Library/Application Support/com.apple.TCC/TCC.db", scopeLabel: "System")
        let usrTCC = readTCCDatabaseReadOnly(path: "\(home)/Library/Application Support/com.apple.TCC/TCC.db", scopeLabel: "User")
        let tccReadable = sysTCC.openedOK || usrTCC.openedOK

        var clientServices: [String: (isBundleID: Bool, rawServices: Set<String>, labels: [String], hasOverride: Bool)] = [:]

        for grant in (sysTCC.grants + usrTCC.grants) {
            if isIgnoredSystemOrSelfClient(grant.client) { continue }
            guard let classified = classifyHighPrivilegeService(grant.service, L: L) else { continue }

            var cur = clientServices[grant.client] ?? (grant.clientType == 0, Set<String>(), [], false)
            if !cur.rawServices.contains(grant.service) {
                cur.rawServices.insert(grant.service)
                cur.labels.append(classified.humanBadge)
            }
            if classified.isProtectionOverride {
                cur.hasOverride = true
            }
            clientServices[grant.client] = cur
        }

        // System Extensions
        if let sysextOut = SafeSubprocessRunner.run(executable: "/usr/bin/systemextensionsctl", arguments: ["list"], timeoutSeconds: 3.0) {
            for line in sysextOut.components(separatedBy: .newlines) {
                let lower = line.lowercased()
                guard lower.contains("activated") && lower.contains("enabled") else { continue }
                let cols = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                if let bid = cols.first(where: { $0.contains(".") && !$0.hasPrefix("(") && !$0.hasPrefix("com.apple.") }) {
                    if isIgnoredSystemOrSelfClient(bid) { continue }
                    var cur = clientServices[bid] ?? (true, Set<String>(), [], true)
                    let badge = L.tr("系统底层扩展 (System Extension)", "系統底層延伸功能 (System Extension)", "Active System Extension")
                    if !cur.rawServices.contains("SystemExtension") {
                        cur.rawServices.insert("SystemExtension")
                        cur.labels.insert(badge, at: 0)
                    }
                    cur.hasOverride = true
                    clientServices[bid] = cur
                }
            }
        }

        // Rogue `chflags uchg / schg` immutable locks
        var immutableByClient: [String: Set<String>] = [:]
        let immutableMask = UInt32(UF_IMMUTABLE | SF_IMMUTABLE)
        for item in startupItems where item.channel != .userCrontab {
            var lockedForThisItem: [String] = []
            for candidatePath in [item.plistOrSourcePath, item.executablePath].compactMap({ $0 }) {
                if userTombstonePaths.contains(candidatePath) { continue }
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
                    clientServices[key] = (!key.hasPrefix("/"), Set(["RogueImmutableFlag"]), [
                        L.tr("chflags 防删自保锁", "chflags 防刪自保鎖", "Immutable Self-Lock (uchg/schg)")
                    ], false)
                }
            }
        }

        var results: [ProtectionAuditEntry] = []

        for (client, info) in clientServices {
            let lowerClient = client.lowercased()
            let vendorHint = HumanKnowledgeBase.matchVendor(identifierOrPath: client)

            let matchedApp: InstalledAppBundle? = {
                if info.isBundleID {
                    return installedApps.first {
                        let bid = $0.bundleID.lowercased()
                        return bid == lowerClient || lowerClient.hasPrefix(bid + ".") || bid.hasPrefix(lowerClient + ".")
                    }
                } else {
                    return installedApps.first { client.hasPrefix($0.appURL.path + "/") || client == $0.appURL.path }
                }
            }()

            let linkedStartups: [StartupServiceItem] = startupItems.filter { st in
                let stLabel = st.label.lowercased()
                if stLabel == lowerClient || stLabel.hasPrefix(lowerClient + ".") || lowerClient.hasPrefix(stLabel + ".") {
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
                .filter { $0.channel != .embeddedLoginItem && $0.channel != .userCrontab && FileManager.default.fileExists(atPath: $0.plistOrSourcePath) }
                .map { $0.plistOrSourcePath }

            // Match live background processes running right now in RAM!
            var runningPIDSet = Set<Int32>()
            for st in linkedStartups {
                if let pid = st.runningPID, pid > 0 { runningPIDSet.insert(pid) }
            }
            for proc in backgroundProcesses {
                if let app = matchedApp, proc.executablePath.hasPrefix(app.appURL.path + "/") {
                    runningPIDSet.insert(proc.pid)
                } else if let v = vendorHint, proc.vendorGroupTitle == v.app {
                    runningPIDSet.insert(proc.pid)
                } else if proc.executablePath.lowercased().contains(lowerClient) {
                    runningPIDSet.insert(proc.pid)
                }
            }
            let livePIDs = Array(runningPIDSet).sorted()

            let activeStartups = linkedStartups.filter {
                !$0.isFrozenByMacLimpar && ($0.runAtLoad || $0.keepAlive || $0.runningPID != nil)
            }
            let hasActiveBG = !activeStartups.isEmpty || !livePIDs.isEmpty
            let lockedPaths = Array(immutableByClient[client] ?? []).sorted()

            let existsOnDisk: Bool = {
                if matchedApp != nil || !livePIDs.isEmpty { return true }
                if !info.isBundleID { return FileManager.default.fileExists(atPath: client) }
                if linkedStartups.contains(where: {
                    if let exe = $0.executablePath, FileManager.default.fileExists(atPath: exe) { return true }
                    return FileManager.default.fileExists(atPath: $0.plistOrSourcePath)
                }) {
                    return true
                }
                return false
            }()

            let displayTitle: String = {
                if let app = matchedApp { return app.name }
                if let v = vendorHint { return v.app }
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
                        "主程序已卸载，但 TCC 权限库仍残留其授权；点【撤销权限】即可清理。",
                        "主程式已移除，但 TCC 權限庫仍殘留其授權；點【撤銷權限】即可清理。",
                        "App is uninstalled, yet its elevated grant lingers in TCC.db; click Revoke to clear."
                    )
                case .authorizedManualApp:
                    return L.tr(
                        "已授权上述权限，当前无后台偷跑进程（不再需要时可点【撤销权限】）。",
                        "已授權上述權限，目前無背景偷跑行程（不再需要時可點【撤銷權限】）。",
                        "Authorized app with zero active background processes."
                    )
                }
            }()

            let advice = L.tr(
                "【停止并休眠】立即终止后台偷跑进程并禁止开机自启；【撤销权限】调用官方 tccutil 撤销特权；左侧打勾可将自启配置文件移入垃圾桶。",
                "【停止並休眠】立即終止背景偷跑行程並禁止開機自啟；【撤銷權限】呼叫官方 tccutil 撤銷特權；左側打勾可將自啟設定檔移入垃圾桶。",
                "Stop & Freeze kills active background PIDs and disables autostart; Revoke resets TCC grants; Checkbox stages startup plists to Trash."
            )

            let aliases = ([displayTitle, client] + (vendorHint?.aliases ?? []) + ["override", "tcc", "protection", "越权", "越權", "自保", "幽灵", "幽靈"])

            results.append(ProtectionAuditEntry(
                id: client,
                clientIdentifier: client,
                isBundleIDClient: info.isBundleID,
                displayTitle: displayTitle,
                hostAppPath: matchedApp?.appURL.path,
                riskKind: risk,
                hasProtectionOverride: info.hasOverride,
                grantedServices: info.labels,
                rawServiceKeys: Array(info.rawServices).sorted(),
                linkedStartupLabels: linkedStartups.map { $0.label },
                linkedPlistPaths: removablePlistPaths,
                activeBackgroundPIDs: livePIDs,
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

    private static func readTCCDatabaseReadOnly(path: String, scopeLabel: String) -> (grants: [RawTCCGrant], openedOK: Bool) {
        let testFD = Darwin.open(path, O_RDONLY)
        guard testFD >= 0 else {
            return ([], false)
        }
        Darwin.close(testFD)

        var handle: OpaquePointer?
        var stmt: OpaquePointer?
        let query = "SELECT service, client, client_type, auth_value FROM access WHERE auth_value IN (2, 3);"

        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
           sqlite3_prepare_v2(handle, query, -1, &stmt, nil) == SQLITE_OK {
            let rows = stepAllGrants(stmt: stmt, scopeLabel: scopeLabel)
            sqlite3_finalize(stmt)
            sqlite3_close(handle)
            return (rows, true)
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
            return (rows, true)
        }
        if let st = stmt { sqlite3_finalize(st) }
        if let h = handle { sqlite3_close(h) }
        return ([], false)
    }

    private static func stepAllGrants(stmt: OpaquePointer?, scopeLabel: String) -> [RawTCCGrant] {
        var list: [RawTCCGrant] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let sC = sqlite3_column_text(stmt, 0),
                  let cC = sqlite3_column_text(stmt, 1) else { continue }
            let service = String(cString: sC)
            let client = String(cString: cC)
            let cType = Int(sqlite3_column_int(stmt, 2))
            list.append(RawTCCGrant(service: service, client: client, clientType: cType, scopeLabel: scopeLabel))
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

    private static func classifyHighPrivilegeService(_ rawService: String, L: LocalizationManager) -> (humanBadge: String, isProtectionOverride: Bool)? {
        let lower = rawService.lowercased()

        if lower.contains("override") || lower.contains("protection") || lower.contains("bypass") || lower.contains("devicecontrol") {
            return (L.tr("🚨 系统与应用保护覆写", "🚨 系統與應用保護覆寫", "🚨 Protection Override"), true)
        }
        if lower.contains("endpointsecurity") {
            return (L.tr("🚨 终端安全底层拦截", "🚨 終端安全底層攔截", "🚨 Endpoint Security"), true)
        }
        if lower.contains("sysadminfiles") {
            return (L.tr("🚨 系统管理员配置改写", "🚨 系統管理員設定改寫", "🚨 SysAdmin Override"), true)
        }
        if lower.contains("systempolicyappbundles") || lower.contains("systempolicyappdata") {
            return (L.tr("应用防删/跨应用改写", "應用防刪/跨應用改寫", "App Management"), false)
        }
        if lower.contains("systempolicyallfiles") {
            return (L.tr("完全磁盘访问", "完全磁碟取用", "Full Disk Access"), false)
        }
        if lower.contains("accessibility") {
            return (L.tr("辅助功能全局操控", "輔助使用全域操控", "Accessibility"), false)
        }
        if lower.contains("listenevent") || lower.contains("postevent") {
            return (L.tr("键盘输入监听", "鍵盤輸入監聽", "Input Monitoring"), false)
        }
        if lower.contains("screencapture") {
            return (L.tr("屏幕录制截取", "螢幕錄製擷取", "Screen Recording"), false)
        }
        if lower.contains("developertool") {
            return (L.tr("开发者调试注入", "開發者除錯注入", "Developer Tool"), false)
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
