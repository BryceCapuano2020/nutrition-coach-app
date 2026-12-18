import Foundation
import GRDB

extension AppDatabase {

    // MARK: - WeightLog CRUD

    func logWeight(_ lbs: Double) throws {
        var entry = WeightLog(date: DateHelpers.ymd.string(from: Date()), weightLb: lbs, createdAt: Date())
        try write { db in try entry.insert(db) }
    }

    func getWeightHistory() throws -> [WeightLog] {
        try read { db in
            try WeightLog.order(Column("date"), Column("createdAt")).fetchAll(db)
        }
    }

    func getWeightTrendText(limit: Int = 10) throws -> String {
        let entries = try read { db in
            try WeightLog.order(Column("date").desc).limit(limit).fetchAll(db).reversed()
        }
        guard !entries.isEmpty else { return "" }
        let df = DateFormatter(); df.dateFormat = "MM/dd"
        let summary = entries.map { "\(df.string(from: DateHelpers.ymd.date(from: $0.date) ?? Date())): \($0.weightLb)" }.joined(separator: " | ")
        if entries.count >= 2,
           let first = DateHelpers.ymd.date(from: entries.first!.date),
           let last = DateHelpers.ymd.date(from: entries.last!.date) {
            let days = last.timeIntervalSince(first) / 86400
            if days > 0 {
                let trend = (entries.last!.weightLb - entries.first!.weightLb) / days * 7
                return "Weight history: \(summary) lbs — trend: \(String(format: "%+.1f", trend)) lbs/week"
            }
        }
        return "Weight history: \(summary) lbs"
    }

    // MARK: - Migration from weight_history.txt

    func migrateWeightFile() {
        let t = StartupTimer.mark("migrateWeightFile")
        defer { StartupTimer.end("migrateWeightFile", since: t) }
        let fileManager = FileManager.default
        let url = UserDataService.dataDir.appendingPathComponent("weight_history.txt")
        guard fileManager.fileExists(atPath: url.path) else {
            StartupTimer.log("migrateWeightFile skipped (no legacy file)")
            return
        }

        let existing = (try? read { db in try WeightLog.fetchCount(db) }) ?? 0
        guard existing == 0 else {
            StartupTimer.log("migrateWeightFile skipped (existing rows=\(existing)), deleting legacy file")
            try? fileManager.removeItem(at: url)
            return
        }

        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            StartupTimer.log("migrateWeightFile skipped (legacy file empty)")
            try? fileManager.removeItem(at: url)
            return
        }

        var entries: [WeightLog] = []
        entries.reserveCapacity(lines.count)
        for line in lines {
            let parts = line.components(separatedBy: ":")
            guard parts.count >= 2,
                  let d = DateHelpers.ymd.date(from: parts[0].trimmingCharacters(in: .whitespaces)),
                  let w = Double(parts[1].trimmingCharacters(in: .whitespaces)) else { continue }
            entries.append(WeightLog(date: DateHelpers.ymd.string(from: d), weightLb: w, createdAt: d))
        }

        StartupTimer.log("migrateWeightFile parsed \(entries.count)/\(lines.count) rows")
        guard !entries.isEmpty else { return }

        do {
            try write { db in
                for var entry in entries {
                    try entry.insert(db)
                }
            }
            try? fileManager.removeItem(at: url)
            StartupTimer.log("migrateWeightFile imported \(entries.count) rows and removed legacy file")
        } catch {
            StartupTimer.log("migrateWeightFile failed: \(error.localizedDescription)")
        }
    }
}
