import Foundation
import AppKit
import Darwin

/// Low-level exit hook storage accessible from a `@convention(c)` `atexit` handler without Swift closure captures.
private enum EphemeralRootExitRegistry {
    private static let lock = NSLock()
    private static var registeredHook = false
    private static var sessionDir: String? = nil
    private static var fifoPath: String? = nil
    private static var token: String? = nil
    private static var workerPID: Int32 = 0

    static func register(sessionDir: String, fifoPath: String, token: String, workerPID: Int32) {
        lock.lock()
        defer { lock.unlock() }
        self.sessionDir = sessionDir
        self.fifoPath = fifoPath
        self.token = token
        self.workerPID = workerPID

        if !registeredHook {
            registeredHook = true
            _ = Darwin.atexit {
                EphemeralRootExitRegistry.forceSurrenderSynchronously()
            }
        }
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        self.sessionDir = nil
        self.fifoPath = nil
        self.token = nil
        self.workerPID = 0
    }

    static func forceSurrenderSynchronously() {
        lock.lock()
        let dir = self.sessionDir
        let fifo = self.fifoPath
        let tok = self.token
        self.sessionDir = nil
        self.fifoPath = nil
        self.token = nil
        self.workerPID = 0
        lock.unlock()

        if let fifo = fifo, let tok = tok {
            let fd = Darwin.open(fifo, O_WRONLY | O_NONBLOCK)
            if fd >= 0 {
                let bytes = Array("EXIT \(tok) SURRENDER\n".utf8)
                bytes.withUnsafeBytes { rawBuf in
                    if let base = rawBuf.baseAddress {
                        _ = Darwin.write(fd, base, rawBuf.count)
                    }
                }
                Darwin.close(fd)
            }
        }
        if let dir = dir {
            try? FileManager.default.removeItem(atPath: dir)
        }
    }
}

/// Manages a strictly ephemeral, in-memory-session root worker tied to MacLimpar's PID.
/// - ZERO `SMJobBless`, ZERO `/Library/PrivilegedHelperTools`, ZERO persistent `LaunchDaemon`, ZERO `UserDefaults` persistence.
/// - Prompted ONCE when toggled ON by the user; executes privileged Trash moves, `chflags`, and `launchctl` freeze/wake with 0 repeated password popups.
/// - Guaranteed triple-failsafe surrender on app quit:
///   1. Explicit `SURRENDER` command in `applicationWillTerminate` & window close
///   2. C `atexit(...)` synchronous surrender hook
///   3. 1-second `kill -0 <MacLimpar_PID>` parent-alive watchdog inside the worker script (survives even `SIGKILL` / crashes!)
@MainActor
public final class EphemeralRootSessionManager: ObservableObject {
    public static let shared = EphemeralRootSessionManager()

    @Published public private(set) var isElevated: Bool = false
    @Published public private(set) var isTransitioning: Bool = false
    @Published public private(set) var elevatedSince: Date? = nil
    @Published public private(set) var executedCommandsCount: Int = 0
    @Published public var statusMessage: String? = nil

    private var activeSessionDir: String? = nil
    private var activeToken: String? = nil
    private var activeWorkerPID: Int32 = 0
    private var healthMonitorTask: Task<Void, Never>? = nil

    private init() {}

    public func toggleRootSession() async {
        if isTransitioning { return }
        if isElevated {
            surrenderRootSession()
        } else {
            _ = await acquireRootSession()
        }
    }

    public func acquireRootSession() async -> Bool {
        if isElevated { return true }
        if isTransitioning { return false }

        isTransitioning = true
        defer { isTransitioning = false }

        let L = LocalizationManager.shared
        let appPID = getpid()
        let uid = getuid()
        let gid = getgid()
        let randID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let tok = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

        let dir = "/tmp/maclimpar_ephem_\(appPID)_\(randID)"
        guard Darwin.mkdir(dir, 0o700) == 0 else {
            statusMessage = L.tr("无法创建安全临时会话目录。", "無法建立安全暫存會話目錄。", "Failed to create secure temporary session directory.")
            return false
        }

        let fifoPath = "\(dir)/cmd.fifo"
        guard Darwin.mkfifo(fifoPath, 0o600) == 0 else {
            try? FileManager.default.removeItem(atPath: dir)
            statusMessage = L.tr("无法创建会话安全管道。", "無法建立會話安全管道。", "Failed to create session FIFO.")
            return false
        }

        let tokenFile = "\(dir)/token.secret"
        let workerScriptPath = "\(dir)/worker.sh"

        do {
            try tok.write(toFile: tokenFile, atomically: true, encoding: .utf8)
            _ = Darwin.chmod(tokenFile, 0o600)

            let workerSource = #"""
            #!/bin/bash
            exec </dev/null >/dev/null 2>&1
            SESSION_DIR="$1"
            APP_PID="$2"
            USER_UID="$3"
            USER_GID="$4"

            TOKEN_FILE="${SESSION_DIR}/token.secret"
            if [ ! -f "${TOKEN_FILE}" ]; then
              rm -rf "${SESSION_DIR}" 2>/dev/null || true
              exit 1
            fi
            EXPECTED_TOKEN="$(cat "${TOKEN_FILE}")"
            rm -f "${TOKEN_FILE}"

            WORKER_PID=$$
            printf '%d\n' "${WORKER_PID}" > "${SESSION_DIR}/worker.pid"
            chown "${USER_UID}:${USER_GID}" "${SESSION_DIR}/worker.pid" 2>/dev/null || true

            (
              while kill -0 "${APP_PID}" 2>/dev/null && [ -d "${SESSION_DIR}" ]; do
                sleep 1
              done
              rm -rf "${SESSION_DIR}" 2>/dev/null || true
              kill -TERM "${WORKER_PID}" 2>/dev/null || true
              sleep 0.2
              kill -KILL "${WORKER_PID}" 2>/dev/null || true
            ) </dev/null >/dev/null 2>&1 &
            WATCHDOG_PID=$!

            exec 3<> "${SESSION_DIR}/cmd.fifo"

            printf 'READY\n' > "${SESSION_DIR}/ready.flag"
            chown "${USER_UID}:${USER_GID}" "${SESSION_DIR}/ready.flag" 2>/dev/null || true

            while IFS=' ' read -r REQ_ID IN_TOKEN ACTION <&3; do
              [ "${IN_TOKEN}" = "${EXPECTED_TOKEN}" ] || continue
              if [ "${ACTION}" = "SURRENDER" ]; then
                rm -rf "${SESSION_DIR}" 2>/dev/null || true
                kill -TERM "${WATCHDOG_PID}" 2>/dev/null || true
                exit 0
              fi
              JOB_SH="${SESSION_DIR}/job_${REQ_ID}.sh"
              if [ -f "${JOB_SH}" ]; then
                /bin/bash "${JOB_SH}" > "${SESSION_DIR}/res_${REQ_ID}.out" 2>&1
                RC=$?
                rm -f "${JOB_SH}"
              else
                RC=127
              fi
              chown "${USER_UID}:${USER_GID}" "${SESSION_DIR}/res_${REQ_ID}.out" 2>/dev/null || true
              printf '%d\n' "${RC}" > "${SESSION_DIR}/res_${REQ_ID}.tmp"
              chown "${USER_UID}:${USER_GID}" "${SESSION_DIR}/res_${REQ_ID}.tmp" 2>/dev/null || true
              mv -f "${SESSION_DIR}/res_${REQ_ID}.tmp" "${SESSION_DIR}/res_${REQ_ID}.status"
            done

            rm -rf "${SESSION_DIR}" 2>/dev/null || true
            kill -TERM "${WATCHDOG_PID}" 2>/dev/null || true
            """#

            try workerSource.write(toFile: workerScriptPath, atomically: true, encoding: .utf8)
            _ = Darwin.chmod(workerScriptPath, 0o700)
        } catch {
            try? FileManager.default.removeItem(atPath: dir)
            statusMessage = error.localizedDescription
            return false
        }

        let qWorker = SafeTrashEngine.shared.shellQuote(workerScriptPath)
        let qDir = SafeTrashEngine.shared.shellQuote(dir)
        let launchCmd = "/bin/bash \(qWorker) \(qDir) \(appPID) \(uid) \(gid) </dev/null >/dev/null 2>&1 &"
        let authOK = Self.invokeAppleScriptAdmin(launchCmd)

        guard authOK else {
            try? FileManager.default.removeItem(atPath: dir)
            statusMessage = L.tr("已取消管理员密码输入，保持标准权限模式。", "已取消管理員密碼輸入，保持標準權限模式。", "Authorization cancelled; remaining in standard mode.")
            return false
        }

        let readyFlag = "\(dir)/ready.flag"
        let pidFile = "\(dir)/worker.pid"
        var becameReady = false
        for _ in 0..<80 {
            if FileManager.default.fileExists(atPath: readyFlag) {
                becameReady = true
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        guard becameReady else {
            try? FileManager.default.removeItem(atPath: dir)
            statusMessage = L.tr("临时最高权限通道握手超时，已自动清理。", "臨時最高權限通道握手逾時，已自動清理。", "Ephemeral root handshake timed out; cleaned up.")
            return false
        }

        let wPID = Int32((try? String(contentsOfFile: pidFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0") ?? 0
        self.activeSessionDir = dir
        self.activeToken = tok
        self.activeWorkerPID = wPID
        self.isElevated = true
        self.elevatedSince = Date()
        self.executedCommandsCount = 0
        self.statusMessage = L.tr(
            "⚡ 本次运行最高权限已开启！清理系统残留、防复活锁与休眠服务均免重复输密码；退出软件时将强制自动交还。",
            "⚡ 本次運行最高權限已開啟！清理系統殘留、防復活鎖與休眠服務均免重複輸密碼；退出軟體時將強制自動交還。",
            "⚡ Ephemeral Root Active! Zero repeated password prompts until quit (auto-surrendered on exit)."
        )

        EphemeralRootExitRegistry.register(sessionDir: dir, fifoPath: fifoPath, token: tok, workerPID: wPID)
        startHealthWatchdog()
        return true
    }

    public func surrenderRootSession() {
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        EphemeralRootExitRegistry.forceSurrenderSynchronously()

        let wasElevated = isElevated
        activeSessionDir = nil
        activeToken = nil
        activeWorkerPID = 0
        isElevated = false
        elevatedSince = nil

        if wasElevated {
            let L = LocalizationManager.shared
            statusMessage = L.tr(
                "🔒 已立即销毁并交还最高权限，恢复标准安全模式。",
                "🔒 已立即銷毀並交還最高權限，恢復標準安全模式。",
                "🔒 Root session destroyed and privileges surrendered immediately."
            )
        }
    }

    public nonisolated static func synchronousSurrenderOnExit() {
        EphemeralRootExitRegistry.forceSurrenderSynchronously()
    }

    /// Executes a shell script inside the active ephemeral root session without prompting for a password.
    /// Returns `nil` if no active healthy root session is available (caller can fall back to single-shot prompt).
    public func executePrivilegedScript(_ shellCommand: String, timeoutSeconds: TimeInterval = 45.0) async -> Bool? {
        guard isElevated,
              let dir = activeSessionDir,
              let tok = activeToken else {
            return nil
        }

        let fifoPath = "\(dir)/cmd.fifo"
        guard FileManager.default.fileExists(atPath: fifoPath) else {
            surrenderRootSession()
            return nil
        }

        let reqID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let jobPath = "\(dir)/job_\(reqID).sh"
        let statusPath = "\(dir)/res_\(reqID).status"
        let outPath = "\(dir)/res_\(reqID).out"

        do {
            try shellCommand.write(toFile: jobPath, atomically: true, encoding: .utf8)
            _ = Darwin.chmod(jobPath, 0o600)
        } catch {
            return nil
        }

        let fd = Darwin.open(fifoPath, O_WRONLY | O_NONBLOCK)
        guard fd >= 0 else {
            try? FileManager.default.removeItem(atPath: jobPath)
            surrenderRootSession()
            return nil
        }

        let payloadBytes = Array("\(reqID) \(tok) RUN\n".utf8)
        let wroteOK = payloadBytes.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            return Darwin.write(fd, base, rawBuf.count) == rawBuf.count
        }
        Darwin.close(fd)

        guard wroteOK else {
            try? FileManager.default.removeItem(atPath: jobPath)
            surrenderRootSession()
            return nil
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: statusPath),
               let raw = try? String(contentsOfFile: statusPath, encoding: .utf8),
               let code = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try? FileManager.default.removeItem(atPath: statusPath)
                try? FileManager.default.removeItem(atPath: outPath)
                executedCommandsCount += 1
                return (code == 0)
            }
            if !isWorkerAlive() {
                try? FileManager.default.removeItem(atPath: jobPath)
                surrenderRootSession()
                return nil
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        try? FileManager.default.removeItem(atPath: jobPath)
        try? FileManager.default.removeItem(atPath: statusPath)
        try? FileManager.default.removeItem(atPath: outPath)
        return false
    }

    /// Safe temp-file-backed AppleScript admin invocation (eliminates multiline/quote escaping bugs in `NSAppleScript`!).
    public static func runSingleShotAdminScriptFile(_ shellCommand: String) -> Bool {
        let tmpScript = "/tmp/maclimpar_oneshot_\(getpid())_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).sh"
        defer { try? FileManager.default.removeItem(atPath: tmpScript) }

        do {
            try shellCommand.write(toFile: tmpScript, atomically: true, encoding: .utf8)
            _ = Darwin.chmod(tmpScript, 0o700)
        } catch {
            return false
        }

        let cmd = "/bin/bash \(SafeTrashEngine.shared.shellQuote(tmpScript))"
        return invokeAppleScriptAdmin(cmd)
    }

    private static func invokeAppleScriptAdmin(_ commandLine: String) -> Bool {
        let escaped = commandLine
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"
        var errorDict: NSDictionary?
        let script = NSAppleScript(source: source)
        _ = script?.executeAndReturnError(&errorDict)
        return errorDict == nil
    }

    private func isWorkerAlive() -> Bool {
        guard let dir = activeSessionDir, FileManager.default.fileExists(atPath: dir) else {
            return false
        }
        if activeWorkerPID > 0 {
            if Darwin.kill(activeWorkerPID, 0) == 0 || errno == EPERM {
                return true
            }
            return false
        }
        return true
    }

    private func startHealthWatchdog() {
        healthMonitorTask?.cancel()
        healthMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self = self, self.isElevated else { break }
                if !self.isWorkerAlive() {
                    self.surrenderRootSession()
                    break
                }
            }
        }
    }
}
