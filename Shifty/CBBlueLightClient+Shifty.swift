//
//  CBBlueLightClient+Shifty.swift
//  CBBlueLightClient+Shifty
//
//  Created by Nate Thompson on 8/28/21.
//

import Foundation

extension CBBlueLightClient {
    static var shared = CBBlueLightClient()
    
    func snapshot() -> (schedule: ScheduleType, enabled: Bool)? {
        var status = Status()
        guard getBlueLightStatus(&status) else { return nil }
        let schedule: ScheduleType
        switch status.mode {
        case 0: schedule = .off
        case 1: schedule = .solar
        case 2:
            schedule = .custom(start: status.schedule.fromTime.minutes, end: status.schedule.toTime.minutes)
        default: return nil
        }
        return (schedule, status.enabled.boolValue)
    }

    var blueLightReductionAmount: Float {
        get {
            var strength: Float = 0
            getStrength(&strength)
            return strength
        }
        set {
            setStrength(newValue, commit: true)
        }
    }
    
    func previewBlueLightReductionAmount(_ value: Float) {
        setStrength(value, commit: false)
    }

    var isNightShiftEnabled: Bool {
        snapshot()?.enabled ?? false
    }

    static var supportsNightShift: Bool {
        CBBlueLightClient.supportsBlueLightReduction()
    }

    func applySchedule(_ target: ScheduleType, replacing current: ScheduleType) -> Bool {
        if current == target { return true }
        switch target {
        case .off: return setMode(0)
        case .solar: return setMode(1)
        case .custom(let start, let end):
            guard (0..<1440).contains(start), (0..<1440).contains(end) else { return false }
            // Set times before switching modes to avoid exposing stale custom times.
            var times = Schedule(fromTime: Time(minutes: start), toTime: Time(minutes: end))
            guard setSchedule(&times) else { return false }
            if case .custom = current { return true }
            return setMode(2)
        }
    }

    func scheduledState(for schedule: ScheduleType, enabled: Bool) -> Bool {
        switch schedule {
        case .off: return false
        case .custom: return schedule.contains(ScheduleType.minute(Date()))
        case .solar:
            guard let sunrise = BrightnessSystemClient.shared?.sunrise,
                let sunset = BrightnessSystemClient.shared?.sunset else {
                // Missing solar data does not imply daylight.
                return enabled
            }
            let now = Date()
            // CoreBrightness's isDaylight can disagree with the actual transition times.
            switch Calendar.current.compare(sunrise, to: sunset, toGranularity: .day) {
            case .orderedSame, .orderedAscending:
                return now >= sunset || now <= sunrise
            case .orderedDescending:
                return now >= sunset && now <= sunrise
            }
        }
    }
}
