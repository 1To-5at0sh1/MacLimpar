import SwiftUI
import AppKit
import MacLimparCore
import MoleBridge
import StartupManager
import DocSnapshot

private struct DeltaPillModel {
    let text: String
    let tint: Color
}

// MARK: - 1. Default Home Screen: One-Click Beginner Smart Checkup + Persisted History & Delta
public struct SmartCheckupView: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var startupService = StartupAndBackgroundService.shared
    @ObservedObject var prefs = AppPreferencesStore.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    private var isAnyCheckupRunning: Bool {
        ["scan.mole_caches", "scan.orphans", "scan.startup_bg", "scan.downloads_installers"].contains {
            taskCenter.isKeyActive($0)
        }
    }

    private var hasAnyPersistedBaseline: Bool {
        !appState.moduleScanMetas.isEmpty || startupService.lastScannedAt != nil || !appState.checkupHistory.isEmpty
    }

    private var resolvedLastCheckupDate: Date? {
        if let explicit = appState.lastCheckupDate { return explicit }
        if let fromHistory = appState.checkupHistory.first?.runAt { return fromHistory }
        return appState.moduleScanMetas.values.map({ $0.lastScannedAt }).max()
    }

    @ViewBuilder
    private var lastCheckupTimestampSubtitle: some View {
        if let lastDate = resolvedLastCheckupDate {
            let elapsedSec = max(0, Date().timeIntervalSince(lastDate))
            let days = Int(elapsedSec / 86_400)
            let hours = Int(elapsedSec / 3_600)
            let mins = Int(elapsedSec / 60)
            let relText: String = {
                if mins < 1 { return L.tr("刚刚", "剛剛", "Just now") }
                if hours < 1 { return L.tr("\(mins) 分钟前", "\(mins) 分鐘前", "\(mins)m ago") }
                if days < 1 { return L.tr("\(hours) 小时前", "\(hours) 小時前", "\(hours)h ago") }
                return L.tr("已过 \(days) 天", "已過 \(days) 天", "\(days)d ago")
            }()
            let dateStr = Self.checkupDateFormatter.string(from: lastDate)
            let isLongAgo = (days >= 3)

            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: isLongAgo ? "clock.badge.exclamationmark" : "clock")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L.tr("上次：\(dateStr)", "上次：\(dateStr)", "Last: \(dateStr)"))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                }
                .foregroundColor(isLongAgo ? Color(red: 1.0, green: 0.85, blue: 0.48) : .white.opacity(0.86))

                Text("(\(relText))")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(isLongAgo ? Color(red: 1.0, green: 0.85, blue: 0.48) : .white.opacity(0.76))
            }
        } else {
            Text(L.tr("尚未体检过", "尚未體檢過", "Never checked yet"))
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.72))
        }
    }

    private static let checkupDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy/MM/dd HH:mm"
        return df
    }()

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Hero Azulejo Banner Card
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(MacLimparTheme.heroGradient)
                        .shadow(color: MacLimparTheme.azulejoDeep.opacity(0.28), radius: 12, x: 0, y: 6)

                    HStack(spacing: 20) {
                        AppBrandLogoView(size: 76)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(L.tr("MacLimpar 智能全景体检", "MacLimpar 智慧全景體檢", "MacLimpar Smart Health Check"))
                                    .font(.system(size: 22, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)

                                Text("Limpar · PT")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(MacLimparTheme.amberGold.opacity(0.28))
                                    .foregroundColor(Color(red: 1.0, green: 0.86, blue: 0.52))
                                    .clipShape(Capsule())
                            }

                            Text(hasAnyPersistedBaseline
                                 ? L.tr("已自动载入上次体检记录，点击右侧按钮即可重新扫描并对比空间增减。",
                                        "已自動載入上次體檢紀錄，點擊右側按鈕即可重新掃描並對比空間增減。",
                                        "Restored last checkup snapshot; click Re-Scan anytime to compare changes.")
                                 : L.tr("一键后台排查缓存、卸载残留、自启越权项与闲置安装包（只进购物车预览，绝不自动直删）。",
                                        "一鍵背景排查快取、解除安裝殘留、自啟越權項與閒置安裝檔（只進購物車預覽，絕不自動直刪）。",
                                        "1-click background checkup for caches, orphans, startup overrides, and old installers."))
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.88))
                                .lineLimit(2)

                            // Smart Full Disk Access clarity badge right in the hero card
                            Button {
                                if prefs.hasFullDiskAccess {
                                    appState.selectModule(.settings)
                                } else {
                                    prefs.presentFDAGuideModal()
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(prefs.hasFullDiskAccess ? Color.green : MacLimparTheme.amberGold)
                                        .frame(width: 8, height: 8)
                                    Text(prefs.hasFullDiskAccess
                                         ? L.tr("磁盘权限：已开启", "磁碟權限：已開啟", "Disk Access: Ready")
                                         : L.tr("开启磁盘权限 ->", "開啟磁碟權限 ->", "Enable Disk Access ->"))
                                        .font(.caption2.weight(.medium))
                                        .foregroundColor(.white.opacity(0.95))
                                }
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.white.opacity(0.14))
                                .clipShape(Capsule())
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        VStack(alignment: .center, spacing: 6) {
                            Button {
                                appState.runOneClickSmartCheckup()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isAnyCheckupRunning ? "rays" : (hasAnyPersistedBaseline ? "arrow.triangle.2.circlepath" : "wand.and.stars"))
                                    Text(isAnyCheckupRunning
                                         ? L.tr("体检中...", "體檢中...", "Scanning...")
                                         : (hasAnyPersistedBaseline
                                            ? L.tr("重新体检", "重新體檢", "Re-Scan")
                                            : L.tr("开始体检", "開始體檢", "Start Checkup")))
                                        .font(.system(size: 14, weight: .bold))
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isAnyCheckupRunning ? Color.white.opacity(0.22) : MacLimparTheme.amberGold)
                                )
                                .foregroundColor(isAnyCheckupRunning ? .white : Color(red: 0.12, green: 0.14, blue: 0.18))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isAnyCheckupRunning)

                            lastCheckupTimestampSubtitle
                        }
                    }
                    .padding(22)
                }

                // Actionable Alert Strip if System & App Protection Override / Ghost TCC / Rogue Self-Lock detected!
                if startupService.actionableProtectionRisksCount > 0 {
                    BentoCard(padding: 13) {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.title2)
                                .foregroundColor(MacLimparTheme.coralAlert)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L.tr(
                                    "发现 \(startupService.actionableProtectionRisksCount) 项【系统保护覆写 (Protection Override) / 防删自保锁 / 幽灵残留权限】关注项",
                                    "發現 \(startupService.actionableProtectionRisksCount) 項【系統保護覆寫 (Protection Override) / 防刪自保鎖 / 幽靈殘留權限】關注項",
                                    "Detected \(startupService.actionableProtectionRisksCount) System & App Protection Override / Self-Lock / Ghost TCC items"
                                ))
                                .font(.subheadline.bold())
                                Text(L.tr(
                                    "部分第三方软件同时持有高阶覆写控制权与开机自启保活，或卸载后仍在 TCC 权限库残留特权，可一键休眠或调用 tccutil 重置。",
                                    "部分第三方軟體同時持有高階覆寫控制權與開機自啟保活，或移除後仍在 TCC 權限庫殘留特權，可一鍵休眠或呼叫 tccutil 重置。",
                                    "Review apps holding override/control privileges with background KeepAlive or orphaned TCC grants; freeze or reset in 1 click."
                                ))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button {
                                StartupBackgroundViewModel.shared.tab = 2
                                appState.selectModule(.startupAndBg)
                            } label: {
                                Text(L.tr("立即查看 ->", "立即查看 ->", "Inspect ->"))
                                    .font(.caption.bold())
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(MacLimparTheme.coralAlert.opacity(0.15))
                                    .foregroundColor(MacLimparTheme.coralAlert)
                                    .clipShape(Capsule())
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 2x2 Bento Checkup Pillars
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    pillarCard(
                        icon: "sparkles.rectangle.stack.fill",
                        tint: MacLimparTheme.azulejoBlue,
                        title: L.tr("系统与开发缓存垃圾", "系統與開發快取垃圾", "System & Developer Caches"),
                        desc: L.tr("Xcode 编译产物、浏览器图片缓存、包管理器与崩溃日志", "Xcode 編譯產物、瀏覽器圖片快取、套件管理器與崩潰日誌", "Xcode DerivedData, browser media caches, npm/brew & crash logs"),
                        metric: formatMetric(module: .moleCleaner),
                        deltaPill: formatDeltaBadge(module: .moleCleaner),
                        targetModule: .moleCleaner
                    )

                    pillarCard(
                        icon: "trash.slash.fill",
                        tint: MacLimparTheme.emeraldSafe,
                        title: L.tr("无主孤立卸载残留", "無主孤立解除安裝殘留", "Orphaned App Leftovers"),
                        desc: L.tr("以前直接拖进废纸篓删掉软件后，遗留在 ~/Library 里的孤岛文件夹", "以前直接拖進垃圾桶刪掉軟體後，遺留在 ~/Library 裡的孤島資料夾", "Leftover containers & caches in ~/Library from apps you already deleted"),
                        metric: formatMetric(module: .deepUninstaller),
                        deltaPill: formatDeltaBadge(module: .deepUninstaller),
                        targetModule: .deepUninstaller
                    )

                    pillarCard(
                        icon: "bolt.shield.fill",
                        tint: MacLimparTheme.coralAlert,
                        title: L.tr("开机自启与越权自保审计", "開機自啟與越權自保審計", "Startup & Protection Override"),
                        desc: L.tr("揪出隐藏 LaunchDaemons（如 Ivanti VPN）、Protection Override 越权自启与 TCC 幽灵权限", "揪出隱藏 LaunchDaemons（如 Ivanti VPN）、Protection Override 越權自啟與 TCC 幽靈權限", "Unmasks hidden LaunchDaemons, System & App Protection Override & Ghost TCC grants"),
                        metric: startupMetricText,
                        deltaPill: startupDeltaBadge,
                        targetModule: .startupAndBg
                    )

                    pillarCard(
                        icon: "shippingbox.fill",
                        tint: MacLimparTheme.amberGold,
                        title: L.tr("下载目录大文件与安装包", "下載目錄大檔案與安裝檔", "Downloads & Old Installers"),
                        desc: L.tr("软件装完后忘在“下载”文件夹里的 .dmg / .pkg 镜像与超大陈旧文件", "軟體裝完後忘在「下載」資料夾裡的 .dmg / .pkg 映像檔與超大陳舊檔案", "Redundant .dmg / .pkg disk images and large files sitting in Downloads"),
                        metric: formatMetric(module: .diskAnalyzer),
                        deltaPill: formatDeltaBadge(module: .diskAnalyzer),
                        targetModule: .diskAnalyzer
                    )
                }

                // Checkup History & Delta Timeline Card
                if !appState.checkupHistory.isEmpty {
                    checkupHistoryTimelineCard
                }


            }
            .padding(20)
        }
    }

    private var checkupHistoryTimelineCard: some View {
        BentoCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "clock.arrow.2.circlepath")
                        .foregroundColor(MacLimparTheme.azulejoBlue)
                    Text(L.tr("全景体检历史记录与增减趋势 (\(appState.checkupHistory.count))",
                              "全景體檢歷史紀錄與增減趨勢 (\(appState.checkupHistory.count))",
                              "Checkup History & Delta Timeline (\(appState.checkupHistory.count))"))
                        .font(.subheadline.bold())
                    Spacer()
                    Button(L.tr("清空记录", "清空紀錄", "Clear")) {
                        Task { await appState.clearCheckupHistory() }
                    }
                    .font(.caption)
                    .buttonStyle(.link)
                }

                VStack(spacing: 7) {
                    ForEach(appState.checkupHistory.prefix(6)) { rec in
                        HStack(spacing: 10) {
                            Text(rec.runAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .frame(width: 145, alignment: .leading)

                            let totalStr = ByteCountFormatter.string(fromByteCount: rec.totalReclaimableBytes, countStyle: .file)
                            Text(L.tr("检出总量 \(totalStr)", "檢出總量 \(totalStr)", "Total \(totalStr)"))
                                .font(.caption.bold())

                            historyDeltaChip(rec.netDeltaVsPrevBytes)

                            Spacer()

                            let cStr = ByteCountFormatter.string(fromByteCount: rec.cacheBytes, countStyle: .file)
                            let oStr = ByteCountFormatter.string(fromByteCount: rec.orphanBytes, countStyle: .file)
                            Text(L.tr(
                                "缓存 \(cStr) · 残留 \(oStr) · 自启 \(rec.startupCount) (\(rec.keepAliveCount) 保活) · 越权 \(rec.overrideRiskCount)",
                                "快取 \(cStr) · 殘留 \(oStr) · 自啟 \(rec.startupCount) (\(rec.keepAliveCount) 保活) · 越權 \(rec.overrideRiskCount)",
                                "Cache \(cStr) · Orphan \(oStr) · Startup \(rec.startupCount) · Override \(rec.overrideRiskCount)"
                            ))
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func historyDeltaChip(_ delta: Int64?) -> some View {
        if let d = delta {
            let sz = ByteCountFormatter.string(fromByteCount: abs(d), countStyle: .file)
            if d > 65_536 {
                Text("📈 +\(sz)")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(MacLimparTheme.amberGold.opacity(0.18))
                    .foregroundColor(MacLimparTheme.amberGold)
                    .clipShape(Capsule())
            } else if d < -65_536 {
                Text("📉 −\(sz)")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(MacLimparTheme.emeraldSafe.opacity(0.16))
                    .foregroundColor(MacLimparTheme.emeraldSafe)
                    .clipShape(Capsule())
            } else {
                Text(L.tr("持平", "持平", "±0"))
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07))
                    .foregroundColor(.secondary)
                    .clipShape(Capsule())
            }
        } else {
            Text(L.tr("首次基准", "首次基準", "Baseline"))
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(MacLimparTheme.azulejoBlue.opacity(0.14))
                .foregroundColor(MacLimparTheme.azulejoBlue)
                .clipShape(Capsule())
        }
    }

    private func formatMetric(module: ModuleIdentifier) -> String {
        let count = appState.countForModule(module)
        let bytes = appState.bytesForModule(module)
        if count == 0 {
            if appState.moduleScanMetas[module] != nil {
                return L.tr("✅ 已清理干净 (0 项)", "✅ 已清理乾淨 (0 項)", "✅ Clean (0 items)")
            }
            return L.tr("待体检", "待體檢", "Not scanned yet")
        }
        let sz = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return L.tr("\(count) 项 · \(sz)", "\(count) 項 · \(sz)", "\(count) items · \(sz)")
    }

    private func formatDeltaBadge(module: ModuleIdentifier) -> DeltaPillModel? {
        guard let meta = appState.moduleScanMetas[module], meta.hasPreviousBaseline else { return nil }
        let sz = ByteCountFormatter.string(fromByteCount: abs(meta.netDeltaBytes), countStyle: .file)
        if meta.netDeltaBytes > 65_536 {
            return DeltaPillModel(text: "+\(sz)", tint: MacLimparTheme.amberGold)
        } else if meta.netDeltaBytes < -65_536 {
            return DeltaPillModel(text: "−\(sz)", tint: MacLimparTheme.emeraldSafe)
        } else if meta.newItemsCount > 0 {
            return DeltaPillModel(text: L.tr("🆕 +\(meta.newItemsCount) 项", "🆕 +\(meta.newItemsCount) 項", "🆕 +\(meta.newItemsCount)"), tint: MacLimparTheme.coralAlert)
        }
        return nil
    }

    private var startupMetricText: String {
        let count = startupService.startupItems.count
        if count == 0 && startupService.lastScannedAt == nil {
            return L.tr("待体检", "待體檢", "Not scanned yet")
        }
        let ka = startupService.startupItems.filter { $0.keepAlive }.count
        let ov = startupService.actionableProtectionRisksCount
        if ov > 0 {
            return L.tr("\(count) 自启 (\(ka) 保活 · \(ov) 越权)", "\(count) 自啟 (\(ka) 保活 · \(ov) 越權)", "\(count) startups (\(ov) override)")
        }
        return L.tr("\(count) 项自启 (\(ka) 保活)", "\(count) 項自啟 (\(ka) 保活)", "\(count) items (\(ka) KeepAlive)")
    }

    private var startupDeltaBadge: DeltaPillModel? {
        if startupService.newStartupItemsCount > 0 {
            return DeltaPillModel(text: L.tr("🆕 +\(startupService.newStartupItemsCount) 自启", "🆕 +\(startupService.newStartupItemsCount) 自啟", "🆕 +\(startupService.newStartupItemsCount)"), tint: MacLimparTheme.coralAlert)
        }
        if let d = startupService.startupDeltaCount, d < 0 {
            return DeltaPillModel(text: "\(d)", tint: MacLimparTheme.emeraldSafe)
        }
        return nil
    }

    private func pillarCard(
        icon: String,
        tint: Color,
        title: String,
        desc: String,
        metric: String,
        deltaPill: DeltaPillModel?,
        targetModule: ModuleIdentifier
    ) -> some View {
        let activeJob = taskCenter.runningOrQueuedJob(for: targetModule)
        return BentoCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tint.opacity(0.15))
                            .frame(width: 38, height: 38)
                        Image(systemName: icon)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(tint)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 14, weight: .bold))
                        HStack(spacing: 6) {
                            Text(metric)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundColor(tint)
                            if let dp = deltaPill {
                                Text(dp.text)
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                                    .background(dp.tint.opacity(0.16))
                                    .foregroundColor(dp.tint)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    Spacer()

                    Button {
                        appState.selectModule(targetModule)
                    } label: {
                        HStack(spacing: 3) {
                            Text(L.tr("查看详情", "查看詳情", "Inspect"))
                            Image(systemName: "chevron.right")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(tint.opacity(0.12))
                        .foregroundColor(tint)
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Text(desc)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)

                if let job = activeJob {
                    VStack(alignment: .leading, spacing: 4) {
                        SmoothProgressBar(fraction: job.status == .queued ? 0.05 : job.progress, height: 6)
                        Text(job.status == .queued
                             ? L.tr("⏳ 队列排期等待中...", "⏳ 佇列排期等待中...", "⏳ Queued...")
                             : "\(Int(job.progress * 100))% · \(job.stepDetail)")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                appState.selectModule(targetModule)
            }
        }
    }
}

// MARK: - 2. Right-Hand Collapsible Mission Control & Live Mac Telemetry HUD
public struct MissionControlRightPanel: View {
    @ObservedObject var telemetry = SystemTelemetryService.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var appState = AppState.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Section A: Live Mac Telemetry Gauges
            BentoCard(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .foregroundColor(MacLimparTheme.azulejoBlue)
                        Text(L.tr("Mac 实时性能负载", "Mac 即時效能負載", "Live Mac Telemetry"))
                            .font(.subheadline.bold())
                        Spacer()
                        Text("arm64")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(MacLimparTheme.emeraldSafe.opacity(0.16))
                            .foregroundColor(MacLimparTheme.emeraldSafe)
                            .clipShape(Capsule())
                    }

                    HStack(spacing: 6) {
                        CircularMetricRing(
                            title: "CPU",
                            centerText: "\(Int(telemetry.cpuUsageFraction * 100))%",
                            subtitle: L.tr("总负载", "總負載", "Load"),
                            fraction: telemetry.cpuUsageFraction,
                            tint: telemetry.cpuUsageFraction > 0.8 ? MacLimparTheme.coralAlert : MacLimparTheme.azulejoBlue
                        )
                        MemoryPressureLiquidGauge(
                            title: L.tr("内存/压力", "記憶體/壓力", "RAM/Press"),
                            capacityFraction: telemetry.memoryFraction,
                            pressureFraction: telemetry.memoryPressureFraction,
                            pressureLevel: telemetry.memoryPressureLevel,
                            usedSummary: String(format: "%.1f/%.0fG", telemetry.memoryUsedGB, telemetry.memoryTotalGB),
                            pressureLabel: telemetry.memoryPressureLevel >= 4
                                ? L.tr("吃紧", "吃緊", "Crit")
                                : (telemetry.memoryPressureLevel == 2 ? L.tr("偏高", "偏高", "Warn") : L.tr("轻松", "輕鬆", "OK")),
                            wavePhase: telemetry.wavePhase,
                            hoverDetail: L.tr(
                                "外蓝环为已调用容量 (\(String(format: "%.1f/%.0f GB", telemetry.memoryUsedGB, telemetry.memoryTotalGB))，macOS 会积极利用空闲内存做缓存加速)；内球水位与颜色代表内核真实【内存压力 \(Int(telemetry.memoryPressureFraction * 100))%】（已压缩 \(String(format: "%.2f GB", telemetry.memoryCompressedGB)) · 绿=轻松 / 黄=偏高 / 红=吃紧）。",
                                "外藍環為已調用容量 (\(String(format: "%.1f/%.0f GB", telemetry.memoryUsedGB, telemetry.memoryTotalGB))，macOS 會積極利用空閒記憶體做快取加速)；內球水位與顏色代表核心真實【記憶體壓力 \(Int(telemetry.memoryPressureFraction * 100))%】（已壓縮 \(String(format: "%.2f GB", telemetry.memoryCompressedGB)) · 綠=輕鬆 / 黃=偏高 / 紅=吃緊）。",
                                "Outer blue ring = allocated RAM (\(String(format: "%.1f/%.0f GB", telemetry.memoryUsedGB, telemetry.memoryTotalGB))); inner rising liquid wave = XNU Kernel Memory Pressure \(Int(telemetry.memoryPressureFraction * 100))% (Compressed \(String(format: "%.2f GB", telemetry.memoryCompressedGB)) · Green=Normal, Amber=Warn, Red=Critical)."
                            )
                        )
                        CircularMetricRing(
                            title: L.tr("磁盘", "磁碟", "Disk"),
                            centerText: String(format: "%.0fG", telemetry.diskFreeGB),
                            subtitle: L.tr("可用余量", "可用餘量", "Free"),
                            fraction: telemetry.diskUsedFraction,
                            tint: MacLimparTheme.emeraldSafe
                        )
                    }
                }
            }

            // Section B: Active & Queued Background Task Center
            BentoCard(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "square.stack.3d.up.fill")
                            .foregroundColor(MacLimparTheme.amberGold)
                        Text(L.tr("后台任务与排期", "背景任務與排期", "Tasks & Queue"))
                            .font(.subheadline.bold())
                        Spacer()
                        Text("\(taskCenter.activeOrQueuedJobs.count)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08))
                            .clipShape(Capsule())
                    }

                    if taskCenter.activeOrQueuedJobs.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle")
                                .foregroundColor(MacLimparTheme.emeraldSafe)
                            Text(L.tr("当前无后台扫描任务（零空闲占用）", "目前無背景掃描任務（零閒置佔用）", "Idle · Zero background load"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 6)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(taskCenter.activeOrQueuedJobs) { job in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text(job.title)
                                                .font(.caption.bold())
                                                .lineLimit(1)
                                            Spacer()
                                            if job.status == .queued {
                                                Text(L.tr("排队中", "排隊中", "Queued"))
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundColor(MacLimparTheme.amberGold)
                                            } else {
                                                Text("\(Int(job.progress * 100))%")
                                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                    .foregroundColor(MacLimparTheme.azulejoBlue)
                                            }
                                            Button {
                                                taskCenter.cancelJob(job.id)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        SmoothProgressBar(fraction: job.status == .queued ? 0.04 : job.progress, height: 5)
                                        Text(job.stepDetail)
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .padding(8)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                                }
                            }
                        }
                        .frame(maxHeight: 220)
                    }
                }
            }

            // Section C: Recent Completed Scans
            BentoCard(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L.tr("最近完成", "最近完成", "Recent Results"))
                            .font(.caption.bold())
                            .foregroundColor(.secondary)
                        Spacer()
                        if !taskCenter.recentCompletedJobs.isEmpty {
                            Button(L.tr("清空", "清空", "Clear")) {
                                taskCenter.clearFinishedJobs()
                            }
                            .font(.caption2)
                            .buttonStyle(.link)
                        }
                    }

                    if taskCenter.recentCompletedJobs.isEmpty {
                        Text(L.tr("完成的扫描任务会显示在这里，方便一键跳转查看。", "完成的掃描任務會顯示在這裡，方便一鍵跳轉查看。", "Finished background scans appear here for quick navigation."))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(taskCenter.recentCompletedJobs) { job in
                                    Button {
                                        if job.key.hasPrefix("gather.suite.") {
                                            appState.cartModuleFilter = nil
                                            appState.showTrashCartDrawer = true
                                        } else {
                                            appState.selectModule(job.module)
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: job.status == .completed ? "checkmark.circle.fill" : "slash.circle")
                                                .foregroundColor(job.status == .completed ? MacLimparTheme.emeraldSafe : .secondary)
                                                .font(.caption)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(job.title).font(.caption.weight(.medium)).lineLimit(1)
                                                Text(job.resultSummary ?? job.stepDetail)
                                                    .font(.system(size: 10))
                                                    .foregroundColor(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Image(systemName: "arrow.right.circle")
                                                .font(.caption)
                                                .foregroundColor(MacLimparTheme.azulejoBlue)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(6)
                                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.03)))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }

            Spacer()
        }
        .padding(12)
        .frame(width: 268)
        .background(Color(NSColor.windowBackgroundColor).opacity(0.55))
    }
}

// MARK: - 3. Dedicated Settings, Permissions, Residence & Dual-OTA Center
public struct RootSessionSlidingSwitch: View {
    public let isElevated: Bool
    public let isBusy: Bool
    public let onToggle: () -> Void
    @ObservedObject var L = LocalizationManager.shared

    public init(isElevated: Bool, isBusy: Bool, onToggle: @escaping () -> Void) {
        self.isElevated = isElevated
        self.isBusy = isBusy
        self.onToggle = onToggle
    }

    public var body: some View {
        Button(action: onToggle) {
            Group {
                if isBusy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(L.tr("授权握手中...", "授權握手中...", "Authorizing..."))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(MacLimparTheme.amberGold)
                    }
                    .frame(width: 138, height: 32)
                    .background(Capsule().fill(MacLimparTheme.amberGold.opacity(0.14)))
                    .overlay(Capsule().stroke(MacLimparTheme.amberGold.opacity(0.55), lineWidth: 1.2))
                } else if isElevated {
                    HStack(spacing: 6) {
                        Text(L.tr("⚡ 最高权限:开", "⚡ 最高權限:開", "⚡ ROOT: ON"))
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.leading, 11)
                        Spacer(minLength: 2)
                        ZStack {
                            Circle()
                                .fill(Color.white)
                                .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 1)
                            Image(systemName: "bolt.shield.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(red: 0.84, green: 0.40, blue: 0.05))
                        }
                        .frame(width: 24, height: 24)
                        .padding(.trailing, 4)
                    }
                    .frame(width: 138, height: 32)
                    .background(
                        Capsule().fill(
                            LinearGradient(
                                colors: [Color(red: 0.93, green: 0.52, blue: 0.09), Color(red: 0.78, green: 0.35, blue: 0.04)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    )
                    .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: Color(red: 0.90, green: 0.48, blue: 0.08).opacity(0.38), radius: 5, x: 0, y: 2)
                } else {
                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(Color(NSColor.windowBackgroundColor))
                                .shadow(color: Color.black.opacity(0.14), radius: 1.5, x: 0, y: 1)
                            Image(systemName: "key.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 24, height: 24)
                        .padding(.leading, 4)
                        Spacer(minLength: 2)
                        Text(L.tr("最高权限:关", "最高權限:關", "Root: OFF"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.trailing, 11)
                    }
                    .frame(width: 138, height: 32)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .overlay(Capsule().stroke(Color.primary.opacity(0.18), lineWidth: 1))
                }
            }
            .contentShape(Rectangle())
            .animation(.easeInOut(duration: 0.18), value: isElevated)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

public struct SettingsCenterView: View {
    @ObservedObject var prefs = AppPreferencesStore.shared
    @ObservedObject var rootSession = EphemeralRootSessionManager.shared
    @ObservedObject var moleManager = MoleEngineManager.shared
    @ObservedObject var snapshotService = DocSnapshotService.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Brand & Version Header Card
                BentoCard(padding: 18) {
                    HStack(spacing: 16) {
                        AppBrandLogoView(size: 62)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("MacLimpar")
                                    .font(.title2.bold())
                                Text("v\(AppPreferencesStore.currentVersion) · Native Apple Silicon (arm64)")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(MacLimparTheme.azulejoBlue.opacity(0.14))
                                    .foregroundColor(MacLimparTheme.azulejoBlue)
                                    .clipShape(Capsule())
                            }
                            Text(L.tr("Limpar 源自葡萄牙语“清扫、洁净”。基于开源 tw93/Mole 只读规则双核驱动，坚守零 rm -rf 废纸篓安全红线 (GPL-3.0)。",
                                      "Limpar 源自葡萄牙語「清掃、潔淨」。基於開源 tw93/Mole 唯讀規則雙核驅動，堅守零 rm -rf 垃圾桶安全紅線 (GPL-3.0)。",
                                      "'Limpar' means 'to clean' in Portuguese. Powered by an updatable read-only tw93/Mole probe core with strict Trash-only safety (GPL-3.0)."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                }

                // Card 1: Smart Full Disk Access Diagnostic
                BentoCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: prefs.hasFullDiskAccess ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                                .font(.title2)
                                .foregroundColor(prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(L.tr("完全磁盘访问权限 (Full Disk Access) 智能诊断",
                                          "完全磁碟取用權限 (Full Disk Access) 智慧診斷",
                                          "Full Disk Access Smart Check"))
                                    .font(.headline)

                                Text(prefs.hasFullDiskAccess
                                     ? L.tr("🟢 当前状态：已开启！您不需要再点授权，MacLimpar 已可完整扫描 Safari 缓存、沙盒容器及只读审计 TCC.db 越权权限库。",
                                            "🟢 目前狀態：已開啟！您不需要再點授權，MacLimpar 已可完整掃描 Safari 快取、沙盒容器及唯讀審計 TCC.db 越權權限庫。",
                                            "🟢 Status: Already Granted! MacLimpar can inspect Safari caches, app containers, and read-only TCC.db grants.")
                                     : L.tr("🟠 当前状态：尚未开启（建议开启）。开启后可完整扫描 Safari/邮件缓存，并只读排查第三方软件在 TCC.db 中的越权与残留权限。",
                                            "🟠 目前狀態：尚未開啟（建議開啟）。開啟後可完整掃描 Safari/郵件快取，並唯讀排查第三方軟體在 TCC.db 中的越權與殘留權限。",
                                            "🟠 Status: Not Granted Yet (Recommended). Needed to scan Safari caches and read-only TCC.db override/ghost records."))
                                    .font(.caption)
                                    .foregroundColor(prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : .primary)
                            }
                            Spacer()

                            Button(L.tr("当场检测", "當場檢測", "Verify")) {
                                prefs.runImmediateManualFDACheck()
                            }

                            if !prefs.hasFullDiskAccess {
                                Button(L.tr("清旧失效记录并去授权 ↗", "清舊失效紀錄並去授權 ↗", "Reset Stale & Open ↗")) {
                                    Task { await prefs.resetStaleSelfTCCEntry(openSettingsAfterReset: true) }
                                }
                                .help(L.tr("若系统设置里开关看似已开、但仍弹“想访问其他 App”被拒，点此一键清除旧编译版本的失效签名记录并打开设置重加一次",
                                           "若系統設定裡開關看似已開、但仍彈「想存取其他 App」被拒，點此一鍵清除舊編譯版本的失效簽章紀錄並打開設定重加一次",
                                           "Clears stale ad-hoc build TCC row when switch looks ON in Settings, then opens Privacy & Security"))
                            }

                            Button(prefs.hasFullDiskAccess
                                   ? L.tr("授权说明", "授權說明", "Guide")
                                   : L.tr("授权引导", "授權引導", "Setup")) {
                                prefs.presentFDAGuideModal()
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        // Persistent Certificate Signature Anchor Status Strip
                        HStack(spacing: 8) {
                            Image(systemName: prefs.signatureAnchor.isStableCertificateAnchored ? "lock.seal.checkmark.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(prefs.signatureAnchor.isStableCertificateAnchored ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)
                                .font(.caption)

                            if prefs.signatureAnchor.isStableCertificateAnchored {
                                Text(L.tr(
                                    "🔐 签名身份已固定 (\(prefs.signatureAnchor.authorityLabel))：今后编译或升级任何新版本均永久保留完全磁盘访问权限，无需重复授权！",
                                    "🔐 簽章身分已固定 (\(prefs.signatureAnchor.authorityLabel))：今後編譯或升級任何新版本均永久保留完全磁碟取用權限，無需重複授權！",
                                    "🔐 Persistent Certificate Anchor (\(prefs.signatureAnchor.authorityLabel)): Full Disk Access survives all future updates!"
                                ))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            } else {
                                Text(L.tr(
                                    "⚠️ 当前为临时 Ad-Hoc 哈希签名（每次升级版本都会导致磁盘权限暗中失效）",
                                    "⚠️ 目前為臨時 Ad-Hoc 雜湊簽章（每次升級版本都會導致磁碟權限暗中失效）",
                                    "⚠️ Currently Ad-Hoc signed (Full Disk Access breaks on every update)"
                                ))
                                .font(.caption)
                                .foregroundColor(Color(red: 0.82, green: 0.44, blue: 0.04))

                                Spacer()

                                Button {
                                    Task { await prefs.stabilizeSelfSignatureAndRelaunch() }
                                } label: {
                                    Label(
                                        prefs.isStabilizingSignature
                                            ? L.tr("签名中...", "簽章中...", "Signing...")
                                            : L.tr("一键本机固定签名并重启", "一鍵本機固定簽章並重啟", "Bind Local Cert & Relaunch"),
                                        systemImage: "signature"
                                    )
                                    .font(.caption.weight(.semibold))
                                }
                                .controlSize(.small)
                                .disabled(prefs.isStabilizingSignature)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(
                            (prefs.signatureAnchor.isStableCertificateAnchored ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold).opacity(0.08)
                        ))

                        if let feedback = prefs.fdaManualCheckFeedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundColor(prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.azulejoBlue)
                        }
                    }
                }

                // Card 1B: One-Click Ephemeral In-Session Root Mode (Auto-Surrendered on Every App Exit!)
                BentoCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 14) {
                            Image(systemName: rootSession.isElevated ? "bolt.shield.fill" : "key.radiowaves.forward.fill")
                                .font(.title2)
                                .foregroundColor(rootSession.isElevated ? Color(red: 0.90, green: 0.48, blue: 0.08) : MacLimparTheme.azulejoBlue)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(L.tr("本次运行最高权限通道（免重复输密码 · 退出强制交还）",
                                              "本次運行最高權限通道（免重複輸密碼 · 退出強制交還）",
                                              "In-Session Root Mode (One-Time Password · Auto-Surrendered on Quit)"))
                                        .font(.headline)

                                    Text(L.tr("退出必归还", "退出必歸還", "Ephemeral Only"))
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(
                                            (rootSession.isElevated ? Color(red: 0.90, green: 0.48, blue: 0.08) : MacLimparTheme.emeraldSafe)
                                                .opacity(0.15)
                                        )
                                        .foregroundColor(rootSession.isElevated ? Color(red: 0.84, green: 0.40, blue: 0.05) : MacLimparTheme.emeraldSafe)
                                        .clipShape(Capsule())
                                }

                                Text(rootSession.isElevated
                                     ? L.tr("⚡ 当前状态：最高权限生效中（本次已免密执行 \(rootSession.executedCommandsCount) 次系统级操作）！再次点击右侧开关可立即交还；关闭或退出 MacLimpar 时也会 100% 自动销毁并交还权限。",
                                            "⚡ 目前狀態：最高權限生效中（本次已免密執行 \(rootSession.executedCommandsCount) 次系統級操作）！再次點擊右側開關可立即交還；關閉或退出 MacLimpar 時也會 100% 自動銷毀並交還權限。",
                                            "⚡ Active (\(rootSession.executedCommandsCount) privileged actions run without prompts). Click switch to surrender anytime; 100% auto-surrendered when MacLimpar exits.")
                                     : L.tr("🔒 当前状态：未开启（标准用户权限）。开启时仅需输入一次密码，本次运行期间清理系统残留、开关防复活锁、休眠系统级守护进程均不再反复弹窗；绝不写入常驻后台服务，退出程序必自动交还。",
                                            "🔒 目前狀態：未開啟（標準使用者權限）。開啟時僅需輸入一次密碼，本次運行期間清理系統殘留、開關防復活鎖、休眠系統級守護行程均不再反覆彈窗；絕不寫入常駐背景服務，退出程式必自動交還。",
                                            "🔒 Off (Standard user mode). Turn ON once to run system cleanups, tombstone locks, and daemon freezes without repeated prompts; strictly auto-surrendered when quitting."))
                                    .font(.caption)
                                    .foregroundColor(rootSession.isElevated ? Color(red: 0.78, green: 0.36, blue: 0.04) : .secondary)

                                if let msg = rootSession.statusMessage {
                                    Text(msg)
                                        .font(.caption2.weight(.medium))
                                        .foregroundColor(rootSession.isElevated ? Color(red: 0.82, green: 0.38, blue: 0.04) : .secondary)
                                }
                            }

                            Spacer()

                            RootSessionSlidingSwitch(
                                isElevated: rootSession.isElevated,
                                isBusy: rootSession.isTransitioning
                            ) {
                                Task { await rootSession.toggleRootSession() }
                            }
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            rootSession.isElevated ? Color(red: 0.90, green: 0.48, blue: 0.08).opacity(0.78) : Color.clear,
                            lineWidth: rootSession.isElevated ? 1.6 : 0
                        )
                )

                // Card 2: Language, Window-Close Policy & Official Launch at Login
                BentoCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(L.tr("通用、界面语言与驻留自启偏好", "一般、介面語言與駐留自啟偏好", "General, Language & Lifecycle"))
                            .font(.headline)

                        HStack {
                            Text(L.tr("界面显示语言", "介面顯示語言", "Display Language"))
                                .font(.subheadline)
                            Spacer()
                            Picker("", selection: $L.selectedLanguage) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .frame(width: 220)
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L.tr("关闭主窗口时的行为", "關閉主視窗時的行為", "When Main Window Closes"))
                                    .font(.subheadline)
                                Text(L.tr("默认推荐“用完即退（零后台驻留）”；若您习惯随时从屏幕右上角菜单栏唤出清理，可切换为常驻菜单栏（注：开启模块 4 文档快照监听时也会自动保持菜单栏图标）。",
                                          "預設推薦「用完即退（零背景駐留）」；若您習慣隨時從螢幕右上角選單列喚出清理，可切換為常駐選單列（註：開啟模組 4 文件快照監聽時也會自動保持選單列圖示）。",
                                          "Default quits completely on close (0 background process); enable Menu Bar mode if you prefer quick access from the top bar."))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Picker("", selection: $prefs.keepResidentInMenuBar) {
                                Text(L.tr("用完即退（彻底退出）", "用完即退（徹底結束）", "Quit Completely")).tag(false)
                                Text(L.tr("保留顶部菜单栏常驻", "保留頂部選單列常駐", "Stay in Menu Bar")).tag(true)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 300)
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L.tr("开机登录时自动启动 MacLimpar", "開機登入時自動啟動 MacLimpar", "Launch MacLimpar at Login"))
                                    .font(.subheadline)
                                Text(L.tr("使用 Apple 官方 SMAppService 标准接口登记（在系统设置 -> 通用 -> 登录项中完全透明可见，绝不写隐藏流氓 plist）。",
                                          "使用 Apple 官方 SMAppService 標準介面登記（在系統設定 -> 一般 -> 登入項目中完全透明可見，絕不寫隱藏流氓 plist）。",
                                          "Uses official Apple SMAppService (transparently visible in System Settings > Login Items, zero hidden plists)."))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                if let msg = prefs.loginItemMessage {
                                    Text(msg).font(.caption2).foregroundColor(MacLimparTheme.amberGold)
                                }
                            }
                            Spacer()
                            Button(L.tr("系统登录项", "系統登入項", "Login Items")) {
                                prefs.openSystemLoginItemsSettings()
                            }
                            .font(.caption)

                            Toggle("", isOn: Binding<Bool>(
                                get: { prefs.launchAtLoginEnabled },
                                set: { prefs.setLaunchAtLogin($0) }
                            ))
                            .toggleStyle(.switch)
                        }
                    }
                }

                // Card 3: Dual-Track OTA Updates
                BentoCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(L.tr("软件版本与双引擎 OTA 热更新中心", "軟體版本與雙引擎 OTA 熱更新中心", "Version & Dual-Engine OTA Updates"))
                            .font(.headline)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(L.tr("MacLimpar 主程序 OTA 更新源 (GitHub 仓库)", "MacLimpar 主程式 OTA 更新源 (GitHub 儲存庫)", "MacLimpar App GitHub Release Repo"))
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                TextField("owner/MacLimpar", text: $prefs.githubRepoSlug)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 220)
                                Button {
                                    Task { await prefs.checkGitHubAppOTA() }
                                } label: {
                                    Label(prefs.isCheckingOTA ? L.tr("检查中...", "檢查中...", "Checking...") : L.tr("检查更新", "檢查更新", "Check OTA"), systemImage: "icloud.and.arrow.down")
                                }
                                .disabled(prefs.isCheckingOTA)

                                if let url = prefs.latestReleaseURL {
                                    Button(L.tr("打开发布页", "開啟發佈頁", "Open Release")) {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                            }
                            if !prefs.otaStatusText.isEmpty {
                                Text(prefs.otaStatusText).font(.caption).foregroundColor(MacLimparTheme.azulejoBlue)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L.tr("底座 Mole 规则探测核心（独立热更新，无需重编主程序）",
                                              "底座 Mole 規則探測核心（獨立熱更新，無需重編主程式）",
                                              "Mole Probe Rule Engine (Independent Hot-Update)"))
                                        .font(.subheadline.weight(.medium))
                                    Text(L.tr("当前加载：\(moleManager.status.sourceLabel) · 版本：\(moleManager.status.version)",
                                              "目前載入：\(moleManager.status.sourceLabel) · 版本：\(moleManager.status.version)",
                                              "Active: \(moleManager.status.sourceLabel) · Version: \(moleManager.status.version)"))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if moleManager.status.canRollback {
                                    Button(L.tr("回退核心", "回退核心", "Rollback")) {
                                        moleManager.rollbackToPreviousEngine()
                                    }
                                }
                                Button {
                                    Task { await moleManager.pullLatestFromOfficialGitHub() }
                                } label: {
                                    Label(moleManager.isUpdating ? L.tr("拉取中...", "拉取中...", "Updating...") : L.tr("更新核心", "更新核心", "Update Core"), systemImage: "arrow.triangle.2.circlepath")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(moleManager.isUpdating)
                            }
                            if let msg = moleManager.lastUpdateMessage {
                                Text(msg).font(.caption).foregroundColor(MacLimparTheme.emeraldSafe)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            prefs.refreshSystemStates()
        }
    }
}


// MARK: - 4. macOS 27.3+ Full Disk Access Step-by-Step Guided Modal & Live On-the-Spot Verifier
public struct FullDiskAccessWizardModal: View {
    @ObservedObject var prefs = AppPreferencesStore.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var L = LocalizationManager.shared

    public init() {}

    public var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture {
                    prefs.dismissFDAGuideModal()
                }

            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 12) {
                    AppBrandLogoView(size: 42)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.tr(
                            "完全磁盘访问权限 · 三步授权引导",
                            "完全磁碟取用權限 · 三步授權引導",
                            "Full Disk Access · 3-Step Setup"
                        ))
                        .font(.system(size: 17, weight: .bold, design: .rounded))

                        Text(L.tr(
                            "窗口开启期间每秒自动检测一次；当前应用路径：\(prefs.runningAppPath)",
                            "視窗開啟期間每秒自動檢測一次；目前程式路徑：\(prefs.runningAppPath)",
                            "Auto-checks every second · Path: \(prefs.runningAppPath)"
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Circle()
                            .fill(prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)
                            .frame(width: 8, height: 8)
                        Text(prefs.hasFullDiskAccess
                             ? L.tr("已生效", "已生效", "Active")
                             : L.tr("等待授权...", "等待授權...", "Waiting..."))
                            .font(.caption.bold())
                            .foregroundColor(prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        (prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)
                            .opacity(0.14)
                    )
                    .clipShape(Capsule())

                    Button {
                        prefs.dismissFDAGuideModal()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Divider()

                // Step 1
                stepContainer(number: "1", tint: MacLimparTheme.azulejoBlue, title: L.tr(
                    "第一步：进入【隐私与安全性 -> 完全磁盘访问权限】添加 /Applications/MacLimpar",
                    "第一步：進入【隱私權與安全性 -> 完全磁碟取用權限】加入 /Applications/MacLimpar",
                    "Step 1: Privacy & Security -> Full Disk Access -> Add /Applications/MacLimpar"
                )) {
                    Text(L.tr(
                        "若列表里已有旧版本留下的 MacLimpar 开关（重编后旧签名会失效），请先点下方【重置旧授权】清空旧记录，再在系统设置点 + 号选择“应用程序 -> MacLimpar”开启。",
                        "若清單裡已有舊版本留下的 MacLimpar 開關（重編後舊簽章會失效），請先點下方【重置舊授權】清空舊紀錄，再在系統設定點 + 號選擇「應用程式 -> MacLimpar」開啟。",
                        "If an older build's MacLimpar entry is already listed, click 'Reset Old' first, then click + in System Settings and pick /Applications/MacLimpar."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        Button {
                            prefs.openFullDiskAccessSettings()
                        } label: {
                            Label(L.tr("打开设置", "打開設定", "Open Settings"), systemImage: "gearshape.fill")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            Task { await prefs.resetStaleSelfTCCEntry() }
                        } label: {
                            Label(L.tr("重置旧授权", "重置舊授權", "Reset Old"), systemImage: "arrow.counterclockwise")
                                .font(.caption)
                        }
                        .help(L.tr("清除旧编译版本的失效签名记录，解决开关看似打开却仍无法读取的问题", "清除舊編譯版本的失效簽章紀錄，解決開關看似打開卻仍無法讀取的問題", "Clears stale ad-hoc build TCC records"))

                        Button {
                            prefs.revealCurrentAppBundleInFinder()
                        } label: {
                            Label(L.tr("定位 App", "定位 App", "Show App"), systemImage: "folder")
                                .font(.caption)
                        }
                    }
                    .padding(.top, 2)
                }

                // Step 2
                stepContainer(number: "2", tint: MacLimparTheme.amberGold, title: L.tr(
                    "第二步：弹窗中请选左下角【Bypass System Protections】",
                    "第二步：彈窗中請選左下角【Bypass System Protections】",
                    "Step 2: Choose 'Bypass System Protections' (Bottom-Left)"
                )) {
                    Text(L.tr(
                        "切勿点右侧默认的 Choose Folders（只授权单文件夹会拦截 Safari 缓存、沙盒卸载残留与 TCC 审计）。",
                        "切勿點右側預設的 Choose Folders（只授權單一資料夾會攔截 Safari 快取、沙盒殘留與 TCC 審計）。",
                        "Do not pick Choose Folders — partial folder mode blocks Safari caches, app containers, and TCC audit."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)

                    HStack(spacing: 10) {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(MacLimparTheme.emeraldSafe)
                            Text("Bypass System Protections")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                            Text(L.tr("← 选此项", "← 選此項", "← Pick"))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(MacLimparTheme.emeraldSafe)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8).fill(MacLimparTheme.emeraldSafe.opacity(0.14)))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(MacLimparTheme.emeraldSafe, lineWidth: 1.5))

                        Spacer()

                        Text("Cancel")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))

                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(MacLimparTheme.coralAlert)
                            Text("Choose Folders")
                                .font(.system(size: 11))
                                .strikethrough()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7).fill(MacLimparTheme.coralAlert.opacity(0.09)))
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }

                // Step 3
                stepContainer(number: "3", tint: MacLimparTheme.azulejoBlue, title: L.tr(
                    "第三步：点完 3 个红色【OK】解锁按钮，验证指纹或密码",
                    "第三步：點完 3 個紅色【OK】解鎖按鈕，驗證指紋或密碼",
                    "Step 3: Click the 3 Red 'OK' Buttons & Authenticate"
                )) {
                    Text(L.tr(
                        "点完三项红色 OK 后点击【Turn On Full Disk Access】并验证密码；若提示重开可直接重开或点下方【重启生效】。",
                        "點完三項紅色 OK 後點擊【Turn On Full Disk Access】並驗證密碼；若提示重開可直接重開或點下方【重啟生效】。",
                        "Click the 3 red OK buttons, click Turn On Full Disk Access, and authenticate."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                }

                // Live Dual Probe Box
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 18) {
                        probeCheckItem(
                            passed: prefs.fdaProbeDetail.userTCCDatabaseReadable,
                            label: L.tr("用户 TCC 权限库读取 (~/Library/.../TCC.db)", "使用者 TCC 權限庫讀取 (~/Library/.../TCC.db)", "User TCC.db Read Probe")
                        )
                        probeCheckItem(
                            passed: prefs.fdaProbeDetail.userContainersReadable,
                            label: L.tr("受保护缓存容器读取 (Safari / Mail)", "受保護快取容器讀取 (Safari / Mail)", "Protected Containers Probe")
                        )
                        Spacer()
                    }

                    if let msg = prefs.fdaManualCheckFeedback {
                        Text(msg)
                            .font(.caption.weight(.medium))
                            .foregroundColor(prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.amberGold)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(11)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((prefs.hasFullDiskAccess ? MacLimparTheme.emeraldSafe : MacLimparTheme.azulejoBlue).opacity(0.08))
                )

                // Crisp Short Footer Buttons
                HStack(spacing: 10) {
                    Button {
                        prefs.runImmediateManualFDACheck()
                    } label: {
                        Label(L.tr("当场检测", "當場檢測", "Verify"), systemImage: "checkmark.seal.fill")
                    }

                    if !prefs.hasFullDiskAccess {
                        Button {
                            prefs.relaunchAppToApplyPermissions()
                        } label: {
                            Label(L.tr("重启生效", "重啟生效", "Relaunch"), systemImage: "arrow.clockwise")
                        }
                        .help(L.tr("自动重开 MacLimpar 以加载最新 TCC 权限令牌", "自動重開 MacLimpar 以載入最新 TCC 權限權杖", "Relaunch MacLimpar to pick up new TCC token"))
                    }

                    Spacer()

                    if prefs.hasFullDiskAccess {
                        Button {
                            prefs.dismissFDAGuideModal()
                            taskCenter.enqueue(
                                key: "scan.startup_bg",
                                module: .startupAndBg,
                                title: L.tr("刷新 TCC 越权与自启审计", "重新整理 TCC 越權與自啟審計", "Refresh TCC Override Audit"),
                                initialStep: L.tr("正在只读加载 TCC.db...", "正在唯讀載入 TCC.db...", "Reading TCC.db...")
                            ) { reporter in
                                await StartupAndBackgroundService.shared.refreshAll(reporter: reporter)
                                let r = await MainActor.run { StartupAndBackgroundService.shared.actionableProtectionRisksCount }
                                return L.tr("TCC 审计已就绪（关注项 \(r) 个）", "TCC 審計已就緒（關注項 \(r) 個）", "TCC audit ready (\(r) alerts)")
                            }
                        } label: {
                            Label(L.tr("完成", "完成", "Done"), systemImage: "checkmark.circle.fill")
                                .font(.system(size: 13, weight: .bold))
                                .padding(.horizontal, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MacLimparTheme.emeraldSafe)
                    } else {
                        Button(L.tr("稍后", "稍後", "Later")) {
                            prefs.dismissFDAGuideModal()
                        }
                    }
                }
            }
            .padding(20)
            .frame(width: 680)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(NSColor.windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(MacLimparTheme.azulejoBlue.opacity(0.25), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.32), radius: 24, x: 0, y: 12)
        }
    }

    private func stepContainer<Content: View>(
        number: String,
        tint: Color,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 25, height: 25)
                Text(number)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(tint)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                content()
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(NSColor.controlBackgroundColor).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1))
    }

    private func probeCheckItem(passed: Bool, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: passed ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundColor(passed ? MacLimparTheme.emeraldSafe : .secondary)
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundColor(passed ? .primary : .secondary)
        }
    }
}
