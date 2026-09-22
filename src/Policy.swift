import Foundation

func sleepAssertionIdentity(_ assertions: [[String: Any]]) -> String? {
    var identities: [String] = []
    for item in assertions {
        guard let level = item["AssertLevel"] as? NSNumber else { return nil }
        if level.intValue <= 0 { continue }
        guard let type = item["AssertType"] as? String else { return nil }
        guard ["PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion"].contains(type) else { continue }
        if let id = item["GlobalUniqueID"] as? NSNumber { identities.append(id.stringValue) }
        else if let id = item["AssertionId"] as? NSNumber, let when = item["AssertStartWhen"] as? Date {
            identities.append("\(id):\(when.timeIntervalSince1970)")
        } else {
            // An unidentifiable active assertion is unknown, not an ended session.
            return nil
        }
    }
    return identities.sorted().joined(separator: ",")
}

struct RetakeBudget: Codable {
    var recent: [Double] = []
    var total = 0
    mutating func reserve(at now: Double) -> Bool {
        recent = recent.filter { $0 <= now && now - $0 < 60 }
        // Normal remote reconnects can continue for an arbitrarily long session.
        // Stop only a burst or sustained dense conflict with another power manager.
        guard recent.filter({ now - $0 < 10 }).count < 5, recent.count < 10 else { return false }
        recent.append(now)
        total += 1
        return true
    }
}

struct Session: Codable {
    var version = 1
    var token = UUID().uuidString
    var ownerPID: Int32
    var ownerStarted: Double
    var boot: String
    var began: Double
    var phase = "active"
    var budget = RetakeBudget()
    var daemonStarts = 0
    var readyPID: Int32 = 0
    var confirmed = false
    var assertionIdentity: String? = nil
}

struct EndSleepSnapshot {
    var sameBoot = true
    var sessionPresent = false
    var amphetamineActive: Bool? = false
    var sleepDisabled: Bool? = false
    var lidClosed: Bool? = true

    var skipReason: String? {
        if !sameBoot { return "different-boot" }
        if sessionPresent { return "session-present" }
        guard let active = amphetamineActive else { return "assertion-unavailable" }
        if active { return "Amphetamine-still-active" }
        guard sleepDisabled == false else { return "sleep-not-enabled" }
        guard let closed = lidClosed else { return "lid-unavailable" }
        return closed ? nil : "lid-open"
    }
}

enum EndSleepOutcome: Equatable {
    case skipped(String)
    case requested(Int32)
}

func isSessionEnd(_ reason: String) -> Bool {
    ["PowerProtect-disable", "session-evidence-ended", "owner-or-session-ended"].contains(reason)
}

// Used only after successful gate restoration and state cleanup, under the control
// lock. Unknown state is never permission to sleep. No delayed work or retries.
func completeEndSleep(reason: String, wasActive: Bool,
                      snapshot: () -> EndSleepSnapshot,
                      request: () -> Int32) -> EndSleepOutcome {
    guard isSessionEnd(reason), wasActive else { return .skipped("not-session-end") }
    if let skip = snapshot().skipReason { return .skipped(skip) }
    // Recheck immediately before the one-shot request: the app and lid can change
    // independently of our lock. No user-space check makes those changes atomic.
    if let skip = snapshot().skipReason { return .skipped(skip) }
    return .requested(request())
}

func endSleepTests() {
    precondition(sleepAssertionIdentity([]) == "")
    let activeRecord: [String: Any] = ["AssertLevel": NSNumber(value: 1), "AssertType": "PreventUserIdleSystemSleep"]
    precondition(sleepAssertionIdentity([activeRecord]) == nil)
    var identified = activeRecord
    identified["GlobalUniqueID"] = NSNumber(value: 42)
    precondition(sleepAssertionIdentity([identified]) == "42")
    precondition(sleepAssertionIdentity([identified, activeRecord]) == nil)
    precondition(sleepAssertionIdentity([[:]]) == nil)
    var calls = 0
    func check(_ value: EndSleepSnapshot, _ reason: String) {
        let before = calls
        let result = completeEndSleep(reason: "PowerProtect-disable", wasActive: true,
                                      snapshot: { value }, request: { calls += 1; return 0 })
        precondition(result == .skipped(reason) && calls == before)
    }
    check(EndSleepSnapshot(sameBoot: false), "different-boot")
    check(EndSleepSnapshot(sessionPresent: true), "session-present")
    check(EndSleepSnapshot(amphetamineActive: nil), "assertion-unavailable")
    check(EndSleepSnapshot(amphetamineActive: true), "Amphetamine-still-active")
    check(EndSleepSnapshot(sleepDisabled: true), "sleep-not-enabled")
    check(EndSleepSnapshot(sleepDisabled: nil), "sleep-not-enabled")
    check(EndSleepSnapshot(lidClosed: false), "lid-open")
    check(EndSleepSnapshot(lidClosed: nil), "lid-unavailable")
    for reason in ["replace-stale-session", "assertion-query-failed", "start-failed",
                   "retry-stop-after-error", "conflict-limit-stand-down", "signal-15"] {
        precondition(completeEndSleep(reason: reason, wasActive: true,
            snapshot: { preconditionFailure("Not an end; must not inspect or request sleep") },
            request: { preconditionFailure("Not an end") }) == .skipped("not-session-end"))
    }
    precondition(completeEndSleep(reason: "PowerProtect-disable", wasActive: false,
        snapshot: { EndSleepSnapshot() }, request: { calls += 1; return 0 }) == .skipped("not-session-end"))
    precondition(calls == 0)
    // A lid opening or a new session during the last check cancels the request.
    for changed in [EndSleepSnapshot(lidClosed: false), EndSleepSnapshot(amphetamineActive: true),
                    EndSleepSnapshot(sessionPresent: true), EndSleepSnapshot(sameBoot: false)] {
        var reads = 0
        let result = completeEndSleep(reason: "PowerProtect-disable", wasActive: true,
            snapshot: { reads += 1; return reads == 1 ? EndSleepSnapshot() : changed },
            request: { calls += 1; return 0 })
        precondition(result == .skipped(changed.skipReason!) && reads == 2 && calls == 0)
    }
    for reason in ["PowerProtect-disable", "session-evidence-ended", "owner-or-session-ended"] {
        let before = calls
        precondition(completeEndSleep(reason: reason, wasActive: true,
            snapshot: { EndSleepSnapshot() }, request: { calls += 1; return 0 }) == .requested(0))
        precondition(calls == before + 1)
    }
    let beforeFailure = calls
    precondition(completeEndSleep(reason: "PowerProtect-disable", wasActive: true,
        snapshot: { EndSleepSnapshot() }, request: { calls += 1; return -1 }) == .requested(-1))
    precondition(calls == beforeFailure + 1) // A rejected request is never retried.
    print("PASS: end-sleep conditions, last-check races, unknown/failure states, exactly one request, no retries")
}

func policyTests() {
    var budget = RetakeBudget()
    for index in 0..<5 { precondition(budget.reserve(at: 100 + Double(index))) }
    precondition(!budget.reserve(at: 109))
    let saved = try! JSONEncoder().encode(budget)
    var restored = try! JSONDecoder().decode(RetakeBudget.self, from: saved)
    precondition(!restored.reserve(at: 109)) // Restart cannot reset the burst limit.
    precondition(restored.reserve(at: 110))
    var dense = RetakeBudget()
    for index in 0..<10 { precondition(dense.reserve(at: Double(index * 5))) }
    precondition(!dense.reserve(at: 50))
    precondition(dense.reserve(at: 60))
    var lifetime = RetakeBudget()
    for index in 0..<1000 { precondition(lifetime.reserve(at: Double(index * 30))) }
    precondition(lifetime.total == 1000) // No lifetime limit on ordinary reconnects.
    print("PASS: 5/10s burst limit, 10/60s density limit, restart persistence, 1000 spaced reconnects")
    endSleepTests()
}
