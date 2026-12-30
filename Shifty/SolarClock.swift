import CoreLocation
import Foundation

// With no onChange listener this only observes permission revocation for
// previously saved locations. It never requests a fix in that state.
final class SolarClock: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private static let cacheKey = "approximateSolarLocation"
    private static let timestampKey = "solarLocationTimestamp"
    static var hasCache: Bool { UserDefaults.standard.object(forKey: cacheKey) != nil }
    var usingCache: Bool { schedule != nil && request.status != .ready }
    private(set) var nativeSchedule: ScheduleType?
    var isNight: Bool? {
        nativeSchedule?.contains(ScheduleType.minute(Date())) ?? schedule?.isNight(at: Date())
    }
    private var timer: Timer?
    private var request = SolarLocationRequest()
    private(set) var schedule: SolarSchedule?
    private(set) var nextTransition: Date?
    var locationStatus: SolarLocationRequest.Status { request.status }
    var onChange: (() -> Void)?

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.delegate = self
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(systemTimeChanged(_:)), name: name, object: nil)
        }
    }

    deinit {
        timer?.invalidate()
        manager.stopUpdatingLocation()
    }

    private var authorization: CLAuthorizationStatus {
        if #available(macOS 11, *) { return manager.authorizationStatus }
        return CLLocationManager.authorizationStatus()
    }

    private var authorized: Bool {
        authorization == .authorizedAlways
    }

    @objc private func systemTimeChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func refresh() {
        tick(force: true)
    }

    private func tick(force: Bool = false) {
        let now = Date()
        let status = authorization
        if status == .notDetermined { schedule = nil }
        if status == .denied || status == .restricted {
            schedule = nil
            Self.forgetLocation()
        }
        guard onChange != nil else { return }
        if schedule == nil, authorized,
           let pair = UserDefaults.standard.array(forKey: Self.cacheKey) as? [Double],
           pair.count == 2, abs(pair[0]) <= 90, abs(pair[1]) <= 180 {
            schedule = SolarSchedule(latitude: pair[0], longitude: pair[1])
        }
        switch request.advance(at: now, authorization: status, force: force) {
        case .start:
            // On macOS a location request can prompt for permission itself.
            // Don't wait for a separate authorization callback before requesting a fix.
            manager.requestLocation()
        case .cancel:
            manager.stopUpdatingLocation()
        case .none:
            break
        }

        nativeSchedule = schedule?.nativeSchedule(at: now)
        // Match the minute precision of macOS's custom schedule.
        nextTransition = schedule?.nextTransition(after: now.addingTimeInterval(30)).map {
            Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded() * 60)
        }
        // Check periodically even during polar day/night or after a missed timer.
        let check = min(request.deadline ?? .distantFuture, now.addingTimeInterval(900))
        let next = min(nextTransition ?? check, check)
        timer?.invalidate()
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        onChange?()
    }

    @available(macOS 11, *)
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        tick()
    }

    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        if #available(macOS 11, *) { return }
        tick()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard onChange != nil else { return }
        let lastFix = UserDefaults.standard.object(forKey: Self.timestampKey) as? Date
        guard authorized, let fix = locations.last, fix.horizontalAccuracy >= 0,
              Self.isFresh(fix.timestamp, after: lastFix, now: Date()),
              CLLocationCoordinate2DIsValid(fix.coordinate) else {
            request.failed(at: Date())
            tick()
            return
        }
        // Keep only a coarse point on disk and never log coordinates.
        let lat = (fix.coordinate.latitude * 10).rounded() / 10
        let lon = (fix.coordinate.longitude * 10).rounded() / 10
        UserDefaults.standard.set([lat, lon], forKey: Self.cacheKey)
        UserDefaults.standard.set(fix.timestamp, forKey: Self.timestampKey)
        schedule = SolarSchedule(latitude: lat, longitude: lon)
        request.succeeded(at: Date())
        tick()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        request.failed(at: Date())
        tick()
    }

    static func isFresh(_ timestamp: Date, after previous: Date?, now: Date) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        guard (-60...1200).contains(age) else { return false }
        // Don't let an earlier incorrect system clock block future fixes.
        guard let previous = previous, previous <= now else { return true }
        return timestamp > previous
    }

    static func forgetLocation() {
        UserDefaults.standard.removeObject(forKey: cacheKey)
        UserDefaults.standard.removeObject(forKey: timestampKey)
    }
}

// Independent of CLLocationManager so a missing callback can be tested without
// requesting real location access or waiting for a wall-clock timeout.
struct SolarLocationRequest {
    enum Status { case permission, locating, ready, denied, unavailable, noPermissionResponse }
    enum Action { case start, cancel, none }

    private(set) var status = Status.permission
    private(set) var deadline: Date?
    private var nextRequest = Date.distantPast
    private var retryInterval: TimeInterval = 900
    private var lastAuthorization: CLAuthorizationStatus?

    mutating func advance(at now: Date, authorization: CLAuthorizationStatus, force: Bool = false) -> Action {
        let changed = lastAuthorization != authorization
        lastAuthorization = authorization
        if authorization == .denied || authorization == .restricted {
            status = .denied
            let pending = deadline != nil
            deadline = nil
            return pending ? .cancel : .none
        }
        if let end = deadline {
            if changed && authorization == .authorizedAlways {
                status = .locating
                deadline = now.addingTimeInterval(30)
                return .none
            }
            if now >= end {
                failed(at: now)
                return .cancel
            }
            return .none
        }
        guard changed || force || now >= nextRequest else { return .none }
        status = authorization == .notDetermined ? .permission : .locating
        deadline = now.addingTimeInterval(30)
        return .start
    }

    mutating func succeeded(at now: Date) {
        deadline = nil
        retryInterval = 900
        nextRequest = now.addingTimeInterval(3 * 3600)
        status = .ready
    }

    mutating func failed(at now: Date) {
        deadline = nil
        nextRequest = now.addingTimeInterval(retryInterval)
        retryInterval = min(retryInterval * 2, 3 * 3600)
        status = lastAuthorization == .notDetermined ? .noPermissionResponse : .unavailable
    }
}
