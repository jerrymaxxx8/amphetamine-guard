import Foundation
import AppKit
import IOKit
import IOKit.pwr_mgt
import IOKit.ps
import Darwin

let fm = FileManager.default
let userHome = String(cString: getpwuid(getuid()).pointee.pw_dir)
let base = userHome + "/Library/Application Support/AmphetamineGuard"
let statePath = base + "/session.json"
let recoveryPath = base + "/recovery.json"
let blockedPath = base + "/blocked.json"
let logPath = base + "/events.log"
let markerDir = userHome + "/Library/Containers/com.if.Amphetamine/Data/Library/Application Support/Amphetamine/cdmPowerAdapter"
let markerPath = markerDir + "/cdmPowerAdapter.amphetamine"
let label = "local.amphetamine.session-guard"
let service = "gui/\(getuid())/\(label)"
let stateQueue = DispatchQueue(label: "local.amphetamine.guard.events", qos: .utility)
let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

enum Failure: Error { case message(String) }
func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure.message(message) }
}
func bootID() -> String {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0 else { return "unknown" }
    var bytes = [CChar](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return "unknown" }
    return String(cString: bytes)
}
func rootBool(_ key: String) -> Bool? {
    guard root != 0, let value = IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
    return (value as? NSNumber)?.boolValue
}
func owner() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.if.Amphetamine").first { !$0.isTerminated }
}
func ownerMatches(_ session: Session) -> Bool {
    guard let app = NSRunningApplication(processIdentifier: session.ownerPID), !app.isTerminated,
          app.bundleIdentifier == "com.if.Amphetamine", let started = app.launchDate else { return false }
    return abs(started.timeIntervalSince1970 - session.ownerStarted) < 0.01
}
func assertionIdentity(_ pid: Int32) -> String? {
    var unmanaged: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess, let unmanaged else { return nil }
    let all = unmanaged.takeRetainedValue() as NSDictionary
    guard let value = all[NSNumber(value: pid)] else { return "" }
    guard let assertions = value as? [[String: Any]] else { return nil }
    return sleepAssertionIdentity(assertions)
}
func activeAssertion(_ pid: Int32) -> Bool? {
    assertionIdentity(pid).map { !$0.isEmpty }
}
func guardAlive(_ pid: Int32) -> Bool {
    guard pid > 0, kill(pid, 0) == 0 else { return false }
    var bytes = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return false }
    return String(cString: bytes) == base + "/amphetamine-guard"
}
func safetyReason() -> String? {
    if ProcessInfo.processInfo.thermalState == .critical { return "critical-temperature" }
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for item in list {
        guard let dict = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any],
              dict[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              dict[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
              let current = dict[kIOPSCurrentCapacityKey] as? Int,
              let max = dict[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        if current * 100 / max <= 10 { return "battery-at-or-below-10-percent" }
    }
    return nil
}

func loadSession() throws -> Session? {
    guard fm.fileExists(atPath: statePath) else { return nil }
    return try JSONDecoder().decode(Session.self, from: Data(contentsOf: URL(fileURLWithPath: statePath)))
}
func save(_ session: Session) throws {
    let data = try JSONEncoder().encode(session)
    try data.write(to: URL(fileURLWithPath: statePath), options: .atomic)
}
func withLock<T>(_ body: () throws -> T) throws -> T {
    let fd = open(base + "/control.lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Failure.message("cannot-open-lock") }
    defer { close(fd) }
    let deadline = uptime() + 8
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        if errno != EWOULDBLOCK || uptime() >= deadline { throw Failure.message("control-lock-timeout") }
        usleep(20_000)
    }
    defer { flock(fd, LOCK_UN) }
    return try body()
}

// Fixed executable/arguments, no shell; even a stuck privileged command has a deadline.
func run(_ executable: String, _ arguments: [String], timeout: Double = 4) throws -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": userHome]
    let done = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in done.signal() }
    try task.run()
    if done.wait(timeout: .now() + timeout) == .timedOut {
        task.terminate()
        if done.wait(timeout: .now() + 0.5) == .timedOut {
            kill(task.processIdentifier, SIGKILL)
            _ = done.wait(timeout: .now() + 0.5)
        }
        throw Failure.message("command-timeout: \(executable)")
    }
    return task.terminationStatus
}
func setGate(_ disabled: Bool) throws {
    if rootBool("SleepDisabled") == disabled { return }
    let result = try run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"])
    try require(result == 0, "pmset-failed-\(result)")
    for _ in 0..<20 {
        if rootBool("SleepDisabled") == disabled { return }
        usleep(20_000)
    }
    throw Failure.message("gate-verification-failed")
}
// Bounded transition log: no heartbeat, polling, or event-by-event disk logging.
func log(_ message: String) {
    if let size = (try? fm.attributesOfItem(atPath: logPath)[.size]) as? NSNumber, size.intValue > 65536 {
        try? fm.removeItem(atPath: logPath + ".1")
        try? fm.moveItem(atPath: logPath, toPath: logPath + ".1")
    }
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    let fd = open(logPath, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return }
    _ = line.withCString { write(fd, $0, strlen($0)) }
    close(fd)
}
func clearOwnRecord() throws {
    if fm.fileExists(atPath: statePath) { try fm.removeItem(atPath: statePath) }
}
func notifyFailure(_ reason: String) {
    let script = "on run argv\n display notification (item 1 of argv) with title \"Amphetamine 合盖保护\"\nend run"
    _ = try? run("/usr/bin/osascript", ["-e", script, "保护已停止：\(reason)。请查看 AmphetamineGuard/events.log。"], timeout: 3)
}
func disarmService(_ reason: String) -> Never {
    log("ERROR service-disabled reason=\(reason)")
    notifyFailure(reason)
    // If filesystem failure prevents removal of demand, unload instead of respawning.
    _ = try? run("/bin/launchctl", ["bootout", service], timeout: 3)
    exit(1)
}
func retireDemand(to path: String) throws {
    if fm.fileExists(atPath: statePath) {
        try require(rename(statePath, path) == 0, "cannot-disarm-demand")
    }
}
func sleepAfterEndLocked(_ session: Session, reason: String) {
    guard isSessionEnd(reason), session.phase == "active" else { return }
    let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
    defer { if connection != 0 { IOServiceClose(connection) } }
    let outcome = completeEndSleep(reason: reason, wasActive: true, snapshot: {
        let app = owner()
        let active = app.map { activeAssertion($0.processIdentifier) } ?? false
        // Read lid last, as close to the sleep request as practical.
        return EndSleepSnapshot(sameBoot: session.boot == bootID(),
                                sessionPresent: fm.fileExists(atPath: statePath),
                                amphetamineActive: active,
                                sleepDisabled: rootBool("SleepDisabled"),
                                lidClosed: rootBool("AppleClamshellState"))
    }, request: {
        guard connection != 0 else { return kIOReturnNotOpen }
        return IOPMSleepSystem(connection)
    })
    switch outcome {
    case .skipped(let why): log("end-sleep token=\(session.token) skipped=\(why)")
    case .requested(let code):
        // API acceptance is not proof the machine finished sleeping. Correlate
        // this event with powerd's sleep/wake log during the real closed-lid test.
        log("end-sleep token=\(session.token) requested result=\(code)")
    }
}
// Match the original Power Protect contract: ending its session restores 0.
// This global bool cannot encode third-party ownership; it is not a multi-app lock.
func finishLocked(_ session: Session, reason: String) throws {
    var stopped = session
    stopped.phase = "stopping"
    stopped.readyPID = 0
    // A full disk must not prevent the most important operation: releasing sleep.
    let stateSaved = (try? save(stopped)) != nil
    let shouldBlock = ["conflict-limit-stand-down", "repeated-guard-crashes", "reconcile-error",
                       "critical-temperature", "battery-at-or-below-10-percent", "guard-start-failed", "start-failed"].contains(reason)
                       || reason.hasPrefix("setup-error")
    if shouldBlock {
        var blocked = session
        blocked.phase = "blocked: " + reason
        // Not a launchd demand path. It prevents a repeated enable resetting the budget.
        do { try JSONEncoder().encode(blocked).write(to: URL(fileURLWithPath: blockedPath), options: .atomic) }
        catch { log("ERROR cannot-persist-conflict-latch: \(error)") }
    }
    do {
        try setGate(false)
        do { try clearOwnRecord() } catch { disarmService("cannot-remove-session-after-release") }
        if fm.fileExists(atPath: recoveryPath) { try? fm.removeItem(atPath: recoveryPath) }
        log("stop token=\(session.token) reason=\(reason) restored=0 retakes=\(session.budget.total) stateSaved=\(stateSaved)")
    } catch {
        // Do not leave the launchd demand armed on persistent restore failure.
        do { try retireDemand(to: recoveryPath) } catch { disarmService("restoration-and-demand-cleanup-failed") }
        log("ERROR restoration-failed reason=\(reason) details=\(error); recovery.json retained")
        notifyFailure("恢复睡眠失败；已停止重试")
        throw error
    }
    // A failed sleep request must not turn successful restoration into recovery
    // demand, or relaunch a watcher. Cleanup above makes this a one-shot action.
    sleepAfterEndLocked(session, reason: reason)
}

func start() throws {
    let token: String = try withLock {
        guard let app = owner(), let launched = app.launchDate else { throw Failure.message("Amphetamine-is-not-running") }
        guard let identity = assertionIdentity(app.processIdentifier), !identity.isEmpty else {
            throw Failure.message("no-active-Amphetamine-session")
        }
        try require(safetyReason() == nil, "unsafe-power-or-temperature")
        if fm.fileExists(atPath: blockedPath) {
            let blocked = try JSONDecoder().decode(Session.self, from: Data(contentsOf: URL(fileURLWithPath: blockedPath)))
            try require(blocked.boot != bootID() || !ownerMatches(blocked) || blocked.assertionIdentity != identity,
                        "protection-blocked-end-current-session-first")
            try fm.removeItem(atPath: blockedPath)
        }
        if let existing = try loadSession() {
            if existing.phase == "active", existing.boot == bootID(), ownerMatches(existing), existing.assertionIdentity == identity {
                if !guardAlive(existing.readyPID) {
                    var pending = existing
                    pending.readyPID = 0
                    try save(pending)
                }
                return existing.token
            }
            try finishLocked(existing, reason: "replace-stale-session")
        }
        var session = Session(ownerPID: app.processIdentifier, ownerStarted: launched.timeIntervalSince1970, boot: bootID(), began: uptime())
        session.assertionIdentity = identity
        try require(session.boot != "unknown", "cannot-identify-boot")
        try save(session) // Write intent first, so a crash during pmset can be recovered.
        do { try setGate(true) } catch {
            try? finishLocked(session, reason: "start-failed")
            throw error
        }
        log("start token=\(session.token) owner=\(session.ownerPID)")
        return session.token
    }
    do {
        try require(try run("/bin/launchctl", ["kickstart", service]) == 0, "launchd-kickstart-failed")
        let deadline = uptime() + 6
        while uptime() < deadline {
            if let session = try loadSession(), session.token == token, guardAlive(session.readyPID) { print("success"); return }
            usleep(50_000)
        }
        throw Failure.message("guard-ready-timeout")
    } catch {
        try? withLock { if let session = try loadSession(), session.token == token { try finishLocked(session, reason: "guard-start-failed") } }
        throw error
    }
}
func stop() throws {
    var oldPID: Int32 = 0
    try withLock {
        if let session = try loadSession() { oldPID = session.readyPID; try finishLocked(session, reason: "PowerProtect-disable") }
        else {
            if rootBool("SleepDisabled") == true { try setGate(false); log("stop original-PowerProtect-fallback restored=0") }
            if rootBool("SleepDisabled") == false, fm.fileExists(atPath: recoveryPath) { try fm.removeItem(atPath: recoveryPath) }
        }
        if fm.fileExists(atPath: blockedPath) { try fm.removeItem(atPath: blockedPath) }
    }
    // The directory event wakes the watcher; wait before a rapid following start.
    let deadline = uptime() + 3
    while guardAlive(oldPID), uptime() < deadline { usleep(20_000) }
    print("success")
}

final class Guard {
    var token = ""
    var notificationPort: IONotificationPortRef?
    var interest: io_object_t = 0
    var sources: [DispatchSourceProtocol] = []
    var powerFileSource: DispatchSourceFileSystemObject?
    var pending = false
    var lastCheck: Double = 0
    var sourceReason = "initial"
    var unknownSince: Double?
    var observer: NSObjectProtocol?
    var preferencesToken: Int32 = 0
    var preferencesTimer: DispatchSourceTimer?
    var preferencesChecks = 0

    func trigger(_ reason: String) {
        guard !pending else { return }
        pending = true
        sourceReason = reason
        // A fixed window, not a sliding debounce: event storms cannot postpone checks.
        let delay = max(0, 0.25 - (uptime() - lastCheck))
        let action = {
            self.pending = false
            self.lastCheck = uptime()
            self.check(self.sourceReason)
        }
        if delay == 0 { stateQueue.async(execute: action) }
        else { stateQueue.asyncAfter(deadline: .now() + delay, execute: action) }
    }
    func watchDir(_ path: String, reason: String) throws {
        let fd = open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        try require(fd >= 0, "cannot-watch-\(reason)")
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: stateQueue)
        source.setEventHandler { self.trigger(reason) }
        source.setCancelHandler { close(fd) }
        source.resume()
        sources.append(source)
    }
    func watchPowerFile() {
        guard powerFileSource == nil else { return }
        let fd = open("/Library/Preferences/com.apple.PowerManagement.plist", O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: stateQueue)
        source.setEventHandler {
            let data = source.data
            if !data.intersection([.delete, .rename, .revoke]).isEmpty {
                source.cancel()
                self.powerFileSource = nil
                stateQueue.asyncAfter(deadline: .now() + 0.1) { self.watchPowerFile() }
            }
            self.trigger("power-settings-file")
        }
        source.setCancelHandler { close(fd) }
        powerFileSource = source
        source.resume()
    }
    func begin() throws {
        guard let initial = try loadSession() else { exit(0) }
        token = initial.token
        try watchDir(base, reason: "session-state")
        // Other apps' containers are privacy-protected for a LaunchAgent on macOS.
        // The Power Protect hook's session.json is the explicit closed-lid lease;
        // IOPM assertions and the owner's identity independently bound its lifetime.
        watchPowerFile()
        // IOPMSetSystemPowerSetting posts this Darwin notification. powerd applies
        // the change asynchronously, so do three short, read-only follow-up checks.
        // The name is an Apple implementation detail: keep IOKit/file/10s fallbacks.
        let preferencesTimer = DispatchSource.makeTimerSource(flags: .strict, queue: stateQueue)
        self.preferencesTimer = preferencesTimer
        preferencesTimer.schedule(deadline: .distantFuture)
        preferencesTimer.setEventHandler {
            self.preferencesChecks -= 1
            self.lastCheck = uptime()
            self.check("power-prefs-notify")
            if self.preferencesChecks <= 0 { preferencesTimer.schedule(deadline: .distantFuture) }
        }
        preferencesTimer.resume()
        let registration = notify_register_dispatch("com.apple.system.powermanagement.prefschange", &preferencesToken, stateQueue) { _ in
            // Do not postpone an already scheduled check when notifications cluster.
            let wasIdle = self.preferencesChecks == 0
            self.preferencesChecks = 3
            if wasIdle {
                preferencesTimer.schedule(deadline: .now() + 0.05, repeating: .milliseconds(200), leeway: .milliseconds(10))
            }
        }
        if registration != NOTIFY_STATUS_OK { log("prefs-notify-unavailable; using fallback observers") }
        let process = DispatchSource.makeProcessSource(identifier: initial.ownerPID, eventMask: .exit, queue: stateQueue)
        process.setEventHandler { self.trigger("Amphetamine-exit") }
        process.resume()
        sources.append(process)
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { throw Failure.message("no-IOKit-notification-port") }
        notificationPort = port
        IONotificationPortSetDispatchQueue(port, stateQueue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let result = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, _, _ in
            if let context { Unmanaged<Guard>.fromOpaque(context).takeUnretainedValue().trigger("IOKit") }
        }, context, &interest)
        try require(result == KERN_SUCCESS, "IOKit-notification-registration-failed")
        let timer = DispatchSource.makeTimerSource(queue: stateQueue)
        timer.schedule(deadline: .now() + 10, repeating: .seconds(10), leeway: .seconds(2))
        timer.setEventHandler { self.watchPowerFile(); self.trigger("fallback-timer") }
        timer.resume()
        sources.append(timer)
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: stateQueue)
            source.setEventHandler { self.end("signal-\(sig)") }
            source.resume()
            sources.append(source)
        }
        observer = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
            stateQueue.async { self.trigger("thermal") }
        }
        try withLock {
            guard var session = try loadSession(), session.token == token else { exit(0) }
            if session.phase != "active" || session.boot != bootID() || !ownerMatches(session) {
                try finishLocked(session, reason: "stale-owner-or-boot"); exit(0)
            }
            session.daemonStarts += 1
            if session.daemonStarts > 3 { try finishLocked(session, reason: "repeated-guard-crashes"); exit(0) }
            session.readyPID = getpid()
            try save(session)
            log("ready token=\(token) pid=\(getpid()) launch=\(session.daemonStarts)")
        }
        check("initial")
        stateQueue.asyncAfter(deadline: .now() + 5) { self.trigger("startup-validation") }
    }
    func end(_ reason: String) {
        do { try withLock {
            if let session = try loadSession(), session.token == token { try finishLocked(session, reason: reason) }
        } } catch {
            // A malformed state must not keep the launchd PathState armed forever.
            do { try withLock {
                if fm.fileExists(atPath: statePath) {
                    // Between the two lock acquisitions a new session may have begun.
                    // Never turn a valid, different token into an 'invalid record'.
                    if let valid = try? loadSession() {
                        if valid.token != token { exit(0) }
                        try finishLocked(valid, reason: "retry-stop-after-error")
                    } else {
                        let released = (try? setGate(false)) != nil
                        try retireDemand(to: released ? base + "/last-invalid-session.json" : recoveryPath)
                        log("ERROR invalid-session quarantined restored=\(released)")
                    }
                }
            } } catch { disarmService("unrecoverable-state-error") }
            notifyFailure("会话状态异常，守护已退出")
        }
        exit(0)
    }
    func check(_ reason: String) {
        do { try withLock {
            guard var session = try loadSession() else { exit(0) }
            if session.token != token { exit(0) } // An old watcher may not touch a newer session.
            if session.phase != "active" || session.boot != bootID() || !ownerMatches(session) {
                try finishLocked(session, reason: "owner-or-session-ended"); exit(0)
            }
            if let unsafe = safetyReason() { try finishLocked(session, reason: unsafe); exit(0) }
            let identity = assertionIdentity(session.ownerPID)
            let active = identity != nil && identity != "" && identity == session.assertionIdentity
            if !active {
                if session.confirmed || uptime() - session.began >= 5 {
                    try finishLocked(session, reason: identity == nil ? "assertion-query-failed" : "session-evidence-ended"); exit(0)
                }
                return
            }
            if !session.confirmed { session.confirmed = true; try save(session) }
            guard let disabled = rootBool("SleepDisabled") else {
                if unknownSince == nil { unknownSince = uptime() }
                if uptime() - unknownSince! >= 10 { try finishLocked(session, reason: "cannot-read-sleep-state"); exit(0) }
                return
            }
            unknownSince = nil
            if disabled { return }
            if !session.budget.reserve(at: uptime()) {
                try finishLocked(session, reason: "conflict-limit-stand-down")
                notifyFailure("其他程序反复覆盖；已达到重试上限")
                exit(0)
            }
            try save(session) // Persist BEFORE the command so restart cannot reset retry budgets.
            try setGate(true)
            log("retake token=\(token) count=\(session.budget.total) source=\(reason) restored=1")
        } } catch {
            log("ERROR reconcile: \(error)")
            end("reconcile-error")
        }
    }
}

func status() throws {
    let app = owner()
    let session = try loadSession()
    let result: [String: Any] = [
        "sleepDisabled": rootBool("SleepDisabled") as Any? ?? NSNull(),
        "lidClosed": rootBool("AppleClamshellState") as Any? ?? NSNull(),
        "amphetaminePID": app?.processIdentifier as Any? ?? NSNull(),
        "activeAssertion": app.flatMap { activeAssertion($0.processIdentifier) } as Any? ?? NSNull(),
        "markerExists": fm.fileExists(atPath: markerPath),
        "session": session.map { try! JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? NSNull(),
        "recoveryPending": fm.fileExists(atPath: recoveryPath),
        "conflictBlocked": fm.fileExists(atPath: blockedPath)
    ]
    print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
}

do {
    switch CommandLine.arguments.dropFirst().first ?? "status" {
    case "status": try status()
    case "self-test": policyTests()
    case "start": try start()
    case "stop": try stop()
    case "watch":
        let guardInstance = Guard()
        stateQueue.async {
            do { try guardInstance.begin() } catch { guardInstance.end("setup-error-\(error)") }
        }
        dispatchMain()
    default: throw Failure.message("expected status | start | stop | watch | self-test")
    }
} catch {
    fputs("AmphetamineGuard: \(error)\n", stderr)
    exit(1)
}
