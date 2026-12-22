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

    /// True ONLY for standalone `.plist` files outside `.app` bundles (deleting files inside `.app/Contents/...` breaks code signatures!).
    public var hasStandaloneTrashablePlist: Bool {
        switch channel {
        case .userLaunchAgent, .systemLaunchAgent, .systemLaunchDaemon:
            return !plistOrSourcePath.contains(".app/Contents/")
        case .embeddedLaunchAgent, .embeddedLaunchDaemon, .embeddedLoginItem, .userCrontab:
            return false
        }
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

/// Module 7: Full-Spectrum Autostart Penetration, App-Embedded `SMAppService` Scanner, System Extension Detector & TCC Auditor.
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

    private let frozenLedgerURL: URL
    private var frozenLabels: Set<String> = []

    private static let startupSnapshotKey = "v9.startup_items"
    private static let protectionSnapshotKey = "v9.protection_audit"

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

        let previousIDs = Set(self.startupItems.map { $0.id })
        let hadPreviousBaseline = (self.lastScannedAt != nil)
        let previousCount = self.startupItems.count
        let frozenSnapshot = self.frozenLabels
        let tombstonePaths = Set(AntiResurrectionStore.shared.entries.map { $0.targetPath })

        reporter?.report(0.12, L.tr("正在关联本机应用与开发者签名证书...", "正在關聯本機應用與開發者簽章憑證...", "Correlating installed apps & Team IDs..."), force: true)
        let installedApps = await DeepUninstallerService.shared.discoverInstalledApps(reporter: reporter)
        if reporter?.isCancelled == true { return }

        reporter?.report(0.45, L.tr("正在穿透扫描 Launchd 目录、App 内嵌守护服务与定时任务...", "正在穿透掃描 Launchd 目錄、App 內嵌守護服務與排程任務...", "Scanning Launchd, embedded SMAppService daemons & crontab..."), force: true)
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

        reporter?.report(0.72, L.tr("正在采集后台驻留进程与 SystemExtensions 状态...", "正在採集背景駐留行程與 SystemExtensions 狀態...", "Inspecting live background processes & SystemExtensions..."), force: true)
        let discoveredProcs = (try? await ConcurrencyLimiter.shared.runUtility {
            Self.scanNonAppleBackgroundProcesses(startupItems: rawStartups, installedApps: installedApps)
        }) ?? []

        // Backfill runningPID for root `system/` LaunchDaemons (which unprivileged `launchctl list` hides) by matching live process executable paths!
        var newAdded = 0
        let annotatedStartups: [StartupServiceItem] = rawStartups.map { item in
            var copy = item
            if copy.runningPID == nil, let exe = copy.executablePath {
                if let matchedProc = discoveredProcs.first(where: { $0.executablePath == exe }) {
                    copy.runningPID = matchedProc.pid
                }
            }
            // If it is actively running right now, clear any stale frozen flag so UI always reflects truth
            if copy.runningPID != nil && copy.isFrozenByMacLimpar {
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
        frozenLabels: Set<String>
    ) -> [StartupServiceItem] {
        let L = LocalizationManager.shared
        var items: [StartupServiceItem] = []

        // 1. Scan all 3 standalone Launchd directories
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
                    "【停止并休眠】不删除软件，用 launchctl disable + bootout 彻底掐断开机自启与后台保活；左侧打勾可将此 .plist 移入垃圾桶。",
                    "【停止並休眠】不刪除軟體，用 launchctl disable + bootout 徹底掐斷開機自啟與背景保活；左側打勾可將此 .plist 移入垃圾桶。",
                    "Stop & Freeze unloads and disables auto-start/KeepAlive without deleting the app; check left box to move this .plist to Trash."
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

        // 2. Scan modern `SMAppService` embedded `Contents/Library/LaunchAgents` & `Contents/Library/LaunchDaemons` inside `.app` bundles!
        // (Catches Little Snitch 6 `at.obdev.littlesnitch.daemon`/`agent`, Docker, Raycast, CleanMyMac, 1Password, Adobe, etc.!)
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
                        executablePath: resolvedExe,
                        hostAppPath: app.appURL.path,
                        teamID: app.teamID,
                        runAtLoad: runAtLoad,
                        keepAlive: keepAlive,
                        isFrozenByMacLimpar: frozenLabels.contains(label),
                        runningPID: activePIDs[label],
                        aliases: [app.name, app.bundleID, label] + (vendor?.aliases ?? []),
                        humanSummary: channel == .embeddedLaunchDaemon
                            ? L.tr("内嵌于 \(app.name).app 的系统级守护服务 (SMAppService Daemon)", "內嵌於 \(app.name).app 的系統級守護服務 (SMAppService Daemon)", "App-embedded SMAppService Daemon inside \(app.name).app")
                            : L.tr("内嵌于 \(app.name).app 的用户后台服务 (SMAppService Agent)", "內嵌於 \(app.name).app 的使用者背景服務 (SMAppService Agent)", "App-embedded SMAppService Agent inside \(app.name).app"),
                        hoverFreezeExplanation: L.tr(
                            "位于主程序包内部（不可单删文件以免破坏签名）；点击右侧【停止并休眠】即可停止并禁止自启，也可在系统设置“登录项与延伸功能”中关闭。",
                            "位於主程式包內部（不可單刪檔案以免破壞簽章）；點擊右側【停止並休眠】即可停止並禁止自啟，也可在系統設定「登入項目與延伸功能」中關閉。",
                            "Bundled inside .app (cannot trash single plist without breaking signature); click Stop & Freeze to unload and disable."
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
                        executablePath: hExePath,
                        hostAppPath: app.appURL.path,
                        teamID: app.teamID,
                        runAtLoad: true,
                        keepAlive: false,
                        isFrozenByMacLimpar: frozenLabels.contains(hBID),
                        runningPID: activePIDs[hBID],
                        aliases: [app.name, app.bundleID, hBID] + (vendor?.aliases ?? []),
                        humanSummary: L.tr("内嵌于 \(app.name).app 包内的登录自启助手", "內嵌於 \(app.name).app 套件內的登入自啟助手", "Login helper embedded inside \(app.name).app"),
                        hoverFreezeExplanation: L.tr("内嵌登录项位于主程序包内；可点【停止并休眠】终止当前后台运行，或在系统设置“登录项与延伸功能”关闭允许在后台运行。", "內嵌登入項目位於主程式包內；可點【停止並休眠】終止目前背景執行，或在系統設定「登入項目與延伸功能」關閉允許在背景執行。", "Embedded login item; click Stop & Freeze or toggle off in System Settings > Login Items & Extensions.")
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

    // MARK: - Freeze (Sleep), Wake (Restore), SystemExtensions Settings & TCC Reset
    @MainActor
    public func setFrozenState(_ freeze: Bool, for items: [StartupServiceItem], skipRefresh: Bool = false) async -> Bool {
        let uid = getuid()
        var userCmds: [String] = []
        var rootCmds: [String] = []

        for item in items {
            let qPlist = SafeTrashEngine.shared.shellQuote(item.plistOrSourcePath)
            let qLabel = SafeTrashEngine.shared.shellQuote(item.label)
            switch item.channel {
            case .userLaunchAgent:
                if freeze {
                    userCmds.append("launchctl disable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl bootout gui/\(uid) \(qPlist) >/dev/null 2>&1 || launchctl bootout gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                } else {
                    userCmds.append("launchctl enable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    userCmds.append("launchctl bootstrap gui/\(uid) \(qPlist) >/dev/null 2>&1 || true")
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
                    userCmds.append("launchctl bootstrap gui/\(uid) \(qPlist) >/dev/null 2>&1 || true")
                }
            case .systemLaunchAgent:
                if freeze {
                    rootCmds.append("launchctl disable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootout gui/\(uid) \(qPlist) >/dev/null 2>&1 || launchctl bootout gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                } else {
                    rootCmds.append("launchctl enable gui/\(uid)/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootstrap gui/\(uid) \(qPlist) >/dev/null 2>&1 || true")
                }
            case .systemLaunchDaemon, .embeddedLaunchDaemon:
                if freeze {
                    rootCmds.append("launchctl disable system/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootout system/\(qLabel) >/dev/null 2>&1 || launchctl bootout system \(qPlist) >/dev/null 2>&1 || true")
                    if let pid = item.runningPID, pid > 0 {
                        rootCmds.append("kill -TERM \(pid) >/dev/null 2>&1 || true")
                    }
                } else {
                    rootCmds.append("launchctl enable system/\(qLabel) >/dev/null 2>&1 || true")
                    rootCmds.append("launchctl bootstrap system \(qPlist) >/dev/null 2>&1 || true")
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
                SafeSubprocessRunner.run(executable: "/bin/sh", arguments: ["-c", joinedUser], timeoutSeconds: 5.0)
            }
        }

        var adminOK = true
        if !rootCmds.isEmpty {
            adminOK = await SafeTrashEngine.runAdminShellCommandOnce(rootCmds.joined(separator: "\n"))
        }

        if adminOK {
            for item in items {
                if freeze { frozenLabels.insert(item.label) } else { frozenLabels.remove(item.label) }
            }
            saveFrozenLedger()
            if !skipRefresh {
                try? await Task.sleep(nanoseconds: 250_000_000)
                await refreshAll(waitIfBusy: true)
            }
        }
        return adminOK
    }

    /// Immediately halts linked Launchd services (`disable + bootout`) AND kills any non-SystemExtension background PIDs,
    /// then forces a fresh live re-scan and returns an accurate status summary!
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

        // Escalate to SIGKILL for any stubborn non-SystemExtension process still alive after SIGTERM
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
            return L.tr("⚠️ 未完成管理员授权，部分系统级守护服务未能停止。",
                        "⚠️ 未完成管理員授權，部分系統級守護服務未能停止。",
                        "⚠️ Authorization cancelled; some system daemons remain running.")
        }

        if auditEntry.isSystemExtension {
            return L.tr(
                "已停用可管控守护服务；该软件另有 macOS 系统延伸核心（受 SIP 保护会秒复活），请点该行右侧【延伸开关 ↗】在系统设置关闭！",
                "已停用可管控守護服務；該軟體另有 macOS 系統延伸核心（受 SIP 保護會秒復活），請點該行右側【延伸開關 ↗】在系統設定關閉！",
                "Stopped controllable helpers; to disable its SIP-managed System Extension permanently, click 'Extensions ↗' on the row."
            )
        }

        let updatedEntry = protectionAuditEntries.first { $0.id == auditEntry.id }
        if let rem = updatedEntry?.activeBackgroundPIDs.count, rem > 0 {
            return L.tr(
                "已执行停止指令，但系统登录项仍在自动拉起 (\(rem) 个进程)；请点【延伸开关 ↗】在“允许在后台运行”中关闭开关。",
                "已執行停止指令，但系統登入項仍在自動拉起 (\(rem) 個進程)；請點【延伸開關 ↗】在「允許在背景執行」中關閉開關。",
                "Process respawned by macOS Login Items (\(rem) active); click 'Extensions ↗' to toggle OFF 'Allow in the Background'."
            )
        }

        return L.tr(
            "✅ 已停止 \(auditEntry.displayTitle) 的后台运行并休眠开机自启！",
            "✅ 已停止 \(auditEntry.displayTitle) 的背景執行並休眠開機自啟！",
            "✅ Stopped background processes & froze autostart for \(auditEntry.displayTitle)!"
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
                "🧩 该项为 macOS 系统延伸核心（并非 TCC 隐私记录），已为您打开【登录项与延伸功能】，关闭对应开关即可彻底停用！",
                "🧩 該項為 macOS 系統延伸核心（並非 TCC 隱私紀錄），已為您打開【登入項目與延伸功能】，關閉對應開關即可徹底停用！",
                "🧩 System Extensions are managed in Login Items & Extensions (opened for you) — toggle OFF there to disable!"
            )
        }

        guard auditEntry.isBundleIDClient else {
            AppPreferencesStore.shared.openPrivacyAndSecuritySettings()
            return L.tr("路径型系统权限需在系统设置 -> 隐私与安全性中手动关闭（已为您打开）。",
                        "路徑型系統權限需在系統設定 -> 隱私權與安全性中手動關閉（已為您打開）。",
                        "Binary-path grants must be toggled off in System Settings > Privacy & Security (opened).")
        }

        let bid = auditEntry.clientIdentifier
        let beforeKeys = Set(auditEntry.rawServiceKeys.filter { $0 != "SystemExtension" && $0 != "RogueImmutableFlag" })

        _ = try? await ConcurrencyLimiter.shared.runUtility {
            SafeSubprocessRunner.run(executable: "/usr/bin/tccutil", arguments: ["reset", "All", bid], timeoutSeconds: 4.0, captureStderr: true)
        }

        await refreshAll(waitIfBusy: true)

        let afterEntry = protectionAuditEntries.first { $0.id == auditEntry.id }
        let afterKeys = Set((afterEntry?.rawServiceKeys ?? []).filter { $0 != "SystemExtension" && $0 != "RogueImmutableFlag" })

        if afterKeys.isEmpty {
            return L.tr(
                "✅ 已成功撤销 \(auditEntry.displayTitle) (\(bid)) 的隐私与权限记录！",
                "✅ 已成功撤銷 \(auditEntry.displayTitle) (\(bid)) 的隱私與權限紀錄！",
                "✅ Successfully revoked TCC permissions for \(auditEntry.displayTitle) (\(bid))!"
            )
        } else if afterKeys.count < beforeKeys.count {
            AppPreferencesStore.shared.openPrivacyAndSecuritySettings()
            return L.tr(
                "已清除用户层权限；剩余 \(afterKeys.count) 项属 macOS SIP 保护的系统层开关，已打开【隐私与安全性】请手动拨关。",
                "已清除使用者層權限；剩餘 \(afterKeys.count) 項屬 macOS SIP 保護的系統層開關，已打開【隱私權與安全性】請手動撥關。",
                "Cleared user-level grants; \(afterKeys.count) SIP-protected system switch(es) must be toggled off manually in Privacy & Security (opened)."
            )
        } else {
            AppPreferencesStore.shared.openPrivacyAndSecuritySettings()
            return L.tr(
                "该系统级权限受 macOS SIP 保护（禁止命令行静默篡改），已为您打开系统设置【隐私与安全性】，请手动关闭开关。",
                "該系統級權限受 macOS SIP 保護（禁止命令列靜默篡改），已為您打開系統設定【隱私權與安全性】，請手動關閉開關。",
                "This system-wide grant is SIP-protected against CLI removal; opened Privacy & Security so you can toggle it off."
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
