import Foundation
import AppKit
import Darwin

public struct TrashBatchResult {
    public let movedCount: Int
    public let freedBytes: Int64
    public let unlockedImmutableCount: Int
    public let revokedTCCBundleCount: Int
    public let flushedPrefDomainsCount: Int
    public let failures: [(path: String, reason: String)]

    public init(
        movedCount: Int,
        freedBytes: Int64,
        unlockedImmutableCount: Int = 0,
        revokedTCCBundleCount: Int = 0,
        flushedPrefDomainsCount: Int = 0,
        failures: [(path: String, reason: String)]
    ) {
        self.movedCount = movedCount
        self.freedBytes = freedBytes
        self.unlockedImmutableCount = unlockedImmutableCount
        self.revokedTCCBundleCount = revokedTCCBundleCount
        self.flushedPrefDomainsCount = flushedPrefDomainsCount
        self.failures = failures
    }
}

/// THE ONLY PERMITTED DELETION SINK IN MACLIMPAR (Red Line #2) — Revo-Grade 6-Stage Pre-Flight & Registry Flush Pipeline:
/// When uninstalling an `.app` bundle, executes IN THIS STRICT ORDER:
///   1. **Pre-Trash TCC Revocation (`tccutil reset All`)** on the main `.app` AND every nested `.systemextension` / `LoginItem` / `XPCService` / `LaunchDaemon` WHILE the `.app` is still on disk so LaunchServices resolves every Bundle ID before it can turn into an orphaned ghost permission!
///   2. **Pre-Trash `launchctl disable + bootout`** on all embedded `Contents/Library/LaunchDaemons` & `LaunchAgents`!
///   3. **Graceful + Force Termination** of running `.app` and nested helper binaries!
///   4. **Finder-Native `.app` Recycling** (`NSWorkspace.shared.recycle` + Finder AppleEvent fallback for SystemExtension bundles so macOS `sysextd` officially uninstalls System Extensions!).
///   5. **Post-Trash `cfprefsd` In-Memory Registry Flush (`defaults delete <domain>`) & `.pkg` Receipt Cleanup (`pkgutil --forget`)** so macOS never writes cached preferences back to disk!
public final class SafeTrashEngine {
    public static let shared = SafeTrashEngine()

    private let forbiddenPrefixes: [String] = [
        "/System", "/usr/bin", "/usr/sbin", "/usr/lib", "/usr/libexec", "/bin", "/sbin", "/Library/Apple", "/Library/SystemExtensions", "/private/var/db/receipts"
    ]

    private let exactProtectedContainers: Set<String> = [
        "/", "/Applications", "/Library", "/Users", "/Volumes", "/cores", "/dev", "/etc", "/private", "/private/etc", "/private/var", "/tmp", "/var",
        "/usr", "/usr/local", "/usr/local/bin", "/usr/local/lib", "/usr/local/share", "/usr/local/include", "/opt", "/opt/homebrew",
        "/Library/Application Support", "/Library/Preferences", "/Library/Caches", "/Library/Logs",
        "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
        "/Library/Frameworks", "/Library/Extensions", "/Library/Internet Plug-Ins", "/Library/Audio"
    ]

    private init() {}

    public func isProtectedSystemPath(_ rawPath: String) -> Bool {
        let resolved = (rawPath as NSString).resolvingSymlinksInPath
        let home = NSHomeDirectory()
        if resolved == "/" || resolved == home || exactProtectedContainers.contains(resolved) {
            return true
        }
        let homeProtected: Set<String> = [
            "\(home)/Applications", "\(home)/Desktop", "\(home)/Documents", "\(home)/Downloads",
            "\(home)/Library", "\(home)/Library/Application Support", "\(home)/Library/Preferences",
            "\(home)/Library/Preferences/ByHost", "\(home)/Library/Caches", "\(home)/Library/Containers",
            "\(home)/Library/Group Containers", "\(home)/Library/LaunchAgents", "\(home)/Library/Logs",
            "\(home)/Library/Saved Application State", "\(home)/Library/HTTPStorages", "\(home)/Library/WebKit",
            "\(home)/Library/Cookies", "\(home)/Library/Application Scripts"
        ]
        if homeProtected.contains(resolved) {
            return true
        }
        for prefix in forbiddenPrefixes {
            if resolved == prefix || resolved.hasPrefix(prefix + "/") {
                return true
            }
        }
        let base = URL(fileURLWithPath: resolved).lastPathComponent.lowercased()
        if base.hasPrefix("com.apple.") {
            return true
        }
        return false
    }

    private struct AppPreFlightMetadata {
        let allBundleIDs: [String]
        let embeddedAgentLabels: [String]
        let embeddedDaemonLabels: [String]
        let hasSystemExtensions: Bool
    }

    /// Extracts every Bundle ID and Launchd Label inside `<App>.app` BEFORE moving `<App>.app` to Trash!
    private func inspectAppBundleBeforeUninstall(appURL: URL) -> AppPreFlightMetadata {
        var bundleIDs = Set<String>()
        var agentLabels: [String] = []
        var daemonLabels: [String] = []
        var hasSysExt = false

        if let mainInfo = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
           let mainBID = mainInfo["CFBundleIdentifier"] as? String,
           !mainBID.isEmpty, !mainBID.hasPrefix("com.apple.") {
            bundleIDs.insert(mainBID)
        }

        let subBundleDirs = [
            "Contents/Library/SystemExtensions",
            "Contents/Library/LoginItems",
            "Contents/XPCServices",
            "Contents/PlugIns",
            "Contents/Helpers"
        ]
        for rel in subBundleDirs {
            let dir = appURL.appendingPathComponent(rel)
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                if item.pathExtension == "systemextension" {
                    hasSysExt = true
                }
                if let info = NSDictionary(contentsOf: item.appendingPathComponent("Contents/Info.plist")),
                   let sbid = info["CFBundleIdentifier"] as? String,
                   !sbid.isEmpty, !sbid.hasPrefix("com.apple.") {
                    bundleIDs.insert(sbid)
                }
            }
        }

        let agentDir = appURL.appendingPathComponent("Contents/Library/LaunchAgents")
        if let files = try? FileManager.default.contentsOfDirectory(at: agentDir, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "plist" {
                if let dict = NSDictionary(contentsOf: f),
                   let label = dict["Label"] as? String, !label.hasPrefix("com.apple.") {
                    agentLabels.append(label)
                    bundleIDs.insert(label)
                }
            }
        }

        let daemonDir = appURL.appendingPathComponent("Contents/Library/LaunchDaemons")
        if let files = try? FileManager.default.contentsOfDirectory(at: daemonDir, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "plist" {
                if let dict = NSDictionary(contentsOf: f),
                   let label = dict["Label"] as? String, !label.hasPrefix("com.apple.") {
                    daemonLabels.append(label)
                    bundleIDs.insert(label)
                }
            }
        }

        return AppPreFlightMetadata(
            allBundleIDs: Array(bundleIDs).sorted(),
            embeddedAgentLabels: agentLabels,
            embeddedDaemonLabels: daemonLabels,
            hasSystemExtensions: hasSysExt
        )
    }

    /// Stage 1-3 Pre-Flight before `.app` leaves `/Applications`:
    /// Revokes TCC grants while LaunchServices still resolves the `.app`, unloads embedded agents/daemons, and terminates active processes!
    private func runPreTrashUninstallSweep(appURL: URL, meta: AppPreFlightMetadata) async -> Int {
        let uid = getuid()
        let appPath = appURL.path

        // 1. Revoke TCC permissions for main bundle + every sub-bundle WHILE the .app is still registered on disk!
        var revokedCount = 0
        for bid in meta.allBundleIDs {
            _ = SafeSubprocessRunner.run(
                executable: "/usr/bin/tccutil",
                arguments: ["reset", "All", bid],
                timeoutSeconds: 2.5
            )
            revokedCount += 1
        }

        // 2. Unload & disable user-domain embedded SMAppService LaunchAgents
        for label in meta.embeddedAgentLabels {
            _ = SafeSubprocessRunner.run(executable: "/bin/launchctl", arguments: ["disable", "gui/\(uid)/\(label)"], timeoutSeconds: 2.0)
            _ = SafeSubprocessRunner.run(executable: "/bin/launchctl", arguments: ["bootout", "gui/\(uid)/\(label)"], timeoutSeconds: 2.0)
        }

        // 3. If Ephemeral Root Session is active, silently unload system-domain embedded LaunchDaemons too!
        if !meta.embeddedDaemonLabels.isEmpty, await MainActor.run(body: { EphemeralRootSessionManager.shared.isElevated }) {
            let cmds = meta.embeddedDaemonLabels.map { lbl -> String in
                let q = shellQuote(lbl)
                return "launchctl disable system/\(q) >/dev/null 2>&1 || true ; launchctl bootout system/\(q) >/dev/null 2>&1 || true"
            }.joined(separator: "\n")
            _ = await EphemeralRootSessionManager.shared.executePrivilegedScript(cmds)
        }

        // 4. Gracefully & forcefully quit the app and any nested helper apps
        await MainActor.run {
            for running in NSWorkspace.shared.runningApplications {
                if let bPath = running.bundleURL?.path, (bPath == appPath || bPath.hasPrefix(appPath + "/")) {
                    _ = running.terminate()
                }
            }
        }
        try? await Task.sleep(nanoseconds: 180_000_000)
        await MainActor.run {
            for running in NSWorkspace.shared.runningApplications {
                if let bPath = running.bundleURL?.path, (bPath == appPath || bPath.hasPrefix(appPath + "/")) {
                    _ = running.forceTerminate()
                }
            }
        }
        _ = SafeSubprocessRunner.run(executable: "/usr/bin/pkill", arguments: ["-TERM", "-f", "\(appPath)/Contents/"], timeoutSeconds: 1.5)

        return revokedCount
    }

    private func recycleViaFinderWorkspace(url: URL) async -> URL? {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle([url]) { trashedMap, error in
                if error == nil, let dest = trashedMap[url] {
                    continuation.resume(returning: dest)
                } else if !FileManager.default.fileExists(atPath: url.path) {
                    let fallback = URL(fileURLWithPath: "\(NSHomeDirectory())/.Trash/\(url.lastPathComponent)")
                    continuation.resume(returning: fallback)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// For root-owned `.app` bundles containing SystemExtensions (like Little Snitch), asks Finder directly to delete the POSIX file
    /// so Finder pops macOS's official System Extension deactivation prompt instead of bypassing `sysextd`!
    private func recycleSystemExtensionAppViaFinderAppleEvent(appPath: String) async -> Bool {
        await MainActor.run {
            let escaped = appPath
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let source = "tell application \"Finder\" to delete POSIX file \"\(escaped)\""
            var errorDict: NSDictionary?
            let script = NSAppleScript(source: source)
            _ = script?.executeAndReturnError(&errorDict)
            return !FileManager.default.fileExists(atPath: appPath)
        }
    }

    public func moveCandidatesToTrash(_ candidates: [CleanupCandidate]) async -> TrashBatchResult {
        let selected = candidates.filter { $0.isSelected }
        if selected.isEmpty {
            return TrashBatchResult(movedCount: 0, freedBytes: 0, unlockedImmutableCount: 0, failures: [])
        }

        // Sort `.app` bundles FIRST so Pre-Trash TCC & embedded daemon sweeps run cleanly while `.app` is intact,
        // and associated leftover caches/plists are swept right after!
        let orderedSelected = selected.sorted { a, b in
            let aIsApp = a.url.path.hasSuffix(".app")
            let bIsApp = b.url.path.hasSuffix(".app")
            if aIsApp != bIsApp { return aIsApp && !bIsApp }
            return false
        }

        var moved = 0
        var freed: Int64 = 0
        var unlockedCount = 0
        var revokedTCCCount = 0
        var prefDomainsToFlush = Set<String>()
        var uninstalledMainBundleIDs = Set<String>()
        var embeddedDaemonLabelsForRoot: [String] = []
        var failures: [(String, String)] = []
        var privilegedQueue: [CleanupCandidate] = []

        let currentUID = getuid()
        let userImmutableMask = UInt32(UF_IMMUTABLE | UF_APPEND)
        let sysImmutableMask  = UInt32(SF_IMMUTABLE | SF_APPEND)

        for item in orderedSelected {
            let path = item.url.path
            if path.hasPrefix("/Library/SystemExtensions/") {
                failures.append((path, "SIP protected System Extension (toggle OFF in Login Items & Extensions or uninstall host .app)"))
                continue
            }
            if isProtectedSystemPath(path) {
                failures.append((path, "Protected macOS system path"))
                continue
            }
            guard FileManager.default.fileExists(atPath: path) else { continue }

            // Track `cfprefsd` preference domains so we flush RAM preference cache after moving `.plist`s to Trash!
            if path.contains("/Library/Preferences/") && path.hasSuffix(".plist") {
                let domain = item.url.deletingPathExtension().lastPathComponent
                if !domain.isEmpty && !domain.hasPrefix("com.apple.") {
                    prefDomainsToFlush.insert(domain)
                }
            }

            var st = stat()
            let statOK = lstat(path, &st) == 0
            let origUID = statOK ? st.st_uid : currentUID
            let origGID = statOK ? st.st_gid : getgid()
            let origMode = statOK ? UInt16(st.st_mode & 0o7777) : 0o644

            // Preserve MacLimpar's own active Anti-Resurrection tombstone locks
            if statOK && path.hasSuffix(".plist") && st.st_size < 2048 && (st.st_flags & (userImmutableMask | sysImmutableMask)) != 0 {
                if let content = try? String(contentsOfFile: path, encoding: .utf8),
                   content.contains("org.maclimpar.tombstone.") {
                    continue
                }
            }

            // FULL 6-STAGE PRE-FLIGHT FOR `.app` BUNDLES!
            if path.hasSuffix(".app") {
                let preMeta = inspectAppBundleBeforeUninstall(appURL: item.url)
                for bid in preMeta.allBundleIDs {
                    prefDomainsToFlush.insert(bid)
                    uninstalledMainBundleIDs.insert(bid)
                }
                embeddedDaemonLabelsForRoot.append(contentsOf: preMeta.embeddedDaemonLabels)
                revokedTCCCount += await runPreTrashUninstallSweep(appURL: item.url, meta: preMeta)

                if let recycledURL = await recycleViaFinderWorkspace(url: item.url),
                   !FileManager.default.fileExists(atPath: path) {
                    moved += 1
                    if !item.isAPFSClone { freed += item.physicalBytes }
                    await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                        id: UUID().uuidString,
                        originalPath: path,
                        trashedPath: recycledURL.path,
                        originalUID: origUID,
                        originalGID: origGID,
                        originalMode: origMode,
                        byteSize: item.physicalBytes,
                        deletedAt: Date(),
                        moduleRaw: item.module.rawValue
                    ))
                    continue
                }

                // If `.app` has SystemExtensions (like Little Snitch) and `NSWorkspace.recycle` needed Finder elevation,
                // invoke Finder AppleEvent so Finder triggers macOS `sysextd` deactivation dialog instead of raw `mv`!
                if preMeta.hasSystemExtensions {
                    let finderDeleted = await recycleSystemExtensionAppViaFinderAppleEvent(appPath: path)
                    if finderDeleted {
                        moved += 1
                        if !item.isAPFSClone { freed += item.physicalBytes }
                        await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                            id: UUID().uuidString,
                            originalPath: path,
                            trashedPath: "\(NSHomeDirectory())/.Trash/\(item.url.lastPathComponent)",
                            originalUID: origUID,
                            originalGID: origGID,
                            originalMode: origMode,
                            byteSize: item.physicalBytes,
                            deletedAt: Date(),
                            moduleRaw: item.module.rawValue
                        ))
                        continue
                    }
                }

                privilegedQueue.append(item)
                continue
            }

            if statOK && ((st.st_flags & sysImmutableMask) != 0 || st.st_uid != currentUID) {
                privilegedQueue.append(item)
                continue
            }

            if statOK && (st.st_flags & userImmutableMask) != 0 {
                let clearedFlags = st.st_flags & ~userImmutableMask
                if chflags(path, clearedFlags) == 0 {
                    unlockedCount += 1
                } else {
                    privilegedQueue.append(item)
                    continue
                }
            }

            if item.requiresAdmin || !FileManager.default.isDeletableFile(atPath: path) {
                privilegedQueue.append(item)
                continue
            }

            if path.contains("/Library/LaunchAgents/") && path.hasSuffix(".plist") {
                _ = SafeSubprocessRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootout", "gui/\(currentUID)", path],
                    timeoutSeconds: 2.5
                )
            }

            do {
                var trashedURL: NSURL?
                try FileManager.default.trashItem(at: item.url, resultingItemURL: &trashedURL)
                if !FileManager.default.fileExists(atPath: path) {
                    let dest = (trashedURL as URL?)?.path ?? "\(NSHomeDirectory())/.Trash/\(item.url.lastPathComponent)"
                    moved += 1
                    if !item.isAPFSClone { freed += item.physicalBytes }
                    await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                        id: UUID().uuidString,
                        originalPath: path,
                        trashedPath: dest,
                        originalUID: origUID,
                        originalGID: origGID,
                        originalMode: origMode,
                        byteSize: item.physicalBytes,
                        deletedAt: Date(),
                        moduleRaw: item.module.rawValue
                    ))
                } else {
                    privilegedQueue.append(item)
                }
            } catch {
                privilegedQueue.append(item)
            }
        }

        if !privilegedQueue.isEmpty {
            let privOutcome = await movePrivilegedItemsSinglePrompt(
                privilegedQueue,
                extraDaemonLabelsToBootout: embeddedDaemonLabelsForRoot,
                uninstalledBundleIDsForPkgForget: Array(uninstalledMainBundleIDs)
            )
            moved += privOutcome.movedCount
            freed += privOutcome.freedBytes
            unlockedCount += privOutcome.unlockedImmutableCount
            failures.append(contentsOf: privOutcome.failures)
        } else if !uninstalledMainBundleIDs.isEmpty, await MainActor.run(body: { EphemeralRootSessionManager.shared.isElevated }) {
            // Even if no files needed root to move, if Ephemeral Root is ON, clean up `/var/db/receipts` pkgutil registration silently!
            let forgetCmds = buildPkgutilForgetCommands(forBundleIDs: Array(uninstalledMainBundleIDs))
            if !forgetCmds.isEmpty {
                _ = await EphemeralRootSessionManager.shared.executePrivilegedScript(forgetCmds)
            }
        }

        // Stage 5: Flush macOS `cfprefsd` in-memory "Registry" cache so deleted preferences are NEVER rewritten from RAM back to disk!
        var flushedDomains = 0
        if moved > 0 && !prefDomainsToFlush.isEmpty {
            for domain in prefDomainsToFlush {
                // Only flush if its user preference plist is now truly gone from ~/Library/Preferences
                let userPrefPath = "\(NSHomeDirectory())/Library/Preferences/\(domain).plist"
                if !FileManager.default.fileExists(atPath: userPrefPath) {
                    _ = SafeSubprocessRunner.run(
                        executable: "/usr/bin/defaults",
                        arguments: ["delete", domain],
                        timeoutSeconds: 1.5
                    )
                    flushedDomains += 1
                }
            }
        }

        return TrashBatchResult(
            movedCount: moved,
            freedBytes: freed,
            unlockedImmutableCount: unlockedCount,
            revokedTCCBundleCount: revokedTCCCount,
            flushedPrefDomainsCount: flushedDomains,
            failures: failures
        )
    }

    private func buildPkgutilForgetCommands(forBundleIDs bundleIDs: [String]) -> String {
        guard !bundleIDs.isEmpty,
              let allPkgsOut = SafeSubprocessRunner.run(executable: "/usr/sbin/pkgutil", arguments: ["--pkgs"], timeoutSeconds: 2.5) else {
            return ""
        }
        let lowerTargets = bundleIDs.map { $0.lowercased() }
        var matchedPkgs: [String] = []
        for raw in allPkgsOut.components(separatedBy: .newlines) {
            let pkg = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let pLower = pkg.lowercased()
            if pLower.isEmpty || pLower.hasPrefix("com.apple.") { continue }
            if lowerTargets.contains(where: { pLower == $0 || pLower.hasPrefix($0 + ".") }) {
                matchedPkgs.append(pkg)
            }
        }
        return matchedPkgs.map { "/usr/sbin/pkgutil --forget \(shellQuote($0)) >/dev/null 2>&1 || true" }.joined(separator: "\n")
    }

    private func movePrivilegedItemsSinglePrompt(
        _ items: [CleanupCandidate],
        extraDaemonLabelsToBootout: [String] = [],
        uninstalledBundleIDsForPkgForget: [String] = []
    ) async -> TrashBatchResult {
        let uid = getuid()
        let gid = getgid()
        let stamp = Int(Date().timeIntervalSince1970)
        let recoveryFolder = "\(NSHomeDirectory())/.Trash/MacLimpar-System-\(stamp)"

        var scriptLines: [String] = [
            "mkdir -p \(shellQuote(recoveryFolder))",
            "chown -h \(uid):\(gid) \(shellQuote(recoveryFolder))"
        ]

        for lbl in Set(extraDaemonLabelsToBootout) {
            let qLbl = shellQuote(lbl)
            scriptLines.append("launchctl disable system/\(qLbl) >/dev/null 2>&1 || true")
            scriptLines.append("launchctl bootout system/\(qLbl) >/dev/null 2>&1 || true")
        }

        var unlockedInBatch = 0
        let anyImmutableMask = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
        var plannedAudits: [(CleanupCandidate, String, UInt32, UInt32, UInt16)] = []

        for (idx, item) in items.enumerated() {
            let path = item.url.path
            if isProtectedSystemPath(path) { continue }
            var st = stat()
            let statOK = lstat(path, &st) == 0
            let oUID = statOK ? st.st_uid : 0
            let oGID = statOK ? st.st_gid : 0
            let oMode = statOK ? UInt16(st.st_mode & 0o7777) : 0o644
            if statOK && (st.st_flags & anyImmutableMask) != 0 {
                unlockedInBatch += 1
            }

            let qPath = shellQuote(path)
            let destPath = "\(recoveryFolder)/\(idx)_\(item.url.lastPathComponent)"
            let qDest = shellQuote(destPath)

            scriptLines.append("if [ -e \(qPath) ] || [ -L \(qPath) ]; then")
            if path.hasSuffix(".app") {
                scriptLines.append("  pkill -TERM -f \(shellQuote(path + "/Contents/")) >/dev/null 2>&1 || true")
            }
            if path.hasPrefix("/Library/LaunchDaemons/") && path.hasSuffix(".plist") {
                scriptLines.append("  launchctl bootout system \(qPath) >/dev/null 2>&1 || true")
            } else if path.contains("/Library/LaunchAgents/") && path.hasSuffix(".plist") {
                scriptLines.append("  launchctl bootout gui/\(uid) \(qPath) >/dev/null 2>&1 || true")
            } else if path.hasPrefix("/Library/PrivilegedHelperTools/") {
                let helperLabel = shellQuote(item.url.lastPathComponent)
                scriptLines.append("  launchctl disable system/\(helperLabel) >/dev/null 2>&1 || true")
                scriptLines.append("  launchctl bootout system/\(helperLabel) >/dev/null 2>&1 || true")
                scriptLines.append("  pkill -TERM -x \(helperLabel) >/dev/null 2>&1 || true")
            }
            scriptLines.append("  chflags -R nouchg,noschg,nouappnd,nosappnd \(qPath) >/dev/null 2>&1 || true")
            scriptLines.append("  mv -f \(qPath) \(qDest) >/dev/null 2>&1 || true")
            scriptLines.append("  chown -hR \(uid):\(gid) \(qDest) >/dev/null 2>&1 || true")
            scriptLines.append("fi")
            plannedAudits.append((item, destPath, oUID, oGID, oMode))
        }

        let pkgForgetCmds = buildPkgutilForgetCommands(forBundleIDs: uninstalledBundleIDsForPkgForget)
        if !pkgForgetCmds.isEmpty {
            scriptLines.append(pkgForgetCmds)
        }

        let fullScript = scriptLines.joined(separator: "\n")
        let ok = await Self.runAdminShellCommandOnce(fullScript)
        if !ok {
            let errs = items.map { ($0.url.path, "Administrator authorization cancelled") }
            return TrashBatchResult(movedCount: 0, freedBytes: 0, unlockedImmutableCount: 0, failures: errs)
        }

        var moved = 0
        var freed: Int64 = 0
        var actualFailures: [(String, String)] = []

        for (item, dest, oUID, oGID, oMode) in plannedAudits {
            let origStillThere = FileManager.default.fileExists(atPath: item.url.path)
            let destExists = FileManager.default.fileExists(atPath: dest)

            if destExists && !origStillThere {
                moved += 1
                if !item.isAPFSClone { freed += item.physicalBytes }
                await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                    id: UUID().uuidString,
                    originalPath: item.url.path,
                    trashedPath: dest,
                    originalUID: oUID,
                    originalGID: oGID,
                    originalMode: oMode,
                    byteSize: item.physicalBytes,
                    deletedAt: Date(),
                    moduleRaw: item.module.rawValue
                ))
            } else if origStillThere {
                actualFailures.append((item.url.path, "Protected by macOS SIP, App Management, or an active System Extension"))
            }
        }
        return TrashBatchResult(movedCount: moved, freedBytes: freed, unlockedImmutableCount: unlockedInBatch, failures: actualFailures)
    }

    public func restoreFromTrash(_ record: TrashAuditRecord) async -> Bool {
        guard FileManager.default.fileExists(atPath: record.trashedPath) else { return false }
        let parentDir = URL(fileURLWithPath: record.originalPath).deletingLastPathComponent().path

        if record.originalUID == 0 || !FileManager.default.isWritableFile(atPath: parentDir) {
            let cmd = [
                "mkdir -p \(shellQuote(parentDir))",
                "mv -f \(shellQuote(record.trashedPath)) \(shellQuote(record.originalPath))",
                "chown -h \(record.originalUID):\(record.originalGID) \(shellQuote(record.originalPath))",
                "chmod \(String(record.originalMode, radix: 8)) \(shellQuote(record.originalPath))"
            ].joined(separator: "\n")
            let ok = await Self.runAdminShellCommandOnce(cmd)
            if ok { await DatabaseActor.shared.removeTrashAudit(id: record.id) }
            return ok
        } else {
            do {
                try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                try FileManager.default.moveItem(atPath: record.trashedPath, toPath: record.originalPath)
                await DatabaseActor.shared.removeTrashAudit(id: record.id)
                return true
            } catch {
                return false
            }
        }
    }

    public static func runAdminShellCommandOnce(_ shellCommand: String) async -> Bool {
        if let sessionOutcome = await EphemeralRootSessionManager.shared.executePrivilegedScript(shellCommand) {
            return sessionOutcome
        }
        return await MainActor.run {
            EphemeralRootSessionManager.runSingleShotAdminScriptFile(shellCommand)
        }
    }

    public func shellQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: #"'\\''"#) + "'"
    }
}
