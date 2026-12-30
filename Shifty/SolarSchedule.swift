import Foundation

// NOAA general solar position equations, evaluated in UTC so travel, DST
// and local calendar changes do not shift the instant of sunrise or sunset.
// https://gml.noaa.gov/grad/solcalc/solareqns.PDF
struct SolarSchedule {
    let latitude: Double
    let longitude: Double
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    func isNight(at date: Date) -> Bool {
        let calendar = Self.utc
        let days = calendar.range(of: .day, in: .year, for: date)!.count
        let day = calendar.ordinality(of: .day, in: .year, for: date)!
        let minutes = date.timeIntervalSince(calendar.startOfDay(for: date)) / 60
        let angle = 2 * Double.pi / Double(days) * (Double(day - 1) + minutes / 1440 - 0.5)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(angle) - 0.032077 * sin(angle)
            - 0.014615 * cos(2 * angle) - 0.040849 * sin(2 * angle))
        let declination = 0.006918 - 0.399912 * cos(angle) + 0.070257 * sin(angle)
            - 0.006758 * cos(2 * angle) + 0.000907 * sin(2 * angle)
            - 0.002697 * cos(3 * angle) + 0.00148 * sin(3 * angle)
        let hourAngle = (minutes + equation + 4 * longitude - 720) * .pi / 720
        let lat = latitude * .pi / 180
        let sinElevation = sin(lat) * sin(declination) + cos(lat) * cos(declination) * cos(hourAngle)
        // Standard horizon correction for atmospheric refraction and solar radius.
        return sinElevation < sin(-0.833 * .pi / 180)
    }

    // No crossing in the next day is normal at high latitudes.
    func nextTransition(after date: Date) -> Date? {
        let night = isNight(at: date)
        var lower = date
        for _ in 0..<96 {
            var upper = lower.addingTimeInterval(900)
            if isNight(at: upper) != night {
                while upper.timeIntervalSince(lower) > 1 {
                    let middle = lower.addingTimeInterval(upper.timeIntervalSince(lower) / 2)
                    if isNight(at: middle) == night { lower = middle } else { upper = middle }
                }
                return upper
            }
            lower = upper
        }
        return nil
    }
}

extension SolarSchedule {
    // Keep the same sunset/sunrise pair throughout the night. Updating the
    // sunset to tomorrow's immediately after sunset can turn Night Shift back off.
    func nativeSchedule(at date: Date, calendar: Calendar = .current) -> ScheduleType? {
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date),
              let anchor = date >= noon ? noon : calendar.date(byAdding: .day, value: -1, to: noon),
              !isNight(at: anchor),
              let sunset = nextTransition(after: anchor),
              let sunrise = nextTransition(after: sunset),
              sunrise.timeIntervalSince(anchor) < 25 * 3600 else { return nil }
        let start = ScheduleType.minute(sunset.addingTimeInterval(30), calendar: calendar)
        let end = ScheduleType.minute(sunrise.addingTimeInterval(30), calendar: calendar)
        guard start != end else { return nil }
        return .custom(start: start, end: end)
    }
}
