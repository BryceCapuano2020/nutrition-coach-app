import XCTest
@testable import NutritionCoachApp

final class UserDataServiceTests: XCTestCase {

    var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NutritionCoachTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        UserDataService._testDataDir = tempDir
    }

    override func tearDown() {
        UserDataService._testDataDir = nil
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - Helpers

    private func write(_ filename: String, _ content: String) {
        let url = tempDir.appendingPathComponent(filename)
        try? content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ filename: String) -> String {
        let url = tempDir.appendingPathComponent(filename)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    // MARK: - parseTargets

    func test_parseTargets_parsesAllSevenDays() {
        write("targets.txt", """
        mon: 2500 | 175 | 250 | 80
        tue: 2600 | 180 | 260 | 85
        wed: 2500 | 175 | 250 | 80
        thu: 2500 | 175 | 250 | 80
        fri: 2500 | 175 | 250 | 80
        sat: 2800 | 190 | 280 | 90
        sun: 2300 | 160 | 230 | 75
        """)

        let targets = UserDataService.parseTargets()
        XCTAssertEqual(targets.count, 7)
        let (kcal, p, c, f) = targets[0]! // Monday
        XCTAssertEqual(kcal, 2500)
        XCTAssertEqual(p, 175)
        XCTAssertEqual(c, 250)
        XCTAssertEqual(f, 80)
        let (satKcal, _, _, _) = targets[5]! // Saturday
        XCTAssertEqual(satKcal, 2800)
    }

    func test_parseTargets_skipsCommentsAndBlankLines() {
        write("targets.txt", """
        # Daily targets
        mon: 2500 | 175 | 250 | 80

        # Weekend
        sat: 2800 | 190 | 280 | 90
        """)

        let targets = UserDataService.parseTargets()
        XCTAssertEqual(targets.count, 2)
        XCTAssertNotNil(targets[0])
        XCTAssertNotNil(targets[5])
    }

    func test_parseTargets_emptyFile_returnsEmptyDict() {
        write("targets.txt", "")
        XCTAssertTrue(UserDataService.parseTargets().isEmpty)
    }

    func test_parseTargets_missingFile_returnsEmptyDict() {
        XCTAssertTrue(UserDataService.parseTargets().isEmpty)
    }

    // MARK: - setTargets

    func test_setTargets_writesNewTargets() {
        UserDataService.setTargets(["mon": [2500, 175, 250, 80], "fri": [2700, 185, 265, 85]])
        let targets = UserDataService.parseTargets()
        XCTAssertEqual(targets[0]?.0, 2500) // mon
        XCTAssertEqual(targets[4]?.0, 2700) // fri
    }

    func test_setTargets_mergesOverExisting() {
        write("targets.txt", """
        mon: 2500 | 175 | 250 | 80
        tue: 2600 | 180 | 260 | 85
        """)

        UserDataService.setTargets(["mon": [3000, 200, 300, 100]])

        let targets = UserDataService.parseTargets()
        XCTAssertEqual(targets[0]?.0, 3000) // monday updated
        XCTAssertEqual(targets[1]?.0, 2600) // tuesday preserved
    }

    func test_setTargets_ignoresUnknownDayNames() {
        UserDataService.setTargets(["monday": [2500, 175, 250, 80]]) // full name, not abbrev
        XCTAssertTrue(UserDataService.parseTargets().isEmpty)
    }

    // MARK: - todayWeekdayIndex

    func test_todayWeekdayIndex_inRange() {
        let idx = UserDataService.todayWeekdayIndex()
        XCTAssertGreaterThanOrEqual(idx, 0)
        XCTAssertLessThanOrEqual(idx, 6)
    }

    func test_todayWeekdayIndex_delegatesToDateHelpers() {
        // todayWeekdayIndex() must return the same value as DateHelpers.weekdayIndex(from: Date())
        XCTAssertEqual(UserDataService.todayWeekdayIndex(), DateHelpers.weekdayIndex(from: Date()))
    }

    // MARK: - updateProfile

    func test_updateProfile_updatesExistingKey() {
        write("profile.txt", "weight_lb: 180\ngoal: lose weight\n")
        UserDataService.updateProfile(["weight_lb": "175"])
        let content = read("profile.txt")
        XCTAssertTrue(content.contains("weight_lb: 175"))
        XCTAssertFalse(content.contains("weight_lb: 180"))
    }

    func test_updateProfile_appendsNewKey() {
        write("profile.txt", "weight_lb: 180\n")
        UserDataService.updateProfile(["goal": "build muscle"])
        let content = read("profile.txt")
        XCTAssertTrue(content.contains("goal: build muscle"))
        XCTAssertTrue(content.contains("weight_lb: 180"))
    }

    func test_updateProfile_createsFileIfMissing() {
        UserDataService.updateProfile(["age": "28"])
        let content = read("profile.txt")
        XCTAssertTrue(content.contains("age: 28"))
    }

    // MARK: - loadUserContext

    func test_loadUserContext_excludesTargetsAndWeightHistory() {
        write("targets.txt", "mon: 2500 | 175 | 250 | 80")
        write("weight_history.txt", "2024-01-01: 180.0")
        write("profile.txt", "weight_lb: 180")
        write("conversation_log.txt", "user: full transcript")

        let context = UserDataService.loadUserContext()
        XCTAssertFalse(context.contains("Targets"))
        XCTAssertFalse(context.contains("Weight History"))
        XCTAssertFalse(context.contains("conversation_log"))
        XCTAssertFalse(context.contains("full transcript"))
        XCTAssertTrue(context.contains("Profile"))
    }

    func test_loadUserContext_includesNonExcludedFiles() {
        write("insights.txt", "user prefers chicken over beef")
        let context = UserDataService.loadUserContext()
        XCTAssertTrue(context.contains("user prefers chicken over beef"))
    }

    func test_loadUserContext_emptyDirectory_returnsEmpty() {
        XCTAssertEqual(UserDataService.loadUserContext(), "")
    }

    func test_loadUserContext_foodLoggingMode_onlyIncludesCoreFiles() {
        write("profile.txt", "weight_lb: 180")
        write("goals.txt", "fiber_g_min: 30")
        write("insights.txt", "user prefers chicken over beef")
        write("notes.txt", "private notes")
        write("conversation_log.txt", "full transcript")

        let context = UserDataService.loadUserContext(mode: .foodLogging)

        XCTAssertTrue(context.contains("Profile"))
        XCTAssertTrue(context.contains("Goals"))
        XCTAssertTrue(context.contains("Insights"))
        XCTAssertFalse(context.contains("private notes"))
        XCTAssertFalse(context.contains("full transcript"))
    }
}
