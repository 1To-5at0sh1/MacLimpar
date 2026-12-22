import Foundation
import Darwin
import SQLite3
import MacLimparCore
import DeepUninstaller

public enum ProtectionRiskKind: String, Codable, Hashable {
    /// Holds System & App Protection Override or high-privilege TCC/SystemExtension AND runs automatically in background
    case overrideWithAutostart = "override_autostart"
    /// Placed BSD immutable (`chflags uchg/schg`) self-protection flags on its own LaunchDaemon/Agent plist or helper
    case selfLockedLaunchd = "self_locked_launchd"
    /// Uninstalled app whose privileged TCC grant still lingers as a ghost entry in TCC.db
    case orphanedGhostGrant = "orphaned_ghost_tcc"
    /// Installed app holding elevated TCC permissions without active stealth autostart/KeepAlive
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
            return hasProtectionOverride
        }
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
/// Active System Extensions, Orphaned Ghost TCC Records, and Rogue `chflags uchg/schg` Self-Protected Launchd items.
/// Strictly read-only on `TCC.db` (zero SIP violations); pairs with `launchctl` Freeze and `/usr/bin/tccutil reset`.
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
        userTombstonePaths: Set<String>
    ) -> ProtectionAuditResult {
        let L = LocalizationManager.shared
        let home = NSHomeDirectory()

        // 1. Read System & User TCC.db strictly in Read-Only mode (with `?immutable=1` URI fallback for root-owned WAL DBs)
        let sysTCC = readTCCDatabaseReadOnly(path: "/Library/Application Support/com.apple.TCC/TCC.db", scopeLabel: "System")
        let usrTCC = readTCCDatabaseReadOnly(path: "\(home)/Library/Application Support/com.apple.TCC/TCC.db", scopeLabel: "User")
        let tccReadable = sysTCC.openedOK || usrTCC.openedOK

        // Group elevated TCC services by client identifier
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

        // 2. Inspect active macOS System Extensions (`systemextensionsctl list`)
        if let sysextOut = SafeSubprocessRunner.run(executable: "/usr/bin/systemextensionsctl", arguments: ["list"], timeoutSeconds: 3.0) {
            for line in sysextOut.components(separatedBy: .newlines) {
                let lower = line.lowercased()
                guard lower.contains("activated") && lower.contains("enabled") else { continue }
                let cols = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                // Typical columns: `*`, `<TeamID>`, `<BundleID>`, `(version)`, `DisplayName`, `[activated enabled]`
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

        // 3. Detect rogue `chflags uchg / schg` immutable locks on third-party Launchd plists & executables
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

        // 4. Build unified correlated ProtectionAuditEntry list
        var results: [ProtectionAuditEntry] = []

        for (client, info) in clientServices {
            let lowerClient = client.lowercased()
            let vendorHint = HumanKnowledgeBase.matchVendor(identifierOrPath: client)

            // Match installed .app bundle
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

            // Match linked Launchd / LoginItem startup items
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

            let activeStartups = linkedStartups.filter {
                !$0.isFrozenByMacLimpar && ($0.runAtLoad || $0.keepAlive || $0.runningPID != nil)
            }
            let hasActiveBG = !activeStartups.isEmpty
            let lockedPaths = Array(immutableByClient[client] ?? []).sorted()

            // Check if binary/bundle actually still exists on this Mac
            let existsOnDisk: Bool = {
                if matchedApp != nil { return true }
                if !info.isBundleID { return FileManager.default.fileExists(atPath: client) }
                if linkedStartups.contains(where: {
                    if let exe = $0.executablePath, FileManager.default.fileExists(atPath: exe) { return true }
                    return FileManager.default.fileExists(atPath: $0.plistOrSourcePath)
                }) {
                    return true
                }
                // Check common non-App-folder system bundles (e.g. /Library/SystemExtensions or ~/Library/Application Support)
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
                    if info.hasOverride {
                        return L.tr(
                            "检测到 macOS 27.3【系统与应用保护覆写 / 底层接管】特权，且伴有 \(activeStartups.count) 个后台自启/保活守护服务（可能触发顶部菜单栏蓝色接管提示并阻止被清理）。",
                            "偵測到 macOS 27.3【系統與應用保護覆寫 / 底層接管】特權，且伴有 \(activeStartups.count) 個背景自啟/保活守護服務（可能觸發頂部選單列藍色接管提示並阻止被清理）。",
                            "Holds System & App Protection Override / deep control privileges alongside \(activeStartups.count) active background autostart/KeepAlive daemon(s)."
                        )
                    } else {
                        return L.tr(
                            "同时持有高阶隐私控制权与 \(activeStartups.count) 个开机自启/保活守护进程；若非日常必备工具，建议一键休眠其后台自启或重置权限。",
                            "同時持有高階隱私控制權與 \(activeStartups.count) 個開機自啟/保活守護行程；若非日常必備工具，建議一鍵休眠其背景自啟或重置權限。",
                            "Combines elevated TCC control permissions with \(activeStartups.count) active autostart/KeepAlive background service(s)."
                        )
                    }
                case .selfLockedLaunchd:
                    return L.tr(
                        "发现第三方软件给自己施加了 BSD 防删自保锁 (chflags uchg/schg)：\(lockedPaths.first ?? "")，导致普通删除报错失败。",
                        "發現第三方軟體給自己施加了 BSD 防刪自保鎖 (chflags uchg/schg)：\(lockedPaths.first ?? "")，導致一般刪除報錯失敗。",
                        "Third-party software placed BSD immutable self-protection flags (`chflags uchg/schg`) on \(lockedPaths.first ?? "") to block removal."
                    )
                case .orphanedGhostGrant:
                    return L.tr(
                        "幽灵残留权限：主程序已从 Mac 卸载，但系统 TCC 权限库中仍保留其高阶授权记录；建议点击【重置 TCC 权限】彻底销户。",
                        "幽靈殘留權限：主程式已從 Mac 移除，但系統 TCC 權限庫中仍保留其高階授權紀錄；建議點擊【重置 TCC 權限】徹底銷戶。",
                        "Orphaned Ghost Grant: Host app is no longer installed, yet its elevated permission grant remains active in macOS TCC.db."
                    )
                case .authorizedManualApp:
                    return L.tr(
                        "已安装应用持有上述系统权限，未发现隐藏后台保活守护（若不再需要该权限可一键重置）。",
                        "已安裝應用持有上述系統權限，未發現隱藏背景保活守護（若不再需要該權限可一鍵重置）。",
                        "Installed app holds elevated permissions with zero stealth KeepAlive daemons detected."
                    )
                }
            }()

            let advice = L.tr(
                "【休眠自启】立刻掐断其后台进程与蓝色菜单栏接管指示；【重置 TCC】调用苹果官方 tccutil 撤销其特权（零 SIP 风险）。",
                "【休眠自啟】立刻掐斷其背景行程與藍色選單列接管指示；【重置 TCC】呼叫蘋果官方 tccutil 撤銷其特權（零 SIP 風險）。",
                "Freeze stops its background daemons & blue Override indicator; Reset TCC invokes official `/usr/bin/tccutil` safely."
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
            if a.hasProtectionOverride != b.hasProtectionOverride {
                return a.hasProtectionOverride && !b.hasProtectionOverride
            }
            return a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle) == .orderedAscending
        }

        return ProtectionAuditResult(entries: sorted, tccDatabaseReadable: tccReadable)
    }

    // MARK: - Private Read-Only SQLite TCC Reader
    private static func readTCCDatabaseReadOnly(path: String, scopeLabel: String) -> (grants: [RawTCCGrant], openedOK: Bool) {
        let testFD = Darwin.open(path, O_RDONLY)
        guard testFD >= 0 else {
            return ([], false)
        }
        Darwin.close(testFD)

        var handle: OpaquePointer?
        var stmt: OpaquePointer?
        let query = "SELECT service, client, client_type, auth_value FROM access WHERE auth_value IN (2, 3);"

        // Attempt 1: Standard read-only open
        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
           sqlite3_prepare_v2(handle, query, -1, &stmt, nil) == SQLITE_OK {
            let rows = stepAllGrants(stmt: stmt, scopeLabel: scopeLabel)
            sqlite3_finalize(stmt)
            sqlite3_close(handle)
            return (rows, true)
        }
        if let st = stmt { sqlite3_finalize(st); stmt = nil }
        if let h = handle { sqlite3_close(h); handle = nil }

        // Attempt 2: Immutable URI fallback (bypasses root-owned directory `-shm` creation errors on `/Library/.../TCC.db`)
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

        // macOS 27.3 System & App Protection Override / Bypass System Protections / Endpoint Security / SysAdmin
        if lower.contains("override") || lower.contains("protection") || lower.contains("bypass") || lower.contains("devicecontrol") {
            return (L.tr("🚨 系统与应用保护覆写 (Protection Override)", "🚨 系統與應用保護覆寫 (Protection Override)", "🚨 System & App Protection Override"), true)
        }
        if lower.contains("endpointsecurity") {
            return (L.tr("🚨 终端安全底层拦截 (Endpoint Security)", "🚨 終端安全底層攔截 (Endpoint Security)", "🚨 Endpoint Security Client"), true)
        }
        if lower.contains("sysadminfiles") {
            return (L.tr("🚨 系统管理员配置改写 (SysAdmin)", "🚨 系統管理員設定改寫 (SysAdmin)", "🚨 System Admin Files Override"), true)
        }
        if lower.contains("systempolicyappbundles") || lower.contains("systempolicyappdata") {
            return (L.tr("应用包防删/跨应用改写 (App Management)", "應用套件防刪/跨應用改寫 (App Management)", "App Management (Modify Other Apps)"), false)
        }
        if lower.contains("systempolicyallfiles") {
            return (L.tr("完全磁盘访问 (Full Disk Access)", "完全磁碟取用 (Full Disk Access)", "Full Disk Access"), false)
        }
        if lower.contains("accessibility") {
            return (L.tr("辅助功能全局操控 (Accessibility)", "輔助使用全域操控 (Accessibility)", "Accessibility UI Control"), false)
        }
        if lower.contains("listenevent") || lower.contains("postevent") {
            return (L.tr("键盘输入监听/注入 (Input Monitoring)", "鍵盤輸入監聽/注入 (Input Monitoring)", "Input / Keystroke Monitoring"), false)
        }
        if lower.contains("screencapture") {
            return (L.tr("屏幕录制与画面截取 (Screen Recording)", "螢幕錄製與畫面擷取 (Screen Recording)", "Screen Recording"), false)
        }
        if lower.contains("developertool") {
            return (L.tr("开发者调试与注入权限 (Developer Tool)", "開發者除錯與注入權限 (Developer Tool)", "Developer Tool Execution"), false)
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
