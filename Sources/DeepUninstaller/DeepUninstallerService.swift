import Foundation
import AppKit
import MacLimparCore

public struct InstalledAppBundle: Identifiable, Hashable, Codable {
    public let id: String
    public let name: String
    public let bundleID: String
    public let teamID: String?
    public let appURL: URL
    public let appSizeBytes: Int64

    public init(id: String, name: String, bundleID: String, teamID: String?, appURL: URL, appSizeBytes: Int64) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.teamID = teamID
        self.appURL = appURL
        self.appSizeBytes = appSizeBytes
    }
}

/// Module 2: Deep App Uninstaller + Standalone Orphaned Leftovers ("Remaining Files") Scanner.
/// Enforces confidence tiers: exact Bundle ID items checked by default; fuzzy vendor/name & App Group items unchecked!
public final class DeepUninstallerService {
    public static let shared = DeepUninstallerService()
    private init() {}

    public func discoverInstalledApps(reporter: JobProgressReporter? = nil) async -> [InstalledAppBundle] {
        reporter?.report(0.10, LocalizationManager.shared.tr("正在枚举 /Applications 与 Spotlight 应用目录...", "正在列舉 /Applications 與 Spotlight 應用目錄...", "Enumerating /Applications & Spotlight bundles..."), force: true)
        return (try? await ConcurrencyLimiter.shared.runUtility {
            var appURLs = Set<URL>()
            let roots = [
                URL(fileURLWithPath: "/Applications"),
                URL(fileURLWithPath: "\(NSHomeDirectory())/Applications")
            ]
            for root in roots {
                if let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for item in items {
                        if item.pathExtension == "app" {
                            appURLs.insert(item)
                        } else if let sub = try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                            for s in sub where s.pathExtension == "app" { appURLs.insert(s) }
                        }
                    }
                }
            }

            // Supplement via Spotlight `mdfind` for apps installed in non-standard paths
            let mdfind = Process()
            mdfind.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            mdfind.arguments = ["kMDItemContentType == 'com.apple.application-bundle'"]
            let pipe = Pipe()
            mdfind.standardOutput = pipe
            mdfind.standardError = Pipe()
            if (try? mdfind.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                mdfind.waitUntilExit()
                if let out = String(data: data, encoding: .utf8) {
                    for line in out.components(separatedBy: .newlines) where line.hasPrefix("/Applications/") || line.hasPrefix("\(NSHomeDirectory())/") {
                        if !line.contains("/System/") && !line.contains(".Trash") && !line.contains("/Contents/") {
                            appURLs.insert(URL(fileURLWithPath: line))
                        }
                    }
                }
            }

            var bundles: [InstalledAppBundle] = []
            let arr = Array(appURLs)
            let total = max(1, arr.count)
            for (idx, url) in arr.enumerated() {
                if reporter?.isCancelled == true { return [] }
                reporter?.report(0.15 + 0.80 * (Double(idx + 1) / Double(total)), url.lastPathComponent)
                guard let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                      let bid = plist["CFBundleIdentifier"] as? String,
                      !bid.hasPrefix("com.apple.") else { continue }
                let name = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let size = PhysicalFileInspector.directoryPhysicalBytes(at: url, maxEntries: 15_000)
                let team = Self.extractCodesignTeamID(for: url.path)
                bundles.append(InstalledAppBundle(id: "\(bid)|\(url.path)", name: name, bundleID: bid, teamID: team, appURL: url, appSizeBytes: size))
            }
            return bundles.sorted { $0.appSizeBytes > $1.appSizeBytes }
        }) ?? []
    }

    public func buildUninstallPlan(for app: InstalledAppBundle, allInstalled: [InstalledAppBundle]) async -> [CleanupCandidate] {
        await PkgReceiptIndexer.shared.syncReceiptsToSQLite()
        let L = LocalizationManager.shared
        let siblingExists = allInstalled.contains { $0.bundleID == app.bundleID && $0.appURL != app.appURL }

        var list: [CleanupCandidate] = [
            CleanupCandidate(
                url: app.appURL,
                physicalBytes: app.appSizeBytes,
                requiresAdmin: !FileManager.default.isDeletableFile(atPath: app.appURL.path),
                confidence: .safeExact,
                module: .deepUninstaller,
                categoryKey: "Application Bundle",
                hostAppName: app.name,
                hostAppPath: app.appURL.path,
                vendorAliases: [app.bundleID, app.teamID ?? ""].filter { !$0.isEmpty },
                humanTitle: "\(app.name) (.app)",
                humanDescription: L.tr("应用程序主程序包 (\(app.bundleID))", "應用程式主程式包 (\(app.bundleID))", "Main Application Bundle (\(app.bundleID))"),
                hoverImpactNote: L.tr("移入废纸篓即可卸载主程序；未清空废纸篓前可随时拖回还原。", "移入垃圾桶即可解除安裝主程式；未清空垃圾桶前可隨時拖回還原。", "Moves the main .app bundle to Trash; restorable while in Trash.")
            )
        ]

        // Protect shared data if another copy of the exact same Bundle ID is still installed
        if siblingExists { return list }

        let homeLib = "\(NSHomeDirectory())/Library"
        let exactLocations: [(dir: String, desc: String)] = [
            ("\(homeLib)/Caches", "App Runtime Cache"),
            ("\(homeLib)/Preferences", "App Preferences (.plist)"),
            ("\(homeLib)/Containers", "Sandboxed App Container"),
            ("\(homeLib)/Saved Application State", "Window Restore State"),
            ("\(homeLib)/HTTPStorages", "Web & Cookie Storage"),
            ("\(homeLib)/WebKit", "WebKit Engine Storage"),
            ("\(homeLib)/Logs", "Application Logs")
        ]

        let bidLower = app.bundleID.lowercased()
        let nameToken = app.name.lowercased().replacingOccurrences(of: " ", with: "")

        for (dir, _) in exactLocations {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries {
                let eLower = entry.lowercased()
                let fullURL = URL(fileURLWithPath: "\(dir)/\(entry)")
                if eLower == bidLower || eLower == "\(bidLower).plist" || eLower.hasPrefix("\(bidLower).") {
                    let sz = PhysicalFileInspector.directoryPhysicalBytes(at: fullURL, maxEntries: 10_000)
                    let exp = HumanKnowledgeBase.explain(url: fullURL)
                    list.append(CleanupCandidate(
                        url: fullURL, physicalBytes: sz, confidence: .safeExact,
                        module: .deepUninstaller, categoryKey: "Exact Bundle Match",
                        hostAppName: app.name, hostAppPath: app.appURL.path,
                        vendorAliases: [app.bundleID], humanTitle: exp.title,
                        humanDescription: exp.description, hoverImpactNote: exp.hoverImpact
                    ))
                }
            }
        }

        // Fuzzy / Personal Data & App Group Containers -> UNCHECKED by default (`reviewSuggested`)
        for fuzzyDir in ["\(homeLib)/Application Support", "\(homeLib)/Group Containers", "/Library/Application Support"] {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: fuzzyDir) else { continue }
            for entry in entries {
                let eLower = entry.lowercased()
                let matchesBID = eLower.contains(bidLower)
                let matchesTeam = (app.teamID != nil && fuzzyDir.hasSuffix("Group Containers") && eLower.hasPrefix(app.teamID!.lowercased() + "."))
                let matchesName = nameToken.count >= 4 && eLower.replacingOccurrences(of: " ", with: "").contains(nameToken)
                guard matchesBID || matchesTeam || matchesName else { continue }

                let fullURL = URL(fileURLWithPath: "\(fuzzyDir)/\(entry)")
                let sz = PhysicalFileInspector.directoryPhysicalBytes(at: fullURL, maxEntries: 10_000)
                let exp = HumanKnowledgeBase.explain(url: fullURL)
                list.append(CleanupCandidate(
                    url: fullURL, physicalBytes: sz,
                    requiresAdmin: !FileManager.default.isDeletableFile(atPath: fullURL.path),
                    confidence: .reviewSuggested, isSelected: false,
                    module: .deepUninstaller, categoryKey: "Personal Data & App Groups (Review)",
                    hostAppName: app.name, hostAppPath: app.appURL.path,
                    vendorAliases: [app.bundleID, app.teamID ?? ""],
                    humanTitle: exp.title, humanDescription: exp.description, hoverImpactNote: exp.hoverImpact
                ))
            }
        }

        // LaunchAgents & LaunchDaemons linked by Bundle ID, Team ID, or executable path inside the .app
        let plistDirs = ["\(homeLib)/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"]
        for pDir in plistDirs {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: pDir) else { continue }
            for entry in entries where entry.hasSuffix(".plist") && !entry.hasPrefix("com.apple.") {
                let fullPath = "\(pDir)/\(entry)"
                let dict = NSDictionary(contentsOfFile: fullPath)
                let prog = (dict?["Program"] as? String) ?? ((dict?["ProgramArguments"] as? [String])?.first ?? "")
                let progMatchesApp = !prog.isEmpty && prog.hasPrefix(app.appURL.path)
                let idMatches = entry.lowercased().hasPrefix(bidLower)
                let teamMatches = (app.teamID != nil && !prog.isEmpty && Self.extractCodesignTeamID(for: prog) == app.teamID)

                guard progMatchesApp || idMatches || teamMatches else { continue }
                let fullURL = URL(fileURLWithPath: fullPath)
                let exp = HumanKnowledgeBase.explain(url: fullURL)
                let exact = progMatchesApp || idMatches
                list.append(CleanupCandidate(
                    url: fullURL,
                    physicalBytes: PhysicalFileInspector.physicalAllocatedBytes(for: fullURL).bytes,
                    requiresAdmin: pDir.hasPrefix("/Library/"),
                    confidence: exact ? .safeExact : .reviewSuggested,
                    isSelected: exact,
                    module: .deepUninstaller,
                    categoryKey: "Associated Startup Plists",
                    hostAppName: app.name,
                    hostAppPath: app.appURL.path,
                    vendorAliases: [app.bundleID, prog],
                    humanTitle: exp.title,
                    humanDescription: exp.description,
                    hoverImpactNote: exp.hoverImpact
                ))
            }
        }

        // Supplement with SQLite-indexed `.pkg` BOM receipt paths
        let pkgPaths = await DatabaseActor.shared.queryPkgFiles(matchingPkgPrefix: app.bundleID, limit: 80)
        let existingSet = Set(list.map { $0.url.path })
        for pkgPath in pkgPaths where !existingSet.contains(pkgPath) && FileManager.default.fileExists(atPath: pkgPath) {
            if SafeTrashEngine.shared.isProtectedSystemPath(pkgPath) { continue }
            let url = URL(fileURLWithPath: pkgPath)
            let exp = HumanKnowledgeBase.explain(url: url)
            list.append(CleanupCandidate(
                url: url,
                physicalBytes: PhysicalFileInspector.directoryPhysicalBytes(at: url, maxEntries: 5_000),
                requiresAdmin: !FileManager.default.isDeletableFile(atPath: pkgPath),
                confidence: .reviewSuggested,
                isSelected: false,
                module: .deepUninstaller,
                categoryKey: "PKG Installer Receipt Files",
                hostAppName: app.name,
                hostAppPath: app.appURL.path,
                vendorAliases: [app.bundleID, "pkg"],
                humanTitle: exp.title,
                humanDescription: exp.description,
                hoverImpactNote: exp.hoverImpact
            ))
        }

        return list
    }

    /// Standalone "Orphaned Leftovers (Remaining Files)" view: finds `~/Library` containers/caches/plists whose host `.app` no longer exists!
    public func scanOrphanedLeftovers(reporter: JobProgressReporter? = nil) async -> [CleanupCandidate] {
        let installed = await discoverInstalledApps(reporter: reporter)
        if reporter?.isCancelled == true { return [] }
        reporter?.report(0.75, LocalizationManager.shared.tr("正在交叉反查 ~/Library 孤立无主残留...", "正在交叉反查 ~/Library 孤立無主殘留...", "Cross-checking ~/Library for orphaned leftovers..."), force: true)
        let activeBIDs = Set(installed.map { $0.bundleID.lowercased() })
        let L = LocalizationManager.shared
        let homeLib = "\(NSHomeDirectory())/Library"

        return (try? await ConcurrencyLimiter.shared.runUtility {
            var orphans: [CleanupCandidate] = []
            let scanTargets: [(dir: String, tier: ConfidenceTier)] = [
                ("\(homeLib)/Containers", .safeExact),
                ("\(homeLib)/Saved Application State", .safeExact),
                ("\(homeLib)/Caches", .safeExact),
                ("\(homeLib)/LaunchAgents", .reviewSuggested)
            ]

            for (dir, defaultTier) in scanTargets {
                guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries {
                    let lower = entry.lowercased()
                    if lower.hasPrefix("com.apple.") || lower.contains("maclimpar") || lower.contains("homebrew") { continue }

                    let stripped = lower
                        .replacingOccurrences(of: ".savedstate", with: "")
                        .replacingOccurrences(of: ".plist", with: "")
                    let parts = stripped.split(separator: ".")
                    guard parts.count >= 3 else { continue }

                    let hasHost = activeBIDs.contains { bid in
                        stripped == bid || stripped.hasPrefix(bid + ".") || bid.hasPrefix(stripped + ".")
                    }
                    if hasHost { continue }

                    let fullPath = "\(dir)/\(entry)"
                    if dir.hasSuffix("LaunchAgents"), let dict = NSDictionary(contentsOfFile: fullPath) {
                        let prog = (dict["Program"] as? String) ?? ((dict["ProgramArguments"] as? [String])?.first ?? "")
                        if !prog.isEmpty && FileManager.default.fileExists(atPath: prog) {
                            continue
                        }
                    }

                    let url = URL(fileURLWithPath: fullPath)
                    let bytes = PhysicalFileInspector.directoryPhysicalBytes(at: url, maxEntries: 8_000)
                    if bytes == 0 && !dir.hasSuffix("LaunchAgents") { continue }

                    let exp = HumanKnowledgeBase.explain(url: url, L: L)
                    orphans.append(CleanupCandidate(
                        url: url,
                        physicalBytes: bytes,
                        confidence: defaultTier,
                        module: .deepUninstaller,
                        categoryKey: "Orphaned Leftovers",
                        hostAppName: exp.hostAppHint ?? stripped,
                        vendorAliases: exp.aliases + [stripped, "orphan", "残留", "殘留"],
                        humanTitle: L.tr("[无主残留] \(exp.title)", "[無主殘留] \(exp.title)", "[Orphaned] \(exp.title)"),
                        humanDescription: L.tr("未在系统中找到对应的已安装宿主应用 (\(stripped))，疑似旧软件卸载残留。", "未在系統中找到對應的已安裝宿主應用 (\(stripped))，疑似舊軟體解除安裝殘留。", "No matching installed host app found for \(stripped); leftover from a removed app."),
                        hoverImpactNote: exp.hoverImpact
                    ))
                }
            }
            return orphans.sorted { $0.physicalBytes > $1.physicalBytes }
        }) ?? []
    }

    public static func extractCodesignTeamID(for binaryOrBundlePath: String) -> String? {
        guard FileManager.default.fileExists(atPath: binaryOrBundlePath) else { return nil }
        guard let text = SafeSubprocessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["-dv", binaryOrBundlePath],
            timeoutSeconds: 1.5,
            captureStderr: true
        ) else { return nil }
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("TeamIdentifier=") {
            let val = line.replacingOccurrences(of: "TeamIdentifier=", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (val == "not set" || val.isEmpty) ? nil : val
        }
        return nil
    }
}
