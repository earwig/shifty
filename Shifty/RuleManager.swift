//
//  RuleManager.swift
//
//
//  Created by Saagar Jha on 1/14/18.
//

import Cocoa
import PublicSuffix
import SwiftLog

class RuleManager {
    static let shared = RuleManager()

    private let dimming = DisplayDimming()
    private var displayRefresh: DispatchWorkItem?
    private var brightnessRetry: DispatchWorkItem?
    private var onlineDisplays = [CGDirectDisplayID: String]()
    private var displayNames = [String: String]()

    init() {
        if let appData = UserDefaults.standard.value(
            forKey: Keys.currentAppDisableRules
        ) as? Data {
            do {
                currentAppDisableRules = try PropertyListDecoder().decode(
                    Set<AppRule>.self,
                    from: appData
                )
            } catch {
                logw("Error: \(error.localizedDescription)")
            }
        }

        if let appData = UserDefaults.standard.value(
            forKey: Keys.runningAppDisableRules
        ) as? Data {
            do {
                runningAppDisableRules = try PropertyListDecoder().decode(
                    Set<AppRule>.self,
                    from: appData
                )
            } catch let error {
                logw("Error: \(error.localizedDescription)")
            }
        }

        if let browserData = UserDefaults.standard.value(
            forKey: Keys.browserRules
        ) as? Data {
            do {
                browserRules = try PropertyListDecoder().decode(
                    Set<BrowserRule>.self,
                    from: browserData
                )
            } catch let error {
                logw("Error: \(error.localizedDescription)")
            }
        }

        if let displayData = UserDefaults.standard.value(
            forKey: Keys.displayRules
        ) as? Data {
            do {
                displayRules = try PropertyListDecoder().decode(
                    Set<DisplayRule>.self,
                    from: displayData
                )
            } catch let error {
                logw("Error: \(error.localizedDescription)")
            }
        }

        refreshDisplays()
        rememberDisplayNames()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            self.appSwitched(notification: notification)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            self.appSwitched(notification: notification)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            self.appSwitched(notification: notification)
        }

        CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, nil)
    }

    deinit {
        CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, nil)
    }

    private let displayReconfigurationCallback: CGDisplayReconfigurationCallBack = {
        _, flags, _ in
        guard !flags.contains(.beginConfigurationFlag) else { return }
        // Read the complete topology after reconfiguration, including add/remove
        // and mirroring changes where the old display ID may no longer resolve.
        DispatchQueue.main.async {
            let rules = RuleManager.shared
            rules.displayRefresh?.cancel()
            let work = DispatchWorkItem {
                if rules.refreshDisplays() { NightShiftManager.shared.reconcile() }
            }
            rules.displayRefresh = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
        }
    }

    var currentAppDisableRules = Set<AppRule>() {
        didSet {
            UserDefaults.standard.set(
                try? PropertyListEncoder().encode(currentAppDisableRules),
                forKey: Keys.currentAppDisableRules
            )
        }
    }

    var runningAppDisableRules = Set<AppRule>() {
        didSet {
            UserDefaults.standard.set(
                try? PropertyListEncoder().encode(runningAppDisableRules),
                forKey: Keys.runningAppDisableRules
            )
        }
    }

    var browserRules = Set<BrowserRule>() {
        didSet(newValue) {
            UserDefaults.standard.set(
                try? PropertyListEncoder().encode(browserRules),
                forKey: Keys.browserRules
            )
        }
    }

    var displayRules = Set<DisplayRule>() {
        didSet(newValue) {
            UserDefaults.standard.set(
                try? PropertyListEncoder().encode(displayRules),
                forKey: Keys.displayRules
            )
            updateDisplayBrightness()
        }
    }

    var currentApp: NSRunningApplication? {
        NSWorkspace.shared.menuBarOwningApplication
    }

    var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
    }

    var displays: [DisplayInfo] {
        rememberDisplayNames()
        return onlineDisplays.map { id, uuid in
            DisplayInfo(name: displayNames[uuid] ?? "(display: \(id))", uuid: uuid)
        }
    }

    var isDisabledForCurrentApp: Bool {
        guard let bundleIdentifier = currentApp?.bundleIdentifier else {
            logw("Could not obtain bundle identifier of current application")
            return false
        }
        return currentAppDisableRules.filter {
            $0.bundleIdentifier == bundleIdentifier
        }.count > 0
    }

    func addCurrentAppDisableRule(forApp app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier else { return }
        let rule = AppRule(bundleIdentifier: bundleID, fullScreenOnly: false)
        currentAppDisableRules.insert(rule)
        NightShiftManager.shared.reconcile()
    }

    func removeCurrentAppDisableRule(forApp app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier,
            let index = currentAppDisableRules.firstIndex(where: {
                $0.bundleIdentifier == bundleID
            })
        else { return }

        currentAppDisableRules.remove(at: index)
        NightShiftManager.shared.reconcile()
    }

    /// The currently running apps that Night Shift is disabled for
    var disabledCurrentlyRunningApps: [NSRunningApplication] {
        guard !runningAppDisableRules.isEmpty else { return [] }
        let disabledBundleIDs = Set(
            runningAppDisableRules.map { $0.bundleIdentifier }
        )
        return runningApps.filter {
            guard let bundleID = $0.bundleIdentifier else { return false }
            return disabledBundleIDs.contains(bundleID)
        }
    }

    func isDisabledWhenRunningApp(_ app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier else { return false }
        return runningAppDisableRules.contains(where: {
            $0.bundleIdentifier == bundleID
        })
    }

    func addRunningAppDisableRule(forApp app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier else { return }
        let rule = AppRule(bundleIdentifier: bundleID, fullScreenOnly: false)

        runningAppDisableRules.insert(rule)
        NightShiftManager.shared.reconcile()
    }

    func removeRunningAppDisableRule(forApp app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier,
            let index = runningAppDisableRules.firstIndex(where: {
                $0.bundleIdentifier == bundleID
            })
        else { return }

        runningAppDisableRules.remove(at: index)
        NightShiftManager.shared.reconcile()
    }

    var isDisabledForDomain: Bool {
        guard let currentDomain = BrowserManager.shared.currentDomain else {
            return false
        }
        let disabledDomain =
            browserRules.filter {
                $0.type == .domain && $0.host == currentDomain
            }.count > 0
        return disabledDomain
    }

    func addDomainDisableRule(forDomain domain: String) {
        let rule = BrowserRule(type: .domain, host: domain)
        browserRules.insert(rule)

        NightShiftManager.shared.reconcile()
    }

    func removeDomainDisableRule(forDomain domain: String) {
        let rule = BrowserRule(type: .domain, host: domain)
        guard let index = browserRules.firstIndex(of: rule) else { return }
        browserRules.remove(at: index)

        NightShiftManager.shared.reconcile()
    }

    func getSubdomainRule(forSubdomain subdomain: String) -> SubdomainRuleType {
        if isDisabledForDomain {
            let isEnabled =
                (browserRules.filter {
                    $0.type == .subdomainEnabled
                        && $0.host == subdomain
                }.count > 0)
            if isEnabled {
                return .enabled
            }
        } else {
            let isDisabled =
                (browserRules.filter {
                    $0.type == .subdomainDisabled
                        && $0.host == subdomain
                }.count > 0)
            if isDisabled {
                return .disabled
            }
        }
        return .none
    }

    var ruleForCurrentSubdomain: SubdomainRuleType {
        guard let currentSubdomain = BrowserManager.shared.currentSubdomain
        else { return .none }
        return getSubdomainRule(forSubdomain: currentSubdomain)
    }

    func setSubdomainRule(
        _ ruleType: SubdomainRuleType,
        forSubdomain subdomain: String
    ) {
        switch ruleType {
        case .disabled:
            browserRules.insert(BrowserRule(type: .subdomainDisabled, host: subdomain))
        case .enabled:
            browserRules.insert(BrowserRule(type: .subdomainEnabled, host: subdomain))
        case .none:
            let type: RuleType = isDisabledForDomain ? .subdomainEnabled : .subdomainDisabled
            browserRules.remove(BrowserRule(type: type, host: subdomain))
        }
        NightShiftManager.shared.reconcile()
    }

    @discardableResult
    func refreshDisplays(retry: Bool = true) -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        let capacity = count
        guard CGGetOnlineDisplayList(capacity, &ids, &count) == .success else {
            logw("Could not get display list")
            return false
        }
        var current = [CGDirectDisplayID: String]()
        for id in ids.prefix(Int(count)) {
            if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                current[id] = CFUUIDCreateString(kCFAllocatorDefault, uuid) as String
            } else {
                current[id] = onlineDisplays[id]
            }
        }
        let changed = current != onlineDisplays
        onlineDisplays = current
        if retry {
            updateDisplayBrightness()
        } else {
            applyDisplayBrightness()
        }
        return changed
    }

    func updateDisplayBrightness() {
        brightnessRetry?.cancel()
        applyDisplayBrightness()
        // A newly connected display may not yet accept brightness commands.
        guard dimming.needsRestore || (UserDefaults.standard.bool(forKey: Keys.dimOtherDisplays)
            && !displayRules.isEmpty) else { return }
        let retry = DispatchWorkItem { [weak self] in
            if self?.refreshDisplays(retry: false) == true {
                NightShiftManager.shared.reconcile()
            }
        }
        brightnessRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: retry)
    }

    func restoreDisplayBrightness() {
        displayRefresh?.cancel()
        brightnessRetry?.cancel()
        applyDisplayBrightness(restoring: true)
    }

    private func applyDisplayBrightness(restoring: Bool = false) {
        let enabled = !restoring && UserDefaults.standard.bool(forKey: Keys.dimOtherDisplays)
        let triggers = enabled ? Set(displayRules.map { $0.uuid }) : []
        guard !triggers.isEmpty || dimming.needsRestore else { return }
        // Never write through a stale or reused display ID, even on a delayed retry.
        let external = onlineDisplays.filter { id, uuid in
            guard CGDisplayIsBuiltin(id) == 0, CGDisplayIsOnline(id) != 0,
                  let current = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return false }
            return CFUUIDCreateString(nil, current) as String == uuid
        }
        dimming.update(external: external, triggers: triggers)
    }

    // A mirrored display can remain online without its own NSScreen.
    // Keep its last name by UUID, since numeric IDs can be reassigned.
    private func rememberDisplayNames() {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[key] as? CGDirectDisplayID,
                  let uuid = onlineDisplays[id] else { continue }
            displayNames[uuid] = screen.localizedName
        }
    }

    func isDisabledForDisplay(forDisplay uuid: String) -> Bool {
        displayRules.contains(DisplayRule(uuid: uuid))
    }

    func addDisplayDisableRule(forDisplay uuid: String) {
        let rule = DisplayRule(uuid: uuid)
        displayRules.insert(rule)
        NightShiftManager.shared.reconcile()
    }

    func removeDisplayDisableRule(forDisplay uuid: String) {
        guard
            let index = displayRules.firstIndex(where: {
                $0.uuid == uuid
            })
        else { return }

        displayRules.remove(at: index)
        NightShiftManager.shared.reconcile()
    }

    var matchingRules: Set<DisableReason> {
        var rules = Set<DisableReason>()
        if !displayRules.isEmpty {
            for uuid in onlineDisplays.values where isDisabledForDisplay(forDisplay: uuid) {
                rules.insert(.display(uuid))
            }
        }
        if isDisabledForCurrentApp, let id = currentApp?.bundleIdentifier {
            rules.insert(.activeApp(id))
        }
        for app in disabledCurrentlyRunningApps {
            if let id = app.bundleIdentifier { rules.insert(.runningApp(id)) }
        }
        if !browserRules.isEmpty, let url = BrowserManager.shared.currentURL,
           let host = url.host,
           let reason = browserRules.disableReason(host: host, domain: url.registeredDomain) {
            rules.insert(reason)
        }
        return rules
    }

    private func appSwitched(notification: Notification) {
        BrowserManager.shared.stopBrowserWatcher()
        if BrowserManager.shared.currentAppIsSupportedBrowser {
            BrowserManager.shared.updateForSupportedBrowser()
        } else {
            NightShiftManager.shared.reconcile()
        }
    }

}

enum SubdomainRuleType: String, Codable {
    case none
    case disabled
    case enabled
}

struct AppRule: CustomStringConvertible, Hashable, Codable {
    var bundleIdentifier: BundleIdentifier
    // Currently unused
    var fullScreenOnly: Bool

    var description: String {
        return
            "Rule for \(bundleIdentifier); full screen only: \(fullScreenOnly)"
    }

    static func == (lhs: AppRule, rhs: AppRule) -> Bool {
        return lhs.bundleIdentifier == rhs.bundleIdentifier
            && lhs.fullScreenOnly == rhs.fullScreenOnly
    }
}

struct DisplayInfo {
    let name: String
    let uuid: String
}

struct DisplayRule: CustomStringConvertible, Hashable, Codable {
    var uuid: String

    var description: String {
        return "Rule for \(uuid)"
    }

    static func == (lhs: DisplayRule, rhs: DisplayRule) -> Bool {
        return lhs.uuid == rhs.uuid
    }
}
