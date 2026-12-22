import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Codable {
    case followSystem = "system"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case english = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followSystem: return "跟随系统 / System"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .english: return "English"
        }
    }
}

public enum ModuleIdentifier: String, CaseIterable, Identifiable, Codable {
    case smartCheckup = "smart_checkup"
    case moleCleaner = "mole_cleaner"
    case deepUninstaller = "deep_uninstaller"
    case startupAndBg = "startup_bg"
    case dedupAndSimilar = "dedup_similar"
    case docSnapshots = "doc_snapshots"
    case diskAnalyzer = "disk_analyzer"
    case clamAVScanner = "clamav_scanner"
    case settings = "settings"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .smartCheckup: return "wand.and.stars"
        case .moleCleaner: return "sparkles.rectangle.stack.fill"
        case .deepUninstaller: return "trash.slash.fill"
        case .startupAndBg: return "bolt.shield.fill"
        case .dedupAndSimilar: return "square.on.square.badge.person.crop"
        case .docSnapshots: return "clock.arrow.circlepath"
        case .diskAnalyzer: return "externaldrive.fill.badge.timemachine"
        case .clamAVScanner: return "checkmark.shield.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

public enum ConfidenceTier: String, Codable {
    case safeExact = "safe_exact"
    case reviewSuggested = "review_suggested"
    case apfsSharedClone = "apfs_clone"
}

public enum CandidateDeltaKind: String, Codable, Hashable {
    case unchanged = "unchanged"
    case newlyAdded = "newly_added"
    case sizeIncreased = "size_increased"
}

public struct CleanupCandidate: Identifiable, Hashable, Codable {
    public let id: UUID
    public let url: URL
    public let physicalBytes: Int64
    public let isAPFSClone: Bool
    public let requiresAdmin: Bool
    public let confidence: ConfidenceTier
    public var isSelected: Bool
    public let module: ModuleIdentifier
    public let categoryKey: String
    public let hostAppName: String?
    public let hostAppPath: String?
    public let vendorAliases: [String]
    public let humanTitle: String
    public let humanDescription: String
    public let hoverImpactNote: String
    public let lastAccessedAt: Date?
    public var deltaKind: CandidateDeltaKind
    public var deltaBytes: Int64

    public init(
        id: UUID = UUID(),
        url: URL,
        physicalBytes: Int64,
        isAPFSClone: Bool = false,
        requiresAdmin: Bool = false,
        confidence: ConfidenceTier,
        isSelected: Bool? = nil,
        module: ModuleIdentifier,
        categoryKey: String,
        hostAppName: String? = nil,
        hostAppPath: String? = nil,
        vendorAliases: [String] = [],
        humanTitle: String,
        humanDescription: String,
        hoverImpactNote: String,
        lastAccessedAt: Date? = nil,
        deltaKind: CandidateDeltaKind = .unchanged,
        deltaBytes: Int64 = 0
    ) {
        self.id = id
        self.url = url
        self.physicalBytes = physicalBytes
        self.isAPFSClone = isAPFSClone
        self.requiresAdmin = requiresAdmin
        self.confidence = confidence
        if let explicit = isSelected {
            self.isSelected = explicit
        } else {
            self.isSelected = (confidence == .safeExact && !isAPFSClone)
        }
        self.module = module
        self.categoryKey = categoryKey
        self.hostAppName = hostAppName
        self.hostAppPath = hostAppPath
        self.vendorAliases = vendorAliases
        self.humanTitle = humanTitle
        self.humanDescription = humanDescription
        self.hoverImpactNote = hoverImpactNote
        self.lastAccessedAt = lastAccessedAt
        self.deltaKind = deltaKind
        self.deltaBytes = deltaBytes
    }

    public func matchesSearch(_ rawQuery: String) -> Bool {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if humanTitle.lowercased().contains(q) { return true }
        if humanDescription.lowercased().contains(q) { return true }
        if url.path.lowercased().contains(q) { return true }
        if let host = hostAppName?.lowercased(), host.contains(q) { return true }
        if deltaKind == .newlyAdded && (q == "new" || q.contains("新增")) { return true }
        if deltaKind == .sizeIncreased && (q == "delta" || q.contains("增") || q.contains("grow")) { return true }
        return vendorAliases.contains { $0.lowercased().contains(q) }
    }
}

/// Per-module persisted scan summary & delta comparison against previous run.
public struct ModuleScanMeta: Identifiable, Codable, Hashable {
    public var id: String { moduleRaw }
    public let moduleRaw: String
    public let lastScannedAt: Date
    public let totalBytes: Int64
    public let itemCount: Int
    public let hasPreviousBaseline: Bool
    public let netDeltaBytes: Int64
    public let newItemsCount: Int
    public let removedItemsCount: Int

    public init(
        moduleRaw: String,
        lastScannedAt: Date,
        totalBytes: Int64,
        itemCount: Int,
        hasPreviousBaseline: Bool,
        netDeltaBytes: Int64,
        newItemsCount: Int,
        removedItemsCount: Int
    ) {
        self.moduleRaw = moduleRaw
        self.lastScannedAt = lastScannedAt
        self.totalBytes = totalBytes
        self.itemCount = itemCount
        self.hasPreviousBaseline = hasPreviousBaseline
        self.netDeltaBytes = netDeltaBytes
        self.newItemsCount = newItemsCount
        self.removedItemsCount = removedItemsCount
    }
}

/// Persisted Smart Health Checkup history record with signed delta against previous checkup.
public struct CheckupHistoryRecord: Identifiable, Codable, Hashable {
    public let id: String
    public let runAt: Date
    public let totalReclaimableBytes: Int64
    public let cacheBytes: Int64
    public let orphanBytes: Int64
    public let installerBytes: Int64
    public let startupCount: Int
    public let keepAliveCount: Int
    public let overrideRiskCount: Int
    public let netDeltaVsPrevBytes: Int64?

    public init(
        id: String,
        runAt: Date,
        totalReclaimableBytes: Int64,
        cacheBytes: Int64,
        orphanBytes: Int64,
        installerBytes: Int64,
        startupCount: Int,
        keepAliveCount: Int,
        overrideRiskCount: Int,
        netDeltaVsPrevBytes: Int64?
    ) {
        self.id = id
        self.runAt = runAt
        self.totalReclaimableBytes = totalReclaimableBytes
        self.cacheBytes = cacheBytes
        self.orphanBytes = orphanBytes
        self.installerBytes = installerBytes
        self.startupCount = startupCount
        self.keepAliveCount = keepAliveCount
        self.overrideRiskCount = overrideRiskCount
        self.netDeltaVsPrevBytes = netDeltaVsPrevBytes
    }
}

public struct TrashAuditRecord: Identifiable, Codable {
    public let id: String
    public let originalPath: String
    public let trashedPath: String
    public let originalUID: UInt32
    public let originalGID: UInt32
    public let originalMode: UInt16
    public let byteSize: Int64
    public let deletedAt: Date
    public let moduleRaw: String

    public init(
        id: String,
        originalPath: String,
        trashedPath: String,
        originalUID: UInt32,
        originalGID: UInt32,
        originalMode: UInt16,
        byteSize: Int64,
        deletedAt: Date,
        moduleRaw: String
    ) {
        self.id = id
        self.originalPath = originalPath
        self.trashedPath = trashedPath
        self.originalUID = originalUID
        self.originalGID = originalGID
        self.originalMode = originalMode
        self.byteSize = byteSize
        self.deletedAt = deletedAt
        self.moduleRaw = moduleRaw
    }
}
