import Foundation
import GRDB

extension AppDatabase {
    private static let displayMessageMaxLength = 280
    private static let modelMessageMaxLength = 600

    // MARK: - ConversationMessage CRUD

    @discardableResult
    func saveMessage(role: String, content: String, actionType: String? = nil) throws -> ConversationMessage {
        var msg = ConversationMessage(role: role, content: content, actionType: actionType, createdAt: Date())
        try write { db in try msg.insert(db) }
        appendToConversationLog(role: role, content: content, date: msg.createdAt)
        return msg
    }

    private static let logFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f
    }()

    private static var conversationLogURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("user_data")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("conversation_log.txt")
    }

    private func appendToConversationLog(role: String, content: String, date: Date) {
        let url = AppDatabase.conversationLogURL
        let line = "[\(AppDatabase.logFmt.string(from: date))] \(role): \(content)\n"
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            }
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Trims conversation_log.txt to the last `maxLines` lines. Call once per launch from the
    /// bootstrap task — not on every append, since reading and rewriting the full file is expensive.
    static func pruneConversationLogIfNeeded(maxLines: Int = 1500) {
        let url = conversationLogURL
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = content.components(separatedBy: "\n")
        guard lines.count > maxLines + 200 else { return }
        let trimmed = lines.suffix(maxLines).joined(separator: "\n")
        try? trimmed.write(to: url, atomically: true, encoding: .utf8)
    }

    func getRecentMessages(limit: Int = 20) throws -> [ConversationMessage] {
        try read { db in
            try ConversationMessage
                .order(Column("createdAt").desc, Column("id").desc)
                .limit(limit)
                .fetchAll(db)
                .reversed()
        }
    }

    func getRecentDisplayMessages(limit: Int = 8) throws -> [ConversationDisplayMessage] {
        let t = StartupTimer.mark("DB.getRecentDisplayMessages(limit:\(limit))")
        let result = try read { db in
            try ConversationMessage
                .order(Column("createdAt").desc, Column("id").desc)
                .limit(limit)
                .fetchAll(db)
                .reversed()
                .compactMap(Self.makeDisplayMessage)
        }
        StartupTimer.end("DB.getRecentDisplayMessages → \(result.count) rows", since: t)
        return result
    }

    func getRecentModelMessages(limit: Int = 20) throws -> [ConversationMessage] {
        try read { db in
            try ConversationMessage
                .order(Column("createdAt").desc, Column("id").desc)
                .limit(limit)
                .fetchAll(db)
                .reversed()
                .compactMap(Self.makeModelMessage)
        }
    }

    func getConversationMessages(ids: [Int64]) throws -> [ConversationMessage] {
        guard !ids.isEmpty else { return [] }
        return try read { db in
            let rows = try ConversationMessage
                .filter(ids.contains(Column("id")))
                .fetchAll(db)
            let byID = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
                row.id.map { ($0, row) }
            })
            return ids.compactMap { byID[$0] }
        }
    }

    func countUnsummarized() throws -> Int {
        try read { db in
            let lastSummary = try ConversationSummary
                .order(Column("periodEnd").desc)
                .fetchOne(db)
            var req = ConversationMessage.all()
            if let ls = lastSummary {
                // Use the summary row creation time so messages created after the summary
                // are never excluded, even if they share the same summarized period end.
                let cutoffId = try ConversationMessage
                    .filter(Column("createdAt") <= ls.createdAt)
                    .order(Column("id").desc)
                    .fetchOne(db)?.id ?? 0
                req = req.filter(Column("id") > cutoffId)
            }
            return try req.fetchCount(db)
        }
    }

    func getUnsummarized(limit: Int = 30) throws -> [ConversationMessage] {
        try read { db in
            try Self.fetchUnsummarizedMessages(db: db, limit: limit)
        }
    }

    func getUnsummarizedModelMessages(limit: Int = 30) throws -> [ConversationMessage] {
        try read { db in
            try Self.fetchUnsummarizedMessages(db: db, limit: limit)
                .compactMap(Self.makeModelMessage)
        }
    }

    // MARK: - ConversationSummary CRUD

    @discardableResult
    func saveSummary(periodStart: Date, periodEnd: Date, summary: String) throws -> ConversationSummary {
        var s = ConversationSummary(periodStart: periodStart, periodEnd: periodEnd, summary: summary, createdAt: Date())
        try write { db in try s.insert(db) }
        return s
    }

    func getRecentSummaries(limit: Int = 3) throws -> [ConversationSummary] {
        try read { db in
            try ConversationSummary
                .order(Column("createdAt").desc)
                .limit(limit)
                .fetchAll(db)
                .reversed()
        }
    }

    func deleteMessage(id: Int64) throws {
        try write { db in
            try ConversationMessage
                .filter(Column("id") == id)
                .deleteAll(db)
        }
    }

    func clearConversation() throws {
        try write { db in
            try ConversationMessage.deleteAll(db)
            try ConversationSummary.deleteAll(db)
        }
    }

    private static func fetchUnsummarizedMessages(db: Database, limit: Int) throws -> [ConversationMessage] {
        let lastSummary = try ConversationSummary
            .order(Column("periodEnd").desc)
            .fetchOne(db)
        var req = ConversationMessage.order(Column("createdAt"), Column("id"))
        if let ls = lastSummary {
            let cutoffId = try ConversationMessage
                .filter(Column("createdAt") <= ls.periodEnd)
                .order(Column("id").desc)
                .fetchOne(db)?.id ?? 0
            req = ConversationMessage
                .filter(Column("id") > cutoffId)
                .order(Column("createdAt"), Column("id"))
        }
        return try req.limit(limit).fetchAll(db)
    }

    private static func makeDisplayMessage(_ message: ConversationMessage) -> ConversationDisplayMessage? {
        guard let id = message.id else { return nil }
        let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }

        if message.role == "error" {
            let compact = firstUsefulLine(in: trimmed)
            guard !compact.isEmpty else { return nil }
            return ConversationDisplayMessage(
                id: id,
                role: message.role,
                text: compact,
                actionType: message.actionType,
                createdAt: message.createdAt,
                isPreview: false,
                canLoadFullContent: false
            )
        }

        if message.role == "assistant", shouldCompactTranscript(trimmed) {
            return ConversationDisplayMessage(
                id: id,
                role: message.role,
                text: compactAssistantText(actionType: message.actionType, fallback: trimmed, maxLength: displayMessageMaxLength),
                actionType: message.actionType,
                createdAt: message.createdAt,
                isPreview: false,
                canLoadFullContent: false
            )
        }

        let truncated = truncate(trimmed, maxLength: displayMessageMaxLength)
        let isPreview = truncated != trimmed
        return ConversationDisplayMessage(
            id: id,
            role: message.role,
            text: truncated,
            actionType: message.actionType,
            createdAt: message.createdAt,
            isPreview: isPreview,
            canLoadFullContent: isPreview
        )
    }

    private static func makeModelMessage(_ message: ConversationMessage) -> ConversationMessage? {
        var model = message
        let trimmed = model.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }

        if model.role == "error" {
            let compact = firstUsefulLine(in: trimmed)
            guard !compact.isEmpty else { return nil }
            model.content = compact
            return model
        }

        if model.role == "assistant", model.actionType?.isEmpty == false {
            model.content = compactAssistantText(actionType: model.actionType, fallback: trimmed, maxLength: modelMessageMaxLength)
            return model
        }

        if model.role == "assistant", shouldCompactTranscript(trimmed) {
            model.content = compactAssistantText(actionType: model.actionType, fallback: trimmed, maxLength: modelMessageMaxLength)
            return model
        }

        model.content = truncate(trimmed, maxLength: modelMessageMaxLength)
        return model
    }

    private static func compactAssistantText(actionType: String?, fallback: String, maxLength: Int) -> String {
        if let actionType, !actionType.isEmpty {
            switch actionType {
            case "correct_nutrition":
                return "Updated nutrition entries."
            case "replace_meal":
                return "Replaced a full meal."
            case "log_food":
                return "Logged food items."
            case "delete_food":
                return "Removed food items."
            case "reset_day":
                return "Reset the day's food log."
            case "query_data":
                return "Reviewed historical nutrition data."
            default:
                return "Completed \(actionType.replacingOccurrences(of: "_", with: " "))."
            }
        }

        let firstLine = firstUsefulLine(in: fallback)
        guard !firstLine.isEmpty else { return "Reviewed prior chat activity." }
        return truncate(firstLine, maxLength: maxLength)
    }

    private static func shouldCompactTranscript(_ text: String) -> Bool {
        text.contains("TOOL:") ||
        text.contains("[USER]") ||
        text.contains("[ASSISTANT]") ||
        text.contains("[DB] WARNING:") ||
        text.contains("──────────────────────")
    }

    private static func firstUsefulLine(in text: String) -> String {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("TOOL:") || line.hasPrefix("[DB] WARNING:") { continue }
            if line.hasPrefix("────────────────") || line.hasPrefix("═══════════════") { continue }
            return line
        }
        return ""
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
