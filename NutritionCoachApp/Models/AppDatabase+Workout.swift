import Foundation
import GRDB

extension AppDatabase {

    // MARK: - WorkoutLog CRUD

    @discardableResult
    func saveWorkout(description: String, durationMin: Int? = nil, caloriesBurned: Int? = nil, date: String = AppDatabase.todayString()) throws -> WorkoutLog {
        var w = WorkoutLog(
            date: date,
            description: description,
            durationMin: durationMin,
            caloriesBurned: caloriesBurned,
            createdAt: Date()
        )
        try write { db in try w.insert(db) }
        return w
    }

    func getRecentWorkouts(days: Int = 7) throws -> [WorkoutLog] {
        let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date())!
        let startStr = DateHelpers.ymd.string(from: start)
        return try read { db in
            try WorkoutLog
                .filter(Column("date") >= startStr)
                .order(Column("date"), Column("createdAt"))
                .fetchAll(db)
        }
    }
}
