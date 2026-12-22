import SwiftUI
import AppKit
import MacLimparCore

public enum MacLimparTheme {
    /// Portuguese Azulejo Sapphire Blue & Luminous Amber Gold palette
    public static let azulejoDeep = Color(red: 0.08, green: 0.22, blue: 0.42)
    public static let azulejoBlue = Color(red: 0.14, green: 0.40, blue: 0.68)
    public static let amberGold   = Color(red: 0.89, green: 0.60, blue: 0.18)
    public static let emeraldSafe = Color(red: 0.12, green: 0.66, blue: 0.45)
    public static let coralAlert  = Color(red: 0.88, green: 0.32, blue: 0.28)

    public static let heroGradient = LinearGradient(
        colors: [
            Color(red: 0.07, green: 0.19, blue: 0.36),
            Color(red: 0.13, green: 0.34, blue: 0.58)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let cachedBrandIcon: NSImage? = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("AppIcon.png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        let devPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/AppIcon.png")
        return NSImage(contentsOf: devPath)
    }()
}

/// Displays the custom Portuguese Azulejo & Golden Wave MacLimpar logo.
public struct AppBrandLogoView: View {
    public var size: CGFloat = 40

    public init(size: CGFloat = 40) {
        self.size = size
    }

    public var body: some View {
        if let icon = MacLimparTheme.cachedBrandIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(MacLimparTheme.heroGradient)
                Image(systemName: "sparkles")
                    .font(.system(size: size * 0.48, weight: .bold))
                    .foregroundColor(MacLimparTheme.amberGold)
            }
            .frame(width: size, height: size)
        }
    }
}

/// Modern translucent Bento card container with crisp border & subtle elevation.
public struct BentoCard<Content: View>: View {
    public var padding: CGFloat
    public let content: Content

    public init(padding: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(NSColor.controlBackgroundColor).opacity(0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, x: 0, y: 2)
    }
}

/// Animated Circular Progress Ring for CPU, Memory, Disk & Checkup metrics.
public struct CircularMetricRing: View {
    public let title: String
    public let centerText: String
    public let subtitle: String
    public let fraction: Double
    public let tint: Color

    public init(title: String, centerText: String, subtitle: String, fraction: Double, tint: Color) {
        self.title = title
        self.centerText = centerText
        self.subtitle = subtitle
        self.fraction = min(1.0, max(0.0, fraction))
        self.tint = tint
    }

    public var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .stroke(tint.opacity(0.15), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.35), value: fraction)
                Text(centerText)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
            }
            .frame(width: 54, height: 54)

            Text(title)
                .font(.caption.weight(.semibold))
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Pure stateless sine-wave liquid fill shape rising from the bottom (0% -> 100%).
public struct LiquidWaveShape: Shape {
    public var progress: Double
    public var phase: Double
    public var amplitude: CGFloat

    public init(progress: Double, phase: Double, amplitude: CGFloat = 2.4) {
        self.progress = min(1.0, max(0.0, progress))
        self.phase = phase
        self.amplitude = amplitude
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        let waterTopY = rect.height * CGFloat(1.0 - progress)
        path.move(to: CGPoint(x: 0, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: waterTopY))

        let width = max(1.0, rect.width)
        var x: CGFloat = 0
        while x <= width {
            let rel = Double(x / width)
            let angle = rel * Double.pi * 2.0 + phase
            let y = waterTopY + CGFloat(sin(angle)) * amplitude
            path.addLine(to: CGPoint(x: x, y: y))
            x += 2.0
        }

        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.closeSubpath()
        return path
    }
}

/// Dual-Layer macOS Memory Gauge:
/// - Outer Ring: Total allocated memory capacity ratio (`usedGB / totalGB`)
/// - Inner Liquid Sphere: Rising water level driven by real XNU Kernel Memory Pressure (`1=Green`, `2=Amber`, `4=Red`)!
public struct MemoryPressureLiquidGauge: View {
    public let title: String
    public let capacityFraction: Double
    public let pressureFraction: Double
    public let pressureLevel: Int
    public let usedSummary: String
    public let pressureLabel: String
    public let wavePhase: Double
    public let hoverDetail: String

    public init(
        title: String,
        capacityFraction: Double,
        pressureFraction: Double,
        pressureLevel: Int,
        usedSummary: String,
        pressureLabel: String,
        wavePhase: Double,
        hoverDetail: String
    ) {
        self.title = title
        self.capacityFraction = min(1.0, max(0.0, capacityFraction))
        self.pressureFraction = min(1.0, max(0.0, pressureFraction))
        self.pressureLevel = pressureLevel
        self.usedSummary = usedSummary
        self.pressureLabel = pressureLabel
        self.wavePhase = wavePhase
        self.hoverDetail = hoverDetail
    }

    private var pressureColor: Color {
        if pressureLevel >= 4 || pressureFraction >= 0.80 {
            return MacLimparTheme.coralAlert
        } else if pressureLevel == 2 || pressureFraction >= 0.55 {
            return MacLimparTheme.amberGold
        } else {
            return MacLimparTheme.emeraldSafe
        }
    }

    public var body: some View {
        VStack(spacing: 5) {
            ZStack {
                ZStack {
                    Circle()
                        .fill(pressureColor.opacity(0.08))

                    LiquidWaveShape(progress: pressureFraction, phase: wavePhase + 1.6, amplitude: 2.0)
                        .fill(pressureColor.opacity(0.28))

                    LiquidWaveShape(progress: pressureFraction, phase: wavePhase, amplitude: 2.4)
                        .fill(
                            LinearGradient(
                                colors: [pressureColor.opacity(0.75), pressureColor.opacity(0.45)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    VStack(spacing: 0) {
                        Text("\(Int(pressureFraction * 100))%")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                        Text(pressureLabel)
                            .font(.system(size: 8, weight: .bold))
                            .opacity(0.88)
                    }
                }
                .frame(width: 42, height: 42)
                .clipShape(Circle())
                .animation(.easeInOut(duration: 0.55), value: pressureFraction)

                Circle()
                    .stroke(MacLimparTheme.azulejoBlue.opacity(0.16), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: capacityFraction)
                    .stroke(MacLimparTheme.azulejoBlue, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.35), value: capacityFraction)
            }
            .frame(width: 54, height: 54)

            Text(title)
                .font(.caption.weight(.semibold))
            Text(usedSummary)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .help(hoverDetail)
        .onHover { inside in
            if inside {
                AppState.shared.setHoverExplanation(title: title, detail: hoverDetail)
            } else {
                AppState.shared.clearHoverExplanation(matchingTitle: title)
            }
        }
    }
}

/// Smooth capsule progress bar with Azulejo blue-gold gradient.
public struct SmoothProgressBar: View {
    public let fraction: Double
    public var height: CGFloat = 7

    public init(fraction: Double, height: CGFloat = 7) {
        self.fraction = min(1.0, max(0.02, fraction))
        self.height = height
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [MacLimparTheme.azulejoBlue, MacLimparTheme.amberGold],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(height, geo.size.width * fraction))
                    .animation(.easeOut(duration: 0.2), value: fraction)
            }
        }
        .frame(height: height)
    }
}

/// Live inline progress banner shown automatically at the top of any module page while its background job is running or queued!
public struct ModuleInlineProgressBanner: View {
    public let module: ModuleIdentifier
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var L = LocalizationManager.shared

    public init(module: ModuleIdentifier) {
        self.module = module
    }

    public var body: some View {
        if let job = taskCenter.runningOrQueuedJob(for: module) {
            BentoCard(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: job.status == .queued ? "hourglass" : "rays")
                            .foregroundColor(MacLimparTheme.amberGold)
                        Text(job.title)
                            .font(.subheadline.bold())
                        if job.status == .queued {
                            Text(L.tr("排队等待中", "排隊等待中", "Queued"))
                                .font(.caption2.bold())
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(MacLimparTheme.amberGold.opacity(0.18))
                                .foregroundColor(MacLimparTheme.amberGold)
                                .clipShape(Capsule())
                        } else {
                            Text("\(Int(job.progress * 100))%")
                                .font(.caption.monospacedDigit().bold())
                                .foregroundColor(MacLimparTheme.azulejoBlue)
                        }
                        Spacer()
                        Text(L.tr("可自由切换页面，扫描将在后台继续", "可自由切換頁面，掃描將在背景繼續", "Safe to switch tabs; runs in background"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Button {
                            taskCenter.cancelJob(job.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L.tr("取消此扫描任务", "取消此掃描任務", "Cancel this scan task"))
                    }
                    SmoothProgressBar(fraction: job.status == .queued ? 0.04 : job.progress, height: 7)
                    Text(job.stepDetail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

/// Persisted scan timestamp & net Delta comparison strip shown at the top of scan modules!
public struct ModuleScanHistoryBar: View {
    public let module: ModuleIdentifier
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared

    public init(module: ModuleIdentifier) {
        self.module = module
    }

    public var body: some View {
        if let meta = appState.moduleScanMetas[module] {
            HStack(spacing: 10) {
                Image(systemName: "clock.badge.checkmark")
                    .foregroundColor(MacLimparTheme.azulejoBlue)
                    .font(.caption)

                Text(L.tr(
                    "上次扫描：\(meta.lastScannedAt.formatted(date: .abbreviated, time: .shortened))（已自动载入 \(meta.itemCount) 项记录）",
                    "上次掃描：\(meta.lastScannedAt.formatted(date: .abbreviated, time: .shortened))（已自動載入 \(meta.itemCount) 項紀錄）",
                    "Last scan: \(meta.lastScannedAt.formatted(date: .abbreviated, time: .shortened)) (\(meta.itemCount) cached items loaded)"
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                if meta.hasPreviousBaseline {
                    deltaSummaryPill(meta)

                    if meta.newItemsCount > 0 {
                        Button {
                            appState.globalSearchText = L.tr("新增", "新增", "new")
                        } label: {
                            Text(L.tr("🆕 新增 \(meta.newItemsCount) 项（点此筛选）", "🆕 新增 \(meta.newItemsCount) 項（點此篩選）", "🆕 \(meta.newItemsCount) new (click to filter)"))
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 2.5)
                                .background(MacLimparTheme.coralAlert.opacity(0.14))
                                .foregroundColor(MacLimparTheme.coralAlert)
                                .clipShape(Capsule())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if meta.removedItemsCount > 0 {
                        Text(L.tr("已清理消失 \(meta.removedItemsCount) 项", "已清理消失 \(meta.removedItemsCount) 項", "\(meta.removedItemsCount) removed since prev"))
                            .font(.caption2)
                            .foregroundColor(MacLimparTheme.emeraldSafe)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MacLimparTheme.azulejoBlue.opacity(0.06)))
        }
    }

    @ViewBuilder
    private func deltaSummaryPill(_ meta: ModuleScanMeta) -> some View {
        let absBytes = abs(meta.netDeltaBytes)
        let sz = ByteCountFormatter.string(fromByteCount: absBytes, countStyle: .file)
        if meta.netDeltaBytes > 65_536 {
            Text(L.tr("📈 较前次 +\(sz)", "📈 較前次 +\(sz)", "📈 +\(sz) vs prev"))
                .font(.caption2.bold())
                .padding(.horizontal, 8).padding(.vertical, 2.5)
                .background(MacLimparTheme.amberGold.opacity(0.18))
                .foregroundColor(MacLimparTheme.amberGold)
                .clipShape(Capsule())
        } else if meta.netDeltaBytes < -65_536 {
            Text(L.tr("📉 较前次 −\(sz)", "📉 較前次 −\(sz)", "📉 −\(sz) vs prev"))
                .font(.caption2.bold())
                .padding(.horizontal, 8).padding(.vertical, 2.5)
                .background(MacLimparTheme.emeraldSafe.opacity(0.16))
                .foregroundColor(MacLimparTheme.emeraldSafe)
                .clipShape(Capsule())
        } else {
            Text(L.tr("⚖️ 与前次基本持平", "⚖️ 與前次基本持平", "⚖️ Unchanged vs prev"))
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 2.5)
                .background(Color.primary.opacity(0.07))
                .foregroundColor(.secondary)
                .clipShape(Capsule())
        }
    }
}

public struct RealFileIconView: View {
    public let path: String
    public let hostAppPath: String?
    public var size: CGFloat = 28

    public init(path: String, hostAppPath: String? = nil, size: CGFloat = 28) {
        self.path = path
        self.hostAppPath = hostAppPath
        self.size = size
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)

            if let host = hostAppPath, host != path {
                Image(nsImage: NSWorkspace.shared.icon(forFile: host))
                    .resizable()
                    .frame(width: size * 0.46, height: size * 0.46)
                    .background(Circle().fill(Color(NSColor.windowBackgroundColor)))
            }
        }
    }
}

public struct HoverExplainBadge: View {
    public let label: String
    public let color: Color
    public let tooltipTitle: String
    public let tooltipBody: String

    public init(label: String, color: Color, tooltipTitle: String, tooltipBody: String) {
        self.label = label
        self.color = color
        self.tooltipTitle = tooltipTitle
        self.tooltipBody = tooltipBody
    }

    public var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14))
            .foregroundColor(color)
            .clipShape(Capsule())
            .help("\(tooltipTitle)：\(tooltipBody)")
            .onHover { inside in
                if inside {
                    AppState.shared.setHoverExplanation(title: tooltipTitle, detail: tooltipBody)
                } else {
                    AppState.shared.clearHoverExplanation(matchingTitle: tooltipTitle)
                }
            }
    }
}

public struct UniversalSearchHeader: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared
    public let placeholder: String
    public var showConfidencePills: Bool = true

    public init(placeholder: String, showConfidencePills: Bool = true) {
        self.placeholder = placeholder
        self.showConfidencePills = showConfidencePills
    }

    public var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(MacLimparTheme.azulejoBlue)
                TextField(placeholder, text: $appState.globalSearchText)
                    .textFieldStyle(.plain)
                if !appState.globalSearchText.isEmpty {
                    Button {
                        appState.globalSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(NSColor.controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 1))

            if showConfidencePills {
                Toggle(isOn: $appState.showSelectedOnly) {
                    Text(L.tr("仅看已勾选", "僅看已勾選", "Selected Only"))
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)
            }
        }
    }
}

public struct HumanCandidateRow: View {
    public let item: CleanupCandidate
    public let onToggle: () -> Void
    @ObservedObject var L = LocalizationManager.shared

    public init(item: CleanupCandidate, onToggle: @escaping () -> Void) {
        self.item = item
        self.onToggle = onToggle
    }

    public var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(item.isSelected ? MacLimparTheme.azulejoBlue : .secondary.opacity(0.6))
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.hoverImpactNote)

            RealFileIconView(path: item.url.path, hostAppPath: item.hostAppPath, size: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.humanTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    confidenceBadge
                    deltaBadge
                    if item.requiresAdmin {
                        HoverExplainBadge(
                            label: L.tr("需单次授权", "需單次授權", "Admin Prompt"),
                            color: MacLimparTheme.amberGold,
                            tooltipTitle: L.tr("系统目录单次授权说明", "系統目錄單次授權說明", "System Directory Single Prompt"),
                            tooltipBody: L.tr("位于系统 /Library 目录；确认移入废纸篓时仅合并弹出一次管理员密码框，零常驻守护进程。", "位於系統 /Library 目錄；確認移入垃圾桶時僅合併彈出一次管理員密碼框，零常駐守護行程。", "Located in /Library; prompts once for admin approval when trashing.")
                        )
                    }
                }
                Text(item.humanDescription)
                    .font(.caption)
                    .foregroundColor(.primary.opacity(0.78))
                    .lineLimit(2)
                Text(item.url.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(ByteCountFormatter.string(fromByteCount: item.physicalBytes, countStyle: .file))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(item.isAPFSClone ? .secondary : .primary)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help(L.tr("在访达 (Finder) 中定位此文件", "在 Finder 中定位此檔案", "Reveal in Finder"))
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(item.isSelected ? MacLimparTheme.azulejoBlue.opacity(0.09) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                AppState.shared.setHoverExplanation(title: item.humanTitle, detail: item.hoverImpactNote)
            } else {
                AppState.shared.clearHoverExplanation(matchingTitle: item.humanTitle)
            }
        }
    }

    @ViewBuilder
    private var deltaBadge: some View {
        switch item.deltaKind {
        case .unchanged:
            EmptyView()
        case .newlyAdded:
            HoverExplainBadge(
                label: L.tr("🆕 新增", "🆕 新增", "🆕 New"),
                color: MacLimparTheme.coralAlert,
                tooltipTitle: L.tr("较上次扫描新出现的项目", "較上次掃描新出現的項目", "Newly Appeared Since Last Scan"),
                tooltipBody: L.tr("上次扫描时此路径尚不存在，属于近期新产生的缓存或残留。", "上次掃描時此路徑尚不存在，屬於近期新產生的快取或殘留。", "This path was not present during your previous scan of this module.")
            )
        case .sizeIncreased:
            let diffStr = ByteCountFormatter.string(fromByteCount: item.deltaBytes, countStyle: .file)
            HoverExplainBadge(
                label: "📈 +\(diffStr)",
                color: MacLimparTheme.amberGold,
                tooltipTitle: L.tr("体积较上次扫描明显增长", "體積較上次掃描明顯增長", "Grew Since Previous Scan"),
                tooltipBody: L.tr("此目录物理占用较上次扫描膨胀了 +\(diffStr)。", "此目錄物理佔用較上次掃描膨脹了 +\(diffStr)。", "Physical disk usage grew by +\(diffStr) compared to the previous scan.")
            )
        }
    }

    @ViewBuilder
    private var confidenceBadge: some View {
        switch item.confidence {
        case .safeExact:
            HoverExplainBadge(
                label: L.tr("安全可清", "安全可清", "Safe"),
                color: MacLimparTheme.emeraldSafe,
                tooltipTitle: L.tr("精确匹配 / 可自动重建缓存", "精確匹配 / 可自動重建快取", "Exact Match / Rebuildable"),
                tooltipBody: item.hoverImpactNote
            )
        case .reviewSuggested:
            HoverExplainBadge(
                label: L.tr("建议核对", "建議核對", "Check First"),
                color: MacLimparTheme.amberGold,
                tooltipTitle: L.tr("默认不勾选（可能含配置或个人数据）", "預設不勾選（可能含設定或個人資料）", "Unchecked by Default"),
                tooltipBody: item.hoverImpactNote
            )
        case .apfsSharedClone:
            HoverExplainBadge(
                label: L.tr("APFS 共享块", "APFS 共享區塊", "APFS Clone"),
                color: MacLimparTheme.azulejoBlue,
                tooltipTitle: L.tr("APFS 克隆副本（不额外释放物理空间）", "APFS 複製副本（不額外釋放物理空間）", "APFS Shared Block"),
                tooltipBody: item.hoverImpactNote
            )
        }
    }
}


// MARK: - Mouse-Wheel Safe Vertical Scroll Container (Eliminates NSTableView / Nested ScrollView Dead Zones)
public struct WheelFriendlyScrollList<Content: View>: View {
    public var spacing: CGFloat
    public let content: Content

    public init(spacing: CGFloat = 6, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: spacing) {
                content
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.76))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

public extension ModuleIdentifier {
    func cartCategoryTitle(_ L: LocalizationManager) -> String {
        switch self {
        case .smartCheckup:
            return L.tr("全景体检", "全景體檢", "Checkup")
        case .moleCleaner:
            return L.tr("系统与开发缓存", "系統與開發快取", "Caches")
        case .deepUninstaller:
            return L.tr("应用卸载与残留", "應用解除安裝與殘留", "Uninstaller")
        case .startupAndBg:
            return L.tr("开机自启配置", "開機自啟設定檔", "Startup Plists")
        case .dedupAndSimilar:
            return L.tr("重复与近似文件", "重複與近似檔案", "Duplicates")
        case .docSnapshots:
            return L.tr("文档快照", "文件快照", "Snapshots")
        case .diskAnalyzer:
            return L.tr("大文件与安装包", "大檔案與安裝檔", "Disk & Installers")
        case .clamAVScanner:
            return L.tr("特征扫描", "特徵掃描", "Security")
        case .settings:
            return L.tr("设置", "設定", "Settings")
        }
    }
}
