import Foundation
import MacLimparCore

public struct ClamAVFinding: Identifiable, Hashable {
    public let id: UUID
    public let fileURL: URL
    public let signatureName: String

    public init(id: UUID = UUID(), fileURL: URL, signatureName: String) {
        self.id = id
        self.fileURL = fileURL
        self.signatureName = signatureName
    }
}

/// Module 6: Optional On-Demand ClamAV Plugin (Never pre-installed, 0 background daemon).
/// Explicitly discloses that ClamAV focuses on mail-gateway/cross-platform signatures and is NOT a real-time Endpoint Security blocker.
public final class ClamAVScanner: ObservableObject {
    public static let shared = ClamAVScanner()

    @Published public private(set) var detectedBinaryPath: String?
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var findings: [ClamAVFinding] = []
    @Published public private(set) var lastLogSummary: String = ""

    private init() {
        refreshInstallationStatus()
    }

    public func refreshInstallationStatus() {
        for candidate in ["/opt/homebrew/bin/clamscan", "/usr/local/bin/clamscan"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                detectedBinaryPath = candidate
                return
            }
        }
        detectedBinaryPath = nil
    }

    @MainActor
    public func scanDirectory(_ targetURL: URL) async -> [CleanupCandidate] {
        refreshInstallationStatus()
        guard let bin = detectedBinaryPath, !isRunning else { return [] }
        isRunning = true
        findings = []
        lastLogSummary = LocalizationManager.shared.tr("正在以低优先级按需调用本机 clamscan...", "正在以低優先級按需呼叫本機 clamscan...", "Running local clamscan on low-priority queue...")
        defer { isRunning = false }

        let result: ([ClamAVFinding], String) = (try? await ConcurrencyLimiter.shared.runUtility {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["-r", "--infected", "--no-summary", targetURL.path]
            proc.qualityOfService = .utility

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()

            let output = String(data: data, encoding: .utf8) ?? ""
            var hits: [ClamAVFinding] = []
            for line in output.components(separatedBy: .newlines) where line.hasSuffix(" FOUND") {
                let parts = line.components(separatedBy: ": ")
                if parts.count >= 2 {
                    let fPath = parts[0]
                    let sig = parts[1].replacingOccurrences(of: " FOUND", with: "")
                    hits.append(ClamAVFinding(fileURL: URL(fileURLWithPath: fPath), signatureName: sig))
                }
            }
            return (hits, output)
        }) ?? ([], "")

        self.findings = result.0
        let L = LocalizationManager.shared
        self.lastLogSummary = result.0.isEmpty
            ? L.tr("扫描完成：指定目录未命中已知 ClamAV 威胁特征。", "掃描完成：指定目錄未命中已知 ClamAV 威脅特徵。", "Scan finished: 0 known ClamAV threat signatures found.")
            : L.tr("发现 \(result.0.count) 个命中特征文件，请核对预览列表后移入废纸篓隔离。", "發現 \(result.0.count) 個命中特徵檔案，請核對預覽列表後移入垃圾桶隔離。", "Found \(result.0.count) signature matches; review before moving to Trash.")

        return result.0.map { hit in
            let sz = PhysicalFileInspector.physicalAllocatedBytes(for: hit.fileURL).bytes
            return CleanupCandidate(
                url: hit.fileURL,
                physicalBytes: sz,
                confidence: .reviewSuggested,
                isSelected: false,
                module: .clamAVScanner,
                categoryKey: "ClamAV Signature Match",
                vendorAliases: [hit.signatureName, "virus", "malware", "clamav"],
                humanTitle: "⚠️ \(hit.fileURL.lastPathComponent) [\(hit.signatureName)]",
                humanDescription: L.tr("命中 ClamAV 特征库：\(hit.signatureName)", "命中 ClamAV 特徵庫：\(hit.signatureName)", "Matched ClamAV signature: \(hit.signatureName)"),
                hoverImpactNote: L.tr("ClamAV 偏重通用与邮件附件特征（偶有宏/破解工具误报）。移入废纸篓不会立即销毁文件，需要时仍可还原。", "ClamAV 偏重通用與郵件附件特徵（偶有巨集/工具誤報）。移入垃圾桶不會立即銷毀檔案，需要時仍可還原。", "ClamAV focuses on mail/cross-platform signatures; trashing isolates the file safely without permanent rm -rf.")
            )
        }
    }
}
