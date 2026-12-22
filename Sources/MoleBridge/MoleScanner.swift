import Foundation
import MacLimparCore

public final class MoleScanner {
    public static let shared = MoleScanner()
    private init() {}

    public func scanSystemAndDevCaches(reporter: JobProgressReporter? = nil) async -> [CleanupCandidate] {
        let L = LocalizationManager.shared
        var discoveredPaths = Set<String>()
        var candidates: [CleanupCandidate] = []

        reporter?.report(0.08, L.tr("正在读取安全白名单与探测引擎规则...", "正在讀取安全白名單與探測引擎規則...", "Loading whitelist & probe rules..."), force: true)

        if let moleBin = MoleEngineManager.shared.status.executablePath {
            reporter?.report(0.15, L.tr("正在调用 Mole 只读预览模式 (MOLE_DRY_RUN=1)...", "正在呼叫 Mole 唯讀預覽模式 (MOLE_DRY_RUN=1)...", "Running Mole read-only dry-run probe..."), force: true)
            let cliPaths = (try? await ConcurrencyLimiter.shared.runUtility {
                self.probeMoleDryRunPaths(moleExecutable: moleBin)
            }) ?? []
            for p in cliPaths where !SafeTrashEngine.shared.isProtectedSystemPath(p) && !p.contains("/.Trash") {
                discoveredPaths.insert(p)
            }
        }

        if reporter?.isCancelled == true { return [] }

        let home = NSHomeDirectory()
        let wellKnownTargets: [String] = [
            "Library/Developer/Xcode/DerivedData",
            "Library/Developer/Xcode/iOS DeviceSupport",
            "Library/Caches/Google/Chrome",
            "Library/Caches/com.apple.Safari",
            "Library/Caches/Firefox",
            "Library/Caches/Homebrew",
            ".npm/_cacache",
            "Library/pnpm/store",
            ".bun/install/cache",
            "Library/Caches/CocoaPods",
            "Library/Caches/pip",
            "Library/Logs/DiagnosticReports"
        ]

        for rel in wellKnownTargets {
            let full = "\(home)/\(rel)"
            if FileManager.default.fileExists(atPath: full) {
                discoveredPaths.insert(full)
            }
        }

        let userCachesURL = URL(fileURLWithPath: "\(home)/Library/Caches")
        if let items = try? FileManager.default.contentsOfDirectory(at: userCachesURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for item in items {
                let name = item.lastPathComponent
                if name.lowercased().hasPrefix("com.apple.") || name.lowercased().contains("maclimpar") { continue }
                discoveredPaths.insert(item.path)
            }
        }

        let sortedPaths = Array(discoveredPaths).sorted()
        let total = max(1, sortedPaths.count)

        for (idx, path) in sortedPaths.enumerated() {
            if reporter?.isCancelled == true { return [] }
            if path.hasPrefix("\(home)/.Trash") { continue }
            let url = URL(fileURLWithPath: path)

            let frac = 0.25 + 0.72 * (Double(idx + 1) / Double(total))
            reporter?.report(frac, L.tr("正在计算缓存体积 (\(idx + 1)/\(total))：\(url.lastPathComponent)", "正在計算快取體積 (\(idx + 1)/\(total))：\(url.lastPathComponent)", "Measuring cache (\(idx + 1)/\(total)): \(url.lastPathComponent)"))

            let bytes = (try? await ConcurrencyLimiter.shared.runUtility {
                PhysicalFileInspector.directoryPhysicalBytes(at: url, maxEntries: 20_000)
            }) ?? 0
            if bytes < 64 * 1024 { continue }

            let exp = HumanKnowledgeBase.explain(url: url)
            let tier: ConfidenceTier = path.lowercased().contains("devicesupport") || path.lowercased().contains("pnpm/store")
                ? .reviewSuggested
                : .safeExact

            candidates.append(CleanupCandidate(
                url: url,
                physicalBytes: bytes,
                requiresAdmin: !FileManager.default.isDeletableFile(atPath: path),
                confidence: tier,
                module: .moleCleaner,
                categoryKey: exp.hostAppHint ?? "System & App Cache",
                hostAppName: exp.hostAppHint,
                vendorAliases: exp.aliases,
                humanTitle: exp.title,
                humanDescription: exp.description,
                hoverImpactNote: exp.hoverImpact
            ))
        }

        return candidates.sorted { $0.physicalBytes > $1.physicalBytes }
    }

    private func probeMoleDryRunPaths(moleExecutable: String) -> [String] {
        var found: [String] = []
        let home = NSHomeDirectory()

        for subcmd in [["clean", "--dry-run", "--debug"], ["installer", "--dry-run"]] {
            guard let raw = SafeSubprocessRunner.run(
                executable: moleExecutable,
                arguments: subcmd,
                extraEnv: ["MOLE_DRY_RUN": "1", "MOLE_TEST_NO_AUTH": "1"],
                timeoutSeconds: 8.0
            ) else { continue }

            let stripped = stripANSI(raw)
            for line in stripped.components(separatedBy: .newlines) {
                for extracted in extractUnixPaths(from: line, home: home) {
                    if FileManager.default.fileExists(atPath: extracted) {
                        found.append(extracted)
                    }
                }
            }
        }
        return found
    }

    private func stripANSI(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\u{001B}\\[[0-9;]*[A-Za-z]") else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private func extractUnixPaths(from line: String, home: String) -> [String] {
        var results: [String] = []
        let normalized = line.replacingOccurrences(of: "~/", with: "\(home)/")
        guard let regex = try? NSRegularExpression(pattern: #"(/Users/[^\s"'│]+|/Library/[^\s"'│]+)"#) else { return [] }
        let ns = normalized as NSString
        for match in regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
            let candidate = ns.substring(with: match.range)
                .trimmingCharacters(in: CharacterSet(charactersIn: ",.;:)"))
            results.append(candidate)
        }
        return results
    }
}
