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
    private var restoreTrueTone = false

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
    
    var schedule: ScheduleType {
        get {
            client.schedule
        }
        set {
            client.schedule = newValue
        }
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
        reconcile()
        updateDarkMode()
        client.setStatusNotificationBlock { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.reconcile()
                self.updateDarkMode()
                self.nightShiftChangeListeners.forEach { $0() }
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            RuleManager.shared.refreshDisplays()
            self?.reconcile()
            self?.updateDarkMode()
        }
    }

    func onNightShiftChange(_ listener: @escaping () -> Void) {
        nightShiftChangeListeners.append(listener)
    }
    
    func updateDarkMode() {
        if UserDefaults.standard.bool(forKey: Keys.isDarkModeSyncEnabled) {
            let scheduledState = client.scheduledState
            
            switch client.schedule {
            case .off:
                let darkModeState = isNightShiftEnabled || isDisableRuleActive || isDisabledWithTimer || policy.manual == true
                SLSSetAppearanceThemeLegacy(darkModeState)
                logw("Dark mode set to \(darkModeState)")
            case .solar:
                SLSSetAppearanceThemeLegacy(scheduledState)
                logw("Dark mode set to \(scheduledState)")
            case .custom(start: _, end: _):
                SLSSetAppearanceThemeLegacy(scheduledState)
                logw("Dark mode set to \(scheduledState)")
            }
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
        let schedule = client.schedule
        let enabled = client.isNightShiftEnabled
        let desired = policy.reconcile(
            enabled: enabled, scheduled: client.scheduledState,
            scheduleChanged: previousSchedule != nil && previousSchedule != schedule,
            rules: RuleManager.shared.matchingRules, timer: isDisabledWithTimer,
            userRequest: userRequest
        )
        previousSchedule = schedule
        if enabled != desired {
            client.setNightShiftEnabled(desired)
        }
        updateTrueTone(controlEnabled: UserDefaults.standard.bool(forKey: Keys.trueToneControl))
    }

    func updateTrueTone(controlEnabled: Bool) {
        if controlEnabled && isDisableRuleActive {
            if CBTrueToneClient.shared.isTrueToneEnabled {
                restoreTrueTone = true
                CBTrueToneClient.shared.isTrueToneEnabled = false
            }
        } else if restoreTrueTone {
            restoreTrueTone = false
            CBTrueToneClient.shared.isTrueToneEnabled = true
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
