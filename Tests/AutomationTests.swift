import Foundation
import Testing

struct SolarScheduleTests {
    private func utc(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    @Test func winterSunsetAndSunriseInNewYork() throws {
        let sun = SolarSchedule(latitude: 40.7, longitude: -74)
        let noon = utc("2026-12-21T17:00:00Z")
        #expect(!sun.isNight(at: noon))
        let sunset = try #require(sun.nextTransition(after: noon))
        #expect(abs(sunset.timeIntervalSince(utc("2026-12-21T21:32:00Z"))) < 300)
        #expect(sun.isNight(at: sunset))
        let sunrise = try #require(sun.nextTransition(after: sunset))
        #expect(abs(sunrise.timeIntervalSince(utc("2026-12-22T12:17:00Z"))) < 300)
        #expect(!sun.isNight(at: sunrise))
    }

    @Test func movingAcrossTimeZonesChangesDaylight() {
        let now = utc("2028-02-29T17:00:00Z")
        #expect(!SolarSchedule(latitude: 40.7, longitude: -74).isNight(at: now))
        #expect(SolarSchedule(latitude: 35.7, longitude: 139.7).isNight(at: now))
    }

    @Test func polarDayAndNight() {
        let sun = SolarSchedule(latitude: 80, longitude: 20)
        let summer = utc("2026-06-21T00:00:00Z")
        let winter = utc("2026-12-21T12:00:00Z")
        #expect(!sun.isNight(at: summer))
        #expect(sun.isNight(at: winter))
        #expect(sun.nextTransition(after: summer) == nil)
        #expect(sun.nextTransition(after: winter) == nil)
    }

    @Test func firstLocationOverridesStaleSystemState() {
        var policy = NightShiftPolicy()
        let enabled = policy.reconcile(enabled: false, scheduled: true, scheduleChanged: true,
                                       rules: [], timer: false)
        #expect(enabled)
    }
}

struct DisplayDimmingTests {
    private let suite = UUID().uuidString

    @Test func letsMacOSResumeAutoWhenRaisedManually() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var level: Float = 0.9
        let controller = DisplayDimming(defaults: defaults, read: { _ in level }, write: { _, value in
            level = value
            return true
        }, automatic: { _ in level > 0 }, setAutomatic: { _, _ in Issue.record("Auto already resumed") })
        controller.update(external: [1: "monitor", 2: "tv"], triggers: ["tv"])
        #expect(level == 0)
        level = 0.2
        controller.update(external: [1: "monitor"], triggers: [])
        #expect(level == 0.2)
        #expect(!controller.needsRestore)
    }

    @Test func pausesAutoOnlyForRestoreAndResumesEvenOnFailure() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var level: Float = 0.8
        var auto = true
        var fail = true
        let controller = DisplayDimming(defaults: defaults, read: { _ in level }, write: { _, value in
            if value == 0 {
                #expect(auto)
            } else {
                #expect(!auto)
                if fail { return false }
            }
            level = value
            return true
        }, automatic: { _ in auto }, setAutomatic: { _, enabled in auto = enabled })
        controller.update(external: [1: "monitor", 2: "tv"], triggers: ["tv"])
        #expect(auto && level == 0)
        controller.update(external: [1: "monitor"], triggers: [])
        #expect(auto && controller.needsRestore)
        fail = false
        controller.update(external: [1: "monitor"], triggers: [])
        #expect(auto && level == 0.8)
        #expect(!controller.needsRestore)
    }

    @Test func retriesAutoAfterRestartWithoutRewritingBrightness() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var level: Float = 0.6
        var auto = true
        var attempts = 0
        func makeController() -> DisplayDimming {
            DisplayDimming(defaults: defaults, read: { _ in level }, write: { _, value in
                level = value
                if value == 0 { auto = false }
                return true
            }, automatic: { _ in auto }, setAutomatic: { _, enabled in
                #expect(enabled)
                attempts += 1
                auto = attempts > 1
            })
        }
        makeController().update(external: [1: "monitor", 2: "tv"], triggers: ["tv"])
        let restarted = makeController()
        restarted.update(external: [9: "monitor"], triggers: [])
        #expect(level == 0.6)
        #expect(restarted.needsRestore)
        level = 0.3
        restarted.update(external: [9: "monitor"], triggers: [])
        #expect(level == 0.3)
        #expect(auto)
        #expect(!restarted.needsRestore)
    }

    @Test func leavesManualDisplaysManualAndWaitsForUnknownState() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var levels: [UInt32: Float] = [1: 0.5, 2: 0.3]
        let controller = DisplayDimming(defaults: defaults, read: { levels[$0] },
            write: { levels[$0] = $1; return true }, automatic: { $0 == 1 ? false : nil },
            setAutomatic: { _, _ in Issue.record("Unexpected change to Auto") })
        controller.update(external: [1: "left", 2: "right", 3: "tv"], triggers: ["tv"])
        #expect(levels == [1: 0, 2: 0.3])
        controller.update(external: [1: "left", 2: "right"], triggers: [])
        #expect(levels == [1: 0.5, 2: 0.3])
    }

    @Test func dimsOnceAndRestoresByUUID() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var levels: [UInt32: Float] = [1: 0.25, 2: 0.3125, 3: 1]
        let controller = DisplayDimming(defaults: defaults, read: { levels[$0] },
                                        write: { levels[$0] = $1; return true })
        controller.update(external: [1: "left", 3: "tv"], triggers: ["tv"])
        #expect(levels[1] == 0)
        levels[1] = 0.5
        controller.update(external: [1: "left", 2: "right", 3: "tv"], triggers: ["tv"])
        #expect(levels == [1: 0.5, 2: 0, 3: 1])
        controller.update(external: [2: "left", 1: "right"], triggers: ["tv"])
        #expect(levels == [1: 0.3125, 2: 0.25, 3: 1])
        #expect(!controller.needsRestore)
    }

    @Test func recoversAfterRestartAndRetriesFailedRestore() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DisplayDimming(defaults: defaults, read: { _ in 0.4 }, write: { _, _ in true })
        controller.update(external: [1: "monitor", 2: "tv"], triggers: ["tv"])
        var restored: Float?
        var ready = false
        let restarted = DisplayDimming(defaults: defaults, read: { _ in nil }, write: { _, value in
            guard ready else { return false }
            restored = value
            return true
        })
        restarted.update(external: [:], triggers: [])
        restarted.update(external: [9: "monitor"], triggers: [])
        #expect(restarted.needsRestore)
        ready = true
        restarted.update(external: [9: "monitor"], triggers: [])
        #expect(restored == 0.4)
        #expect(!restarted.needsRestore)
    }

    @Test func disablingDimmingRestoresBothMonitorsWhileTVIsPresent() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let original: [UInt32: Float] = [1: 0.25, 2: 0.3125, 3: 1]
        var levels = original
        let screens: [UInt32: String] = [1: "left", 2: "right", 3: "tv"]
        let controller = DisplayDimming(defaults: defaults, read: { levels[$0] },
                                        write: { levels[$0] = $1; return true })
        controller.update(external: screens, triggers: ["tv"])
        #expect(levels == [1: 0, 2: 0, 3: 1])
        controller.update(external: screens, triggers: [])
        #expect(levels == original)
    }

    @Test func skipsUnsupportedDisplaysAndAllTriggers() {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DisplayDimming(defaults: defaults, read: { id in id == 1 ? nil : 1 },
                                        write: { _, _ in Issue.record("Unexpected write"); return false })
        controller.update(external: [1: "unsupported", 2: "tv", 3: "other"], triggers: ["tv", "other"])
        #expect(!controller.needsRestore)
    }
}

struct SolarLocationRequestTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func firstUseRequestsFixWithoutWaitingForAuthorizationCallback() {
        var request = SolarLocationRequest()
        let first = request.advance(at: now, authorization: .notDetermined)
        #expect(first == .start)
        #expect(request.status == .permission)
        let grant = request.advance(at: now.addingTimeInterval(20), authorization: .authorizedAlways)
        #expect(grant == .none)
        #expect(request.status == .locating)
        #expect(request.deadline == now.addingTimeInterval(50))
        request.succeeded(at: now.addingTimeInterval(22))
        #expect(request.status == .ready)
        #expect(request.deadline == nil)
    }

    @Test func missingPermissionCallbackCanBeRetried() {
        var request = SolarLocationRequest()
        _ = request.advance(at: now, authorization: .notDetermined)
        let timeout = request.advance(at: now.addingTimeInterval(30), authorization: .notDetermined)
        #expect(timeout == .cancel)
        #expect(request.status == .noPermissionResponse)
        let retry = request.advance(at: now.addingTimeInterval(31), authorization: .notDetermined, force: true)
        #expect(retry == .start)
    }

    @Test func noFixTimesOutAndRetriesAutomatically() {
        var request = SolarLocationRequest()
        _ = request.advance(at: now, authorization: .authorizedAlways)
        let timeout = request.advance(at: now.addingTimeInterval(30), authorization: .authorizedAlways)
        #expect(timeout == .cancel)
        #expect(request.status == .unavailable)
        let retry = request.advance(at: now.addingTimeInterval(930), authorization: .authorizedAlways)
        #expect(retry == .start)
    }

    @Test func denialStopsRequestUntilPermissionGranted() {
        var request = SolarLocationRequest()
        _ = request.advance(at: now, authorization: .notDetermined)
        let denied = request.advance(at: now, authorization: .denied)
        #expect(denied == .cancel)
        #expect(request.status == .denied)
        let retry = request.advance(at: now, authorization: .denied, force: true)
        #expect(retry == .none)
        let granted = request.advance(at: now, authorization: .authorizedAlways)
        #expect(granted == .start)
    }
}

struct ScheduleControlTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let original = ScheduleType.custom(start: 1080, end: 390)
    private let winter = ScheduleType.custom(start: 992, end: 437)

    @Test func solarPairStaysStableOvernightAndHandlesDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let sun = SolarSchedule(latitude: 40.7, longitude: -74)
        let before = try #require(ISO8601DateFormatter().date(from: "2026-03-07T21:00:00Z"))
        let pair = try #require(sun.nativeSchedule(at: before, calendar: calendar))
        let after = before.addingTimeInterval(14 * 3600)
        #expect(pair == sun.nativeSchedule(at: after, calendar: calendar))
        #expect(!pair.contains(16 * 60))
        #expect(pair.contains(19 * 60))
        #expect(pair.contains(7 * 60))
        #expect(!pair.contains(8 * 60))
    }

    @Test func polarDaysHaveNoCustomPair() {
        let sun = SolarSchedule(latitude: 89, longitude: 0)
        #expect(sun.nativeSchedule(at: now) == nil)
    }

    @Test func recognizesCrashRecoveryAndExternalEdits() throws {
        var owner = ScheduleOwnership(current: original)
        owner.prepare(winter)
        let data = try PropertyListEncoder().encode(owner)
        var loaded = try PropertyListDecoder().decode(ScheduleOwnership.self, from: data)
        let applied = loaded.observe(winter)
        #expect(applied)
        #expect(loaded.original == original)
        #expect(loaded.pending == nil)
        let edited = loaded.observe(.off)
        #expect(!edited)
        loaded.prepare(original)
        let restored = loaded.observe(original)
        #expect(restored)
        let changedWhileClosed = loaded.observe(.solar)
        #expect(!changedWhileClosed)
    }

    @Test func retryBurstIsBoundedEvenWithRepeatedNotifications() {
        var retry = WriteRetry<Bool>()
        let times = [0.0, 0.1, 0.5, 2.5, 7.5, 8.0]
        let attempts = times.compactMap { retry.begin(true, now: now.addingTimeInterval($0)) }
        #expect(attempts == [0.5, 2, 5])
        let changed = retry.begin(false, now: now.addingTimeInterval(9))
        #expect(changed == 0.5)
    }

    @Test func onlyRestoresTrueToneThatShiftyDisabled() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let control = TrueToneControl(defaults: defaults)
        var writes = [Bool]()
        control.update(disable: true, enabled: false) { writes.append($0); return true }
        control.update(disable: false, enabled: false) { writes.append($0); return true }
        #expect(writes.isEmpty)
        control.update(disable: true, enabled: true) { writes.append($0); return true }
        let restarted = TrueToneControl(defaults: defaults)
        restarted.update(disable: false, enabled: false) { writes.append($0); return false }
        restarted.update(disable: false, enabled: false) { writes.append($0); return true }
        restarted.update(disable: false, enabled: false) { writes.append($0); return true }
        #expect(writes == [false, true, true])
    }

    @Test func failedDimDoesNotRestoreOverManualChanges() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var brightness: Float = 0.25
        let controller = DisplayDimming(defaults: defaults, read: { _ in brightness }, write: { _, value in
            if value == 0 { return false }
            brightness = value
            return true
        })
        controller.update(external: [1: "display", 2: "tv"], triggers: ["tv"])
        #expect(!controller.needsRestore)
        brightness = 0.75
        controller.update(external: [1: "display"], triggers: ["tv"])
        #expect(brightness == 0.75)
    }

    @Test func rejectsStaleAndOutOfOrderFixes() {
        #expect(!SolarClock.isFresh(now.addingTimeInterval(-1300), after: nil, now: now))
        #expect(!SolarClock.isFresh(now.addingTimeInterval(-10), after: now, now: now))
        #expect(SolarClock.isFresh(now, after: now.addingTimeInterval(-86400), now: now))
    }

    @Test func retriesBackOffAndWakeCanForceRefresh() {
        var request = SolarLocationRequest()
        _ = request.advance(at: now, authorization: .authorizedAlways)
        request.failed(at: now)
        let first = request.advance(at: now.addingTimeInterval(900), authorization: .authorizedAlways)
        #expect(first == .start)
        request.failed(at: now.addingTimeInterval(900))
        let early = request.advance(at: now.addingTimeInterval(1800), authorization: .authorizedAlways)
        #expect(early == .none)
        let wake = request.advance(at: now.addingTimeInterval(1800), authorization: .authorizedAlways, force: true)
        #expect(wake == .start)
    }
}
