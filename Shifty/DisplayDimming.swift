import CoreGraphics
import Foundation

// DisplayServices is private. Missing symbols or unsupported displays should
// leave the rest of Shifty fully functional.
private enum DisplayBrightness {
    typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetValue = @convention(c) (CGDirectDisplayID, Float) -> Int32
    typealias HasAuto = @convention(c) (CGDirectDisplayID) -> Bool
    typealias GetAuto = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Bool>) -> Int32
    typealias SetAuto = @convention(c) (CGDirectDisplayID, Bool) -> Int32
    static let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL)
    static let get = library.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
        .map { unsafeBitCast($0, to: Get.self) }
    static let set = library.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
        .map { unsafeBitCast($0, to: SetValue.self) }

    static let hasAuto = library.flatMap { dlsym($0, "DisplayServicesHasAmbientLightCompensation") }
        .map { unsafeBitCast($0, to: HasAuto.self) }
    static let getAuto = library.flatMap { dlsym($0, "DisplayServicesAmbientLightCompensationEnabled") }
        .map { unsafeBitCast($0, to: GetAuto.self) }
    static let setAuto = library.flatMap { dlsym($0, "DisplayServicesEnableAmbientLightCompensation") }
        .map { unsafeBitCast($0, to: SetAuto.self) }

    static func automatic(_ id: CGDirectDisplayID) -> Bool? {
        guard hasAuto?(id) == true else { return false }
        var enabled = false
        guard getAuto?(id, &enabled) == 0, !enabled || setAuto != nil else { return nil }
        return enabled
    }

    static func read(_ id: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        guard get?(id, &value) == 0, (0...1).contains(value) else { return nil }
        return value
    }

    static func write(_ id: CGDirectDisplayID, _ value: Float) -> Bool {
        set?(id, value) == 0
    }
}

final class DisplayDimming {
    private let defaults: UserDefaults
    private let key = "brightnessBeforeDimming"
    private let read: (CGDirectDisplayID) -> Float?
    private let write: (CGDirectDisplayID, Float) -> Bool
    private let automatic: (CGDirectDisplayID) -> Bool?
    private let setAutomatic: (CGDirectDisplayID, Bool) -> Void
    private struct Snapshot: Codable {
        let brightness: Float
        let automatic: Bool
    }
    private var saved: [String: Snapshot]
    var needsRestore: Bool { !saved.isEmpty }
    private var dimmed = Set<String>()

    convenience init() {
        self.init(defaults: .standard, read: DisplayBrightness.read, write: DisplayBrightness.write,
                  automatic: DisplayBrightness.automatic, setAutomatic: { id, enabled in
                      _ = DisplayBrightness.setAuto?(id, enabled)
                  })
    }

    init(defaults: UserDefaults,
         read: @escaping (CGDirectDisplayID) -> Float?,
         write: @escaping (CGDirectDisplayID, Float) -> Bool,
         automatic: @escaping (CGDirectDisplayID) -> Bool? = { _ in false },
         setAutomatic: @escaping (CGDirectDisplayID, Bool) -> Void = { _, _ in }) {
        self.defaults = defaults
        self.read = read
        self.write = write
        self.automatic = automatic
        self.setAutomatic = setAutomatic
        if let data = defaults.data(forKey: key),
           let snapshots = try? PropertyListDecoder().decode([String: Snapshot].self, from: data) {
            saved = snapshots
        } else {
            // A previous version may have exited while a display was dimmed.
            let levels = defaults.dictionary(forKey: key) as? [String: Float] ?? [:]
            saved = levels.mapValues { Snapshot(brightness: $0, automatic: false) }
        }
    }

    private func persist() {
        defaults.set(try? PropertyListEncoder().encode(saved), forKey: key)
    }

    private func restore(_ original: Snapshot, on id: CGDirectDisplayID) -> Bool {
        guard original.automatic else { return write(id, original.brightness) }
        guard let current = read(id), let enabled = automatic(id) else { return false }
        if current > 0 {
            // Preserve a manual adjustment, including while retrying Auto.
            if enabled { return true }
            setAutomatic(id, true)
            return automatic(id) == true
        }

        // At zero macOS suspends Auto but still reports it enabled. Raising
        // brightness then commits a preference at the current ambient light.
        // Pause Auto only for the write, and resume even if the write fails.
        if enabled { setAutomatic(id, false) }
        let restored = automatic(id) == false && write(id, original.brightness)
        setAutomatic(id, true)
        return restored && automatic(id) == true
    }

    // Keep disconnected displays in saved until they can be restored. Only
    // write once per connection so manual brightness changes survive.
    func update(external: [CGDirectDisplayID: String], triggers: Set<String>) {
        let shouldDim = !triggers.isDisjoint(with: external.values)
        dimmed.formIntersection(external.values)
        for (id, uuid) in external {
            if shouldDim && !triggers.contains(uuid) {
                guard !dimmed.contains(uuid) else { continue }
                let firstWrite = saved[uuid] == nil
                if firstWrite {
                    guard let value = read(id), value > 0, let auto = automatic(id) else { continue }
                    saved[uuid] = Snapshot(brightness: value, automatic: auto)
                    persist()
                }
                if write(id, 0) {
                    dimmed.insert(uuid)
                } else if firstWrite {
                    // Don't restore a value we never changed. Preserve an older
                    // recovery record if this was a retry after a restart.
                    saved.removeValue(forKey: uuid)
                    persist()
                }
            } else if let original = saved[uuid], restore(original, on: id) {
                dimmed.remove(uuid)
                saved.removeValue(forKey: uuid)
                persist()
            }
        }
    }
}
