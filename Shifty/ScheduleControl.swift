import Foundation

// Native custom schedules are wall-clock minutes, including across a DST change.
enum ScheduleType: Equatable, Codable {
    case off
    case solar
    case custom(start: Int, end: Int)

    static func minute(_ date: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    func contains(_ minute: Int) -> Bool {
        guard case let .custom(start, end) = self else { return false }
        if start < end { return minute >= start && minute < end }
        return minute >= start || minute < end
    }
}

// Save both sides of the handoff. A different value in System Settings,
// including while Shifty was stopped, takes precedence over our copy.
struct ScheduleOwnership: Equatable, Codable {
    let original: ScheduleType
    private(set) var installed: ScheduleType
    private(set) var pending: ScheduleType?

    init(current: ScheduleType) {
        original = current
        installed = current
    }

    mutating func observe(_ actual: ScheduleType) -> Bool {
        if actual == pending {
            installed = actual
            pending = nil
        }
        return actual == installed
    }

    mutating func prepare(_ target: ScheduleType) {
        pending = target
    }
}

// Limit repeated writes even if CoreBrightness notifies us after every failure.
struct WriteRetry<Value: Equatable> {
    private var value: Value?
    private var attempts = 0
    private var nextAttempt = Date.distantPast

    mutating func begin(_ target: Value, now: Date = Date()) -> TimeInterval? {
        if target != value { self = Self() }
        guard now >= nextAttempt else { return nil }
        value = target
        let delays: [TimeInterval] = [0.5, 2, 5]
        if attempts == delays.count {
            // Allow another burst on a later wake, periodic check or user action.
            nextAttempt = now.addingTimeInterval(60)
            attempts = 0
            return nil
        }
        let delay = delays[attempts]
        attempts += 1
        nextAttempt = now.addingTimeInterval(delay)
        return delay
    }
}

struct TrueToneControl {
    private let defaults: UserDefaults
    private let key = "restoreTrueToneAfterRule"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var needsRestore: Bool { defaults.bool(forKey: key) }

    func update(disable: Bool, enabled: Bool, write: (Bool) -> Bool) {
        if disable {
            guard enabled else { return }
            if write(false) { defaults.set(true, forKey: key) }
        } else if needsRestore {
            if enabled || write(true) { defaults.removeObject(forKey: key) }
        }
    }
}
