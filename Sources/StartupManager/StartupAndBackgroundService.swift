import Foundation
import AppKit
import Darwin
import MacLimparCore
import DeepUninstaller

public enum StartupChannel: String, Codable {
    case userLaunchAgent = "User LaunchAgent"
    case systemLaunchAgent = "System LaunchAgent"
    case systemLaunchDaemon = "System LaunchDaemon"
    case embeddedLoginItem = "Embedded LoginItem (SMAppService)"
    case userCrontab = "User Crontab"
}

public struct StartupServiceItem: Identifiable, Hashable, Codable {
    public var id: String { "\(channel.rawValue)|\(label)|\(plistOrSourcePath)" }
    public let label: String
    public let vendorGroupTitle: String
    public let channel: StartupChannel
    public let plistOrSourcePath: String
    public let executablePath: String?
    public let hostAppPath: String?
    public let teamID: String?
    public let runAtLoad: Bool
    public let keepAlive: Bool
    public var isFrozenByMacLimpar: Bool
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
        executablePath: String?,
        hostAppPath: String?,
        teamID: String?,
        runAtLoad: Bool,
        keepAlive: Bool,
        isFrozenByMacLimpar: Bool,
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
        self.executablePath = executablePath
        self.hostAppPath = hostAppPath
        self.teamID = teamID
        self.runAtLoad = runAtLoad
        self.keepAlive = keepAlive
        self.isFrozenByMacLimpar = isFrozenByMacLimpar
        self.runningPID = runningPID
        self.aliases = aliases
        self.humanSummary = humanSummary
        self.hoverFreezeExplanation = hoverFreezeExplanation
        self.isNewlyAddedSinceLastScan = isNewlyAddedSinceLastScan
    }

    public func matchesSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if label.lowercased().contains(q) || vendorGroupTitle.lowercased().contains(q) { return true }
        if plistOrSourcePath.lowercased().contains(q) { return true }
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
        self.aliases = aliases
    }

    public func matchesSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if name.lowercased().contains(q) || executablePath.lowercased().contains(q) || vendorGroupTitle.lowercased().contains(q) {
            return true
        }
        if String(pid) == q { return true }
        return aliases.contains { $0.lowercased().contains(q) }
    }
}

/// Module 7: Full-Spectrum Autostart Penetration, Background Process Manager & macOS 27.3 Protection/TCC Auditor.
/// Unmasks renamed/stealth daemons (e.g., groups `net.pulsesecure.*` under **Ivanti Secure Access VPN**),
/// audits `System & App Protection Override` + orphaned TCC grants, and persists snapshots across restarts!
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

    private let frozenLedgerURL: URL
    private var frozenLabels: Set<String> = []

    private static let startupSnapshotKey = "v8.startup_items"
    private static let protectionSnapshotKey = "v8.protection_audit"

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacLimpar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.frozenLedgerURL = dir.appendingPathComponent("frozen_startup_services.json")
        if let data = try? Data(contentsOf: frozenLedgerURL),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            self.frozenLabels = Set(saved)
        }
    }

    public var actionableProtectionRisksCount: Int {
        protectionAuditEntries.filter { $0.isActionableRisk }.count
    }

    private func saveFrozenLedger() {
        if let data = try? JSONEncoder().encode(Array(frozenLabels)) {
            try? data.write(to: frozenLedgerURL)
        }
    }

    /// Instant hydration from SQLite on app launch so Startup & Protection tabs are never empty!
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
    public func refreshAll(reporter: JobProgressReporter? = nil) async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        let L = LocalizationManager.shared

        let previousIDs = Set(self.startupItems.map { $0.id })
        let hadPreviousBaseline = (self.lastScannedAt != nil)
        let previousCount = self.startupItems.count
        let frozenSnapshot = self.frozenLabels
        let tombstonePaths = Set(AntiResurrectionStore.shared.entries.map { $0.targetPath })

        reporter?.report(0.12, L.tr("正在关联本机应用与开发者签名证书...", "正在關聯本機應用與開發者簽章憑證...", "Correlating installed apps & Team IDs..."), force: true)
        let installedApps = await DeepUninstallerService.shared.discoverInstalledApps(reporter: reporter)
        if reporter?.isCancelled == true { return }

        reporter?.report(0.48, L.tr("正在穿透扫描三大 Launchd 目录、内嵌登录项与定时任务...", "正在穿透掃描三大 Launchd 目錄、內嵌登入項與排程任務...", "Scanning LaunchDaemons, LaunchAgents, LoginItems & crontab..."), force: true)
        let launchctlRunningMap = (try? await ConcurrencyLimiter.shared.runUtility {
            Self.queryActiveLaunchctlPIDs()
        }) ?? [:]

        let rawStartups = (try? await ConcurrencyLimiter.shared.runUtility {
            Self.scanAllStartupChannels(
                installedApps: installedApps,
                activePIDs: launchctlRunningMap,
                frozenLabels: frozenSnapshot
            )
        }) ?? []

        // Annotate newly appeared startup items compared to previous persisted snapshot
        var newAdded = 0
        let annotatedStartups: [StartupServiceItem] = rawStartups.map { item in
            var copy = item
            if hadPreviousBaseline && !previousIDs.contains(item.id) {
                copy.isNewlyAddedSinceLastScan = true
                newAdded += 1
            } else {
                copy.isNewlyAddedSinceLastScan = false
            }
            return copy
        }

        reporter?.report(0.74, L.tr("正在采集后台驻留进程与 KeepAlive 保活锁状态...", "正在採集背景駐留行程與 KeepAlive 保活鎖狀態...", "Inspecting live background processes & KeepAlive locks..."), force: true)
        let discoveredProcs = (try? await ConcurrencyLimiter.shared.runUtility {
            Self.scanNonAppleBackgroundProcesses(startupItems: annotatedStartups)
        }) ?? []

        reporter?.report(0.88, L.tr("正在审计 System & App Protection Override 与 TCC 高危残留权限...", "正在審計 System & App Protection Override 與 TCC 高危殘留權限...", "Auditing System & App Protection Override & TCC grants..."), force: true)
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

        // Persist snapshots to SQLite asynchronously so next app open hydrates immediately!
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
        frozenLabels: Set<String>
    ) -> [StartupServiceItem] {
        let L = LocalizationManager.shared
        var items: [StartupServiceItem] = []

        // 1. Scan all 3 Launchd directories (catches stealth plists bypassing System Settings!)
        let dirs: [(String, StartupChannel)] = [
            ("\(NSHomeDirectory())/Library/LaunchAgents", .userLaunchAgent),
            ("/Library/LaunchAgents", .systemLaunchAgent),
            ("/Library/LaunchDaemons", .systemLaunchDaemon)
        ]

        for (dirPath, channel) in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else { continue }
            for file in files where file.hasSuffix(".plist") && !file.hasPrefix("com.apple.") && !file.contains("maclimpar") {
                let fullPath = "\(dirPath)/\(file)"
                guard let dict = NSDictionary(contentsOfFile: fullPath) else { continue }
                let label = (dict["Label"] as? String) ?? (file as NSString).deletingPathExtension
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
                    "【休眠冻结】不删除软件，仅用 launchctl disable + bootout 彻底掐断开机自启与后台保活；需要用该软件（如连 VPN）时点击【唤醒】即可恢复。",
                    "【休眠凍結】不刪除軟體，僅用 launchctl disable + bootout 徹底掐斷開機自啟與背景保活；需要用該軟體（如連 VPN）時點擊【喚醒】即可恢復。",
                    "Freeze stops and disables auto-start/KeepAlive across reboots without deleting the app; click Wake anytime you need to use it."
                )

                items.append(StartupServiceItem(
                    label: label,
                    vendorGroupTitle: resolved.vendorTitle,
                    channel: channel,
                    plistOrSourcePath: fullPath,
                    executablePath: prog,
                    hostAppPath: resolved.hostAppPath,
                    teamID: team,
                    runAtLoad: runAtLoad,
                    keepAlive: keepAlive,
                    isFrozenByMacLimpar: frozenLabels.contains(label),
                    runningPID: activePIDs[label],
                    aliases: resolved.aliases,
                    humanSummary: summary,
                    hoverFreezeExplanation: tooltip
                ))
            }
        }

        // 2. Scan embedded `.app/Contents/Library/LoginItems/` (SMAppService helpers hidden inside .app bundles)
        for app in installedApps {
            let embeddedDir = app.appURL.appendingPathComponent("Contents/Library/LoginItems")
            guard let helpers = try? FileManager.default.contentsOfDirectory(at: embeddedDir, includingPropertiesForKeys: nil) else { continue }
            for helper in helpers where helper.pathExtension == "app" {
                let hPlist = NSDictionary(contentsOf: helper.appendingPathComponent("Contents/Info.plist"))
                let hBID = (hPlist?["CFBundleIdentifier"] as? String) ?? helper.deletingPathExtension().lastPathComponent
                let vendor = HumanKnowledgeBase.matchVendor(identifierOrPath: hBID)
                items.append(StartupServiceItem(
                    label: hBID,
                    vendorGroupTitle: vendor?.app ?? app.name,
                    channel: .embeddedLoginItem,
                    plistOrSourcePath: helper.path,
                    executablePath: helper.path,
                    hostAppPath: app.appURL.path,
                    teamID: app.teamID,
                    runAtLoad: true,
                    keepAlive: false,
                    isFrozenByMacLimpar: frozenLabels.contains(hBID),
                    runningPID: activePIDs[hBID],
                    aliases: [app.name, app.bundleID, hBID] + (vendor?.aliases ?? []),
                    humanSummary: L.tr("内嵌于 \(app.name).app 包内的登录自启助手", "內嵌於 \(app.name).app 套件內的登入自啟助手", "Login helper embedded inside \(app.name).app"),
                    hoverFreezeExplanation: L.tr("内嵌登录项由 macOS 系统设置 -> 通用 -> 登录项与扩展 管控，也可通过休眠指令停止当前后台辅助进程。", "內嵌登入項目由 macOS 系統設定 -> 一般 -> 登入項目與延伸功能 管控，也可透過休眠指令停止目前背景輔助行程。", "Managed via SMAppService / Login Items; Freeze terminates active helper instance.")
                ))
            }
        }

        // 3. Scan user `crontab -l`
        if let cronText = SafeSubprocessRunner.run(executable: "/usr/bin/crontab", arguments: ["-l"], timeoutSeconds: 2.0) {
            for (idx, rawLine) in cronText.components(separatedBy: .newlines).enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.lowercased().contains("no crontab") { continue }
                items.append(StartupServiceItem(
                    label: "crontab.line.\(idx + 1)",
                    vendorGroupTitle: "User Scheduled Cron Tasks",
                    channel: .userCrontab,
                    plistOrSourcePath: trimmed,
                    executablePath: nil,
                    hostAppPath: nil,
                    teamID: nil,
                    runAtLoad: false,
                    keepAlive: true,
                    isFrozenByMacLimpar: false,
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

    private static func scanNonAppleBackgroundProcesses(startupItems: [StartupServiceItem]) -> [RunningBackgroundProcess] {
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

            let linked = startupItems.first { item in
                item.runningPID == pid || (item.executablePath != nil && item.executablePath == commPath)
            }
            let vendorMatch = HumanKnowledgeBase.matchVendor(identifierOrPath: commPath)
            let groupTitle = linked?.vendorGroupTitle ?? vendorMatch?.app ?? baseName

            list.append(RunningBackgroundProcess(
                pid: pid,
                ppid: ppid,
                name: baseName,
                executablePath: commPath,
                vendorGroupTitle: groupTitle,
                cpuPercent: cpu,
                memoryMB: rssKB / 1024.0,
                linkedLaunchdLabel: linked?.label,
                hasKeepAliveLock: linked?.keepAlive ?? false,
                aliases: (linked?.aliases ?? []) + (vendorMatch?.aliases ?? [])
            ))
        }

        return list.sorted { ($0.memoryMB + $0.cpuPercent * 10) > ($1.memoryMB + $1.cpuPercent * 10) }
    }

    // MARK: - Freeze (Sleep), Wake (Restore), TCC Reset & Rogue Self-Lock Removal
    @MainActor
    public func setFrozenState(_ freeze: Bool, for items: [StartupServiceItem]) async -> Bool {
        let uid = getuid()
        var userCmds: [String] = []
        var rootCmds: [String] = []

        for item in items {
            let qPlist = SafeTrashEngine.shared.shellQuote(item.plistOrSourcePath)
            switch item.channel {
            case .userLaunchAgent:
                if freeze {
                    userCmds.append("launchctl bootout gui/\(uid) \(qPlist) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl disable gui/\(uid)/\(SafeTrashEngine.shared.shellQuote(item.label)) >/dev/null 2>&1 || true")
                } else {
                    userCmds.append("launchctl enable gui/\(uid)/\(SafeTrashEngine.shared.shellQuote(item.label)) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl bootstrap gui/\(uid) \(qPlist) >/dev/null 2>&1 || true")
                }
            case .systemLaunchAgent:
                if freeze {
                    rootCmds.append("launchctl bootout gui/\(uid) \(qPlist) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl disable gui/\(uid)/\(SafeTrashEngine.shared.shellQuote(item.label)) >/dev/null 2>&1 || true")
                } else {
                    rootCmds.append("launchctl enable gui/\(uid)/\(SafeTrashEngine.shared.shellQuote(item.label)) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootstrap gui/\(uid) \(qPlist) >/dev/null 2>&1 || true")
                }
            case .systemLaunchDaemon:
                if freeze {
                    rootCmds.append("launchctl bootout system \(qPlist) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl disable system/\(SafeTrashEngine.shared.shellQuote(item.label)) >/dev/null 2>&1 || true")
                } else {
                    rootCmds.append("launchctl enable system/\(SafeTrashEngine.shared.shellQuote(item.label)) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootstrap system \(qPlist) >/dev/null 2>&1 || true")
                }
            case .embeddedLoginItem:
                if freeze, let pid = item.runningPID {
                    userCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                }
            case .userCrontab:
                break
            }
        }

        if !userCmds.isEmpty {
            let joinedUser = userCmds.joined(separator: " ; ")
            _ = try? await ConcurrencyLimiter.shared.runUtility {
                SafeSubprocessRunner.run(executable: "/bin/sh", arguments: ["-c", joinedUser], timeoutSeconds: 4.0)
            }
        }

        var adminOK = true
        if !rootCmds.isEmpty {
            adminOK = await SafeTrashEngine.runAdminShellCommandOnce(rootCmds.joined(separator: " ; "))
        }

        if adminOK {
            for item in items {
                if freeze { frozenLabels.insert(item.label) } else { frozenLabels.remove(item.label) }
            }
            saveFrozenLedger()
            await refreshAll()
        }
        return adminOK
    }

    /// Immediately halts both linked Launchd services (`bootout + disable`) AND any live background PIDs running right now!
    @MainActor
    public func stopAndFreezeAuditEntry(_ auditEntry: ProtectionAuditEntry) async -> Bool {
        let labelSet = Set(auditEntry.linkedStartupLabels)
        let targets = startupItems.filter { labelSet.contains($0.label) }
        var ok = true
        if !targets.isEmpty {
            ok = await setFrozenState(true, for: targets)
        }
        // Also terminate any remaining live background processes belonging to this software
        var needAdminPIDs: [Int32] = []
        for pid in auditEntry.activeBackgroundPIDs where pid > 0 {
            if kill(pid, SIGTERM) != 0 && errno == EPERM {
                needAdminPIDs.append(pid)
            }
        }
        if !needAdminPIDs.isEmpty {
            let pidArgs = needAdminPIDs.map(String.init).joined(separator: " ")
            _ = await SafeTrashEngine.runAdminShellCommandOnce("kill -TERM \(pidArgs) >/dev/null 2>&1 || true")
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        await refreshAll()
        return ok
    }

    /// Invokes official `/usr/bin/tccutil reset All <bundleID>` to cleanly revoke elevated or orphaned TCC grants.
    @MainActor
    public func resetTCCPermissions(for auditEntry: ProtectionAuditEntry) async -> String {
        let L = LocalizationManager.shared
        guard auditEntry.isBundleIDClient else {
            return L.tr("路径型命令行权限请在系统设置 -> 隐私与安全性中手动关闭。", "路徑型命令列權限請在系統設定 -> 隱私權與安全性中手動關閉。", "Binary-path grants must be toggled off in System Settings > Privacy & Security.")
        }
        let bid = auditEntry.clientIdentifier
        let out = (try? await ConcurrencyLimiter.shared.runUtility {
            SafeSubprocessRunner.run(executable: "/usr/bin/tccutil", arguments: ["reset", "All", bid], timeoutSeconds: 4.0, captureStderr: true)
        }) ?? nil

        await refreshAll()
        if let text = out, text.lowercased().contains("successfully") {
            return L.tr("已通过官方 tccutil 成功重置 \(auditEntry.displayTitle) (\(bid)) 的全部隐私与覆写权限。",
                        "已透過官方 tccutil 成功重置 \(auditEntry.displayTitle) (\(bid)) 的全部隱私與覆寫權限。",
                        "Successfully reset all TCC permissions for \(auditEntry.displayTitle) (\(bid)).")
        } else {
            return L.tr("已执行 tccutil 重置 \(bid)；若系统级项目仍存在，请点【隐私设置】在系统开关中关闭。",
                        "已執行 tccutil 重置 \(bid)；若系統級項目仍存在，請點【隱私設定】在系統開關中關閉。",
                        "Executed tccutil reset for \(bid); toggle System Settings if a system-level switch remains.")
        }
    }

    /// Removes rogue `chflags uchg / schg` immutable flags placed by third-party software on its own plists/helpers.
    @MainActor
    public func unlockRogueImmutableLocks(for auditEntry: ProtectionAuditEntry) async -> Bool {
        let paths = auditEntry.lockedImmutablePaths.filter { !SafeTrashEngine.shared.isProtectedSystemPath($0) }
        guard !paths.isEmpty else { return false }

        var needsAdmin = false
        let userMask = UInt32(UF_IMMUTABLE | UF_APPEND)
        let sysMask  = UInt32(SF_IMMUTABLE | SF_APPEND)

        for p in paths {
            var st = stat()
            if lstat(p, &st) == 0 {
                if (st.st_flags & sysMask) != 0 || p.hasPrefix("/Library/") {
                    needsAdmin = true
                } else if chflags(p, st.st_flags & ~userMask) != 0 {
                    needsAdmin = true
                }
            }
        }

        var ok = true
        if needsAdmin {
            let cmds = paths.map { "chflags -R nouchg,noschg,nouappnd,nosappnd \(SafeTrashEngine.shared.shellQuote($0))" }
            ok = await SafeTrashEngine.runAdminShellCommandOnce(cmds.joined(separator: " && "))
        }
        await refreshAll()
        return ok
    }

    @MainActor
    public func terminateBackgroundProcess(_ procItem: RunningBackgroundProcess) async {
        if let label = procItem.linkedLaunchdLabel,
           let matched = startupItems.first(where: { $0.label == label }) {
            _ = await setFrozenState(true, for: [matched])
            return
        }
        if kill(procItem.pid, SIGTERM) != 0 {
            _ = await SafeTrashEngine.runAdminShellCommandOnce("kill -TERM \(procItem.pid)")
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        await refreshAll()
    }
}
