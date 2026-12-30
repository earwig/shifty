import Testing

struct NightShiftPolicyTests {
    private let tv = DisableReason.display("tv")
    private let monitor = DisableReason.display("monitor")

    @Test func appSwitchBeforeSunsetDoesNotSuppressDisplayRule() {
        var policy = NightShiftPolicy()
        for _ in 0..<2 {
            policy.expectEnabled(false, enabled: false, scheduled: false, rules: [tv], timer: false)
        }
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: [tv], timer: false)
    }

    @Test func wakeAndScheduleEditsRespectAllConnectedDisplays() {
        var policy = NightShiftPolicy()
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: [tv], timer: false)
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: [tv], timer: false)
        policy.expectEnabled(false, enabled: true, scheduled: true, scheduleChanged: true,
                                  rules: [tv, monitor], timer: false)
        policy.expectEnabled(false, enabled: false, scheduled: true, rules: [monitor], timer: false)
        policy.expectEnabled(true, enabled: false, scheduled: true, rules: [], timer: false)
    }

    @Test func websiteExceptionOnlyCancelsItsParentRule() {
        let sites: Set<BrowserRule> = [
            BrowserRule(type: .domain, host: "example.org"),
            BrowserRule(type: .subdomainEnabled, host: "allowed.example.org")
        ]
        #expect(sites.disableReason(host: "other.example.org", domain: "example.org") == .website("example.org"))
        let exception = sites.disableReason(host: "allowed.example.org", domain: "example.org")
        #expect(exception == nil)
        var policy = NightShiftPolicy()
        let rules = Set([tv, exception].compactMap { $0 })
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: rules, timer: false)
    }

    @Test func timerSurvivesScheduleChange() {
        var policy = NightShiftPolicy()
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: [], timer: true)
        policy.expectEnabled(false, enabled: true, scheduled: true, scheduleChanged: true, rules: [], timer: true)
        policy.expectEnabled(true, enabled: false, scheduled: true, rules: [], timer: false)
    }

    @Test func manualEnableOnlyOverridesCurrentlyMatchingRulesUntilDisconnect() {
        var policy = NightShiftPolicy()
        policy.expectEnabled(true, enabled: false, scheduled: true, rules: [tv], timer: false, userRequest: true)
        policy.expectEnabled(true, enabled: true, scheduled: true, rules: [tv], timer: false)
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: [tv, monitor], timer: false)
        policy.expectEnabled(true, enabled: false, scheduled: true, rules: [], timer: false)
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: [tv], timer: false)
    }

    @Test func sunriseEndsTemporaryOverride() {
        var policy = NightShiftPolicy()
        policy.expectEnabled(true, enabled: false, scheduled: true, rules: [tv], timer: false, userRequest: true)
        policy.expectEnabled(false, enabled: false, scheduled: false, rules: [tv], timer: false)
        #expect(policy.activeRules == [tv])
    }

    @Test func manualOffSurvivesRuleChangesUntilScheduleEdit() {
        var policy = NightShiftPolicy()
        policy.expectEnabled(false, enabled: true, scheduled: true, rules: [], timer: false, userRequest: false)
        policy.expectEnabled(false, enabled: false, scheduled: true, rules: [.activeApp("app")], timer: false)
        policy.expectEnabled(false, enabled: false, scheduled: true, rules: [], timer: false)
        policy.expectEnabled(true, enabled: false, scheduled: true, scheduleChanged: true, rules: [], timer: false)
    }

    @Test func missedSunsetWriteIsRetriedUntilConfirmed() {
        var policy = NightShiftPolicy()
        policy.expectEnabled(false, enabled: false, scheduled: false, rules: [], timer: false)
        for _ in 0..<3 {
            policy.expectEnabled(true, enabled: false, scheduled: true, rules: [], timer: false)
            #expect(policy.manual == nil)
        }
        policy.expectEnabled(true, enabled: true, scheduled: true, rules: [], timer: false)
        policy.expectEnabled(false, enabled: false, scheduled: true, rules: [], timer: false)
        #expect(policy.manual == false)
    }

    @Test func controlCenterOffEndsTemporaryOverride() {
        var policy = NightShiftPolicy()
        policy.expectEnabled(true, enabled: false, scheduled: false, rules: [tv], timer: false, userRequest: true)
        policy.expectEnabled(true, enabled: true, scheduled: false, rules: [tv], timer: false)
        policy.expectEnabled(false, enabled: false, scheduled: false, rules: [tv], timer: false)
        #expect(policy.activeRules == [tv])
    }
}

private extension NightShiftPolicy {
    mutating func expectEnabled(
        _ expected: Bool, enabled: Bool, scheduled: Bool, scheduleChanged: Bool = false,
        rules: Set<DisableReason>, timer: Bool, userRequest: Bool? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let result = reconcile(
            enabled: enabled, scheduled: scheduled, scheduleChanged: scheduleChanged,
            rules: rules, timer: timer, userRequest: userRequest
        )
        #expect(result == expected, sourceLocation: sourceLocation)
    }
}
