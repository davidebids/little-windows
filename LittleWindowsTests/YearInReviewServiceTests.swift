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
        XCTAssertTrue(mealStory.metrics.contains(.init(2, "Solid meals")))
        XCTAssertEqual(review?.stories.first { $0.id == .foodEncore }?.hero, .init(2, "Meals with Avocado"))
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
        XCTAssertEqual(recap.stories.map(\.id), [.walks, .busiestDay])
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

    func testChildBonusCardsUseSpecificLogsAndRecordedDurations() throws {
        let reviewPeriod = try XCTUnwrap(period(at: date(12, 7)))
        let nap = event(.sleep, at: date(5, 8), until: date(5, 8, hour: 2))
        nap.sleepKind = .nap
        let wet = event(.diaper, at: date(6, 2))
        wet.diaperKind = .wet
        let dirty = event(.diaper, at: date(6, 2, hour: 2))
        dirty.diaperKind = .dirty
        let mixed = event(.diaper, at: date(6, 2, hour: 4))
        mixed.diaperKind = .both
        let book = event(.activity, at: date(7, 1))
        book.activityType = .storyTime
        book.bookTitle = "The Sample Book"
        let repeatBook = event(.activity, at: date(7, 2))
        repeatBook.activityType = .storyTime
        repeatBook.bookTitle = "the sample book"
        let tummyTime = event(.activity, at: date(7, 3), until: date(7, 3, hour: 1))
        tummyTime.activityType = .tummyTime
        let bath = event(.activity, at: date(7, 4))
        bath.activityType = .bath
        let bottle = event(.feed, at: date(8, 1))
        bottle.feedKind = .bottle

        let review = try XCTUnwrap(YearInReviewService.makeReview(
            profileID: profileID, profile: .child, period: reviewPeriod,
            events: [nap, wet, dirty, mixed, book, repeatBook, tummyTime, bath, bottle], milestones: []
        ))
        let stories = Dictionary(uniqueKeysWithValues: review.stories.map { ($0.id, $0) })
        XCTAssertEqual(stories[.naps]?.metrics, [.init("2h", "Longest logged nap")])
        XCTAssertEqual(stories[.diaperPeak]?.hero, .init(2, "Dirty or mixed diapers in one day"))
        XCTAssertEqual(stories[.books]?.detail, "Most logged book: The Sample Book, read 2 times.")
        XCTAssertEqual(stories[.tummyTime]?.metrics, [.init("1h", "Logged on the mat")])
        XCTAssertEqual(stories[.baths]?.hero, .init(1, "Bath logged"))
        XCTAssertEqual(stories[.milk]?.hero, .init(1, "Bottles"))
        XCTAssertNil(stories[.meals])
        XCTAssertNil(stories[.foodEncore])
    }

    func testDogBonusCardsKeepRepeatedTreatsAndSkillsInTheirOwnStats() throws {
        let reviewPeriod = try XCTUnwrap(period(at: date(12, 7)))
        let treats = [date(8, 1), date(8, 2)].map {
            let treat = event(.treat, at: $0)
            treat.dogDetails = DogEventDetails(treatName: "Biscuit")
            return treat
        }
        let training = [date(8, 3), date(8, 4)].map {
            let session = event(.training, at: $0)
            session.dogDetails = DogEventDetails(trainingSkill: "Sit")
            return session
        }
        let rest = event(.rest, at: date(8, 5), until: date(8, 5, hour: 2))
        let review = try XCTUnwrap(YearInReviewService.makeReview(
            profileID: profileID, profile: .dog, period: reviewPeriod,
            events: treats + training + [rest, event(.grooming, at: date(8, 5))], milestones: []
        ))
        XCTAssertEqual(Array(review.stories.prefix(4)).map(\.id), [.treats, .training, .rest, .grooming])
        XCTAssertEqual(review.stories[0].detail, "Most logged treat: Biscuit, in 2 entries.")
        XCTAssertEqual(review.stories[1].detail, "Most practiced skill: Sit, in 2 sessions.")
        XCTAssertEqual(review.stories[2].metrics, [.init("2h", "Longest timed rest")])
    }

    func testShareTextUsesSpecificTotalsAndOmitsMilestoneTitles() throws {
        let reviewPeriod = try XCTUnwrap(period(at: date(12, 7)))
        let bath = event(.activity, at: date(7, 4))
        bath.activityType = .bath
        let tummyTime = event(.activity, at: date(7, 4, hour: 1))
        tummyTime.activityType = .tummyTime
        let milestone = MilestoneEntry(profileID: profileID, title: "First steps", date: date(8, 3))

        let review = try XCTUnwrap(YearInReviewService.makeReview(
            profileID: profileID, profile: .child, period: reviewPeriod, events: [bath, tummyTime], milestones: [milestone]
        ))
        XCTAssertTrue(review.highlights.contains(.init(1, "Baths")))
        XCTAssertTrue(review.highlights.contains(.init(1, "Tummy time sessions")))
        XCTAssertTrue(review.shareText.contains("2026 in little things"))
        XCTAssertTrue(review.shareText.contains("Milestones · 1"))
        XCTAssertFalse(review.shareText.contains(milestone.title))
    }

    func testLastNightDurationIsClippedToTheReviewedYear() throws {
        let reviewPeriod = try XCTUnwrap(period(at: date(1, 2, year: 2027)))
        let overnight = event(.sleep, at: date(12, 31, hour: 21), until: date(1, 1, year: 2027, hour: 7))
        overnight.sleepKind = .nightSleep
        let review = try XCTUnwrap(YearInReviewService.makeReview(
            profileID: profileID, profile: .child, period: reviewPeriod, events: [overnight], milestones: []
        ))
        XCTAssertEqual(review.stories.first?.hero, .init("3h", "Longest logged night sleep"))
        XCTAssertNil(review.stories.first?.detail)
    }

    func testRecapHasMoreThanSixCardsWithOneRegularLogType() throws {
        let reviewPeriod = try XCTUnwrap(period(at: date(12, 7)))
        let walks = [date(3, 7, hour: 8), date(3, 8, hour: 8), date(3, 8, hour: 14),
                     date(3, 9, hour: 8), date(3, 14, hour: 8), date(4, 4, hour: 8)]
            .map { event(.walk, at: $0) }
        let review = try XCTUnwrap(YearInReviewService.makeReview(
            profileID: profileID, profile: .dog, period: reviewPeriod, events: walks, milestones: []
        ))
        // The intro and share summary are displayed in addition to the story cards.
        XCTAssertEqual(review.stories.count + 2, 8)
        let stories = Dictionary(uniqueKeysWithValues: review.stories.map { ($0.id, $0) })
        XCTAssertEqual(stories[.busiestDay]?.hero, .init(2, "Entries on your busiest day"))
        XCTAssertEqual(stories[.busiestMonth]?.hero, .init(4, "Days with entries in \(calendar.monthSymbols[2])"))
        XCTAssertEqual(stories[.weekday]?.hero, .init(3, "Days logged on \(calendar.weekdaySymbols[6])"))
        XCTAssertEqual(stories[.primeTime]?.hero, .init(5, "Logs in your busiest time slot"))
        // The longest streak crosses the March daylight saving time change.
        XCTAssertEqual(stories[.streak]?.hero, .init(3, "Consecutive days with entries"))
        XCTAssertNil(stories[.walks]?.detail)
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
