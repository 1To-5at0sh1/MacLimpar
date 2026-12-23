import Foundation
import AppKit
import Darwin
import MacLimparCore

public enum GhostRowLiveStatus: String, Codable, Equatable, Hashable {
    case waitingForMinusClick = "waiting_minus"
    case switchedOffNeedsMinusClick = "switched_off_needs_minus"
    case physicallyDeleted = "physically_deleted"
}

public struct GhostSettingsSubpaneTarget: Identifiable, Hashable {
    public var id: String { rawServiceKey }
    public let rawServiceKey: String
    public let subpanePathLabel: String
    public let subpaneHintNote: String?
    public let deepLinkURLString: String
    public let tccutilServiceArg: String

    public init(
        rawServiceKey: String,
        subpanePathLabel: String,
        subpaneHintNote: String? = nil,
        deepLinkURLString: String,
        tccutilServiceArg: String
    ) {
        self.rawServiceKey = rawServiceKey
        self.subpanePathLabel = subpanePathLabel
        self.subpaneHintNote = subpaneHintNote
        self.deepLinkURLString = deepLinkURLString
        self.tccutilServiceArg = tccutilServiceArg
    }
}

public struct MaterializedStubRecord: Codable, Hashable {
    public let clientIdentifier: String
    public let isBundleIDClient: Bool
    public let visibleNameInSettings: String
    public let stubAppOrBinaryPath: String
    public let stubSubfolderPath: String?
    public let rootLeaseFilePath: String?

    public init(
        clientIdentifier: String,
        isBundleIDClient: Bool,
        visibleNameInSettings: String,
        stubAppOrBinaryPath: String,
        stubSubfolderPath: String?,
        rootLeaseFilePath: String?
    ) {
        self.clientIdentifier = clientIdentifier
        self.isBundleIDClient = isBundleIDClient
        self.visibleNameInSettings = visibleNameInSettings
        self.stubAppOrBinaryPath = stubAppOrBinaryPath
        self.stubSubfolderPath = stubSubfolderPath
        self.rootLeaseFilePath = rootLeaseFilePath
    }
}

public struct UnresolvedGhostGuideContext: Identifiable, Equatable {
    public let id: UUID
    public let entries: [ProtectionAuditEntry]
    public let materializedNamesByClient: [String: String]
    public var liveStatusesByClient: [String: GhostRowLiveStatus]
    public let autoClearedCount: Int

    public init(
        id: UUID = UUID(),
        entries: [ProtectionAuditEntry],
        materializedNamesByClient: [String: String],
        liveStatusesByClient: [String: GhostRowLiveStatus],
        autoClearedCount: Int = 0
    ) {
        self.id = id
        self.entries = entries
        self.materializedNamesByClient = materializedNamesByClient
        self.liveStatusesByClient = liveStatusesByClient
        self.autoClearedCount = autoClearedCount
    }

    public var allPhysicallyDeleted: Bool {
        !entries.isEmpty && entries.allSatisfy { liveStatusesByClient[$0.clientIdentifier] == .physicallyDeleted }
    }
}

public struct GhostPurgeBatchOutcome {
    public let clearedCount: Int
    public let unresolvedContext: UnresolvedGhostGuideContext?

    public init(clearedCount: Int, unresolvedContext: UnresolvedGhostGuideContext?) {
        self.clearedCount = clearedCount
        self.unresolvedContext = unresolvedContext
    }
}

/// Two-Stage True Physical `TCC.db` Purge & Live Stub Materializer ("零假隐藏 · 100% 物理真删"):
/// 1. Stage 1 (Silent Dual-Scope Auto-Purge): Stages an indexed `~/Applications/MacLimpar_TCC_Cleanup` stub `.app`
///    and runs BOTH user-scope and root-scope (`sudo`) `lsregister -f` + `tccutil reset`, verifying `0` physical rows in `TCC.db`.
/// 2. Stage 2 (Live Stub Materializer for Apple CLI-Locked Rows & Path Helpers): Keeps an inert top-sorting stub
///    (`! [点减号真删] <Name>`) materialized so macOS System Settings stops hiding the uninstalled app and displays it at Row #1!
///    As soon as the user clicks `−` (minus) in System Settings, Apple's `tccd` physically deletes the SQLite row and MacLimpar
///    auto-destroys the temporary stub within 1 second (plus triple-failsafe cleanup on modal close, app exit, and next launch).
public enum GhostTCCPurgeEngine {
    private static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    private static let lock = NSLock()
    private static var activeStubsByClient: [String: MaterializedStubRecord] = [:]
    private static var didInstallAtexitHook = false

    public static var stubRootDirectoryPath: String {
        "\(NSHomeDirectory())/Applications/MacLimpar_TCC_Cleanup"
    }

    private static var ledgerFileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacLimpar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("active_ghost_stubs.json")
    }

    public static func installExitCleanupHookOnce() {
        lock.lock()
        let alreadyInstalled = didInstallAtexitHook
        didInstallAtexitHook = true
        lock.unlock()

        if !alreadyInstalled {
            atexit {
                GhostTCCPurgeEngine.synchronousCleanupAllStubsOnExit()
            }
        }
    }

    /// Returns true if `path` is currently materialized by MacLimpar as an inert `/usr/bin/true` placeholder.
    public static func isActiveMaterializedStubPath(_ path: String) -> Bool {
        if path.contains("/MacLimpar_TCC_Cleanup/") { return true }
        lock.lock()
        defer { lock.unlock() }
        return activeStubsByClient.values.contains { $0.stubAppOrBinaryPath == path }
    }

    /// Cleans up any leftover temporary stubs from a previous crash / power loss on startup.
    public static func cleanupStaleStubsFromPreviousSession() {
        installExitCleanupHookOnce()
        if let data = try? Data(contentsOf: ledgerFileURL),
           let saved = try? JSONDecoder().decode([MaterializedStubRecord].self, from: data) {
            for rec in saved {
                destroySingleRecordSynchronously(rec)
            }
        }
        try? FileManager.default.removeItem(at: ledgerFileURL)
        removeStubRootDirectorySynchronously()
    }

    /// Synchronously destroys all active materialized stubs (called on modal dismiss, window close, and `atexit`).
    public static func synchronousCleanupAllStubsOnExit() {
        lock.lock()
        let records = Array(activeStubsByClient.values)
        activeStubsByClient.removeAll()
        lock.unlock()

        for rec in records {
            destroySingleRecordSynchronously(rec)
        }
        try? FileManager.default.removeItem(at: ledgerFileURL)
        removeStubRootDirectorySynchronously()
    }

    /// Destroys a single client's materialized stub immediately once its `TCC.db` row hits `0`!
    public static func destroyStub(forClient clientIdentifier: String) {
        lock.lock()
        let removed = activeStubsByClient.removeValue(forKey: clientIdentifier)
        let remaining = Array(activeStubsByClient.values)
        lock.unlock()

        if let rec = removed {
            destroySingleRecordSynchronously(rec)
        }
        persistActiveLedger(remaining)
        if remaining.isEmpty {
            removeStubRootDirectorySynchronously()
        }
    }

    private static func persistActiveLedger(_ records: [MaterializedStubRecord]) {
        if records.isEmpty {
            try? FileManager.default.removeItem(at: ledgerFileURL)
        } else if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: ledgerFileURL, options: .atomic)
        }
    }

    private static func destroySingleRecordSynchronously(_ rec: MaterializedStubRecord) {
        if let lease = rec.rootLeaseFilePath {
            _ = Darwin.unlink(lease)
        }
        if rec.isBundleIDClient {
            if FileManager.default.fileExists(atPath: rec.stubAppOrBinaryPath),
               FileManager.default.isExecutableFile(atPath: lsregisterPath) {
                _ = SafeSubprocessRunner.run(
                    executable: lsregisterPath,
                    arguments: ["-u", rec.stubAppOrBinaryPath],
                    timeoutSeconds: 2.0
                )
            }
            if let folder = rec.stubSubfolderPath {
                try? FileManager.default.removeItem(atPath: folder)
            } else {
                try? FileManager.default.removeItem(atPath: rec.stubAppOrBinaryPath)
            }
        } else {
            // Path-based stub: only remove directly in user space if it matches `/usr/bin/true` size/bytes!
            if isVerifiedInertTrueBinary(atPath: rec.stubAppOrBinaryPath) {
                try? FileManager.default.removeItem(atPath: rec.stubAppOrBinaryPath)
            }
        }
    }

    private static func removeStubRootDirectorySynchronously() {
        let rootDir = stubRootDirectoryPath
        guard FileManager.default.fileExists(atPath: rootDir) else { return }
        if FileManager.default.isExecutableFile(atPath: lsregisterPath),
           let subdirs = try? FileManager.default.contentsOfDirectory(atPath: rootDir) {
            for sub in subdirs {
                let subPath = "\(rootDir)/\(sub)"
                if let apps = try? FileManager.default.contentsOfDirectory(atPath: subPath) {
                    for app in apps where app.hasSuffix(".app") {
                        _ = SafeSubprocessRunner.run(
                            executable: lsregisterPath,
                            arguments: ["-u", "\(subPath)/\(app)"],
                            timeoutSeconds: 1.8
                        )
                    }
                }
            }
        }
        try? FileManager.default.removeItem(atPath: rootDir)
    }

    private static func isVerifiedInertTrueBinary(atPath path: String) -> Bool {
        guard let trueData = try? Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")),
              !trueData.isEmpty,
              let targetData = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return false
        }
        return trueData == targetData
    }

    // MARK: - Sub-Pane Mapping
    public static func mapServiceTarget(_ rawKey: String, L: LocalizationManager) -> GhostSettingsSubpaneTarget {
        let lower = rawKey.lowercased()
        let stripped: String = {
            if rawKey.hasPrefix("kTCCService") {
                return String(rawKey.dropFirst("kTCCService".count))
            }
            return rawKey
        }()

        if lower.contains("accessibility") || lower.contains("postevent") {
            return GhostSettingsSubpaneTarget(
                rawServiceKey: rawKey,
                subpanePathLabel: L.tr("隐私与安全性 ➔ 辅助功能 (Accessibility)",
                                       "隱私權與安全性 ➔ 輔助使用 (Accessibility)",
                                       "Privacy & Security ➔ Accessibility"),
                deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
                tccutilServiceArg: stripped
            )
        }
        if lower.contains("screencapture") {
            return GhostSettingsSubpaneTarget(
                rawServiceKey: rawKey,
                subpanePathLabel: L.tr("隐私与安全性 ➔ 录屏与系统录音 (Screen Recording)",
                                       "隱私權與安全性 ➔ 螢幕與系統音訊錄製 (Screen Recording)",
                                       "Privacy & Security ➔ Screen & System Audio Recording"),
                deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
                tccutilServiceArg: "ScreenCapture"
            )
        }
        if lower.contains("listenevent") {
            return GhostSettingsSubpaneTarget(
                rawServiceKey: rawKey,
                subpanePathLabel: L.tr("隐私与安全性 ➔ 输入监控 (Input Monitoring)",
                                       "隱私權與安全性 ➔ 輸入監控 (Input Monitoring)",
                                       "Privacy & Security ➔ Input Monitoring"),
                deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
                tccutilServiceArg: "ListenEvent"
            )
        }
        if lower.contains("systempolicyallfiles") || lower.contains("endpointsecurity") || lower.contains("sysadmin") {
            return GhostSettingsSubpaneTarget(
                rawServiceKey: rawKey,
                subpanePathLabel: L.tr("隐私与安全性 ➔ 完全磁盘访问权限 (Full Disk Access)",
                                       "隱私權與安全性 ➔ 完全磁碟取用權限 (Full Disk Access)",
                                       "Privacy & Security ➔ Full Disk Access"),
                subpaneHintNote: L.tr("打开后点进【完全磁盘访问权限】，列表第 1 行即可看到 `! [点减号真删]` 替身",
                                      "打開後點進【完全磁碟取用權限】，清單第 1 行即可看到 `! [點減號真刪]` 替身",
                                      "Click into 'Full Disk Access' — look at Row #1 at the very top"),
                deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy",
                tccutilServiceArg: lower.contains("systempolicyallfiles") ? "SystemPolicyAllFiles" : stripped
            )
        }
        if lower.contains("systempolicyappbundles") || lower.contains("systempolicyappdata") {
            return GhostSettingsSubpaneTarget(
                rawServiceKey: rawKey,
                subpanePathLabel: L.tr("隐私与安全性 ➔ 应用程序管理 (App Management)",
                                       "隱私權與安全性 ➔ 應用程式管理 (App Management)",
                                       "Privacy & Security ➔ App Management"),
                deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles",
                tccutilServiceArg: stripped
            )
        }
        if lower.contains("developertool") {
            return GhostSettingsSubpaneTarget(
                rawServiceKey: rawKey,
                subpanePathLabel: L.tr("隐私与安全性 ➔ 开发者工具 (Developer Tools)",
                                       "隱私權與安全性 ➔ 開發者工具 (Developer Tools)",
                                       "Privacy & Security ➔ Developer Tools"),
                deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy_DevTools",
                tccutilServiceArg: "DeveloperTool"
            )
        }
        if lower.contains("override") || lower.contains("protection") || lower.contains("bypass") || lower.contains("devicecontrol") {
            return GhostSettingsSubpaneTarget(
                rawServiceKey: rawKey,
                subpanePathLabel: L.tr("隐私与安全性 ➔ 系统与应用保护覆写 (Protection Override)",
                                       "隱私權與安全性 ➔ 系統與應用保護覆寫 (Protection Override)",
                                       "Privacy & Security ➔ System & App Protection Override"),
                subpaneHintNote: L.tr("在【隐私与安全性】往下滑到底部进入【系统与应用保护覆写】，选中替身点「−」减号",
                                      "在【隱私權與安全性】往下滑到底部進入【系統與應用保護覆寫】，選中替身點「−」減號",
                                      "Scroll near the bottom of Privacy & Security to 'System & App Protection Override'"),
                deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy",
                tccutilServiceArg: stripped
            )
        }

        return GhostSettingsSubpaneTarget(
            rawServiceKey: rawKey,
            subpanePathLabel: L.tr("隐私与安全性 ➔ \(stripped)",
                                   "隱私權與安全性 ➔ \(stripped)",
                                   "Privacy & Security ➔ \(stripped)"),
            deepLinkURLString: "x-apple.systempreferences:com.apple.preference.security?Privacy",
            tccutilServiceArg: stripped
        )
    }

    public static func subpaneTargets(for entry: ProtectionAuditEntry, L: LocalizationManager) -> [GhostSettingsSubpaneTarget] {
        var seenLabels = Set<String>()
        var list: [GhostSettingsSubpaneTarget] = []
        let keys = entry.rawServiceKeys.filter { $0 != "SystemExtension" && $0 != "RogueImmutableFlag" }
        for k in keys {
            let t = mapServiceTarget(k, L: L)
            if seenLabels.insert(t.subpanePathLabel).inserted {
                list.append(t)
            }
        }
        return list
    }

    // MARK: - Pre-Trash Fast Revocation Used by DeepUninstaller (App Still Installed on Disk)
    public static func purgeTCCForBundleID(_ bundleID: String, rawServiceKeys: [String]) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("com.apple."),
              !trimmed.contains("/"),
              !trimmed.contains("..") else { return }

        let L = LocalizationManager.shared
        let alreadyRegistered = (NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) != nil)
        var createdRec: MaterializedStubRecord? = nil

        if !alreadyRegistered {
            createdRec = createIndexedBundleStub(bundleID: trimmed, humanLabel: trimmed, L: L)
        }
        defer {
            if let rec = createdRec {
                destroySingleRecordSynchronously(rec)
            }
        }

        runUserScopeTccutilReset(bundleID: trimmed, rawServiceKeys: rawServiceKeys, L: L)
    }

    // MARK: - Full Two-Stage True Physical Purge + Live Materializer for Orphaned Ghost Records
    public static func purgeOrMaterializeGhosts(entries: [ProtectionAuditEntry]) async -> GhostPurgeBatchOutcome {
        installExitCleanupHookOnce()
        synchronousCleanupAllStubsOnExit()

        let validEntries = entries.filter { $0.hasTCCDatabaseGrants }
        guard !validEntries.isEmpty else {
            return GhostPurgeBatchOutcome(clearedCount: 0, unresolvedContext: nil)
        }

        let L = LocalizationManager.shared

        // Stage 1A: User-scope indexed stub creation + `tccutil reset`
        let stage1Map: [String: MaterializedStubRecord] = (try? await ConcurrencyLimiter.shared.runUtility {
            var built: [String: MaterializedStubRecord] = [:]
            for entry in validEntries where entry.isBundleIDClient {
                let bid = entry.clientIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bid.isEmpty, !bid.hasPrefix("com.apple."), !bid.contains("/"), !bid.contains("..") else { continue }
                if let rec = createIndexedBundleStub(bundleID: bid, humanLabel: entry.displayTitle, L: L) {
                    built[bid] = rec
                }
                runUserScopeTccutilReset(bundleID: bid, rawServiceKeys: entry.rawServiceKeys, L: L)
            }
            return built
        }) ?? [:]

        var activeMap = stage1Map
        var clearedCount = 0
        var needStage2Entries: [ProtectionAuditEntry] = []

        for entry in validEntries {
            let liveRows = ProtectionAndTCCAuditor.queryLiveTCCAuthValues(
                client: entry.clientIdentifier,
                rawServiceKeys: entry.rawServiceKeys
            )
            if liveRows.isEmpty {
                if let rec = activeMap.removeValue(forKey: entry.clientIdentifier) {
                    destroySingleRecordSynchronously(rec)
                }
                clearedCount += 1
            } else {
                needStage2Entries.append(entry)
            }
        }

        if needStage2Entries.isEmpty {
            removeStubRootDirectorySynchronously()
            return GhostPurgeBatchOutcome(clearedCount: clearedCount, unresolvedContext: nil)
        }

        // Stage 1B: Root-scope (`sudo`) `lsregister -f` + `tccutil reset` for global `/Library/Application Support/com.apple.TCC/TCC.db`
        // AND root lease-guarded `/usr/bin/true` stub creation for any missing path-based (`client_type == 1`) binaries!
        var rootScriptLines: [String] = []
        let appPID = ProcessInfo.processInfo.processIdentifier
        let qLsreg = SafeTrashEngine.shared.shellQuote(lsregisterPath)

        for entry in needStage2Entries {
            if entry.isBundleIDClient {
                let bid = entry.clientIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                let qBid = SafeTrashEngine.shared.shellQuote(bid)
                if let rec = activeMap[bid] {
                    let qStub = SafeTrashEngine.shared.shellQuote(rec.stubAppOrBinaryPath)
                    rootScriptLines.append("\(qLsreg) -f \(qStub) >/dev/null 2>&1 || true")
                }
                rootScriptLines.append("/usr/bin/tccutil reset All \(qBid) >/dev/null 2>&1 || true")
                for rawKey in entry.rawServiceKeys where rawKey != "SystemExtension" && rawKey != "RogueImmutableFlag" {
                    let svc = mapServiceTarget(rawKey, L: L).tccutilServiceArg
                    let qSvc = SafeTrashEngine.shared.shellQuote(svc)
                    rootScriptLines.append("/usr/bin/tccutil reset \(qSvc) \(qBid) >/dev/null 2>&1 || true")
                }
            } else {
                // Path-based client (`client_type == 1`, e.g. `/Library/PrivilegedHelperTools/com.vendor.helper`)
                let binPath = entry.clientIdentifier
                guard binPath.hasPrefix("/"),
                      !isProtectedSystemPrefix(binPath),
                      !FileManager.default.fileExists(atPath: binPath) else { continue }

                let parentDir = URL(fileURLWithPath: binPath).deletingLastPathComponent().path
                let visibleBinName = URL(fileURLWithPath: binPath).lastPathComponent

                if FileManager.default.isWritableFile(atPath: parentDir) {
                    try? FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: binPath)
                    _ = Darwin.chmod(binPath, 0o755)
                    activeMap[binPath] = MaterializedStubRecord(
                        clientIdentifier: binPath,
                        isBundleIDClient: false,
                        visibleNameInSettings: visibleBinName,
                        stubAppOrBinaryPath: binPath,
                        stubSubfolderPath: nil,
                        rootLeaseFilePath: nil
                    )
                } else {
                    let leasePath = "/tmp/maclimpar_stublease_\(appPID)_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
                    try? "active".write(toFile: leasePath, atomically: true, encoding: .utf8)
                    _ = Darwin.chmod(leasePath, 0o600)

                    let qParent = SafeTrashEngine.shared.shellQuote(parentDir)
                    let qBin = SafeTrashEngine.shared.shellQuote(binPath)
                    let qLease = SafeTrashEngine.shared.shellQuote(leasePath)
                    rootScriptLines.append(
                        "if [ ! -e \(qBin) ]; then mkdir -p \(qParent) && cp /usr/bin/true \(qBin) && chmod 755 \(qBin) ; ( exec </dev/null >/dev/null 2>&1 ; while [ -f \(qLease) ] && kill -0 \(appPID) 2>/dev/null ; do sleep 1 ; done ; rm -f \(qBin) ) </dev/null >/dev/null 2>&1 & fi"
                    )
                    activeMap[binPath] = MaterializedStubRecord(
                        clientIdentifier: binPath,
                        isBundleIDClient: false,
                        visibleNameInSettings: visibleBinName,
                        stubAppOrBinaryPath: binPath,
                        stubSubfolderPath: nil,
                        rootLeaseFilePath: leasePath
                    )
                }
            }
        }

        if !rootScriptLines.isEmpty {
            _ = await SafeTrashEngine.runAdminShellCommandOnce(rootScriptLines.joined(separator: "\n"))
        }

        // Stage 2 Verification: Check which rows are NOW physically `0` in `TCC.db`, and keep stubs ONLY for Apple CLI-locked survivors!
        var finalSurvivors: [ProtectionAuditEntry] = []
        var namesByClient: [String: String] = [:]
        var statusesByClient: [String: GhostRowLiveStatus] = [:]

        for entry in needStage2Entries {
            let liveRows = ProtectionAndTCCAuditor.queryLiveTCCAuthValues(
                client: entry.clientIdentifier,
                rawServiceKeys: entry.rawServiceKeys
            )
            if liveRows.isEmpty {
                if let rec = activeMap.removeValue(forKey: entry.clientIdentifier) {
                    destroySingleRecordSynchronously(rec)
                }
                clearedCount += 1
            } else {
                finalSurvivors.append(entry)
                if let rec = activeMap[entry.clientIdentifier] {
                    namesByClient[entry.clientIdentifier] = rec.visibleNameInSettings
                    if rec.isBundleIDClient && FileManager.default.isExecutableFile(atPath: lsregisterPath) {
                        _ = SafeSubprocessRunner.run(
                            executable: lsregisterPath,
                            arguments: ["-f", rec.stubAppOrBinaryPath],
                            timeoutSeconds: 2.5
                        )
                    }
                } else {
                    namesByClient[entry.clientIdentifier] = entry.displayTitle
                }

                let hasActiveGrant = liveRows.values.contains { $0 >= 2 }
                statusesByClient[entry.clientIdentifier] = hasActiveGrant
                    ? .waitingForMinusClick
                    : .switchedOffNeedsMinusClick
            }
        }

        if finalSurvivors.isEmpty {
            for rec in activeMap.values {
                destroySingleRecordSynchronously(rec)
            }
            removeStubRootDirectorySynchronously()
            return GhostPurgeBatchOutcome(clearedCount: clearedCount, unresolvedContext: nil)
        }

        // Persist surviving materialized stubs for crash-safe cleanup & gently quit stale cached System Settings so it reloads fresh!
        lock.lock()
        activeStubsByClient = activeMap
        lock.unlock()
        persistActiveLedger(Array(activeMap.values))

        await MainActor.run {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences") {
                _ = app.terminate()
            }
        }

        let ctx = UnresolvedGhostGuideContext(
            entries: finalSurvivors,
            materializedNamesByClient: namesByClient,
            liveStatusesByClient: statusesByClient,
            autoClearedCount: clearedCount
        )
        return GhostPurgeBatchOutcome(clearedCount: clearedCount, unresolvedContext: ctx)
    }

    /// Force-refreshes System Settings if it had cached an older list, then opens the exact Privacy sub-pane!
    @MainActor
    public static func openSubpaneRefreshingSettingsIfNeeded(_ deepLinkURLString: String, forceRestartSettings: Bool) async {
        lock.lock()
        let stubs = Array(activeStubsByClient.values)
        lock.unlock()

        for rec in stubs where rec.isBundleIDClient && FileManager.default.isExecutableFile(atPath: lsregisterPath) {
            _ = SafeSubprocessRunner.run(
                executable: lsregisterPath,
                arguments: ["-f", rec.stubAppOrBinaryPath],
                timeoutSeconds: 2.0
            )
        }

        if forceRestartSettings {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            if !running.isEmpty {
                for app in running { _ = app.terminate() }
                try? await Task.sleep(nanoseconds: 420_000_000)
            }
        }

        if let u = URL(string: deepLinkURLString) {
            NSWorkspace.shared.open(u)
        }
    }

    // MARK: - Private Stub Builders
    private static func createIndexedBundleStub(bundleID: String, humanLabel: String, L: LocalizationManager) -> MaterializedStubRecord? {
        let prefix = L.tr("! [点减号真删]", "! [點減號真刪]", "! [Click Minus]")
        let cleanTitle = sanitizeStubDisplayTitle(humanLabel, fallback: bundleID)
        let visibleName = "\(prefix) \(cleanTitle)"

        var hash: UInt64 = 1469598103934665603
        for b in bundleID.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        let subFolder = "\(stubRootDirectoryPath)/stub_\(String(hash, radix: 16))"
        let stubApp = "\(subFolder)/\(visibleName).app"
        let macOSDir = "\(stubApp)/Contents/MacOS"
        let binPath = "\(macOSDir)/StubExec"
        let plistPath = "\(stubApp)/Contents/Info.plist"

        do {
            try? FileManager.default.removeItem(atPath: subFolder)
            try FileManager.default.createDirectory(atPath: macOSDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: binPath)
            _ = Darwin.chmod(binPath, 0o755)

            let escapedBID = xmlEscape(bundleID)
            let escapedVisible = xmlEscape(visibleName)
            let xml = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>StubExec</string>
    <key>CFBundleIdentifier</key>
    <string>\(escapedBID)</string>
    <key>CFBundleName</key>
    <string>\(escapedVisible)</string>
    <key>CFBundleDisplayName</key>
    <string>\(escapedVisible)</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>MacLimparEphemeralGhostStub</key>
    <true/>
</dict>
</plist>
"""
            try xml.write(toFile: plistPath, atomically: true, encoding: .utf8)
            _ = SafeSubprocessRunner.run(
                executable: "/usr/bin/codesign",
                arguments: ["--force", "--identifier", bundleID, "--sign", "-", stubApp],
                timeoutSeconds: 2.5
            )
            if FileManager.default.isExecutableFile(atPath: lsregisterPath) {
                _ = SafeSubprocessRunner.run(
                    executable: lsregisterPath,
                    arguments: ["-f", stubApp],
                    timeoutSeconds: 3.0
                )
            }
            return MaterializedStubRecord(
                clientIdentifier: bundleID,
                isBundleIDClient: true,
                visibleNameInSettings: visibleName,
                stubAppOrBinaryPath: stubApp,
                stubSubfolderPath: subFolder,
                rootLeaseFilePath: nil
            )
        } catch {
            try? FileManager.default.removeItem(atPath: subFolder)
            return nil
        }
    }

    private static func runUserScopeTccutilReset(bundleID: String, rawServiceKeys: [String], L: LocalizationManager) {
        _ = SafeSubprocessRunner.run(
            executable: "/usr/bin/tccutil",
            arguments: ["reset", "All", bundleID],
            timeoutSeconds: 3.5
        )
        for rawKey in rawServiceKeys where rawKey != "SystemExtension" && rawKey != "RogueImmutableFlag" {
            let svc = mapServiceTarget(rawKey, L: L).tccutilServiceArg
            _ = SafeSubprocessRunner.run(
                executable: "/usr/bin/tccutil",
                arguments: ["reset", svc, bundleID],
                timeoutSeconds: 2.5
            )
        }
    }

    private static func sanitizeStubDisplayTitle(_ raw: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0\"'<>|?*")
        let cleanedScalars = raw.unicodeScalars.filter { !forbidden.contains($0) && $0.value >= 32 }
        var str = String(String.UnicodeScalarView(cleanedScalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        if str.isEmpty { str = fallback }
        if str.count > 44 {
            str = String(str.prefix(44))
        }
        return str
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func isProtectedSystemPrefix(_ p: String) -> Bool {
        let lower = p.lowercased()
        return lower.hasPrefix("/system/")
            || lower.hasPrefix("/usr/bin/")
            || lower.hasPrefix("/usr/sbin/")
            || lower.hasPrefix("/usr/libexec/")
            || lower.hasPrefix("/bin/")
            || lower.hasPrefix("/sbin/")
            || lower.hasPrefix("/private/var/db/")
    }
}
