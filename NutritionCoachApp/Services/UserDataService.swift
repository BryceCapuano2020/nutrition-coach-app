import Foundation

extension Notification.Name {
    static let goalsDidChange = Notification.Name("UserDataService.goalsDidChange")
}

enum UserContextMode {
    case chatDefault
    case foodLogging
}

enum UserDataService {
    #if DEBUG
    static var _testDataDir: URL?
    #endif

    static var dataDir: URL {
        #if DEBUG
        if let override = _testDataDir {
            try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }
        #endif
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("user_data")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func read(_ file: String) -> String {
        let url = dataDir.appendingPathComponent(file)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private static func write(_ file: String, _ content: String) {
        let url = dataDir.appendingPathComponent(file)
        try? content.write(to: url, atomically: true, encoding: .utf8)
    }

    static func resetLocalFiles() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("user_data")
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Targets

    private static let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    static func parseTargets() -> [Int: (Int, Int, Int, Int)] {
        var result: [Int: (Int, Int, Int, Int)] = [:]
        for line in read("targets.txt").components(separatedBy: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            let parts = l.components(separatedBy: ":")
            guard parts.count >= 2, let idx = days.firstIndex(of: parts[0].trimmingCharacters(in: .whitespaces).lowercased()) else { continue }
            let vals = parts[1].components(separatedBy: "|").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if vals.count >= 4 { result[idx] = (vals[0], vals[1], vals[2], vals[3]) }
        }
        return result
    }

    static func todayWeekdayIndex() -> Int {
        DateHelpers.weekdayIndex(from: Date())
    }

    static func getTodayTargets() -> String {
        let targets = parseTargets()
        let (kcal, p, c, f) = targets[todayWeekdayIndex()] ?? (2500, 175, 250, 80)
        return "\(kcal) kcal | \(p)g protein | \(c)g carbs | \(f)g fat"
    }

    static func getAllTargetsStr() -> String {
        let targets = parseTargets()
        return days.enumerated().compactMap { (i, day) -> String? in
            guard let (kcal, p, c, f) = targets[i] else { return nil }
            return "  \(day): \(kcal) kcal | \(p)g protein | \(c)g carbs | \(f)g fat"
        }.joined(separator: "\n")
    }

    static func setTargets(_ new: [String: [Int]]) {
        var current = parseTargets()
        for (day, vals) in new {
            if let idx = days.firstIndex(of: day.lowercased()), vals.count >= 4 {
                current[idx] = (vals[0], vals[1], vals[2], vals[3])
            }
        }
        var lines = ["# Daily nutrition targets (kcal | protein_g | carbs_g | fat_g)"]
        for (i, day) in days.enumerated() {
            if let (kcal, p, c, f) = current[i] {
                lines.append("\(day): \(kcal) | \(p) | \(c) | \(f)")
            }
        }
        write("targets.txt", lines.joined(separator: "\n") + "\n")
        NotificationCenter.default.post(name: .goalsDidChange, object: nil)
    }

    static func seedDefaultTargets() {
        let t = StartupTimer.mark("seedDefaultTargets")
        defer { StartupTimer.end("seedDefaultTargets", since: t) }
        let url = dataDir.appendingPathComponent("targets.txt")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let content = """
        # Daily nutrition targets (kcal | protein_g | carbs_g | fat_g)
        mon: 2500 | 175 | 250 | 80
        tue: 2500 | 175 | 250 | 80
        wed: 2500 | 175 | 250 | 80
        thu: 2500 | 175 | 250 | 80
        fri: 2500 | 175 | 250 | 80
        sat: 2500 | 175 | 250 | 80
        sun: 2500 | 175 | 250 | 80
        """
        write("targets.txt", content)
    }

    // MARK: - Profile

    static func updateProfile(_ fields: [String: String]) {
        var lines = read("profile.txt").components(separatedBy: "\n")
        var updatedKeys = Set<String>()
        lines = lines.map { line in
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { return line }
            let key = l.components(separatedBy: ":")[0].trimmingCharacters(in: .whitespaces)
            if let val = fields[key] {
                updatedKeys.insert(key)
                return "\(key): \(val)"
            }
            return line
        }
        for (key, val) in fields where !updatedKeys.contains(key) {
            lines.append("\(key): \(val)")
        }
        write("profile.txt", lines.joined(separator: "\n"))
    }

    static func seedProfile(
        weightLb: Double, goal: String,
        age: Int? = nil, gender: String? = nil, height: String? = nil
    ) {
        var content = "weight_lb: \(Int(weightLb))\ngoal: \(goal)\n"
        if let age { content += "age: \(age)\n" }
        if let gender { content += "gender: \(gender)\n" }
        if let height { content += "height: \(height)\n" }
        write("profile.txt", content)
    }

    static func readProfile() -> String { read("profile.txt") }
    static func writeProfile(_ content: String) { write("profile.txt", content) }

    // MARK: - Weight

    static func logWeight(_ lbs: Double) {
        try? AppDatabase.shared.logWeight(lbs)
        updateProfile(["weight_lb": String(format: "%.1f", lbs)])
    }

    static func getWeightTrend() -> String {
        return (try? AppDatabase.shared.getWeightTrendText()) ?? ""
    }

    // MARK: - Routine

    static func readRoutine() -> String { read("workout_routine.txt") }
    static func writeRoutine(_ content: String) { write("workout_routine.txt", content) }

    // MARK: - Insights

    static func appendInsight(_ insight: String) {
        let maxInsights = 30
        var lines = read("insights.txt")
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        lines.append(insight.trimmingCharacters(in: .whitespacesAndNewlines))
        if lines.count > maxInsights { lines = Array(lines.suffix(maxInsights)) }
        write("insights.txt", lines.joined(separator: "\n"))
    }

    // MARK: - Secondary Goals

    static func loadGoals() -> [String: Int] {
        var result: [String: Int] = [:]
        for line in read("goals.txt").components(separatedBy: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            let parts = l.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let val = Int(parts[1]) { result[parts[0]] = val }
        }
        return result
    }

    static func saveGoals(_ goals: [String: Int]) {
        let lines = goals.sorted(by: { $0.key < $1.key }).map { "\($0.key): \($0.value)" }
        write("goals.txt", lines.joined(separator: "\n") + "\n")
        NotificationCenter.default.post(name: .goalsDidChange, object: nil)
    }

    // MARK: - Context loader

    static func loadUserContext(mode: UserContextMode = .chatDefault) -> String {
        let excludes = Set(["targets.txt", "weight_history.txt", "notes.txt", "workout_routine.txt", "conversation_log.txt"])
        let foodLoggingFiles = Set(["profile.txt", "goals.txt", "insights.txt"])
        var sections: [String] = []
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dataDir.path) else { return "" }
        for file in files.sorted() where file.hasSuffix(".txt") && !excludes.contains(file) {
            if mode == .foodLogging && !foodLoggingFiles.contains(file) { continue }
            let content = read(file).trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                let label = file.replacingOccurrences(of: ".txt", with: "")
                    .replacingOccurrences(of: "_", with: " ")
                    .capitalized
                sections.append("[\(label)]\n\(content)")
            }
        }
        return sections.joined(separator: "\n\n")
    }

    // MARK: - Adherence + Workout summaries

    static func buildAdherenceSummary() -> String {
        guard let logs = try? AppDatabase.shared.getRecentLogs(days: 7), !logs.isEmpty else { return "" }
        let targets = parseTargets()
        var byDate: [String: [FoodLog]] = [:]
        for log in logs { byDate[log.date, default: []].append(log) }
        var lines = ["Last 7 days (kcal actual/target | protein actual/target):"]
        for date in byDate.keys.sorted() {
            let dayLogs = byDate[date]!
            let kcal = dayLogs.reduce(0.0) { $0 + ($1.calories ?? 0) }
            let protein = dayLogs.reduce(0.0) { $0 + ($1.proteinG ?? 0) }
            let d = DateHelpers.ymd.date(from: date) ?? Date()
            let adj = DateHelpers.weekdayIndex(from: d)
            let (tKcal, tProtein, _, _) = targets[adj] ?? (2500, 175, 250, 80)
            lines.append("  \(DateHelpers.display.string(from: d)): \(Int(kcal))/\(tKcal) kcal | \(Int(protein))/\(tProtein)g protein")
        }
        return lines.joined(separator: "\n")
    }

    static func buildWorkoutSummary() -> String {
        guard let workouts = try? AppDatabase.shared.getRecentWorkouts(days: 7), !workouts.isEmpty else { return "" }
        var byDate: [String: [WorkoutLog]] = [:]
        for w in workouts { byDate[w.date, default: []].append(w) }
        var lines = ["Workout log (last 7 days):"]
        for i in stride(from: 6, through: 0, by: -1) {
            let d = Calendar.current.date(byAdding: .day, value: -i, to: Date())!
            let dateStr = DateHelpers.ymd.string(from: d)
            let dow = DateHelpers.displayShort.string(from: d)
            if let ws = byDate[dateStr] {
                for w in ws {
                    var parts = ["  \(dow): \(w.description)"]
                    if let dur = w.durationMin { parts.append("\(dur) min") }
                    if let cal = w.caloriesBurned { parts.append("~\(cal) kcal") }
                    lines.append(parts.joined(separator: " — "))
                }
            } else {
                lines.append("  \(dow): (none logged)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
