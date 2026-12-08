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
        enum Kind: String, CaseIterable, Sendable {
            case sleep, naps, night, meals, foodEncore, milk, diapers, diaperPeak
            case play, books, tummyTime, baths, walks, treats, training, rest, grooming, dogDays, milestones
            case busiestDay, busiestMonth, weekday, primeTime, streak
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

struct YearInReviewSayings {
    private let stories: [YearInReview.Story.Kind: String]
    let finale: String

    init() {
        stories = Dictionary(uniqueKeysWithValues: YearInReview.Story.Kind.allCases.map { kind in
            (kind, Self.pick(from: kind.sayings))
        })
        finale = Self.pick(from: [
            "Roll credits. Cue the next snack.",
            "The blooper reel is just things dropped on the floor.",
            "See you in the sequel. Bring snacks.",
            "And that’s a wrap. Or possibly a swaddle.",
            "A year of tiny things. An unreasonable amount of laundry.",
            "Please stay seated until the snack cart comes to a stop.",
            "The end. The tiny boss has another request.",
            "Same time next year? We’ll pencil it in around nap time."
        ])
    }

    subscript(kind: YearInReview.Story.Kind) -> String {
        stories[kind] ?? ""
    }

    private static func pick(from sayings: [String]) -> String {
        sayings.randomElement() ?? ""
    }
}

extension YearInReview.Story.Kind {
    var sayings: [String] {
        switch self {
        case .busiestDay:
            [
                "The calendar needed a sit-down after this one.",
                "Some days are a whole season’s worth of plot.",
                "This day came with an intermission. In theory.",
                "The clock had a very full schedule.",
                "It had the energy of three days in a trench coat.",
                "If this day had end credits, they’d still be rolling."
            ]
        case .busiestMonth:
            [
                "This month thought it was the main character.",
                "The calendar gave this one a double-page spread.",
                "A whole month that really leaned into the plot.",
                "This chapter called for extra bookmarks.",
                "The other months had some catching up to do.",
                "A lot happened between those two page flips."
            ]
        case .weekday:
            [
                "One weekday clearly understood the assignment.",
                "The calendar’s most reliable guest star.",
                "That recurring appointment called life.",
                "Apparently the calendar has a favorite.",
                "This day has excellent series regular energy.",
                "This one kept showing up for another episode."
            ]
        case .primeTime:
            [
                "A hit show in a very specific time slot.",
                "The clock would like a producer credit.",
                "The ratings were especially strong in this slot.",
                "This time slot came with a full lineup.",
                "The schedule had a surprisingly consistent plot.",
                "You could practically set your clock by it."
            ]
        case .streak:
            [
                "That’s a lot of consecutive days with their own plot.",
                "A limited series that kept getting renewed.",
                "The calendar really got into a groove.",
                "Previously, on yesterday…",
                "One episode led to another.",
                "The days showed up in matching outfits."
            ]
        case .sleep:
            [
                "A rare win for Team Pillow.",
                "The bed finally won arbitration.",
                "Tonight’s special: a generous helping of Zs.",
                "The moon gave this one a standing ovation.",
                "Somewhere, a white noise machine is taking a bow.",
                "The blanket had one job. Nailed it."
            ]
        case .naps:
            [
                "Tiny human. Big nap energy.",
                "An impressive résumé for someone who sleeps on the job.",
                "Out of office. Back after snacks.",
                "The eyelids filed for a short recess.",
                "Naps are just intermissions with better blankets.",
                "Rest assured, there was a lot to do afterward."
            ]
        case .night:
            [
                "The night crew would like a word with scheduling.",
                "The tiny boss called another all-hands.",
                "Everyone agreed it was too early to call it morning.",
                "The moon saw everything and is saying nothing.",
                "Some nights come with bonus episodes.",
                "The snooze button would like to file a complaint."
            ]
        case .meals:
            [
                "The high chair has a tasting menu now.",
                "Chef’s compliments to the floor.",
                "The bib attended every course in an official capacity.",
                "Reservations for one. Cleanup for two.",
                "A tiny fork in the road, probably on the floor.",
                "The critic was small. The opinions were not."
            ]
        case .foodEncore:
            [
                "The high chair asked for an encore.",
                "A classic deserves a second helping.",
                "It went platinum on the snack charts.",
                "Apparently the chef can just play the hits.",
                "Somebody put this track on repeat.",
                "The tiniest superfan kept coming back for more."
            ]
        case .milk:
            [
                "The tiny café kept very irregular hours.",
                "A house special with a very loyal clientele.",
                "The milk bar gave its only customer a loyalty card.",
                "The regular was back. The regular is always back.",
                "The menu was short, but demand was strong.",
                "You could say business was dairy good."
            ]
        case .diapers:
            [
                "Quick changes. Zero costume rehearsals.",
                "The pit crew really earned its stripes.",
                "And the award for fastest costume change goes to…",
                "Somebody give the wipes a producer credit.",
                "A clean slate, several times over.",
                "There were many changes behind the scenes."
            ]
        case .diaperPeak:
            [
                "An excellent day to buy wipes in bulk.",
                "The wipes put in a formal request for backup.",
                "A banner day for the changing table.",
                "A day that will live in diaper history.",
                "The trash can would prefer to keep this private.",
                "The changing table saw action. The hamper pleads the fifth."
            ]
        case .play:
            [
                "The toys would like to thank the floor.",
                "Playtime is serious business. The giggles disagree.",
                "The toy box had excellent turnout.",
                "The floor was the stage and the toys were the cast.",
                "A full schedule of very important goofing around.",
                "The toys were put away. Briefly."
            ]
        case .books:
            [
                "Same plot twist. Still a banger.",
                "The tiny book club had strong feelings about sequels.",
                "Encore! Except make it the exact same book.",
                "The librarian recommends whatever you just finished.",
                "One more story is a surprisingly elastic unit of time.",
                "The pages turned. The audience demanded a reread."
            ]
        case .tummyTime:
            [
                "The floor was the gym. The floor was also the audience.",
                "Good things come to those who wiggle.",
                "The tiniest gym member brought their own sound effects.",
                "Workout plan: lift head, look around, repeat.",
                "The mat offered excellent ground support.",
                "A whole fitness routine with a very low center of gravity."
            ]
        case .baths:
            [
                "The bathwater took a field trip.",
                "The rubber duck describes it as lively.",
                "The towel was ready. The floor was not.",
                "No lifeguard on duty. Several ducks were consulted.",
                "The tub got a standing splash.",
                "The water was supposed to stay in the tub. Cute idea."
            ]
        case .walks:
            [
                "Every lamppost had breaking news.",
                "The route was scenic. The commentary was mostly sniffing.",
                "There’s no such thing as a shortcut past a good bush.",
                "The leash was technically a shared decision.",
                "Took the scenic route, one sniff at a time.",
                "Local sidewalk gets rave reviews from four paws."
            ]
        case .treats:
            [
                "The crunch got a standing ovation.",
                "The snack cupboard has a devoted fan club.",
                "One for the road. The road is the kitchen.",
                "The bag rustled and attendance was immediate.",
                "Pawsitive feedback from a highly motivated customer.",
                "Every crumb was investigated thoroughly."
            ]
        case .training:
            [
                "Diploma pending. Snacks accepted.",
                "The student would like to discuss the grading treats.",
                "Practice makes pawsome.",
                "The homework was edible. Participation soared.",
                "Obedience school valedictorian in snack studies.",
                "The instructor said sit. The audience said awww."
            ]
        case .rest:
            [
                "It’s a full-time job holding down a couch.",
                "The couch passed every softness inspection.",
                "Paw-fessional lounging. References available.",
                "Please direct all calls to the other end of the couch.",
                "A very demanding day of doing very little.",
                "The nap department reports excellent morale."
            ]
        case .grooming:
            [
                "No paparazzi, please.",
                "The floof has entered its red-carpet era.",
                "Bedhead, but make it fashion.",
                "Someone book this coat a runway.",
                "The brush would like a credit in the before-and-after.",
                "Looking fur-bulous is a full-time job."
            ]
        case .dogDays:
            [
                "An excellent year for sniffing the same patch of grass.",
                "Management was available for belly rubs.",
                "Four paws. One very busy social calendar.",
                "Same yard, different gossip.",
                "The daily schedule was approved with a tail wag.",
                "Routine is important. So is inspecting the kitchen floor."
            ]
        case .milestones:
            [
                "Big enough for a victory lap around the living room.",
                "Somewhere, an imaginary brass band is warming up.",
                "Tiny moments with a ridiculously big fan club.",
                "The scrapbook called. It wants an extra page.",
                "A standing ovation from whoever happened to be in the room.",
                "One small moment. Several very proud people."
            ]
        }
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
        let entryDates = events.map(\.startDate) + milestones.map(\.date)
        let entriesByDay = Dictionary(grouping: entryDates) { calendar.startOfDay(for: $0) }.mapValues(\.count)
        let days = entriesByDay.keys.sorted()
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
                    detail: busiest.value > 1 && diaperEvents.count != entryDates.count ? "Busiest change day: \(period.label(for: busiest.key)), with \(busiest.value.formatted()) changes." : nil,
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
                    detail: busiest.flatMap { $0.value > 1 && walks.count != entryDates.count ? "\(period.label(for: $0.key)) took the lead with \($0.value.formatted()) walks." : nil },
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

        stories.append(contentsOf: calendarStories(
            entriesByDay: entriesByDay, days: days, daysByMonth: daysByMonth,
            events: events, period: period
        ))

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

    private static func calendarStories(
        entriesByDay: [Date: Int], days: [Date], daysByMonth: [Int],
        events: [CareEvent], period: YearInReviewPeriod
    ) -> [YearInReview.Story] {
        let calendar = period.calendar
        var stories: [YearInReview.Story] = []
        if let busiest = busiestDay(entriesByDay), busiest.value > 1 {
            stories.append(.init(
                id: .busiestDay,
                hero: .init(busiest.value, "Entries on your busiest day"),
                detail: period.label(for: busiest.key)
            ))
        }

        let activeMonths = daysByMonth.filter { $0 > 0 }.count
        if activeMonths > 1, let mostDays = daysByMonth.max(),
           let month = daysByMonth.firstIndex(of: mostDays) {
            stories.append(.init(
                id: .busiestMonth,
                hero: .init(mostDays, "Days with entries in \(calendar.monthSymbols[month])"),
                detail: daysByMonth.filter { $0 == mostDays }.count > 1 ? "Tied for the most this year." : nil,
                metrics: [.init(activeMonths, "Months with entries")]
            ))
        }

        if days.count >= 4 {
            var weekdays = Array(repeating: 0, count: 7)
            for day in days { weekdays[calendar.component(.weekday, from: day) - 1] += 1 }
            if let mostDays = weekdays.max(), mostDays > 1, let weekday = weekdays.firstIndex(of: mostDays) {
                stories.append(.init(
                    id: .weekday,
                    hero: .init(mostDays, "Days logged on \(calendar.weekdaySymbols[weekday])"),
                    detail: weekdays.filter { $0 == mostDays }.count > 1 ? "Tied for the most this year." : nil
                ))
            }
        }

        // Milestones may have an approximate date, so use timed care logs
        // for time-of-day patterns.
        if events.count >= 4 {
            var timeSlots = Array(repeating: 0, count: 4)
            for event in events { timeSlots[calendar.component(.hour, from: event.startDate) / 6] += 1 }
            if let busiest = timeSlots.max(), busiest > 1, let slot = timeSlots.firstIndex(of: busiest) {
                let ranges = ["Midnight to 6 a.m.", "6 a.m. to noon", "Noon to 6 p.m.", "6 p.m. to midnight"]
                stories.append(.init(
                    id: .primeTime,
                    hero: .init(busiest, "Logs in your busiest time slot"),
                    detail: ranges[slot]
                ))
            }
        }

        if let streak = longestStreak(in: days, calendar: calendar) {
            stories.append(.init(
                id: .streak,
                hero: .init(streak.count, "Consecutive days with entries"),
                detail: "\(period.label(for: streak.start))–\(period.label(for: streak.end))"
            ))
        }
        return stories
    }

    private static func longestStreak(in days: [Date], calendar: Calendar) -> (start: Date, end: Date, count: Int)? {
        guard let first = days.first else { return nil }
        var best = (start: first, end: first, count: 1)
        var start = first
        var count = 1
        for (previous, next) in zip(days, days.dropFirst()) {
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(next, inSameDayAs: tomorrow) {
                count += 1
                if count > best.count { best = (start, next, count) }
            } else {
                start = next
                count = 1
            }
        }
        return best.count > 1 ? best : nil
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
