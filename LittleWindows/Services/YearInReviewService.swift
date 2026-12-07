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

    static var seasonalCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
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

        init(_ value: String, _ label: String) {
            self.value = value
            self.label = label
        }

        init(_ count: Int, _ label: String) {
            self.init(count.formatted(), label)
        }
    }

    struct Story: Identifiable, Sendable {
        enum Kind: String, Sendable {
            case sleep, night, meals, diapers, play, walks, dogDays, milestones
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
            let naps = sleep.filter { $0.sleepKind == .nap }.count
            let nightSleep = sleep.filter { $0.sleepKind == .nightSleep }
            let wakings = sleep.filter(\.isNightWaking)
            let longest = nightSleep.compactMap { duration(of: $0, in: period) }.max() ?? 0
            if !sleep.isEmpty {
                let total = sleep.filter(\.isSleepBlock).compactMap { duration(of: $0, in: period) }.reduce(0, +)
                let totals = metrics([(naps, "Naps"), (nightSleep.count, "Night sleep logs"), (wakings.count, "Night wakings")])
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
                    detail: "On the night of \(period.label(for: busiest.key)). Some nights take the scenic route."
                ))
            }

            let feeds = grouped[.feed, default: []]
            let meals = feeds.filter { $0.feedKind == .solid }
            let bottles = feeds.filter { $0.feedKind == .bottle }.count
            let otherFeeds = feeds.count - meals.count - bottles
            let nursing = grouped[.nursing, default: []]
            let pumps = grouped[.pumping, default: []].count
            let milkAndMeals = metrics([(meals.count, "Solid meals"), (bottles, "Bottles"),
                                       (nursing.count, "Nursing sessions"), (pumps, "Pump sessions"),
                                       (otherFeeds, "Other feed logs")])
            if let leading = milkAndMeals.first {
                let mealIDs = Set(meals.map(\.id))
                let itemsByEvent = Dictionary(grouping: foodItems.filter {
                    $0.profileID == profileID && mealIDs.contains($0.eventID)
                }, by: \.eventID)
                var foodCounts: [String: (name: String, count: Int)] = [:]
                for meal in meals.sorted(by: { $0.startDate < $1.startDate }) {
                    let savedNames = itemsByEvent[meal.id, default: []].map(\.foodNameSnapshot)
                    let names = SolidFoodSelection.deduplicatedNames(savedNames.isEmpty
                        ? meal.solidFoodDetails.map(\.foodName) : savedNames)
                    let foods = names.isEmpty ? SolidFoodSelection.names(from: meal.foodDescription) : names
                    for food in foods {
                        let key = SolidFoodSelection.normalizedName(food)
                        foodCounts[key, default: (food, 0)].count += 1
                    }
                }
                let mostLogged = foodCounts.sorted {
                    $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
                }.first?.value
                let hasNamedFoods = !foodCounts.isEmpty
                let nursingSeconds = nursing.reduce(0.0) { seconds, event in
                    let timedDuration = duration(of: event, in: period)
                    let sideSeconds = event.totalNursingDurationSeconds
                    guard sideSeconds.isFinite, sideSeconds > 0 else { return seconds + (timedDuration ?? 0) }
                    guard let elapsed = event.duration, elapsed > 0 else { return seconds + sideSeconds }
                    return seconds + sideSeconds * (timedDuration ?? 0) / elapsed
                }
                var supporting = hasNamedFoods ? milkAndMeals : Array(milkAndMeals.dropFirst())
                if nursingSeconds.isFinite, nursingSeconds >= 60, nursingSeconds < Double(Int.max) {
                    supporting.append(.init(DurationFormatting.string(seconds: nursingSeconds), "Time nursing"))
                }
                stories.append(.init(
                    id: .meals,
                    hero: hasNamedFoods ? .init(foodCounts.count, foodCounts.count == 1 ? "Different food logged" : "Different foods logged") : leading,
                    detail: mostLogged.flatMap {
                        $0.count > 1 ? "Most logged food: \($0.name), in \($0.count.formatted()) meals." : nil
                    },
                    metrics: Array(supporting.prefix(5))
                ))
            }

            let diaperEvents = grouped[.diaper, default: []]
            let pottyCount = grouped[.potty, default: []].count
            if let busiest = busiestDay(Dictionary(grouping: diaperEvents, by: {
                calendar.startOfDay(for: $0.startDate)
            }).mapValues(\.count)) {
                stories.append(.init(
                    id: .diapers,
                    hero: .init(diaperEvents.count, "Diaper changes"),
                    detail: busiest.value > 1 ? "Busiest change day: \(period.label(for: busiest.key)), with \(busiest.value.formatted()) changes." : nil,
                    metrics: metrics([(pottyCount, "Potty logs")])
                ))
            } else if pottyCount > 0 {
                stories.append(.init(id: .diapers, hero: .init(pottyCount, "Potty logs")))
            }

            let activities = grouped[.activity, default: []]
            let activityTypes = Dictionary(grouping: activities, by: \.activityType)
            let readings = activityTypes[.storyTime, default: []]
            let tummyTime = activityTypes[.tummyTime, default: []]
            let play = activityTypes[.indoorPlay, default: []].count + activityTypes[.outdoorPlay, default: []].count
            let baths = activityTypes[.bath, default: []].count
            if !activities.isEmpty {
                let books = Dictionary(grouping: readings.compactMap(\.bookTitle)
                    .map(SolidFoodSelection.cleanedName).filter { !$0.isEmpty },
                    by: SolidFoodSelection.normalizedName)
                let mostRead = books.sorted {
                    $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
                }.first
                stories.append(.init(
                    id: .play, hero: .init(activities.count, "Activity logs"),
                    detail: mostRead.flatMap { $0.value.count > 1 ? $0.value.sorted().first.map { "Most logged book: \($0)." } : nil },
                    metrics: metrics([(readings.count, "Story times"), (tummyTime.count, "Tummy time sessions"),
                                      (play, "Play sessions"), (baths, "Baths")])
                ))
            }
            highlights = metrics([(naps, "Naps"), (meals.count, "Solid meals"), (diaperEvents.count, "Diaper changes"),
                                  (nursing.count, "Nursing sessions"), (bottles, "Bottles"), (readings.count, "Story times"),
                                  (play, "Play sessions"), (pottyCount, "Potty logs"), (pumps, "Pump sessions"),
                                  (sleep.count, "Sleep logs"), (activities.count, "Activities"), (otherFeeds, "Other feed logs")])
            if naps > 0 { highlights.removeAll { $0.label == "Sleep logs" } }
            if play > 0 || !readings.isEmpty { highlights.removeAll { $0.label == "Activities" } }
        } else {
            let walks = grouped[.walk, default: []]
            let playbook = metrics([(grouped[.treat, default: []].count, "Treat logs"),
                                    (grouped[.training, default: []].count, "Training sessions"),
                                    (grouped[.food, default: []].count, "Meals logged"),
                                    (grouped[.rest, default: []].count, "Rest logs"),
                                    (grouped[.grooming, default: []].count, "Grooming sessions"),
                                    (grouped[.potty, default: []].count, "Potty trips")])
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
                let busiest = busiestDay(Dictionary(grouping: walks, by: { calendar.startOfDay(for: $0.startDate) }).mapValues(\.count))
                stories.append(.init(
                    id: .walks, hero: .init(walks.count, "Walks logged"),
                    detail: busiest.flatMap { $0.value > 1 ? "\(period.label(for: $0.key)) took the lead with \($0.value.formatted()) walks." : nil },
                    metrics: supporting
                ))
            }
            if let leading = playbook.first {
                stories.append(.init(id: .dogDays, hero: leading, metrics: Array(playbook.dropFirst().prefix(4))))
            }
            highlights = metrics([(walks.count, "Walks")]) + playbook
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
