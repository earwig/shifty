//
//  DateTime+Shifty.swift
//  DateTime+Shifty
//
//  Created by Nate Thompson on 8/28/21.
//

import Foundation

extension Time {
    init(minutes: Int) {
        self.init(hour: Int32(minutes / 60), minute: Int32(minutes % 60))
    }

    var minutes: Int { Int(hour) * 60 + Int(minute) }
}

extension Date {
    init(minutes: Int) {
        self = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60,
                                     second: 0, of: Date()) ?? Date()
    }
}
