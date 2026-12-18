import Foundation

enum DateHelpers {
    static let ymd: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let display: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MM/dd"
        return f
    }()

    static let displayShort: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE M/d"
        return f
    }()

    static let dayTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE hh:mm a"
        return f
    }()

    /// Returns 0=Mon … 6=Sun index from a Date
    static func weekdayIndex(from date: Date = Date()) -> Int {
        let w = Calendar.current.component(.weekday, from: date) - 2
        return w < 0 ? 6 : w
    }

    static func weekdayIndex(from dateString: String) -> Int {
        weekdayIndex(from: ymd.date(from: dateString) ?? Date())
    }
}
