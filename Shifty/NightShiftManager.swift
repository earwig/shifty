//
//  NightShiftManager.swift
//  Shifty
//
//  Created by Saagar Jha on 1/13/18.
//

import Cocoa
import SwiftLog


class NightShiftManager {
    static let shared = NightShiftManager()
    let client = CBBlueLightClient.shared
    
    var nightShiftChangeListeners = [() -> Void]()

    private var policy = NightShiftPolicy()
    private var previousSchedule: ScheduleType?
    private var lastEnabled: Bool?
    private var lastLocationError: SolarLocationRequest.Status?
    private let trueTone = TrueToneControl()
    private var enabledRetry = WriteRetry<Bool>()
    private var scheduleRetry = WriteRetry<ScheduleType>()
    private var readRetry = WriteRetry<Bool>()
    private var terminating = false

    private static let ownershipKey = "solarScheduleOwnership"
    private var ownership: ScheduleOwnership? {
        didSet {
            if let ownership = ownership, let data = try? PropertyListEncoder().encode(ownership) {
                UserDefaults.standard.set(data, forKey: Self.ownershipKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.ownershipKey)
            }
        }
    }
    private var requestedSchedule: ScheduleType?
    private var pendingUserRequest: Bool?
    private var cachePermissionMonitor: SolarClock?

    static var supportsNightShift: Bool {
        CBBlueLightClient.supportsNightShift
    }
    
    var isNightShiftEnabled: Bool {
        get {
            client.isNightShiftEnabled
        }
        set {
            setNightShiftEnabled(to: newValue)
        }
    }
    
    var colorTemperature: Float {
        get {
            client.blueLightReductionAmount
        }
        set {
            client.blueLightReductionAmount = newValue
        }
    }
    
    private(set) var solarClock: SolarClock?
    private var usingLocalSun = false

    var schedule: ScheduleType {
        get {
            if usingLocalSun { return .solar }
            return requestedSchedule ?? client.snapshot()?.schedule ?? previousSchedule ?? .off
        }
        set {
            stopSolarClock()
            requestedSchedule = newValue
            scheduleRetry = WriteRetry()
            scheduleUpdated()
        }
    }

    func startSolarClock() {
        requestedSchedule = nil
        cachePermissionMonitor = nil
        let clock = SolarClock()
        solarClock = clock
        UserDefaults.standard.set(true, forKey: Keys.useSolarClock)
        clock.onChange = { [weak self] in self?.scheduleUpdated() }
        clock.refresh()
    }

    private func stopSolarClock() {
        solarClock?.onChange = nil
        solarClock = nil
        if SolarClock.hasCache && cachePermissionMonitor == nil { cachePermissionMonitor = SolarClock() }
        ownership = nil
        UserDefaults.standard.removeObject(forKey: Keys.useSolarClock)
    }

    func forgetLocation() {
        cachePermissionMonitor = nil
        SolarClock.forgetLocation()
        if solarClock != nil {
            let current = client.snapshot()?.schedule
            if let current = current, var owner = ownership, owner.observe(current) {
                schedule = owner.original
            } else {
                stopSolarClock()
                scheduleUpdated()
            }
        } else {
            nightShiftChangeListeners.forEach { $0() }
        }
    }

    // Persist the expected schedule before writing. If Shifty is killed,
    // macOS continues using the last pair and we can still identify it on launch.
    private func synchronizeSchedule(_ current: ScheduleType) {
        if let clock = solarClock {
            var owner = ownership ?? ScheduleOwnership(current: current)
            guard owner.observe(current) else {
                stopSolarClock()
                return
            }
            let target: ScheduleType
            if clock.schedule != nil {
                // Polar day/night has no sensible daily pair. Use direct control.
                target = clock.nativeSchedule ?? .off
            } else {
                target = owner.original
            }
            if owner.pending != target && current != target {
                owner.prepare(target)
            }
            if owner != ownership { ownership = owner }
            writeSchedule(target, replacing: current)
        } else if let target = requestedSchedule {
            if current == target { requestedSchedule = nil }
            writeSchedule(target, replacing: current)
        }
    }

    private func writeSchedule(_ target: ScheduleType, replacing current: ScheduleType) {
        guard target != current else {
            scheduleRetry = WriteRetry()
            return
        }
        guard let delay = scheduleRetry.begin(target) else { return }
        if !client.applySchedule(target, replacing: current) {
            logw("Failed to set Night Shift schedule")
        }
        verifyAfter(delay)
    }

    private func verifyAfter(_ delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.scheduleUpdated()
        }
    }

    func prepareForTermination() {
        terminating = true
        updateTrueTone(controlEnabled: false)
        guard var owner = ownership, let current = client.snapshot()?.schedule,
              owner.observe(current) else { return }
        if client.applySchedule(owner.original, replacing: current) {
            // On restart, accept only the schedule we restored or left installed.
            owner.prepare(owner.original)
            ownership = owner
        } else {
            logw("Failed to restore the previous Night Shift schedule")
        }
    }

    private func scheduleUpdated() {
        guard !terminating else { return }
        // Keep a failed lookup quiet across retries until it recovers or changes.
        switch solarClock?.locationStatus {
        case .denied, .unavailable, .noPermissionResponse:
            if let status = solarClock?.locationStatus, status != lastLocationError {
                logw("Solar location error: \(status)")
                lastLocationError = status
            }
        case .ready, nil:
            lastLocationError = nil
        default:
            break
        }
        reconcile()
        updateDarkMode()
        nightShiftChangeListeners.forEach { $0() }
    }

    var nightShiftDisableTimerState = DisableTimer.off
    var nightShiftDisableTimer: Timer? {
        willSet {
            if let timer = nightShiftDisableTimer {
                timer.invalidate()
            }
        }
    }
    
    var isDisabledWithTimer: Bool {
        return nightShiftDisableTimerState != .off
    }
    
    var isDisableRuleActive: Bool { !policy.activeRules.isEmpty }

    var activeRules: Set<DisableReason> { policy.activeRules }

    init() {
        if UserDefaults.standard.bool(forKey: Keys.useSolarClock) {
            if let data = UserDefaults.standard.data(forKey: Self.ownershipKey) {
                ownership = try? PropertyListDecoder().decode(ScheduleOwnership.self, from: data)
            }
            startSolarClock()
        } else {
            if SolarClock.hasCache { cachePermissionMonitor = SolarClock() }
            scheduleUpdated()
        }
        client.setStatusNotificationBlock { [weak self] in
            DispatchQueue.main.async {
                self?.scheduleUpdated()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            RuleManager.shared.refreshDisplays()
            if let clock = self?.solarClock {
                clock.refresh()
            } else {
                self?.scheduleUpdated()
            }
        }
    }

    func onNightShiftChange(_ listener: @escaping () -> Void) {
        nightShiftChangeListeners.append(listener)
    }
    
    func updateDarkMode() {
        guard UserDefaults.standard.bool(forKey: Keys.isDarkModeSyncEnabled) else { return }
        let dark: Bool
        if let night = solarClock?.isNight {
            dark = night
        } else if let state = client.snapshot() {
            dark = state.schedule == .off
                ? state.enabled || isDisableRuleActive || isDisabledWithTimer || policy.manual == true
                : client.scheduledState(for: state.schedule, enabled: state.enabled)
        } else {
            return
        }
        if SLSGetAppearanceThemeLegacy() != dark {
            SLSSetAppearanceThemeLegacy(dark)
            logw("Dark mode set to \(dark)")
        }
    }

    func setNightShiftEnabled(to state: Bool) {
        if state {
            nightShiftDisableTimer = nil
            nightShiftDisableTimerState = .off
        }
        reconcile(userRequest: state)
    }

    func reconcile(userRequest: Bool? = nil) {
        guard !terminating else { return }
        if let request = userRequest {
            pendingUserRequest = request
            enabledRetry = WriteRetry()
        }
        guard let state = client.snapshot() else {
            if let delay = readRetry.begin(true) { verifyAfter(delay) }
            return
        }
        readRetry = WriteRetry()
        synchronizeSchedule(state.schedule)
        let local = solarClock?.isNight
        let sourceChanged = (local != nil) != usingLocalSun
        usingLocalSun = local != nil
        let schedule = usingLocalSun ? ScheduleType.solar : state.schedule
        let scheduledState = local ?? client.scheduledState(for: schedule, enabled: state.enabled)
        let enabled = state.enabled
        if let previous = lastEnabled, previous != enabled {
            logw("Night Shift state: \(enabled)")
        }
        lastEnabled = enabled
        let desired = policy.reconcile(
            enabled: enabled, scheduled: scheduledState,
            scheduleChanged: sourceChanged || (previousSchedule != nil && previousSchedule != schedule),
            rules: RuleManager.shared.matchingRules, timer: isDisabledWithTimer,
            userRequest: pendingUserRequest
        )
        pendingUserRequest = nil
        previousSchedule = schedule
        if enabled == desired {
            enabledRetry = WriteRetry()
        } else if let delay = enabledRetry.begin(desired) {
            if !client.setEnabled(desired) { logw("Failed to set Night Shift to \(desired)") }
            verifyAfter(delay)
        }
        updateTrueTone(controlEnabled: UserDefaults.standard.bool(forKey: Keys.trueToneControl))
    }

    func updateTrueTone(controlEnabled: Bool) {
        let disable = controlEnabled && isDisableRuleActive
        guard disable || trueTone.needsRestore else { return }
        let tone = CBTrueToneClient.shared
        guard tone.isTrueToneSupported, tone.isTrueToneAvailable else { return }
        trueTone.update(disable: disable, enabled: tone.isTrueToneEnabled) {
            tone.setEnabled($0)
        }
    }

    func setDisableTimer(forTimeInterval timeInterval: TimeInterval) {
        let disableTimer = Timer.scheduledTimer(
            withTimeInterval: timeInterval,
            repeats: false,
            block: { _ in
                self.nightShiftDisableTimerState = .off
                self.reconcile()
            })

        // For longer timers, increase the tolerance to save resources
        if timeInterval > 1800 {
            disableTimer.tolerance = 60
        } else if timeInterval > 300 {
            disableTimer.tolerance = 10
        }

        if timeInterval.rounded() == 3600 {
            nightShiftDisableTimerState = .hour(endDate: disableTimer.fireDate)
        } else {
            nightShiftDisableTimerState = .custom(endDate: disableTimer.fireDate)
        }

        nightShiftDisableTimer = disableTimer
        reconcile()
    }

    func invalidateDisableTimer() {
        nightShiftDisableTimerState = .off
        nightShiftDisableTimer = nil
        reconcile()
    }
}

enum DisableTimer: Equatable {
    case off
    case hour(endDate: Date)
    case custom(endDate: Date)
    
    static func == (lhs: DisableTimer, rhs: DisableTimer) -> Bool {
        switch (lhs, rhs) {
        case (.off, .off):
            return true
        case (let .hour(leftDate), let .hour(rightDate)),
             (let .custom(leftDate), let .custom(rightDate)):
            return leftDate == rightDate
        default:
            return false
        }
    }
}
