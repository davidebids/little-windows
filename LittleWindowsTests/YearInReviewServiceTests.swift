import SwiftData
import XCTest
@testable import LittleWindows

final class YearInReviewServiceTests: XCTestCase {
    private let profileID = UUID()

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    func testSeasonStartsDecember7AndEndsAfterJanuary7InLocalTime() throws {
        XCTAssertNil(period(at: date(12, 6, hour: 23)))
        XCTAssertEqual(period(at: date(12, 7))?.year, 2026)

        let january = try XCTUnwrap(period(at: date(1, 7, year: 2027, hour: 23)))
        XCTAssertEqual(january.year, 2026)
        XCTAssertEqual(january.cutoff, date(1, 1, year: 2027))
        XCTAssertTrue(january.contains(date(12, 31, hour: 23)))
        XCTAssertFalse(january.contains(date(1, 1, year: 2027)))
        XCTAssertNil(period(at: date(1, 8, year: 2027)))
    }

    func testChildReviewUsesItsYearAndProfileAndGroupsNightWakingsAcrossMidnight() throws {
        let reviewPeriod = try XCTUnwrap(period(at: date(12, 7, hour: 12)))
        let longSleep = event(.sleep, at: date(5, 8, hour: 21), until: date(5, 9, hour: 3))
        longSleep.sleepKind = .nightSleep
        longSleep.excludeFromSleepPredictions = true
        let inProgress = event(.sleep, at: date(12, 7, hour: 8))
        inProgress.timerState = .running
        let wakings = [date(5, 8, hour: 23), date(5, 9, hour: 0), date(5, 9, hour: 2)].map { date in
            let wake = event(.sleep, at: date)
            wake.sleepKind = .nightWaking
            return wake
        }
        let otherProfile = event(.diaper, at: date(5, 9))
        otherProfile.profileID = UUID()
        let childDiaper = event(.diaper, at: date(5, 9))
        let medicine = event(.medicine, at: date(7, 1))
        let future = event(.diaper, at: date(12, 7, hour: 18))
        let lastYear = event(.diaper, at: date(12, 10, year: 2025))
        let milestone = MilestoneEntry(profileID: profileID, title: "First steps", date: date(8, 3))

        let recap = try XCTUnwrap(YearInReviewService.makeReview(
            profileID: profileID, profile: .child, period: reviewPeriod,
            events: [longSleep, inProgress, childDiaper, otherProfile, medicine, future, lastYear] + wakings,
            milestones: [milestone]
        ))

        XCTAssertEqual(recap.loggedDays, 3)
        XCTAssertEqual(recap.daysByMonth[4], 2)
        XCTAssertEqual(recap.stories.first { $0.id == .sleep }?.hero.value, "6h")
        XCTAssertEqual(recap.stories.first { $0.id == .night }?.hero.value, "3")
        XCTAssertEqual(recap.stories.first { $0.id == .diapers }?.hero.value, "1")
        XCTAssertTrue(recap.highlights.contains(.init(1, "Milestones")))
        XCTAssertFalse(recap.highlights.contains { $0.value == milestone.title })
    }

    func testReaderCombinesStructuredFoodsAndLegacyMealsUsingTheMealDate() async throws {
        let container = try ModelContainer(
            for: CareEvent.self, MilestoneEntry.self, SolidFoodEventItem.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let first = event(.feed, at: date(6, 2))
        first.feedKind = .solid
        let second = event(.feed, at: date(6, 4))
        second.feedKind = .solid
        second.foodDescription = "AVOCADO, Banana, Banana"
        let otherProfile = event(.feed, at: date(6, 6))
        otherProfile.profileID = UUID()
        otherProfile.feedKind = .solid
        otherProfile.foodDescription = "Carrots"
        context.insert(first)
        context.insert(second)
        context.insert(otherProfile)
        context.insert(SolidFoodEventItem(
            eventID: first.id, profileID: profileID, foodID: "avocado", foodNameSnapshot: "Avocado",
            createdAt: date(2, 1, year: 2027)
        ))
        context.insert(SolidFoodEventItem(
            eventID: first.id, profileID: UUID(), foodID: "peas", foodNameSnapshot: "Peas"
        ))
        try context.save()

        let reviewPeriod = try XCTUnwrap(period(at: date(1, 6, year: 2027)))
        let reader = YearInReviewReader(modelContainer: container)
        let review = try await reader.load(profileID: profileID, profile: .child, period: reviewPeriod)
        let mealStory = try XCTUnwrap(review?.stories.first { $0.id == .meals })
        XCTAssertEqual(mealStory.hero, .init(2, "Different foods logged"))
        XCTAssertEqual(mealStory.detail, "Most logged food: Avocado, in 2 meals.")
        XCTAssertTrue(mealStory.metrics.contains(.init(2, "Solid meals")))
    }

    func testDogReviewConvertsMixedDistanceUnitsAndSkipsChildEvents() throws {
        let first = event(.walk, at: date(4, 8), until: date(4, 8, hour: 1))
        first.dogDetails = DogEventDetails(distance: 1, distanceUnitRawValue: DogDistanceUnit.miles.rawValue)
        let second = event(.walk, at: date(4, 8, hour: 16))
        second.dogDetails = DogEventDetails(distance: 1.609344, distanceUnitRawValue: DogDistanceUnit.kilometers.rawValue)
        let reviewPeriod = try XCTUnwrap(period(at: date(12, 7)))
        let recap = try XCTUnwrap(YearInReviewService.makeReview(
            profileID: profileID, profile: .dog, period: reviewPeriod,
            events: [first, second, event(.diaper, at: date(4, 9))], milestones: []
        ))
        let walks = try XCTUnwrap(recap.stories.first)
        XCTAssertEqual(recap.stories.map(\.id), [.walks])
        XCTAssertEqual(walks.hero, .init(2, "Walks logged"))
        XCTAssertTrue(walks.metrics.contains(.init("2 mi", "Distance logged")))
        XCTAssertTrue(walks.metrics.contains(.init("1h", "Longest timed walk")))
        XCTAssertEqual(recap.loggedDays, 1)
    }

    func testReviewAllowsMilestonesOnTheirOwnAndHidesEmptyProfiles() throws {
        let reviewPeriod = try XCTUnwrap(period(at: date(12, 7)))
        let milestone = MilestoneEntry(profileID: profileID, title: "First steps", date: date(8, 3))
        let populated = YearInReviewService.makeReview(
            profileID: profileID, profile: .child, period: reviewPeriod, events: [], milestones: [milestone]
        )
        let empty = YearInReviewService.makeReview(
            profileID: UUID(), profile: .child, period: reviewPeriod, events: [], milestones: [milestone]
        )
        XCTAssertEqual(populated?.stories.map(\.id), [.milestones])
        XCTAssertNil(empty)
    }

    private func event(_ type: EventType, at start: Date, until end: Date? = nil) -> CareEvent {
        CareEvent(profileID: profileID, type: type, startDate: start, endDate: end)
    }

    private func period(at date: Date) -> YearInReviewPeriod? {
        YearInReviewPeriod.active(at: date, calendar: calendar)
    }

    private func date(_ month: Int, _ day: Int, year: Int = 2026, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
}
