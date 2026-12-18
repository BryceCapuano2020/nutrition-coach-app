import Foundation

struct ChartDateRange: Equatable {
    enum Preset: String, CaseIterable {
        case days7 = "7d"
        case days30 = "30d"
        case days90 = "90d"
        case custom = "Custom"
    }

    var preset: Preset = .days30
    var customStart: Date = Calendar.current.date(byAdding: .day, value: -30, to: Date())!
    var customEnd: Date = Date()

    var start: Date {
        switch preset {
        case .days7:  return Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        case .days30: return Calendar.current.date(byAdding: .day, value: -30, to: Date())!
        case .days90: return Calendar.current.date(byAdding: .day, value: -90, to: Date())!
        case .custom: return customStart
        }
    }

    var end: Date { preset == .custom ? customEnd : Date() }

    var duration: TimeInterval { end.timeIntervalSince(start) }
    var previousStart: Date { start.addingTimeInterval(-duration) }
    var previousEnd: Date { start }
}
