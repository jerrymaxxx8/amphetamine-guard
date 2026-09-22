import Foundation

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
}
