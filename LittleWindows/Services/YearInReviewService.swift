import Foundation
import SwiftData

struct YearInReviewPeriod: Sendable {
    let year: Int
    let start: Date
    let end: Date
    let cutoff: Date
    let calendar: Calendar

    static func active(
        at now: Date = Date(),
        calendar: Calendar = seasonalCalendar
    ) -> Self? {
        let currentYear = calendar.component(.year, from: now)
        let year = calendar.component(.month, from: now) == 1 ? currentYear - 1 : currentYear
        guard let opens = calendar.date(from: DateComponents(year: year, month: 12, day: 7)),
              let closes = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 8)),
              (opens..<closes).contains(now),
              let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else {
            return nil
        }
        return Self(year: year, start: start, end: end, cutoff: min(now, end), calendar: calendar)
    }

    static func activeForPresentation(at now: Date = Date()) -> Self? {
        #if DEBUG && targetEnvironment(simulator)
        if let previewDate { return active(at: previewDate) }
        #endif
        return active(at: now)
    }

    #if DEBUG && targetEnvironment(simulator)
    private static let previewDate: Date? = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["LITTLE_WINDOWS_UI_TESTING"] == "1",
              let value = environment["LITTLE_WINDOWS_RECAP_DATE"] else { return nil }
        return try? Date.ISO8601FormatStyle().parse(value)
    }()
    #endif

    static var seasonalCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        calendar.locale = .autoupdatingCurrent
        return calendar
    }

    func contains(_ date: Date) -> Bool {
        date >= start && date < end && date <= cutoff
    }

    func label(for date: Date) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day())
    }

    var coverageLabel: String {
        cutoff == end ? "January through December" : "Logged through \(label(for: cutoff))"
    }
}

struct YearInReview: Sendable {
    struct Metric: Sendable, Equatable {
        let value: String
        let label: String
        let count: Int?

        init(_ value: String, _ label: String) {
            self.value = value
            self.label = label
            self.count = nil
        }

        init(_ count: Int, _ label: String) {
            self.value = count.formatted()
            self.label = label
            self.count = count
        }
    }

    struct Story: Identifiable, Sendable {
        enum Kind: String, Sendable {
            case sleep, naps, night, meals, foodEncore, milk, diapers, diaperPeak
            case play, books, tummyTime, baths, walks, treats, training, rest, grooming, dogDays, milestones
        }

        let id: Kind
        let hero: Metric
        var detail: String? = nil
        var metrics: [Metric] = []
    }

    let period: YearInReviewPeriod
    let loggedDays: Int
    let daysByMonth: [Int]
    let stories: [Story]
    let highlights: [Metric]

    var shareText: String {
        let heading = "\(period.year.formatted(.number.grouping(.never))) in little things"
        return ([heading, period.coverageLabel] + highlights.map { "\($0.label) · \($0.value)" })
            .joined(separator: "\n")
    }
}

enum YearInReviewService {
    static func supportedEventTypes(for profile: CareProfileType) -> [String] {
        switch profile {
        case .child:
            return [EventType.sleep, .feed, .nursing, .pumping, .diaper, .potty, .activity].map(\.rawValue)
                + ["tummyTime", "reading", "bath"]
        case .dog:
            return [EventType.walk, .food, .treat, .potty, .rest, .training, .grooming].map(\.rawValue)
        case .adult:
            return []
        }
    }

    static func eventDescriptor(
        profileID: UUID, profile: CareProfileType, period: YearInReviewPeriod
    ) -> FetchDescriptor<CareEvent> {
        let types = supportedEventTypes(for: profile)
        let start = period.start
        let end = period.end
        let cutoff = period.cutoff
        return FetchDescriptor(predicate: #Predicate<CareEvent> { event in
            event.profileID == profileID &&
            event.startDate >= start && event.startDate < end && event.startDate <= cutoff &&
            (event.timerStateRawValue == nil || event.endDate != nil) &&
            types.contains(event.typeRawValue)
        })
    }

    static func milestoneDescriptor(
        profileID: UUID, period: YearInReviewPeriod
    ) -> FetchDescriptor<MilestoneEntry> {
        let start = period.start
        let end = period.end
        let cutoff = period.cutoff
        return FetchDescriptor(predicate: #Predicate<MilestoneEntry> { milestone in
            milestone.profileID == profileID &&
            milestone.date >= start && milestone.date < end && milestone.date <= cutoff
        })
    }

    static func makeReview(
        profileID: UUID,
        profile: CareProfileType,
        period: YearInReviewPeriod,
        events: [CareEvent],
        milestones: [MilestoneEntry],
        foodItems: [SolidFoodEventItem] = []
    ) -> YearInReview? {
        guard profile != .adult else { return nil }
        let types = Set(supportedEventTypes(for: profile))
        let events = events.filter {
            $0.profileID == profileID && period.contains($0.startDate) &&
            ($0.timerStateRawValue == nil || $0.endDate != nil) &&
            types.contains($0.typeRawValue)
        }
        let milestones = milestones.filter { $0.profileID == profileID && period.contains($0.date) }
        guard !events.isEmpty || !milestones.isEmpty else { return nil }

        let calendar = period.calendar
        let days = Set(events.map { calendar.startOfDay(for: $0.startDate) })
            .union(milestones.map { calendar.startOfDay(for: $0.date) })
        var daysByMonth = Array(repeating: 0, count: 12)
        for day in days { daysByMonth[calendar.component(.month, from: day) - 1] += 1 }

        let grouped = Dictionary(grouping: events, by: \.type)
        var stories: [YearInReview.Story] = []
        var highlights: [YearInReview.Metric] = []
        if profile == .child {
            let sleep = grouped[.sleep, default: []]
            let naps = sleep.filter { $0.sleepKind == .nap }
            let napCount = naps.count
            let nightSleep = sleep.filter { $0.sleepKind == .nightSleep }
            let wakings = sleep.filter(\.isNightWaking)
            let longest = nightSleep.compactMap { duration(of: $0, in: period) }.max() ?? 0
            if !sleep.isEmpty {
                let total = sleep.filter(\.isSleepBlock).compactMap { duration(of: $0, in: period) }.reduce(0, +)
                let totals = metrics([(napCount, "Naps"), (nightSleep.count, "Night sleep logs"), (wakings.count, "Night wakings")])
                let firstLongNight = nightSleep.filter { (duration(of: $0, in: period) ?? 0) >= 5 * 3_600 }
                    .map(\.startDate).min()
                if longest >= 60 {
                    stories.append(.init(
                        id: .sleep, hero: .init(DurationFormatting.string(seconds: longest), "Longest logged night sleep"),
                        detail: firstLongNight.map { "The first night sleep log of 5 hours or more this year was \(period.label(for: $0))." },
                        metrics: totals
                    ))
                } else if total >= 60 {
                    stories.append(.init(id: .sleep, hero: .init(DurationFormatting.string(seconds: total), "Time in sleep logs"), metrics: totals))
                } else {
                    stories.append(.init(id: .sleep, hero: .init(sleep.count, "Sleep logs"), metrics: totals))
                }
            }
            if napCount > 0 {
                let longestNap = naps.compactMap { duration(of: $0, in: period) }.max() ?? 0
                stories.append(.init(
                    id: .naps, hero: .init(napCount, napCount == 1 ? "Nap logged" : "Naps logged"),
                    metrics: longestNap >= 60 ? [.init(DurationFormatting.string(seconds: longestNap), "Longest logged nap")] : []
                ))
            }
            let nights = Dictionary(grouping: wakings) { event in
                let day = calendar.startOfDay(for: event.startDate)
                return calendar.component(.hour, from: event.startDate) < 12
                    ? calendar.date(byAdding: .day, value: -1, to: day) ?? day
                    : day
            }
            if let busiest = busiestDay(nights.filter { $0.key >= period.start }.mapValues(\.count)),
               busiest.value >= 3 {
                stories.append(.init(
                    id: .night, hero: .init(busiest.value, "Wake-ups logged in one night"),
                    detail: "On the night of \(period.label(for: busiest.key))."
                ))
            }

            let feeds = grouped[.feed, default: []]
            let meals = feeds.filter { $0.feedKind == .solid }
            let bottles = feeds.filter { $0.feedKind == .bottle }.count
            let otherFeeds = feeds.count - meals.count - bottles
            let nursing = grouped[.nursing, default: []]
            let pumps = grouped[.pumping, default: []].count
            if !meals.isEmpty {
                let ranking = rankNames(namesByMeal(meals, foodItems: foodItems, profileID: profileID))
                let variety = ranking.count
                stories.append(.init(
                    id: .meals,
                    hero: variety > 0
                        ? .init(variety, variety == 1 ? "Different food logged" : "Different foods logged")
                        : .init(meals.count, meals.count == 1 ? "Solid meal logged" : "Solid meals logged"),
                    metrics: variety > 0 ? [.init(meals.count, "Solid meals")] : []
                ))
                if let encore = ranking.first, encore.count > 1 {
                    stories.append(.init(
                        id: .foodEncore, hero: .init(encore.count, "Meals with \(encore.name)"),
                        detail: ranking.dropFirst().first?.count == encore.count
                            ? "Tied for most-logged food this year."
                            : "The most-logged food this year."
                    ))
                }
            }
            let milkMetrics = metrics([(bottles, "Bottles"), (nursing.count, "Nursing sessions"),
                                       (pumps, "Pump sessions"), (otherFeeds, "Other feed logs")])
            if let leading = milkMetrics.first {
                let nursingSeconds = nursing.reduce(0.0) { seconds, event in
                    let timedDuration = duration(of: event, in: period)
                    let sideSeconds = event.totalNursingDurationSeconds
                    guard sideSeconds.isFinite, sideSeconds > 0 else { return seconds + (timedDuration ?? 0) }
                    guard let elapsed = event.duration, elapsed > 0 else { return seconds + sideSeconds }
                    return seconds + sideSeconds * (timedDuration ?? 0) / elapsed
                }
                var supporting = Array(milkMetrics.dropFirst())
                if nursingSeconds.isFinite, nursingSeconds >= 60, nursingSeconds < Double(Int.max) {
                    supporting.append(.init(DurationFormatting.string(seconds: nursingSeconds), "Time nursing"))
                }
                stories.append(.init(id: .milk, hero: leading, metrics: supporting))
            }

            let diaperEvents = grouped[.diaper, default: []]
            let pottyCount = grouped[.potty, default: []].count
            if let busiest = busiestDay(dayCounts(diaperEvents, calendar: calendar)) {
                stories.append(.init(
                    id: .diapers,
                    hero: .init(diaperEvents.count, "Diaper changes"),
                    detail: busiest.value > 1 ? "Busiest change day: \(period.label(for: busiest.key)), with \(busiest.value.formatted()) changes." : nil,
                    metrics: metrics([(pottyCount, "Potty logs")])
                ))
            } else if pottyCount > 0 {
                stories.append(.init(id: .diapers, hero: .init(pottyCount, "Potty logs")))
            }

            let messyChanges = diaperEvents.filter { $0.diaperKind?.hasPoo == true }
            if let busiest = busiestDay(dayCounts(messyChanges, calendar: calendar)), busiest.value >= 2 {
                stories.append(.init(
                    id: .diaperPeak, hero: .init(busiest.value, "Dirty or mixed diapers in one day"),
                    detail: "The record was set on \(period.label(for: busiest.key)).",
                    metrics: [.init(messyChanges.count, "Dirty or mixed diapers logged")]
                ))
            }

            let activities = grouped[.activity, default: []]
            let activityTypes = Dictionary(grouping: activities, by: \.activityType)
            let readings = activityTypes[.storyTime, default: []]
            let tummyTime = activityTypes[.tummyTime, default: []]
            let play = activityTypes[.indoorPlay, default: []].count + activityTypes[.outdoorPlay, default: []].count
            let baths = activityTypes[.bath, default: []].count
            let otherActivity = activities.count - readings.count - tummyTime.count - play - baths
            if play > 0 || otherActivity > 0 {
                let indoor = activityTypes[.indoorPlay, default: []].count
                let outdoor = activityTypes[.outdoorPlay, default: []].count
                stories.append(.init(
                    id: .play, hero: play > 0 ? .init(play, "Play sessions") : .init(otherActivity, "Activity logs"),
                    metrics: metrics([(indoor, "Indoors"), (outdoor, "Outdoors")])
                ))
            }
            if !readings.isEmpty {
                let topBook = rankNames(readings.compactMap(\.bookTitle)).first
                stories.append(.init(
                    id: .books, hero: .init(readings.count, readings.count == 1 ? "Story time logged" : "Story times logged"),
                    detail: topBook.flatMap { book in
                        book.count > 1 ? "Most logged book: \(book.name), read \(book.count.formatted()) times." : nil
                    }
                ))
            }
            if !tummyTime.isEmpty {
                let seconds = tummyTime.compactMap { duration(of: $0, in: period) }.reduce(0, +)
                stories.append(.init(
                    id: .tummyTime, hero: .init(tummyTime.count, "Tummy time sessions"),
                    metrics: seconds >= 60 ? [.init(DurationFormatting.string(seconds: seconds), "Logged on the mat")] : []
                ))
            }
            if baths > 0 {
                stories.append(.init(id: .baths, hero: .init(baths, baths == 1 ? "Bath logged" : "Baths logged")))
            }
            highlights = metrics([(napCount, "Naps"), (meals.count, "Solid meals"), (diaperEvents.count, "Diaper changes"),
                                  (nursing.count, "Nursing sessions"), (bottles, "Bottles"), (readings.count, "Story times"),
                                  (play, "Play sessions"), (pottyCount, "Potty logs"), (pumps, "Pump sessions"),
                                  (tummyTime.count, "Tummy time sessions"), (baths, "Baths"),
                                  (nightSleep.count, "Night sleep logs"), (wakings.count, "Night wakings"),
                                  (sleep.count - napCount - nightSleep.count - wakings.count, "Other sleep logs"),
                                  (otherActivity, "Other activities"), (otherFeeds, "Other feed logs")])
        } else {
            let walks = grouped[.walk, default: []]
            let treats = grouped[.treat, default: []]
            let training = grouped[.training, default: []]
            let rest = grouped[.rest, default: []]
            let grooming = grouped[.grooming, default: []]
            let daily = metrics([(grouped[.food, default: []].count, "Meals logged"),
                                 (grouped[.potty, default: []].count, "Potty trips")])
            let playbook = metrics([(walks.count, "Walks"), (treats.count, "Treat logs"),
                                    (training.count, "Training sessions"), (rest.count, "Rest logs"),
                                    (grooming.count, "Grooming sessions")])
            if !walks.isEmpty {
                let longest = walks.compactMap { duration(of: $0, in: period) }.max() ?? 0
                let distances = walks.compactMap { event -> (Double, DogDistanceUnit)? in
                    let details = event.dogDetails
                    guard let value = details.distance, value.isFinite, value > 0 else { return nil }
                    return (value, details.distanceUnit ?? .miles)
                }
                let unit: DogDistanceUnit = distances.allSatisfy { $0.1 == .kilometers } ? .kilometers : .miles
                let distance = distances.reduce(0.0) { sum, entry in
                    sum + (entry.1 == unit ? entry.0 : entry.0 / 1.609344)
                }
                var supporting: [YearInReview.Metric] = []
                if distance.isFinite, distance > 0 {
                    supporting.append(.init("\(distance.formatted(.number.precision(.fractionLength(0...2)))) \(unit.rawValue)", "Distance logged"))
                }
                if longest >= 60 {
                    supporting.append(.init(DurationFormatting.string(seconds: longest), "Longest timed walk"))
                }
                let busiest = busiestDay(dayCounts(walks, calendar: calendar))
                stories.append(.init(
                    id: .walks, hero: .init(walks.count, "Walks logged"),
                    detail: busiest.flatMap { $0.value > 1 ? "\(period.label(for: $0.key)) took the lead with \($0.value.formatted()) walks." : nil },
                    metrics: supporting
                ))
            }
            if !treats.isEmpty {
                let repeatTreat = rankNames(treats.compactMap { $0.dogDetails.treatName }).first
                stories.append(.init(
                    id: .treats, hero: .init(treats.count, "Treat logs"),
                    detail: repeatTreat.flatMap {
                        $0.count > 1 ? "Most logged treat: \($0.name), in \($0.count.formatted()) entries." : nil
                    }
                ))
            }
            if !training.isEmpty {
                let repeatSkill = rankNames(training.compactMap { $0.dogDetails.trainingSkill }).first
                stories.append(.init(
                    id: .training, hero: .init(training.count, "Training sessions"),
                    detail: repeatSkill.flatMap {
                        $0.count > 1 ? "Most practiced skill: \($0.name), in \($0.count.formatted()) sessions." : nil
                    }
                ))
            }
            if !rest.isEmpty {
                let longestRest = rest.compactMap { duration(of: $0, in: period) }.max() ?? 0
                stories.append(.init(
                    id: .rest, hero: .init(rest.count, "Rest logs"),
                    metrics: longestRest >= 60 ? [.init(DurationFormatting.string(seconds: longestRest), "Longest timed rest")] : []
                ))
            }
            if !grooming.isEmpty {
                stories.append(.init(id: .grooming, hero: .init(grooming.count, "Grooming sessions")))
            }
            if let leading = daily.first {
                stories.append(.init(id: .dogDays, hero: leading, metrics: Array(daily.dropFirst())))
            }
            highlights = playbook + daily
        }

        if !milestones.isEmpty {
            let picks = milestones.sorted {
                if $0.isFavorite != $1.isFavorite { return $0.isFavorite }
                if $0.date != $1.date { return $0.date < $1.date }
                return $0.title < $1.title
            }
            let titles = picks.prefix(3).map {
                YearInReview.Metric($0.title, $0.approximateDate ? "Around \(period.label(for: $0.date))" : period.label(for: $0.date))
            }
            stories.append(.init(id: .milestones, hero: .init(milestones.count, "Milestones saved"), metrics: titles))
            highlights.insert(.init(milestones.count, "Milestones"), at: 0)
        }
        return YearInReview(period: period, loggedDays: days.count, daysByMonth: daysByMonth,
                            stories: stories, highlights: Array(highlights.prefix(6)))
    }

    private static func namesByMeal(
        _ meals: [CareEvent], foodItems: [SolidFoodEventItem], profileID: UUID
    ) -> [String] {
        let mealIDs = Set(meals.map(\.id))
        let itemsByEvent = Dictionary(grouping: foodItems.filter {
            $0.profileID == profileID && mealIDs.contains($0.eventID)
        }, by: \.eventID)
        return meals.sorted { $0.startDate < $1.startDate }.flatMap { meal in
            let saved = SolidFoodSelection.deduplicatedNames(
                itemsByEvent[meal.id, default: []].map(\.foodNameSnapshot)
            )
            if !saved.isEmpty { return saved }
            let details = SolidFoodSelection.deduplicatedNames(meal.solidFoodDetails.map(\.foodName))
            return details.isEmpty ? SolidFoodSelection.names(from: meal.foodDescription) : details
        }
    }

    private static func rankNames(_ values: [String]) -> [(name: String, count: Int)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for value in values {
            let name = SolidFoodSelection.cleanedName(value)
            let key = SolidFoodSelection.normalizedName(name)
            guard !key.isEmpty else { continue }
            counts[key, default: (name, 0)].count += 1
        }
        return counts.sorted {
            $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
        }.map(\.value)
    }

    private static func dayCounts(_ events: [CareEvent], calendar: Calendar) -> [Date: Int] {
        Dictionary(grouping: events, by: { calendar.startOfDay(for: $0.startDate) }).mapValues(\.count)
    }

    private static func metrics(_ values: [(Int, String)]) -> [YearInReview.Metric] {
        values.filter { $0.0 > 0 }.map { .init($0.0, $0.1) }
    }

    private static func busiestDay(_ counts: [Date: Int]) -> (key: Date, value: Int)? {
        counts.max { left, right in
            left.value == right.value ? left.key > right.key : left.value < right.value
        }
    }

    private static func duration(of event: CareEvent, in period: YearInReviewPeriod) -> TimeInterval? {
        guard let end = event.endDate, end > event.startDate else { return nil }
        return min(end, period.cutoff).timeIntervalSince(event.startDate)
    }
}

@ModelActor
actor YearInReviewReader {
    func load(
        profileID: UUID, profile: CareProfileType, period: YearInReviewPeriod
    ) throws -> YearInReview? {
        let events = try modelContext.fetch(YearInReviewService.eventDescriptor(profileID: profileID, profile: profile, period: period))
        let milestones = try modelContext.fetch(YearInReviewService.milestoneDescriptor(profileID: profileID, period: period))

        var foodItems: [SolidFoodEventItem] = []
        let mealIDs = events.filter { $0.type == .feed && $0.feedKind == .solid }.map(\.id)
        // Use small ID batches to keep the store query bounded and include backdated meals.
        for start in stride(from: 0, to: mealIDs.count, by: 200) {
            try Task.checkCancellation()
            let ids = Array(mealIDs[start..<min(start + 200, mealIDs.count)])
            foodItems += try modelContext.fetch(FetchDescriptor(predicate: #Predicate<SolidFoodEventItem> {
                $0.profileID == profileID && ids.contains($0.eventID)
            }))
        }
        try Task.checkCancellation()
        return YearInReviewService.makeReview(profileID: profileID, profile: profile, period: period,
                                              events: events, milestones: milestones, foodItems: foodItems)
    }
}
