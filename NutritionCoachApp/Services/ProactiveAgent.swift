import Foundation

/// Rule-based pattern detection. No LLM calls — pure DB queries + threshold comparisons.
/// Returns patterns the chat should surface at the next session.
enum ProactiveAgent {
    private static let defaults = UserDefaults.standard

    struct Pattern {
        let type: String
        let prompt: String  // instruction sent to the chat; never shown to user
        let cooldownDays: Int
    }

    // MARK: - Detection

    static func detectPatterns() -> [Pattern] {
        guard let totals = try? AppDatabase.shared.getDailyTotals(days: 7),
              !totals.isEmpty else { return [] }

        let targets = UserDataService.parseTargets()
        let today = AppDatabase.todayString()
        let calendar = Calendar.current

        // Completed days only (exclude today — partial data)
        let completedDays = totals.filter { $0.date < today }
        guard completedDays.count >= 2 else { return [] }

        var patterns: [Pattern] = []

        // 1. No-logging streak: 2+ consecutive days before today with no DB entries
        let loggedDates = Set(totals.map { $0.date })
        var missingCount = 0
        for daysAgo in 1...3 {
            guard let d = calendar.date(byAdding: .day, value: -daysAgo, to: Date()) else { break }
            if !loggedDates.contains(DateHelpers.ymd.string(from: d)) { missingCount += 1 } else { break }
        }
        if missingCount >= 2 && shouldFire("no_logging", cooldownDays: 1) {
            patterns.append(Pattern(
                type: "no_logging",
                prompt: "The user hasn't logged food for \(missingCount) days in a row. Gently check in — ask what's been going on, no judgment. Keep it to 1-2 sentences.",
                cooldownDays: 1
            ))
        }

        // 2. Protein consistently low: 3+ of last 5 logged days < 75% of protein target
        let recentLogged = completedDays.suffix(5)
        let lowProteinDays = recentLogged.filter { day in
            let (_, tProtein, _, _) = targets[DateHelpers.weekdayIndex(from: day.date)] ?? (2500, 175, 250, 80)
            return day.proteinG < Double(tProtein) * 0.75
        }
        if lowProteinDays.count >= 3 && shouldFire("protein_low", cooldownDays: 3) {
            let avg = Int(recentLogged.reduce(0.0) { $0 + $1.proteinG } / Double(recentLogged.count))
            let typicalTarget = targets[UserDataService.todayWeekdayIndex()].map { $0.1 } ?? 175
            patterns.append(Pattern(
                type: "protein_low",
                prompt: "Protein has been consistently low — averaging ~\(avg)g/day over the last \(recentLogged.count) logged days against a target of ~\(typicalTarget)g. Proactively bring this up: acknowledge the trend, ask what's making it hard, and offer one concrete suggestion. 2-3 sentences.",
                cooldownDays: 3
            ))
        }

        // 3. Calorie surplus streak: 3+ consecutive logged days > 110% of calorie target
        var surplusStreak = 0
        for day in recentLogged.reversed() {
            let (tKcal, _, _, _) = targets[DateHelpers.weekdayIndex(from: day.date)] ?? (2500, 175, 250, 80)
            guard day.calories > 100 else { break }  // skip days with suspiciously low entries
            if day.calories > Double(tKcal) * 1.10 { surplusStreak += 1 } else { break }
        }
        if surplusStreak >= 3 && shouldFire("calorie_surplus", cooldownDays: 3) {
            patterns.append(Pattern(
                type: "calorie_surplus",
                prompt: "The user has been over their calorie target for \(surplusStreak) consecutive days. Bring it up without judgment — acknowledge it, ask if anything's changed, offer a small adjustment. 2-3 sentences.",
                cooldownDays: 3
            ))
        }

        // 4. Calorie consistently low: 3+ of last 5 days < 70% of target (potential under-eating)
        let lowCalDays = recentLogged.filter { day in
            let (tKcal, _, _, _) = targets[DateHelpers.weekdayIndex(from: day.date)] ?? (2500, 175, 250, 80)
            return day.calories > 100 && day.calories < Double(tKcal) * 0.70
        }
        if lowCalDays.count >= 3 && shouldFire("calories_low", cooldownDays: 3) {
            let metered = recentLogged.filter { $0.calories > 100 }
            let avg = Int(metered.reduce(0.0) { $0 + $1.calories } / Double(max(1, metered.count)))
            patterns.append(Pattern(
                type: "calories_low",
                prompt: "The user has been significantly under their calorie target — averaging ~\(avg) kcal over the last \(recentLogged.count) logged days. Flag this proactively: under-eating can stall progress. Ask if they're intentionally cutting or just busy. 2-3 sentences.",
                cooldownDays: 3
            ))
        }

        return patterns
    }

    // MARK: - Cooldown

    static func shouldFire(_ type: String, cooldownDays: Int) -> Bool {
        let key = "proactive_last_\(type)"
        guard let last = defaults.object(forKey: key) as? Date else { return true }
        return Date().timeIntervalSince(last) > Double(cooldownDays) * 86400
    }

    static func markFired(_ type: String) {
        defaults.set(Date(), forKey: "proactive_last_\(type)")
    }

}
