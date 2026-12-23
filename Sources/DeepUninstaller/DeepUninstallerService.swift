import Foundation
import AppKit
import MacLimparCore

public struct InstalledAppBundle: Identifiable, Hashable, Codable {
    public let id: String
    public let name: String
    public let bundleID: String
    public let teamID: String?
    public let vendorOrgName: String?
    public let embeddedSubBundleIDs: [String]
    public let hasSystemExtensions: Bool
    public let appURL: URL
    public let appSizeBytes: Int64

    public init(
        id: String,
        name: String,
        bundleID: String,
        teamID: String?,
        vendorOrgName: String? = nil,
        embeddedSubBundleIDs: [String] = [],
        hasSystemExtensions: Bool = false,
        appURL: URL,
        appSizeBytes: Int64
    ) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.teamID = teamID
        self.vendorOrgName = vendorOrgName
        self.embeddedSubBundleIDs = embeddedSubBundleIDs
        self.hasSystemExtensions = hasSystemExtensions
        self.appURL = appURL
        self.appSizeBytes = appSizeBytes
    }
}

public struct CodesignIdentityMeta {
    public let teamID: String?
    public let vendorOrgName: String?

    public init(teamID: String?, vendorOrgName: String?) {
        self.teamID = teamID
        self.vendorOrgName = vendorOrgName
    }
}

/// Module 2: Revo-Grade 18-Directory Deep App Uninstaller + Full-System Orphaned Leftovers Scanner.
/// - Discovers user `~/Library`, system `/Library`, `PrivilegedHelperTools`, depth-2 vendor parent folders (e.g. `/Library/Application Support/Objective Development/Little Snitch`), `.pkg` BOM receipts, and all embedded sub-bundles/SystemExtensions.
public final class DeepUninstallerService {
    public static let shared = DeepUninstallerService()
    private init() {}

    public func discoverInstalledApps(reporter: JobProgressReporter? = nil) async -> [InstalledAppBundle] {
        reporter?.report(0.10, LocalizationManager.shared.tr("正在枚举 /Applications 与嵌套子组件签名...", "正在列舉 /Applications 與巢狀子元件簽章...", "Enumerating /Applications & sub-bundle signatures..."), force: true)
        return (try? await ConcurrencyLimiter.shared.runUtility {
            var appURLs = Set<URL>()
            let roots = [
                URL(fileURLWithPath: "/Applications"),
                URL(fileURLWithPath: "\(NSHomeDirectory())/Applications")
            ]
            for root in roots {
                if let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for item in items {
                        if item.lastPathComponent == "MacLimpar_TCC_Cleanup" { continue }
                        if item.pathExtension == "app" {
                            appURLs.insert(item)
                        } else if let sub = try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                            for s in sub where s.pathExtension == "app" && !s.path.contains("MacLimpar_TCC_Cleanup") {
                                appURLs.insert(s)
                            }
                        }
                    }
                }
            }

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
                        if !line.contains("/System/") && !line.contains(".Trash") && !line.contains("/Contents/") && !line.contains("MacLimpar_TCC_Cleanup") {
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
                guard !url.path.contains("MacLimpar_TCC_Cleanup"),
                      let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                      (plist["MacLimparEphemeralGhostStub"] as? Bool) != true,
                      let bid = plist["CFBundleIdentifier"] as? String,
                      !bid.hasPrefix("com.apple.") else { continue }
                let name = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let size = PhysicalFileInspector.directoryPhysicalBytes(at: url, maxEntries: 15_000)
                let signMeta = Self.extractCodesignMeta(for: url.path)
                let subScan = Self.inspectEmbeddedSubBundles(inAppURL: url)

                bundles.append(InstalledAppBundle(
                    id: "\(bid)|\(url.path)",
                    name: name,
                    bundleID: bid,
                    teamID: signMeta.teamID,
                    vendorOrgName: signMeta.vendorOrgName,
                    embeddedSubBundleIDs: subScan.subIDs,
                    hasSystemExtensions: subScan.hasSysExt,
                    appURL: url,
                    appSizeBytes: size
                ))
            }
            return bundles.sorted { $0.appSizeBytes > $1.appSizeBytes }
        }) ?? []
    }

    private struct EmbeddedSubBundleScan {
        let subIDs: [String]
        let hasSysExt: Bool
    }

    private static func inspectEmbeddedSubBundles(inAppURL appURL: URL) -> EmbeddedSubBundleScan {
        var ids = Set<String>()
        var hasSysExt = false

        let bundleSubdirs = [
            "Contents/Library/SystemExtensions",
            "Contents/Library/LoginItems",
            "Contents/XPCServices",
            "Contents/PlugIns"
        ]
        for rel in bundleSubdirs {
            let dir = appURL.appendingPathComponent(rel)
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                if item.pathExtension == "systemextension" {
                    hasSysExt = true
                }
                if let info = NSDictionary(contentsOf: item.appendingPathComponent("Contents/Info.plist")),
                   let sbid = info["CFBundleIdentifier"] as? String,
                   !sbid.isEmpty, !sbid.hasPrefix("com.apple.") {
                    ids.insert(sbid)
                }
            }
        }

        let plistSubdirs = [
            "Contents/Library/LaunchDaemons",
            "Contents/Library/LaunchAgents"
        ]
        for rel in plistSubdirs {
            let dir = appURL.appendingPathComponent(rel)
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for f in files where f.pathExtension == "plist" {
                if let dict = NSDictionary(contentsOf: f),
                   let label = dict["Label"] as? String,
                   !label.isEmpty, !label.hasPrefix("com.apple.") {
                    ids.insert(label)
                }
            }
        }

        return EmbeddedSubBundleScan(subIDs: Array(ids).sorted(), hasSysExt: hasSysExt)
    }

    private struct VaultedPlistLedgerProbe: Decodable {
        let label: String
        let originalPath: String
        let vaultedPlistPath: String
    }

    public func buildUninstallPlan(
        for app: InstalledAppBundle,
        allInstalled: [InstalledAppBundle],
        reporter: JobProgressReporter? = nil
    ) async -> [CleanupCandidate] {
        let L = LocalizationManager.shared
        reporter?.report(
            0.10,
            L.tr("正在同步「\(app.name)」的 .pkg 安装收据索引...", "正在同步「\(app.name)」的 .pkg 安裝收據索引...", "Syncing .pkg receipts for \(app.name)..."),
            force: true
        )
        await PkgReceiptIndexer.shared.syncReceiptsToSQLite()
        if reporter?.isCancelled == true { return [] }

        let pkgPaths = await DatabaseActor.shared.queryPkgFiles(matchingPkgPrefix: app.bundleID, limit: 140)
        let activeTombstonePaths = await MainActor.run {
            Set(AntiResurrectionStore.shared.entries.map { $0.targetPath })
        }

        return (try? await ConcurrencyLimiter.shared.runUtility {
            let innerL = LocalizationManager.shared
            let siblingExists = allInstalled.contains { $0.bundleID == app.bundleID && $0.appURL != app.appURL }

            let mainDesc: String = {
                if app.hasSystemExtensions {
                    return innerL.tr(
                        "主程序包 (\(app.bundleID)) · 含系统延伸核心：结算时将自动先撤销全部子权限、停用守护服务并调用 Finder 官方注销延伸核心",
                        "主程式包 (\(app.bundleID)) · 含系統延伸核心：結算時將自動先撤銷全部子權限、停用守護服務並呼叫 Finder 官方註銷延伸核心",
                        "Main Bundle (\(app.bundleID)) · Includes System Extension: auto-revokes TCC grants, stops daemons & recycles via Finder"
                    )
                }
                return innerL.tr(
                    "应用程序主程序包 (\(app.bundleID)) · 结算时将自动先撤销 TCC 隐私权限并刷新系统偏好缓存",
                    "應用程式主程式包 (\(app.bundleID)) · 結算時將自動先撤銷 TCC 隱私權限並刷新系統偏好快取",
                    "Main Application Bundle (\(app.bundleID)) · Auto-revokes TCC grants & flushes cfprefsd before trashing"
                )
            }()

            var list: [CleanupCandidate] = [
                CleanupCandidate(
                    url: app.appURL,
                    physicalBytes: app.appSizeBytes,
                    requiresAdmin: !FileManager.default.isDeletableFile(atPath: app.appURL.path),
                    confidence: .safeExact,
                    isSelected: true,
                    module: .deepUninstaller,
                    categoryKey: "Application Bundle",
                    hostAppName: app.name,
                    hostAppPath: app.appURL.path,
                    vendorAliases: ([app.bundleID, app.teamID ?? ""] + app.embeddedSubBundleIDs).filter { !$0.isEmpty },
                    humanTitle: "\(app.name) (.app)",
                    humanDescription: mainDesc,
                    hoverImpactNote: innerL.tr("结算时遵循先清 TCC 权限、再卸守护服务、后移入废纸篓并刷新 cfprefsd 的标准干净卸载顺序。",
                                              "結算時遵循先清 TCC 權限、再卸守護服務、後移入垃圾桶並刷新 cfprefsd 的標準乾淨卸載順序。",
                                              "Executes Pre-Trash TCC revocation, launchctl bootout, Finder recycle, and cfprefsd cache flush.")
                )
            ]

            if siblingExists { return list }

            var seenPaths = Set<String>([app.appURL.path])
            func appendUnique(_ candidate: CleanupCandidate) {
                let p = candidate.url.path
                guard !SafeTrashEngine.shared.isProtectedSystemPath(p),
                      seenPaths.insert(p).inserted else { return }
                var adjusted = candidate
                if activeTombstonePaths.contains(p) || AntiResurrectionStore.isMacLimparTombstoneFile(path: p) {
                    adjusted.isSelected = false
                }
                list.append(adjusted)
            }

            let homeLib = "\(NSHomeDirectory())/Library"
            let bidLower = app.bundleID.lowercased()
            let allKnownIDsLower = Set(([bidLower] + app.embeddedSubBundleIDs.map { $0.lowercased() }))
            let nameToken = app.name.lowercased().replacingOccurrences(of: " ", with: "")
            let orgToken: String = {
                guard let org = app.vendorOrgName?.lowercased() else { return "" }
                let cleaned = org
                    .replacingOccurrences(of: "software", with: "")
                    .replacingOccurrences(of: "gmbh", with: "")
                    .replacingOccurrences(of: "inc.", with: "")
                    .replacingOccurrences(of: "inc", with: "")
                    .replacingOccurrences(of: "llc", with: "")
                    .replacingOccurrences(of: "ltd", with: "")
                    .replacingOccurrences(of: "corp", with: "")
                    .replacingOccurrences(of: ",", with: "")
                    .replacingOccurrences(of: ".", with: "")
                    .replacingOccurrences(of: " ", with: "")
                return cleaned.count >= 4 ? cleaned : ""
            }()

            let otherSameVendorAppExists = allInstalled.contains { other in
                guard other.appURL != app.appURL else { return false }
                if let t1 = app.teamID, let t2 = other.teamID, !t1.isEmpty, t1 == t2 { return true }
                let p1 = bidLower.split(separator: ".")
                let p2 = other.bundleID.lowercased().split(separator: ".")
                return p1.count >= 2 && p2.count >= 2 && p1.prefix(2) == p2.prefix(2)
            }

            // 1. User & System Exact Bundle-ID Match Directories (13 locations)
            reporter?.report(
                0.28,
                innerL.tr("正在检索「\(app.name)」的 13 个缓存与偏好配置目录...", "正在檢索「\(app.name)」的 13 個快取與偏好設定目錄...", "Scanning 13 cache & preference directories for \(app.name)..."),
                force: true
            )
            let exactLocations: [String] = [
                "\(homeLib)/Caches",
                "\(homeLib)/Preferences",
                "\(homeLib)/Preferences/ByHost",
                "\(homeLib)/Containers",
                "\(homeLib)/Saved Application State",
                "\(homeLib)/HTTPStorages",
                "\(homeLib)/WebKit",
                "\(homeLib)/Logs",
                "\(homeLib)/Cookies",
                "\(homeLib)/Application Scripts",
                "/Library/Preferences",
                "/Library/Caches",
                "/Library/Logs"
            ]

            for dir in exactLocations {
                if reporter?.isCancelled == true { return [] }
                guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries {
                    let eLower = entry.lowercased()
                    if eLower.hasPrefix("com.apple.") { continue }
                    let matchesExactID = allKnownIDsLower.contains { kid in
                        eLower == kid || eLower == "\(kid).plist" || eLower == "\(kid).savedstate" || eLower == "\(kid).binarycookies" || eLower.hasPrefix("\(kid).")
                    }
                    guard matchesExactID else { continue }

                    let fullURL = URL(fileURLWithPath: "\(dir)/\(entry)")
                    let sz = PhysicalFileInspector.directoryPhysicalBytes(at: fullURL, maxEntries: 10_000)
                    let exp = HumanKnowledgeBase.explain(url: fullURL, L: innerL)
                    appendUnique(CleanupCandidate(
                        url: fullURL,
                        physicalBytes: sz,
                        requiresAdmin: dir.hasPrefix("/Library/") || !FileManager.default.isDeletableFile(atPath: fullURL.path),
                        confidence: .safeExact,
                        isSelected: true,
                        module: .deepUninstaller,
                        categoryKey: "Exact Bundle Match",
                        hostAppName: app.name,
                        hostAppPath: app.appURL.path,
                        vendorAliases: [app.bundleID],
                        humanTitle: exp.title,
                        humanDescription: exp.description,
                        hoverImpactNote: exp.hoverImpact
                    ))
                }
            }

            // 2. Application Support & Group Containers (including App-Name & Depth-2 Vendor Parent Folders!)
            reporter?.report(
                0.55,
                innerL.tr("正在穿透 Application Support、开发商父目录与 Group Containers...", "正在穿透 Application Support、開發商父目錄與 Group Containers...", "Penetrating Application Support, vendor folders & Group Containers..."),
                force: true
            )
            for fuzzyDir in ["\(homeLib)/Application Support", "\(homeLib)/Group Containers", "/Library/Application Support"] {
                if reporter?.isCancelled == true { return [] }
                guard let entries = try? FileManager.default.contentsOfDirectory(atPath: fuzzyDir) else { continue }
                for entry in entries where !entry.lowercased().hasPrefix("com.apple.") && entry != "Apple" {
                    let eLower = entry.lowercased()
                    let eCompact = eLower.replacingOccurrences(of: " ", with: "")
                    let fullURL = URL(fileURLWithPath: "\(fuzzyDir)/\(entry)")

                    let matchesBID = allKnownIDsLower.contains { eLower.contains($0) }
                    let matchesTeam = (app.teamID != nil && fuzzyDir.hasSuffix("Group Containers") && eLower.hasPrefix(app.teamID!.lowercased() + "."))
                    let matchesName = (nameToken.count >= 3 && eCompact == nameToken) || (nameToken.count >= 4 && eCompact.contains(nameToken))

                    if matchesBID || matchesTeam || matchesName {
                        let sz = PhysicalFileInspector.directoryPhysicalBytes(at: fullURL, maxEntries: 10_000)
                        let exp = HumanKnowledgeBase.explain(url: fullURL, L: innerL)
                        let autoSelect = matchesBID || !otherSameVendorAppExists
                        appendUnique(CleanupCandidate(
                            url: fullURL,
                            physicalBytes: sz,
                            requiresAdmin: fuzzyDir.hasPrefix("/Library/") || !FileManager.default.isDeletableFile(atPath: fullURL.path),
                            confidence: matchesBID ? .safeExact : .reviewSuggested,
                            isSelected: autoSelect,
                            module: .deepUninstaller,
                            categoryKey: "App Support & Group Containers",
                            hostAppName: app.name,
                            hostAppPath: app.appURL.path,
                            vendorAliases: [app.bundleID, app.teamID ?? ""],
                            humanTitle: exp.title,
                            humanDescription: exp.description,
                            hoverImpactNote: exp.hoverImpact
                        ))
                        continue
                    }

                    let vendorTokenFromBID: String = {
                        let parts = bidLower.split(separator: ".")
                        return parts.count >= 2 && parts[1].count >= 4 ? String(parts[1]) : ""
                    }()
                    let looksLikeVendorParent = (!orgToken.isEmpty && eCompact.contains(orgToken))
                        || (!vendorTokenFromBID.isEmpty && eCompact.contains(vendorTokenFromBID))

                    if looksLikeVendorParent,
                       let children = try? FileManager.default.contentsOfDirectory(atPath: fullURL.path) {
                        for child in children {
                            let cCompact = child.lowercased().replacingOccurrences(of: " ", with: "")
                            if (nameToken.count >= 3 && cCompact.contains(nameToken)) || allKnownIDsLower.contains(where: { child.lowercased().contains($0) }) {
                                let targetURL = (!otherSameVendorAppExists && children.filter({ !$0.hasPrefix(".") }).count <= 1) ? fullURL : fullURL.appendingPathComponent(child)
                                let sz = PhysicalFileInspector.directoryPhysicalBytes(at: targetURL, maxEntries: 10_000)
                                let exp = HumanKnowledgeBase.explain(url: targetURL, L: innerL)
                                appendUnique(CleanupCandidate(
                                    url: targetURL,
                                    physicalBytes: sz,
                                    requiresAdmin: fuzzyDir.hasPrefix("/Library/") || !FileManager.default.isDeletableFile(atPath: targetURL.path),
                                    confidence: .reviewSuggested,
                                    isSelected: !otherSameVendorAppExists,
                                    module: .deepUninstaller,
                                    categoryKey: "Vendor Application Support",
                                    hostAppName: app.name,
                                    hostAppPath: app.appURL.path,
                                    vendorAliases: [app.bundleID, app.vendorOrgName ?? ""],
                                    humanTitle: exp.title,
                                    humanDescription: exp.description,
                                    hoverImpactNote: exp.hoverImpact
                                ))
                            }
                        }
                    }
                }
            }

            // 3. LaunchAgents, LaunchDaemons, `FrozenStartupVault` vaulted plists & `/Library/PrivilegedHelperTools`
            reporter?.report(
                0.80,
                innerL.tr("正在归集 Launchd 自启配置、休眠保险箱与特权 Helper...", "正在歸集 Launchd 自啟設定、休眠保險箱與特權 Helper...", "Collecting Launchd plists, Sleep Vault & PrivilegedHelperTools..."),
                force: true
            )
            let knownVendorHint = HumanKnowledgeBase.matchVendor(identifierOrPath: app.bundleID)
            let plistDirs = ["\(homeLib)/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"]
            for pDir in plistDirs {
                if reporter?.isCancelled == true { return [] }
                guard let entries = try? FileManager.default.contentsOfDirectory(atPath: pDir) else { continue }
                for entry in entries where entry.hasSuffix(".plist") && !entry.hasPrefix("com.apple.") {
                    let fullPath = "\(pDir)/\(entry)"
                    let dict = NSDictionary(contentsOfFile: fullPath)
                    let prog = (dict?["Program"] as? String) ?? ((dict?["ProgramArguments"] as? [String])?.first ?? "")
                    let progMatchesApp = !prog.isEmpty && prog.hasPrefix(app.appURL.path)
                    let idMatches = allKnownIDsLower.contains { entry.lowercased().hasPrefix($0) }
                    let knownVendorMatches: Bool = {
                        guard let kv = knownVendorHint,
                              let pv = HumanKnowledgeBase.matchVendor(identifierOrPath: "\(entry) \(prog)") else { return false }
                        return kv.app == pv.app
                    }()
                    let teamMatches = (!otherSameVendorAppExists && app.teamID != nil && !prog.isEmpty && Self.extractCodesignTeamID(for: prog) == app.teamID)

                    guard progMatchesApp || idMatches || knownVendorMatches || teamMatches else { continue }
                    let fullURL = URL(fileURLWithPath: fullPath)
                    let exp = HumanKnowledgeBase.explain(url: fullURL, L: innerL)
                    let exact = progMatchesApp || idMatches
                    appendUnique(CleanupCandidate(
                        url: fullURL,
                        physicalBytes: max(512, PhysicalFileInspector.physicalAllocatedBytes(for: fullURL).bytes),
                        requiresAdmin: pDir.hasPrefix("/Library/") || !FileManager.default.isDeletableFile(atPath: fullPath),
                        confidence: exact ? .safeExact : .reviewSuggested,
                        isSelected: exact || !otherSameVendorAppExists,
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

            // 3B. Also sweep any deep-frozen `.plist` inside `FrozenStartupVault/` belonging to this app!
            if let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let vaultJSON = appSup.appendingPathComponent("MacLimpar/frozen_startup_vault.json")
                if let vData = try? Data(contentsOf: vaultJSON),
                   let records = try? JSONDecoder().decode([VaultedPlistLedgerProbe].self, from: vData) {
                    for rec in records where FileManager.default.fileExists(atPath: rec.vaultedPlistPath) {
                        let dict = NSDictionary(contentsOfFile: rec.vaultedPlistPath)
                        let prog = (dict?["Program"] as? String) ?? ((dict?["ProgramArguments"] as? [String])?.first ?? "")
                        let progMatchesApp = !prog.isEmpty && prog.hasPrefix(app.appURL.path)
                        let idMatches = allKnownIDsLower.contains { rec.label.lowercased().hasPrefix($0) }
                        let knownVendorMatches: Bool = {
                            guard let kv = knownVendorHint,
                                  let pv = HumanKnowledgeBase.matchVendor(identifierOrPath: "\(rec.label) \(prog)") else { return false }
                            return kv.app == pv.app
                        }()
                        guard progMatchesApp || idMatches || knownVendorMatches else { continue }
                        let vURL = URL(fileURLWithPath: rec.vaultedPlistPath)
                        appendUnique(CleanupCandidate(
                            url: vURL,
                            physicalBytes: max(512, PhysicalFileInspector.physicalAllocatedBytes(for: vURL).bytes),
                            requiresAdmin: false,
                            confidence: .safeExact,
                            isSelected: !otherSameVendorAppExists,
                            module: .deepUninstaller,
                            categoryKey: "Vaulted Startup Plist",
                            hostAppName: app.name,
                            hostAppPath: app.appURL.path,
                            vendorAliases: [app.bundleID, rec.label],
                            humanTitle: innerL.tr("[休眠保险箱] \(rec.label) (.plist)", "[休眠保險箱] \(rec.label) (.plist)", "[Sleep Vault] \(rec.label) (.plist)"),
                            humanDescription: innerL.tr("此前被您休眠进保险箱的启动项（原位置：\(rec.originalPath)）", "此前被您休眠進保險箱的啟動項（原位置：\(rec.originalPath)）", "Previously frozen startup plist (original: \(rec.originalPath))"),
                            hoverImpactNote: innerL.tr("卸载主软件时一并移入垃圾桶，不留任何休眠配置死角。", "解除安裝主軟體時一併移入垃圾桶，不留任何休眠設定死角。", "Moves vaulted startup plist to Trash alongside the app.")
                        ))
                    }
                }
            }

            if let helpers = try? FileManager.default.contentsOfDirectory(atPath: "/Library/PrivilegedHelperTools") {
                for helper in helpers where !helper.hasPrefix("com.apple.") {
                    let hLower = helper.lowercased()
                    let helperPath = "/Library/PrivilegedHelperTools/\(helper)"
                    let idMatches = allKnownIDsLower.contains { hLower.hasPrefix($0) }
                    let knownVendorMatches: Bool = {
                        guard let kv = knownVendorHint,
                              let hv = HumanKnowledgeBase.matchVendor(identifierOrPath: helper) else { return false }
                        return kv.app == hv.app
                    }()
                    let teamMatches = (!otherSameVendorAppExists && app.teamID != nil && Self.extractCodesignTeamID(for: helperPath) == app.teamID)
                    guard idMatches || knownVendorMatches || teamMatches else { continue }

                    let hURL = URL(fileURLWithPath: helperPath)
                    appendUnique(CleanupCandidate(
                        url: hURL,
                        physicalBytes: max(512, PhysicalFileInspector.physicalAllocatedBytes(for: hURL).bytes),
                        requiresAdmin: true,
                        confidence: idMatches ? .safeExact : .reviewSuggested,
                        isSelected: idMatches || !otherSameVendorAppExists,
                        module: .deepUninstaller,
                        categoryKey: "Privileged Helper Tool",
                        hostAppName: app.name,
                        hostAppPath: app.appURL.path,
                        vendorAliases: [app.bundleID, helper],
                        humanTitle: innerL.tr("特权后台驻留助手 (\(helper))", "特權背景駐留助手 (\(helper))", "Privileged Helper (\(helper))"),
                        humanDescription: innerL.tr("软件安装到 /Library/PrivilegedHelperTools 的 root 特权组件", "軟體安裝到 /Library/PrivilegedHelperTools 的 root 特權元件", "Root helper binary installed in /Library/PrivilegedHelperTools"),
                        hoverImpactNote: innerL.tr("卸载软件时一并移入废纸篓可防止残留 root 助手继续常驻。", "解除安裝軟體時一併移入垃圾桶可防止殘留 root 助手繼續常駐。", "Move to Trash alongside the app so no root helper lingers.")
                    ))
                }
            }

            // 4. Supplement with SQLite-indexed `.pkg` BOM receipt leaf paths
            reporter?.report(
                0.94,
                innerL.tr("正在核对 .pkg 安装清单散落文件...", "正在核對 .pkg 安裝清單散落檔案...", "Checking .pkg receipt scatter paths..."),
                force: true
            )
            for pkgPath in pkgPaths where FileManager.default.fileExists(atPath: pkgPath) {
                if SafeTrashEngine.shared.isProtectedSystemPath(pkgPath) { continue }
                let lowerPkgPath = pkgPath.lowercased()
                let matchesLeafIdentity = allKnownIDsLower.contains(where: { lowerPkgPath.contains($0) })
                    || (nameToken.count >= 4 && lowerPkgPath.replacingOccurrences(of: " ", with: "").contains(nameToken))
                let url = URL(fileURLWithPath: pkgPath)
                let exp = HumanKnowledgeBase.explain(url: url, L: innerL)
                appendUnique(CleanupCandidate(
                    url: url,
                    physicalBytes: PhysicalFileInspector.directoryPhysicalBytes(at: url, maxEntries: 5_000),
                    requiresAdmin: !FileManager.default.isDeletableFile(atPath: pkgPath),
                    confidence: .reviewSuggested,
                    isSelected: matchesLeafIdentity && !otherSameVendorAppExists,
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

            reporter?.report(
                1.0,
                innerL.tr("「\(app.name)」周边归集完成（共 \(list.count) 项）", "「\(app.name)」周邊歸集完成（共 \(list.count) 項）", "Found \(list.count) item(s) for \(app.name)"),
                force: true
            )
            return list
        }) ?? []
    }

    /// Full-Spectrum Orphaned Leftovers Scanner across BOTH `~/Library` AND `/Library`!
    public func scanOrphanedLeftovers(reporter: JobProgressReporter? = nil) async -> [CleanupCandidate] {
        let installed = await discoverInstalledApps(reporter: reporter)
        if reporter?.isCancelled == true { return [] }
        reporter?.report(0.75, LocalizationManager.shared.tr("正在深度反查 ~/Library 与 /Library 全部孤立无主残留...", "正在深度反查 ~/Library 與 /Library 全部孤立無主殘留...", "Deep-scanning ~/Library & /Library for orphaned leftovers..."), force: true)

        var activeBIDs = Set<String>()
        for app in installed {
            activeBIDs.insert(app.bundleID.lowercased())
            for sub in app.embeddedSubBundleIDs {
                activeBIDs.insert(sub.lowercased())
            }
        }

        let L = LocalizationManager.shared
        let homeLib = "\(NSHomeDirectory())/Library"

        return (try? await ConcurrencyLimiter.shared.runUtility {
            var orphans: [CleanupCandidate] = []
            let scanTargets: [(dir: String, tier: ConfidenceTier)] = [
                ("\(homeLib)/Containers", .safeExact),
                ("\(homeLib)/Saved Application State", .safeExact),
                ("\(homeLib)/Caches", .safeExact),
                ("\(homeLib)/HTTPStorages", .safeExact),
                ("\(homeLib)/WebKit", .safeExact),
                ("\(homeLib)/Logs", .safeExact),
                ("\(homeLib)/Preferences", .reviewSuggested),
                ("\(homeLib)/Application Support", .reviewSuggested),
                ("\(homeLib)/LaunchAgents", .reviewSuggested),
                ("/Library/Caches", .safeExact),
                ("/Library/Logs", .safeExact),
                ("/Library/Preferences", .reviewSuggested),
                ("/Library/LaunchAgents", .reviewSuggested),
                ("/Library/LaunchDaemons", .reviewSuggested),
                ("/Library/PrivilegedHelperTools", .reviewSuggested)
            ]

            for (dir, defaultTier) in scanTargets {
                guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries {
                    let lower = entry.lowercased()
                    if lower.hasPrefix("com.apple.") || lower.hasPrefix("org.maclimpar") || lower.contains("maclimpar") || lower.contains("homebrew") {
                        continue
                    }

                    let stripped = lower
                        .replacingOccurrences(of: ".savedstate", with: "")
                        .replacingOccurrences(of: ".binarycookies", with: "")
                        .replacingOccurrences(of: ".plist", with: "")
                    let parts = stripped.split(separator: ".")
                    guard parts.count >= 3 else { continue }

                    let fullPath = "\(dir)/\(entry)"
                    if SafeTrashEngine.shared.isProtectedSystemPath(fullPath) { continue }
                    if AntiResurrectionStore.isMacLimparTombstoneFile(path: fullPath) { continue }

                    let hasHost = activeBIDs.contains { bid in
                        if stripped == bid || stripped.hasPrefix(bid + ".") || bid.hasPrefix(stripped + ".") {
                            return true
                        }
                        let bParts = bid.split(separator: ".")
                        return bParts.count >= 3 && parts.prefix(3) == bParts.prefix(3)
                    }
                    if hasHost { continue }

                    if (dir.hasSuffix("LaunchAgents") || dir.hasSuffix("LaunchDaemons")),
                       let dict = NSDictionary(contentsOfFile: fullPath) {
                        let prog = (dict["Program"] as? String) ?? ((dict["ProgramArguments"] as? [String])?.first ?? "")
                        if !prog.isEmpty && FileManager.default.fileExists(atPath: prog) {
                            continue
                        }
                    }

                    let url = URL(fileURLWithPath: fullPath)
                    let bytes = PhysicalFileInspector.directoryPhysicalBytes(at: url, maxEntries: 8_000)
                    if bytes == 0 && !dir.contains("Launch") && !dir.contains("Preferences") && !dir.contains("PrivilegedHelperTools") {
                        continue
                    }

                    let exp = HumanKnowledgeBase.explain(url: url, L: L)
                    let needsAdmin = dir.hasPrefix("/Library/") || !FileManager.default.isDeletableFile(atPath: fullPath)
                    orphans.append(CleanupCandidate(
                        url: url,
                        physicalBytes: max(bytes, 512),
                        requiresAdmin: needsAdmin,
                        confidence: defaultTier,
                        isSelected: (defaultTier == .safeExact && !needsAdmin),
                        module: .deepUninstaller,
                        categoryKey: "Orphaned Leftovers",
                        hostAppName: exp.hostAppHint ?? stripped,
                        vendorAliases: exp.aliases + [stripped, "orphan", "残留", "殘留"],
                        humanTitle: L.tr("[无主残留] \(exp.title)", "[無主殘留] \(exp.title)", "[Orphaned] \(exp.title)"),
                        humanDescription: L.tr("宿主主程序已不在本机 (\(stripped))，属卸载遗留项。", "宿主主程式已不在本機 (\(stripped))，屬解除安裝遺留項。", "Host app no longer installed (\(stripped)); leftover artifact."),
                        hoverImpactNote: exp.hoverImpact
                    ))
                }
            }
            return orphans.sorted { $0.physicalBytes > $1.physicalBytes }
        }) ?? []
    }

    public static func extractCodesignTeamID(for binaryOrBundlePath: String) -> String? {
        extractCodesignMeta(for: binaryOrBundlePath).teamID
    }

    public static func extractCodesignMeta(for binaryOrBundlePath: String) -> CodesignIdentityMeta {
        guard FileManager.default.fileExists(atPath: binaryOrBundlePath) else {
            return CodesignIdentityMeta(teamID: nil, vendorOrgName: nil)
        }
        guard let text = SafeSubprocessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["-dvv", binaryOrBundlePath],
            timeoutSeconds: 1.8,
            captureStderr: true
        ) else {
            return CodesignIdentityMeta(teamID: nil, vendorOrgName: nil)
        }

        var team: String? = nil
        var org: String? = nil
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("TeamIdentifier=") {
                let val = line.replacingOccurrences(of: "TeamIdentifier=", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                if val != "not set" && !val.isEmpty {
                    team = val
                }
            } else if org == nil && line.hasPrefix("Authority=Developer ID Application:") {
                var raw = line.replacingOccurrences(of: "Authority=Developer ID Application:", with: "").trimmingCharacters(in: .whitespaces)
                if let parenRange = raw.range(of: " (", options: .backwards) {
                    raw = String(raw[..<parenRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                }
                if !raw.isEmpty {
                    org = raw
                }
            }
        }
        return CodesignIdentityMeta(teamID: team, vendorOrgName: org)
    }
}
