//
//  PrefRulesViewController.swift
//  Shifty
//
//  Created by Ben Kurtovic on 6/14/25.
//

import Cocoa
import MASPreferences_Shifty

@objcMembers
class PrefRulesViewController: NSViewController, MASPreferencesViewController {

    override var nibName: NSNib.Name {
        return "PrefRulesViewController"
    }

    var viewIdentifier: String = "PrefRulesViewController"

    var toolbarItemImage: NSImage? {
        if #available(macOS 11.0, *) {
            return NSImage(
                systemSymbolName: "list.bullet",
                accessibilityDescription: nil
            )
        } else {
            return NSImage(named: "NSActionTemplate")
        }
    }

    var toolbarItemLabel: String? {
        view.layoutSubtreeIfNeeded()
        return NSLocalizedString("prefs.rules", comment: "Rules")
    }

    var hasResizableWidth = false
    var hasResizableHeight = false

    @IBOutlet weak var rulesContainer: NSView!
    private let scroll = NSTextView.scrollableTextView()
    private var rulesText: NSTextView { scroll.documentView as! NSTextView }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.frame = rulesContainer.bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        rulesText.isEditable = false
        rulesText.drawsBackground = false
        rulesText.font = .systemFont(ofSize: NSFont.systemFontSize)
        rulesContainer.addSubview(scroll)
    }

    override func viewWillAppear() {
        super.viewWillAppear()

        updateRulesText()
    }

    func updateRulesText() {
        let manager = RuleManager.shared
        let displays = manager.displays
        let sections: [(String, [String])] = [
            (NSLocalizedString("rules.active", comment: "Active app rules"),
             manager.currentAppDisableRules.map { $0.bundleIdentifier }),
            (NSLocalizedString("rules.running", comment: "Running app rules"),
             manager.runningAppDisableRules.map { $0.bundleIdentifier }),
            (NSLocalizedString("rules.browser", comment: "Website rules"),
             manager.browserRules.map { rule in
                 rule.type == .subdomainEnabled
                    ? String(format: NSLocalizedString("rules.exception", comment: "Domain exception"), rule.host)
                    : rule.host
             }),
            (NSLocalizedString("rules.display", comment: "Display rules"),
             manager.displayRules.map { rule in
                 displays.first { $0.uuid == rule.uuid }?.name ?? rule.uuid
             })
        ]
        rulesText.string = sections.compactMap { title, entries in
            entries.isEmpty ? nil : ([title] + entries.sorted()).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
