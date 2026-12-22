import Foundation
import MacLimparCore

public struct DiskAnalysisReport {
    public let largeFiles: [CleanupCandidate]
    public let largeFolders: [CleanupCandidate]
    public let staleFiles: [CleanupCandidate]
    public let installers: [CleanupCandidate]

    public init(largeFiles: [CleanupCandidate], largeFolders: [CleanupCandidate], staleFiles: [CleanupCandidate], installers: [CleanupCandidate]) {
        self.largeFiles = largeFiles
        self.largeFolders = largeFolders
        self.staleFiles = staleFiles
        self.installers = installers
    }
}

/// Module 5: True Physical Disk Space Analyzer (`totalFileAllocatedSizeKey`).
/// Immune to sparse-file exaggeration and un-downloaded iCloud Drive placeholders.
public final class PhysicalDiskAnalyzer {
    public static let shared = PhysicalDiskAnalyzer()
    private let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]

    private init() {}

    public func analyze(
        root: URL = URL(fileURLWithPath: NSHomeDirectory()),
        minLargeFileBytes: Int64 = 50 * 1024 * 1024,
        staleDaysThreshold: Int = 180,
        topN: Int = 80,
        reporter: JobProgressReporter? = nil
    ) async -> DiskAnalysisReport {
        reporter?.report(0.12, LocalizationManager.shared.tr("正在统计真实物理磁盘块 (totalFileAllocatedSizeKey)...", "正在統計真實物理磁碟區塊 (totalFileAllocatedSizeKey)...", "Measuring physical disk blocks (excluding iCloud stubs)..."), force: true)
        let L = LocalizationManager.shared
        let staleCutoff = Date().addingTimeInterval(-Double(staleDaysThreshold) * 86_400)

        return (try? await ConcurrencyLimiter.shared.runUtility {
            var largeFiles: [CleanupCandidate] = []
            var staleFiles: [CleanupCandidate] = []
            var installers: [CleanupCandidate] = []
            var topLevelFolderTotals: [URL: Int64] = [:]

            let keys: [URLResourceKey] = [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .totalFileAllocatedSizeKey,
                .fileAllocatedSizeKey,
                .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey,
                .contentAccessDateKey,
                .contentModificationDateKey
            ]

            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else {
                return DiskAnalysisReport(largeFiles: [], largeFolders: [], staleFiles: [], installers: [])
            }

            let rootComponentsCount = root.pathComponents.count

            var scannedCount = 0
            for case let url as URL in enumerator {
                if reporter?.isCancelled == true { break }
                scannedCount += 1
                if scannedCount % 400 == 0 {
                    let frac = min(0.94, 0.15 + Double(scannedCount) / 45_000.0)
                    reporter?.report(frac, url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent)
                }
                if url.path.contains("/.Trash") {
                    enumerator.skipDescendants()
                    continue
                }
                let info = PhysicalFileInspector.physicalAllocatedBytes(for: url)
                if info.isICloudPlaceholder || info.bytes <= 0 { continue }

                // Roll up physical bytes into 1st/2nd-level child folders under `root`
                let comps = url.pathComponents
                if comps.count > rootComponentsCount + 1 {
                    let folderComps = Array(comps.prefix(min(comps.count - 1, rootComponentsCount + 2)))
                    let folderURL = NSURL.fileURL(withPathComponents: folderComps) ?? root
                    topLevelFolderTotals[folderURL, default: 0] += info.bytes
                }

                let ext = url.pathExtension.lowercased()
                let exp = HumanKnowledgeBase.explain(url: url, L: L)

                if self.installerExtensions.contains(ext) {
                    installers.append(CleanupCandidate(
                        url: url, physicalBytes: info.bytes, confidence: .safeExact, isSelected: false,
                        module: .diskAnalyzer, categoryKey: "Installers",
                        hostAppName: exp.hostAppHint, vendorAliases: exp.aliases + ["dmg", "pkg", "installer"],
                        humanTitle: exp.title, humanDescription: exp.description,
                        hoverImpactNote: exp.hoverImpact, lastAccessedAt: info.lastAccess
                    ))
                }

                if info.bytes >= minLargeFileBytes {
                    largeFiles.append(CleanupCandidate(
                        url: url, physicalBytes: info.bytes, confidence: .reviewSuggested, isSelected: false,
                        module: .diskAnalyzer, categoryKey: "Large Files",
                        hostAppName: exp.hostAppHint, vendorAliases: exp.aliases + [ext],
                        humanTitle: exp.title, humanDescription: exp.description,
                        hoverImpactNote: L.tr("真实物理磁盘占用大文件（已排除 iCloud 未下载占位符）；建议确认不再需要后移入废纸篓。", "真實物理磁碟佔用大檔案（已排除 iCloud 未下載佔位符）；建議確認不再需要後移入垃圾桶。", "True physical allocated large file (excludes iCloud placeholders); review before moving to Trash."),
                        lastAccessedAt: info.lastAccess
                    ))
                }

                if info.bytes >= 20 * 1024 * 1024, let lastUsed = info.lastAccess, lastUsed < staleCutoff {
                    staleFiles.append(CleanupCandidate(
                        url: url, physicalBytes: info.bytes, confidence: .reviewSuggested, isSelected: false,
                        module: .diskAnalyzer, categoryKey: "Stale Files",
                        hostAppName: exp.hostAppHint, vendorAliases: exp.aliases + ["stale", "old"],
                        humanTitle: exp.title,
                        humanDescription: L.tr("超过 \(staleDaysThreshold) 天未打开过的陈旧文件", "超過 \(staleDaysThreshold) 天未開啟過的陳舊檔案", "Unopened for more than \(staleDaysThreshold) days"),
                        hoverImpactNote: exp.hoverImpact, lastAccessedAt: lastUsed
                    ))
                }
            }

            let folderCandidates: [CleanupCandidate] = topLevelFolderTotals
                .sorted { $0.value > $1.value }
                .prefix(topN)
                .map { (fURL, bytes) in
                    let exp = HumanKnowledgeBase.explain(url: fURL, L: L)
                    return CleanupCandidate(
                        url: fURL, physicalBytes: bytes, confidence: .reviewSuggested, isSelected: false,
                        module: .diskAnalyzer, categoryKey: "Large Folders",
                        hostAppName: exp.hostAppHint, vendorAliases: exp.aliases,
                        humanTitle: exp.title, humanDescription: exp.description,
                        hoverImpactNote: L.tr("⚠️ 这是整个文件夹汇总，建议点击右侧放大镜在 Finder 中查看内部明细，谨慎整夹移入废纸篓。", "⚠️ 這是整個資料夾彙總，建議點擊右側放大鏡在 Finder 中查看內部明細，謹慎整夾移入垃圾桶。", "⚠️ Aggregated directory total; reveal in Finder to inspect contents before trashing the entire folder.")
                    )
                }

            return DiskAnalysisReport(
                largeFiles: Array(largeFiles.sorted { $0.physicalBytes > $1.physicalBytes }.prefix(topN)),
                largeFolders: folderCandidates,
                staleFiles: Array(staleFiles.sorted { $0.physicalBytes > $1.physicalBytes }.prefix(topN)),
                installers: installers.sorted { $0.physicalBytes > $1.physicalBytes }
            )
        }) ?? DiskAnalysisReport(largeFiles: [], largeFolders: [], staleFiles: [], installers: [])
    }
}
