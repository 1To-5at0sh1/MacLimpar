import Foundation
import AppKit
import Darwin
import ServiceManagement

public struct FullDiskAccessProbeDetail: Equatable {
    public let userTCCDatabaseReadable: Bool
    public let userContainersReadable: Bool
    public let systemTCCDatabaseReadable: Bool
    public let lastErrno: Int32
    public let checkedAt: Date

    public init(
        userTCCDatabaseReadable: Bool,
        userContainersReadable: Bool,
        systemTCCDatabaseReadable: Bool,
        lastErrno: Int32 = 0,
        checkedAt: Date = Date()
    ) {
        self.userTCCDatabaseReadable = userTCCDatabaseReadable
        self.userContainersReadable = userContainersReadable
        self.systemTCCDatabaseReadable = systemTCCDatabaseReadable
        self.lastErrno = lastErrno
        self.checkedAt = checkedAt
    }

    public var isFullyGranted: Bool {
        userTCCDatabaseReadable || userContainersReadable || systemTCCDatabaseReadable
    }
}

/// Accurately detects real XNU kernel Full Disk Access (`kTCCServiceSystemPolicyAllFiles`)
/// using POSIX `open(2)` / `opendir(3)` against the user's own `~/Library/Application Support/com.apple.TCC/TCC.db`
/// (which exists on 100% of Macs and avoids `/Library/.../TCC.db` root-0700 `EACCES` false negatives!).
public enum FullDiskAccessDetector {
    public static func probeDetail() -> FullDiskAccessProbeDetail {
        let home = NSHomeDirectory()
        var capturedErrno: Int32 = 0

        // 1. Gold-standard probe: User's own TCC.db (owned by current user, strictly gated by Full Disk Access)
        var userTCCOK = false
        let userTCCPath = "\(home)/Library/Application Support/com.apple.TCC/TCC.db"
        let ufd = Darwin.open(userTCCPath, O_RDONLY)
        if ufd >= 0 {
            var header = [UInt8](repeating: 0, count: 16)
            let bytesRead = Darwin.read(ufd, &header, 16)
            Darwin.close(ufd)
            if bytesRead > 0 {
                userTCCOK = true
            }
        } else {
            capturedErrno = errno
        }

        // 2. Protected user containers & TimeMachine plist via POSIX opendir / open
        var containersOK = false
        let dirSentinels = [
            "\(home)/Library/Safari",
            "\(home)/Library/Mail",
            "\(home)/Library/Messages",
            "\(home)/Library/Cookies"
        ]
        for dirPath in dirSentinels where FileManager.default.fileExists(atPath: dirPath) {
            if let dirPtr = Darwin.opendir(dirPath) {
                Darwin.closedir(dirPtr)
                containersOK = true
                break
            } else if capturedErrno == 0 {
                capturedErrno = errno
            }
        }

        if !containersOK {
            let tmPath = "/Library/Preferences/com.apple.TimeMachine.plist"
            if FileManager.default.fileExists(atPath: tmPath) {
                let tmfd = Darwin.open(tmPath, O_RDONLY)
                if tmfd >= 0 {
                    Darwin.close(tmfd)
                    containersOK = true
                }
            }
        }

        if !containersOK && userTCCOK {
            containersOK = true
        }

        // 3. Bonus check: System-wide TCC.db (note: may return EACCES 13 on 0700 root dirs even with FDA, so never required alone)
        var sysTCCOK = false
        let sfd = Darwin.open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if sfd >= 0 {
            Darwin.close(sfd)
            sysTCCOK = true
        }

        return FullDiskAccessProbeDetail(
            userTCCDatabaseReadable: userTCCOK,
            userContainersReadable: containersOK,
            systemTCCDatabaseReadable: sysTCCOK,
            lastErrno: (userTCCOK || containersOK || sysTCCOK) ? 0 : capturedErrno,
            checkedAt: Date()
        )
    }

    public static func checkIsGranted() -> Bool {
        return probeDetail().isFullyGranted
    }
}

/// Zero-subprocess live Mac performance monitor powered by Darwin Mach kernel calls (`host_statistics` & `host_statistics64`).
public final class SystemTelemetryService: ObservableObject {
    public static let shared = SystemTelemetryService()

    @Published public private(set) var cpuUsageFraction: Double = 0.08
    @Published public private(set) var memoryUsedGB: Double = 0.0
    @Published public private(set) var memoryTotalGB: Double = 16.0
    @Published public private(set) var memoryFraction: Double = 0.4
    /// XNU kernel memory pressure fraction (0.0 ... 1.0) & level (1 = Normal, 2 = Warn, 4 = Critical)
    @Published public private(set) var memoryPressureFraction: Double = 0.18
    @Published public private(set) var memoryPressureLevel: Int = 1
    @Published public private(set) var memoryCompressedGB: Double = 0.0
    @Published public private(set) var wavePhase: Double = 0.0
    @Published public private(set) var diskFreeGB: Double = 100.0
    @Published public private(set) var diskTotalGB: Double = 512.0
    @Published public private(set) var diskUsedFraction: Double = 0.5

    private let hostPort: mach_port_t = mach_host_self()
    private var prevTicks: (user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)?
    private var phaseTick: Double = 0.0
    private var timer: DispatchSourceTimer?

    private init() {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        self.memoryTotalGB = max(1.0, totalBytes / 1_073_741_824.0)

        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + 0.2, repeating: 2.0)
        t.setEventHandler { [weak self] in
            self?.sampleMetricsOffMainThread()
        }
        self.timer = t
        t.resume()
    }

    private func sampleMetricsOffMainThread() {
        let cpu = readCPULoad()
        let mem = readMemoryAndPressure()
        let disk = readDiskUsage()
        let totalMem = self.memoryTotalGB
        phaseTick += 0.85
        let nextPhase = phaseTick

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.cpuUsageFraction = min(1.0, max(0.0, cpu))
            self.memoryUsedGB = mem.usedGB
            self.memoryFraction = min(1.0, max(0.0, mem.usedGB / totalMem))
            self.memoryPressureFraction = mem.pressureFraction
            self.memoryPressureLevel = mem.pressureLevel
            self.memoryCompressedGB = mem.compressedGB
            self.wavePhase = nextPhase
            self.diskFreeGB = disk.freeGB
            self.diskTotalGB = disk.totalGB
            self.diskUsedFraction = disk.usedFraction
        }
    }

    private func readCPULoad() -> Double {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &load) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return cpuUsageFraction }

        let u = load.cpu_ticks.0
        let s = load.cpu_ticks.1
        let i = load.cpu_ticks.2
        let n = load.cpu_ticks.3

        defer { prevTicks = (u, s, i, n) }
        guard let prev = prevTicks else { return 0.08 }

        let du = Double(u &- prev.user)
        let ds = Double(s &- prev.sys)
        let di = Double(i &- prev.idle)
        let dn = Double(n &- prev.nice)
        let total = du + ds + di + dn
        guard total > 0 else { return cpuUsageFraction }
        return (du + ds + dn) / total
    }

    private func readMemoryAndPressure() -> (usedGB: Double, compressedGB: Double, pressureFraction: Double, pressureLevel: Int) {
        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }

        var pageSize: vm_size_t = 16384
        host_page_size(hostPort, &pageSize)

        let totalBytes = max(1.0, Double(ProcessInfo.processInfo.physicalMemory))
        var usedGB = self.memoryUsedGB
        var compGB = self.memoryCompressedGB
        var fallbackPressure = 0.20

        if kr == KERN_SUCCESS {
            let active = Double(vmStat.active_count) * Double(pageSize)
            let wired = Double(vmStat.wire_count) * Double(pageSize)
            let compressed = Double(vmStat.compressor_page_count) * Double(pageSize)
            let usedBytes = min(totalBytes, active + wired + compressed)
            usedGB = usedBytes / 1_073_741_824.0
            compGB = compressed / 1_073_741_824.0
            fallbackPressure = min(0.96, max(0.08, (wired + compressed * 1.35) / totalBytes))
        }

        var rawLevel: Int32 = 1
        var levelSize = MemoryLayout<Int32>.size
        let lvlOK = sysctlbyname("kern.memorystatus_vm_pressure_level", &rawLevel, &levelSize, nil, 0) == 0
        let kernelLevel = lvlOK ? Int(rawLevel) : 1

        var availPct: Int32 = -1
        var availSize = MemoryLayout<Int32>.size
        var pressureFrac = fallbackPressure
        if sysctlbyname("kern.memorystatus_level", &availPct, &availSize, nil, 0) == 0, availPct >= 0, availPct <= 100 {
            pressureFrac = Double(100 - availPct) / 100.0
        } else {
            if kernelLevel >= 4 {
                pressureFrac = max(pressureFrac, 0.82)
            } else if kernelLevel == 2 {
                pressureFrac = max(pressureFrac, 0.55)
            }
        }

        return (usedGB, compGB, min(0.98, max(0.06, pressureFrac)), kernelLevel)
    }

    private func readDiskUsage() -> (freeGB: Double, totalGB: Double, usedFraction: Double) {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let vals = try? rootURL.resourceValues(forKeys: keys),
              let total = vals.volumeTotalCapacity, total > 0 else {
            return (100.0, 512.0, 0.5)
        }
        let freeBytes = Double(vals.volumeAvailableCapacityForImportantUsage ?? 0)
        let totalBytes = Double(total)
        let freeGB = freeBytes / 1_000_000_000.0
        let totalGB = totalBytes / 1_000_000_000.0
        let usedFrac = min(1.0, max(0.0, (totalBytes - freeBytes) / totalBytes))
        return (freeGB, totalGB, usedFrac)
    }
}

/// Centralized Settings, Full Disk Access Guided Wizard state, Official SMAppService Launch-at-Login, Menu Bar Residence, and GitHub OTA Updater.
@MainActor
public final class AppPreferencesStore: ObservableObject {
    public static let shared = AppPreferencesStore()
    public static let currentVersion = "1.3.2"

    @Published public private(set) var hasFullDiskAccess: Bool = false
    @Published public private(set) var fdaProbeDetail: FullDiskAccessProbeDetail = FullDiskAccessProbeDetail(
        userTCCDatabaseReadable: false,
        userContainersReadable: false,
        systemTCCDatabaseReadable: false
    )
    @Published public var showFDAGuideModal: Bool = false
    @Published public private(set) var fdaManualCheckFeedback: String? = nil

    /// False (default) = Quit immediately when window closes; True = Stay in top menu bar when window closes.
    @Published public var keepResidentInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(keepResidentInMenuBar, forKey: "maclimpar.pref.menubar_resident")
        }
    }

    @Published public private(set) var launchAtLoginEnabled: Bool = false
    @Published public private(set) var launchAtLoginNeedsApproval: Bool = false
    @Published public var loginItemMessage: String? = nil

    @Published public var githubRepoSlug: String {
        didSet {
            UserDefaults.standard.set(githubRepoSlug, forKey: "maclimpar.pref.ota_repo")
        }
    }
    @Published public private(set) var isCheckingOTA: Bool = false
    @Published public private(set) var otaStatusText: String = ""
    @Published public private(set) var latestReleaseURL: URL? = nil

    private var fdaLivePollTask: Task<Void, Never>? = nil

    private init() {
        self.keepResidentInMenuBar = UserDefaults.standard.bool(forKey: "maclimpar.pref.menubar_resident")
        self.githubRepoSlug = UserDefaults.standard.string(forKey: "maclimpar.pref.ota_repo") ?? "1To-5at0sh1/MacLimpar"
        refreshSystemStates()
    }

    public var runningAppPath: String {
        Bundle.main.bundleURL.path
    }

    public func refreshSystemStates() {
        let detail = FullDiskAccessDetector.probeDetail()
        fdaProbeDetail = detail
        hasFullDiskAccess = detail.isFullyGranted

        let status = SMAppService.mainApp.status
        launchAtLoginEnabled = (status == .enabled)
        launchAtLoginNeedsApproval = (status == .requiresApproval)
    }

    public func presentFDAGuideModal() {
        refreshSystemStates()
        fdaManualCheckFeedback = nil
        showFDAGuideModal = true

        fdaLivePollTask?.cancel()
        fdaLivePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self = self, self.showFDAGuideModal else { break }
                self.refreshSystemStates()
            }
        }
    }

    public func dismissFDAGuideModal() {
        showFDAGuideModal = false
        fdaLivePollTask?.cancel()
        fdaLivePollTask = nil
    }

    public func runImmediateManualFDACheck() {
        refreshSystemStates()
        let L = LocalizationManager.shared
        let timeStr = fdaProbeDetail.checkedAt.formatted(date: .omitted, time: .standard)
        if hasFullDiskAccess {
            fdaManualCheckFeedback = L.tr(
                "✅ [\(timeStr)] 检测通过！完全磁盘访问权限已生效。",
                "✅ [\(timeStr)] 檢測通過！完全磁碟取用權限已生效。",
                "✅ [\(timeStr)] Verified! Full Disk Access is active."
            )
        } else {
            fdaManualCheckFeedback = L.tr(
                "🟠 [\(timeStr)] 仍被系统拦截 (errno \(fdaProbeDetail.lastErrno))：若系统设置里开关已是开启状态，说明绑定到了旧编译版本的残留签名，请点上方【重置旧授权】后重新添加 /Applications/MacLimpar.app，或点【重启生效】。",
                "🟠 [\(timeStr)] 仍被系統攔截 (errno \(fdaProbeDetail.lastErrno))：若系統設定裡開關已是開啟狀態，代表綁定到了舊編譯版本的殘留簽章，請點上方【重置舊授權】後重新加入 /Applications/MacLimpar.app，或點【重啟生效】。",
                "🟠 [\(timeStr)] Blocked by TCC (errno \(fdaProbeDetail.lastErrno)): If toggle is already ON, it points to an old build's ad-hoc hash — click 'Reset Old' then re-enable /Applications/MacLimpar.app, or click 'Relaunch'."
            )
        }
    }

    /// Clears stale ad-hoc `cdhash` TCC records from earlier local builds so toggling ON binds cleanly to the current `/Applications/MacLimpar.app` binary.
    public func resetStaleSelfTCCEntry() async {
        let L = LocalizationManager.shared
        _ = try? await ConcurrencyLimiter.shared.runUtility {
            SafeSubprocessRunner.run(
                executable: "/usr/bin/tccutil",
                arguments: ["reset", "SystemPolicyAllFiles", "org.maclimpar.app"],
                timeoutSeconds: 3.0
            )
        }
        refreshSystemStates()
        fdaManualCheckFeedback = L.tr(
            "已清除旧版本的失效签名记录。现在请在系统设置 -> 完全磁盘访问权限中点 + 号选择 /Applications/MacLimpar.app 并开启。",
            "已清除舊版本的失效簽章紀錄。現在請在系統設定 -> 完全磁碟取用權限中點 + 號選擇 /Applications/MacLimpar.app 並開啟。",
            "Cleared stale build entry. Now click + in Full Disk Access and add /Applications/MacLimpar.app."
        )
    }

    public func revealCurrentAppBundleInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public func relaunchAppToApplyPermissions() {
        let bundlePath = Bundle.main.bundleURL.path
        let quoted = SafeTrashEngine.shared.shellQuote(bundlePath)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.45 && open \(quoted)"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        NSApplication.shared.terminate(nil)
    }

    public func setLaunchAtLogin(_ turnOn: Bool) {
        let L = LocalizationManager.shared
        do {
            if turnOn {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshSystemStates()
            if launchAtLoginNeedsApproval {
                loginItemMessage = L.tr("已提交注册，请在弹出的系统设置“登录项”中允许 MacLimpar。", "已提交註冊，請在彈出的系統設定「登入項目」中允許 MacLimpar。", "Registered; please approve MacLimpar in System Settings > Login Items.")
            } else {
                loginItemMessage = nil
            }
        } catch {
            refreshSystemStates()
            loginItemMessage = error.localizedDescription
        }
    }

    public func openSystemLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func openFullDiskAccessSettings() {
        _ = FullDiskAccessDetector.probeDetail()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openPrivacyAndSecuritySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }

    public func checkGitHubAppOTA() async {
        let L = LocalizationManager.shared
        let slug = githubRepoSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard slug.contains("/"), !isCheckingOTA else { return }
        isCheckingOTA = true
        otaStatusText = L.tr("正在查询 GitHub Releases (\(slug))...", "正在查詢 GitHub Releases (\(slug))...", "Checking GitHub Releases (\(slug))...")
        defer { isCheckingOTA = false }

        guard let apiURL = URL(string: "https://api.github.com/repos/\(slug)/releases/latest") else {
            otaStatusText = L.tr("仓库地址格式应为 用户名/仓库名", "儲存庫格式應為 使用者名稱/儲存庫名", "Repo format should be owner/repo")
            return
        }

        do {
            var req = URLRequest(url: apiURL, timeoutInterval: 15)
            req.setValue("MacLimpar-OTA/1.3.2", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 {
                otaStatusText = L.tr("当前仓库尚未发布 Release（当前已是本地最新 v\(Self.currentVersion)）。", "目前儲存庫尚未發佈 Release（目前已是本機最新 v\(Self.currentVersion)）。", "No GitHub Release published yet (running local v\(Self.currentVersion)).")
                return
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else {
                otaStatusText = L.tr("无法解析版本响应", "無法解析版本回應", "Could not parse release response")
                return
            }
            let cleanRemote = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            if let htmlStr = json["html_url"] as? String, let u = URL(string: htmlStr) {
                latestReleaseURL = u
            }
            if cleanRemote != Self.currentVersion && cleanRemote.compare(Self.currentVersion, options: .numeric) == .orderedDescending {
                otaStatusText = L.tr("🎉 发现新版本 \(tag)！点击右侧按钮前往下载更新。", "🎉 發現新版本 \(tag)！點擊右側按鈕前往下載更新。", "🎉 New release \(tag) available! Click Open Release to download.")
            } else {
                otaStatusText = L.tr("✅ 当前 v\(Self.currentVersion) 已是最新版本（远端：\(tag)）。", "✅ 目前 v\(Self.currentVersion) 已是最新版本（遠端：\(tag)）。", "✅ You are on the latest version v\(Self.currentVersion) (remote: \(tag)).")
            }
        } catch {
            otaStatusText = L.tr("检查失败：\(error.localizedDescription)", "檢查失敗：\(error.localizedDescription)", "OTA check failed: \(error.localizedDescription)")
        }
    }
}
