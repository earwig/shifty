// State shared by schedule notifications, user actions, timers and rule changes.
enum DisableReason: Hashable {
    case display(String)
    case activeApp(String)
    case runningApp(String)
    case website(String)
}

struct NightShiftPolicy {
    private var scheduled: Bool?
    private var lastObserved: Bool?
    private var pending: Bool?
    private var overridden = Set<DisableReason>()
    private(set) var manual: Bool?
    private(set) var activeRules = Set<DisableReason>()

    mutating func reconcile(
        enabled: Bool, scheduled: Bool, scheduleChanged: Bool = false,
        rules: Set<DisableReason>, timer: Bool, userRequest: Bool? = nil
    ) -> Bool {
        if self.scheduled == nil && !scheduleChanged {
            // Preserve a system override on launch. With a rule already matching,
            // the disabled state may be left over from the last Shifty session.
            if rules.isEmpty && enabled != scheduled { manual = enabled }
        } else if scheduleChanged || self.scheduled != scheduled {
            manual = nil
            overridden.removeAll()
        } else if pending == nil && enabled != lastObserved && activeRules.isEmpty && !timer {
            // A change outside Shifty, e.g. Control Center. Never consume the
            // next notification just because a rule event occurred.
            manual = enabled == scheduled ? nil : enabled
            if !enabled { overridden.removeAll() }
        }
        self.scheduled = scheduled

        if let request = userRequest {
            manual = request
            overridden = request ? rules : []
        }
        // Once a rule stops matching it must apply again on the next match.
        overridden.formIntersection(rules)
        activeRules = rules.subtracting(overridden)
        let desired = !timer && activeRules.isEmpty && (manual ?? scheduled)
        // A rejected or asynchronous write leaves the old value visible.
        // Only an observed change after confirmation is an external override.
        lastObserved = enabled
        pending = desired == enabled ? nil : desired
        return desired
    }
}

enum RuleType: String, Codable {
    case domain
    case subdomainDisabled
    case subdomainEnabled
}

struct BrowserRule: Hashable, Codable {
    var type: RuleType
    var host: String
}

extension Set where Element == BrowserRule {
    func disableReason(host: String, domain: String?) -> DisableReason? {
        if let domain = domain, contains(BrowserRule(type: .domain, host: domain)) {
            // An exception only cancels its parent domain rule.
            return contains(BrowserRule(type: .subdomainEnabled, host: host))
                ? nil : .website(domain)
        }
        return contains(BrowserRule(type: .subdomainDisabled, host: host)) ? .website(host) : nil
    }
}
