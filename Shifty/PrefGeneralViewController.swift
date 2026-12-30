//
//  GeneralPreferencesViewController.swift
//  Shifty
//
//  Created by Nate Thompson on 11/10/17.
//

import Cocoa
import MASPreferences_Shifty
import ServiceManagement
import AXSwift
import SwiftLog


@objcMembers
class PrefGeneralViewController: NSViewController, MASPreferencesViewController {

    override var nibName: NSNib.Name {
        return "PrefGeneralViewController"
    }

    var viewIdentifier: String = "PrefGeneralViewController"

    var toolbarItemImage: NSImage? {
        if #available(macOS 11.0, *) {
            return NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        } else {
            return NSImage(named: NSImage.preferencesGeneralName)
        }
    }

    var toolbarItemLabel: String? {
        view.layoutSubtreeIfNeeded()
        return NSLocalizedString("prefs.general", comment: "General")
    }

    var hasResizableWidth = false
    var hasResizableHeight = false

    @IBOutlet weak var autoLaunchButton: NSButton!
    @IBOutlet weak var quickToggleButton: NSButton!
    @IBOutlet weak var iconSwitchingButton: NSButton!
    @IBOutlet weak var darkModeSyncButton: NSButton!
    @IBOutlet weak var websiteShiftingButton: NSButton!
    @IBOutlet weak var trueToneControlButton: NSButton!
    
    @IBOutlet weak var trueToneStackView: NSStackView!
    
    @IBOutlet weak var generalStack: NSStackView!
    @IBOutlet weak var scheduleStack: NSStackView!
    private let solarRow = NSStackView()
    private let solarStatus = NSTextField(wrappingLabelWithString: "")
    private lazy var retryLocation = NSButton(
        title: NSLocalizedString("prefs.retryLocation", comment: "Retry location request"),
        target: self, action: #selector(requestLocationAgain)
    )
    private let forgetItem = NSMenuItem(
        title: NSLocalizedString("prefs.forgetLocation", comment: "Clear cached location"),
        action: nil, keyEquivalent: ""
    )
    private let locationItem = NSMenuItem(
        title: NSLocalizedString("prefs.solar", comment: "Shifty solar schedule"),
        action: nil, keyEquivalent: ""
    )

    @IBOutlet weak var schedulePopup: NSPopUpButton!
    @IBOutlet weak var offMenuItem: NSMenuItem!
    @IBOutlet weak var customMenuItem: NSMenuItem!
    @IBOutlet weak var sunMenuItem: NSMenuItem!

    @IBOutlet weak var fromTimePicker: NSDatePicker!
    @IBOutlet weak var toTimePicker: NSDatePicker!
    @IBOutlet weak var fromLabel: NSTextField!
    @IBOutlet weak var toLabel: NSTextField!
    @IBOutlet weak var customTimeStackView: NSStackView!

    var appDelegate: AppDelegate!
    var prefWindow: NSWindow!
    
    var defaultDarkModeState: Bool!

    override func viewDidLoad() {
        super.viewDidLoad()

        appDelegate = NSApplication.shared.delegate as? AppDelegate
        prefWindow = appDelegate.preferenceWindowController.window
        
        let dim = NSButton(checkboxWithTitle: NSLocalizedString("prefs.dim", comment: "Dim other displays"),
                           target: self, action: #selector(toggleDimming(_:)))
        dim.state = UserDefaults.standard.bool(forKey: Keys.dimOtherDisplays) ? .on : .off
        dim.toolTip = NSLocalizedString("prefs.dim.help", comment: "When to dim and restore")
        generalStack.insertArrangedSubview(dim, at: generalStack.arrangedSubviews.count - 1)

        locationItem.toolTip = NSLocalizedString("prefs.solar.help", comment: "Shifty manages the schedule")
        schedulePopup.menu?.addItem(locationItem)
        schedulePopup.menu?.addItem(forgetItem)
        solarStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        solarStatus.textColor = .secondaryLabelColor
        solarStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        retryLocation.controlSize = .small
        retryLocation.bezelStyle = .rounded
        solarRow.orientation = .horizontal
        solarRow.alignment = .centerY
        solarRow.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        solarRow.addArrangedSubview(solarStatus)
        solarRow.addArrangedSubview(retryLocation)
        scheduleStack.addArrangedSubview(solarRow)
        solarRow.widthAnchor.constraint(equalTo: scheduleStack.widthAnchor).isActive = true
        solarRow.isHidden = true

        NightShiftManager.shared.onNightShiftChange {
            self.updateSchedule()
        }

        //Hide True Tone settings on unsupported computers
        if #available(macOS 10.14, *) {
            trueToneStackView.isHidden = CBTrueToneClient.shared.state == .unsupported
        } else {
            trueToneStackView.isHidden = true
        }
        
        defaultDarkModeState = SLSGetAppearanceThemeLegacy()

        //Fix layer-backing issues in 10.12 that cause window corners to not be rounded.
        if !ProcessInfo().isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 10, minorVersion: 13, patchVersion: 0)) {
            view.wantsLayer = false
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()

        updateSchedule()
    }
    
    func updateSchedule() {
        let manager = NightShiftManager.shared
        forgetItem.isHidden = !SolarClock.hasCache
        solarRow.isHidden = manager.solarClock == nil
        if let clock = manager.solarClock {
            retryLocation.isHidden = clock.locationStatus != .unavailable && clock.locationStatus != .noPermissionResponse
            schedulePopup.select(locationItem)
            customTimeStackView.isHidden = true
            if let date = clock.nextTransition {
                let format = clock.isNight == true
                    ? NSLocalizedString("prefs.sunrise", comment: "Next sunrise")
                    : NSLocalizedString("prefs.sunset", comment: "Next sunset")
                solarStatus.stringValue = String(format: format,
                    DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short))
            } else if clock.schedule != nil {
                solarStatus.stringValue = NSLocalizedString("prefs.polar", comment: "Polar day or night")
            } else {
                switch clock.locationStatus {
                case .denied, .noPermissionResponse:
                    solarStatus.stringValue = NSLocalizedString("prefs.noLocation", comment: "Location denied")
                case .permission:
                    solarStatus.stringValue = NSLocalizedString("prefs.permission", comment: "Waiting for permission")
                case .unavailable:
                    solarStatus.stringValue = NSLocalizedString("prefs.noFix", comment: "Could not locate Mac")
                case .locating, .ready:
                    solarStatus.stringValue = NSLocalizedString("prefs.locating", comment: "Waiting for location")
                }
            }
            if clock.usingCache {
                solarStatus.stringValue += " · " + NSLocalizedString("prefs.cached", comment: "Cached solar location")
            }
            return
        }
        switch manager.schedule {
        case .off:
            self.schedulePopup.select(self.offMenuItem)
            self.customTimeStackView.isHidden = true
        case .custom(start: let startTime, end: let endTime):
            self.schedulePopup.select(self.customMenuItem)
            let startDate = Date(minutes: startTime)
            let endDate = Date(minutes: endTime)
            
            self.fromTimePicker.dateValue = startDate
            self.toTimePicker.dateValue = endDate
            self.customTimeStackView.isHidden = false
        case .solar:
            self.schedulePopup.select(self.sunMenuItem)
            self.customTimeStackView.isHidden = true
        }
    }

    //MARK: IBActions

    @objc private func requestLocationAgain() {
        NightShiftManager.shared.solarClock?.refresh()
    }

    @objc private func toggleDimming(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: Keys.dimOtherDisplays)
        RuleManager.shared.updateDisplayBrightness()
    }

    @IBAction func setAutoLaunch(_ sender: NSButtonCell) {
        let launcherAppIdentifier = "io.natethompson.ShiftyHelper"
        SMLoginItemSetEnabled(launcherAppIdentifier as CFString, sender.state == .on)
        logw("Auto launch on login set to \(sender.state.rawValue)")
    }

    @IBAction func quickToggle(_ sender: NSButtonCell) {
        let appDelegate = NSApplication.shared.delegate as! AppDelegate
        appDelegate.setStatusToggle()
        logw("Quick Toggle set to \(sender.state.rawValue)")
    }

    @IBAction func setIconSwitching(_ sender: NSButtonCell) {
        let appDelegate = NSApplication.shared.delegate as! AppDelegate
        appDelegate.updateMenuBarIcon()
        logw("Icon switching set to \(sender.state.rawValue)")
    }

    @IBAction func syncDarkMode(_ sender: NSButtonCell) {
        if sender.state == .on {
            defaultDarkModeState = SLSGetAppearanceThemeLegacy()
            NightShiftManager.shared.updateDarkMode()
        } else {
            SLSSetAppearanceThemeLegacy(defaultDarkModeState)
        }
        logw("Dark mode sync preference set to \(sender.state.rawValue)")
    }

    @IBAction func setWebsiteControl(_ sender: NSButtonCell) {
        logw("Website control preference clicked")
        if sender.state == .on {
            if !UIElement.isProcessTrusted() {
                logw("Accessibility permissions alert shown")

                UserDefaults.standard.set(false, forKey: Keys.isWebsiteControlEnabled)
                NSApp.runModal(for: AccessibilityWindow().window!)
            }
        } else {
            BrowserManager.shared.stopBrowserWatcher()
            logw("Website control disabled")
        }
    }
    
    @IBAction func setTrueToneControl(_ sender: NSButtonCell) {
        NightShiftManager.shared.updateTrueTone(controlEnabled: sender.state == .on)
    }

    @IBAction func analyticsDetailClicked(_ sender: Any) {
        self.presentAsSheet(AnalyticsDetailViewController())
    }
    
    @IBAction func schedulePopup(_ sender: NSPopUpButton) {
        if schedulePopup.selectedItem == forgetItem {
            NightShiftManager.shared.forgetLocation()
            updateSchedule()
        } else if schedulePopup.selectedItem == locationItem {
            NightShiftManager.shared.startSolarClock()
        } else if schedulePopup.selectedItem == offMenuItem {
            NightShiftManager.shared.schedule = .off
            customTimeStackView.isHidden = true
        } else if schedulePopup.selectedItem == customMenuItem {
            scheduleTimePickers(self)
            customTimeStackView.isHidden = false
        } else if schedulePopup.selectedItem == sunMenuItem {
            NightShiftManager.shared.schedule = .solar
            customTimeStackView.isHidden = true
        }
    }

    @IBAction func scheduleTimePickers(_ sender: Any) {
        let fromTime = ScheduleType.minute(fromTimePicker.dateValue)
        let toTime = ScheduleType.minute(toTimePicker.dateValue)
        NightShiftManager.shared.schedule = .custom(start: fromTime, end: toTime)
    }

    override func viewWillDisappear() {
        Event.preferences(autoLaunch: autoLaunchButton.state == .on,
                          quickToggle: quickToggleButton.state == .on,
                          iconSwitching: iconSwitchingButton.state == .on,
                          syncDarkMode: darkModeSyncButton.state == .on,
                          websiteShifting: websiteShiftingButton.state == .on,
                          trueToneControl: trueToneControlButton.state == .on,
                          schedule: NightShiftManager.shared.schedule).record()
    }
}


class PrefWindowController: MASPreferencesWindowController {
    override func windowDidLoad() {
        super.windowDidLoad()
        window?.styleMask = [.titled, .closable]
        
        if #available(macOS 11.0, *) {
            window?.toolbarStyle = .preference
        }
    }
    
    
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 13 && event.modifierFlags.contains(.command) {
            window?.close()
        }
    }
}
