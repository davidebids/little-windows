import CoreTransferable
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct YearInReviewEntry: View {
    @Query private var events: [CareEvent]
    @Query private var milestones: [MilestoneEntry]
    @State private var showingReview = false

    let profile: CareProfile
    let period: YearInReviewPeriod

    init(profile: CareProfile, period: YearInReviewPeriod) {
        self.profile = profile
        self.period = period
        var eventDescriptor = YearInReviewService.eventDescriptor(
            profileID: profile.id, profile: profile.profileType, period: period
        )
        eventDescriptor.fetchLimit = 1
        _events = Query(eventDescriptor)
        var milestoneDescriptor = YearInReviewService.milestoneDescriptor(profileID: profile.id, period: period)
        milestoneDescriptor.fetchLimit = 1
        _milestones = Query(milestoneDescriptor)
    }

    var body: some View {
        if !events.isEmpty || !milestones.isEmpty {
            Button {
                showingReview = true
            } label: {
                HStack(spacing: 14) {
                    ReviewWindow(icon: "sparkle", palette: .plum)
                        .frame(width: 50, height: 56)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(period.year.formatted(.number.grouping(.never)))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(ReviewPalette.plum.accent)
                        Text("Little Things, Big Year")
                            .font(.headline)
                        Text("See \(profile.name)’s highlights")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.white)
                .padding(14)
                .background(alignment: .trailing) {
                    ReviewBackdrop(palette: .plum)
                }
                .clipShape(.rect(cornerRadius: 20))
                .contentShape(.rect(cornerRadius: 20))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("yearInReviewEntry")
            .fullScreenCover(isPresented: $showingReview) {
                YearInReviewPresentation(profileID: profile.id, profile: profile.profileType, profileName: profile.name)
            }
        }
    }
}

private struct YearInReviewPresentation: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var result: Result<YearInReview?, Error>?
    @State private var loadAttempt = 0

    let profileID: UUID
    let profile: CareProfileType
    let profileName: String

    var body: some View {
        Group {
            switch result {
            case .success(.some(let review)):
                YearInReviewStories(review: review, profileName: profileName)
            case .success(.none):
                status {
                    ContentUnavailableView(
                        "No highlights available",
                        systemImage: "sparkles",
                        description: Text("Year in review uses care logs and milestones from the recap year.")
                    )
                }
            case .failure:
                status {
                    ContentUnavailableView {
                        Label("Couldn’t load your year", systemImage: "sparkles")
                    } actions: {
                        Button("Try again") {
                            result = nil
                            loadAttempt += 1
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            case nil:
                status {
                    ProgressView("Gathering your highlights")
                        .tint(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task(id: loadAttempt) {
            guard let period = YearInReviewPeriod.activeForPresentation() else {
                result = .success(nil)
                return
            }
            let container = modelContext.container
            let worker = Task.detached(priority: .userInitiated) {
                let reader = YearInReviewReader(modelContainer: container)
                return try await reader.load(profileID: profileID, profile: profile, period: period)
            }
            do {
                let review = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                if !Task.isCancelled { result = .success(review) }
            } catch {
                if !Task.isCancelled { result = .failure(error) }
            }
        }
    }

    private func status<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack {
            HStack {
                Spacer()
                ReviewCloseButton { dismiss() }
            }
            Spacer()
            content()
            Spacer()
        }
        .padding(.horizontal, 22)
        .background { ReviewBackdrop(palette: .plum).ignoresSafeArea() }
    }
}

private struct YearInReviewStories: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = 0
    @State private var shareContent: ShareContent?
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = 75.0

    let review: YearInReview
    let profileName: String

    private enum ShareContent {
        case image(ReviewShareImage, thumbnail: Image)
        case text(String)
    }

    private var lastPage: Int { review.stories.count + 1 }

    private var palette: ReviewPalette {
        switch selection {
        case 0: .plum
        case lastPage: .berry
        default: review.stories[selection - 1].id.artwork.palette
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    ForEach(0...lastPage, id: \.self) { step in
                        Capsule()
                            .fill(.white.opacity(step <= selection ? 1 : 0.24))
                            .frame(height: step == selection ? 5 : 3)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Story \(selection + 1) of \(lastPage + 1)")
                if selection < lastPage {
                    Button {
                        move(to: lastPage)
                    } label: {
                        Text("Summary")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("yearInReviewSummary")
                }
                ReviewCloseButton { dismiss() }
            }
            .padding(.horizontal, 22)

            TabView(selection: $selection) {
                intro.tag(0)
                ForEach(Array(review.stories.enumerated()), id: \.element.id) { index, story in
                    storyPage(story, pageIndex: index + 1).tag(index + 1)
                }
                finale.tag(lastPage)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            navigation
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 8)
        }
        .foregroundStyle(.white)
        .background { ReviewBackdrop(palette: palette).ignoresSafeArea() }
        .task(id: selection) {
            guard selection == lastPage, shareContent == nil else { return }
            let card = ReviewShareCard(period: review.period, highlights: review.highlights)
            let renderer = ImageRenderer(content: card.dynamicTypeSize(.medium))
            renderer.scale = 3
            if let image = renderer.uiImage, let png = image.pngData() {
                shareContent = .image(ReviewShareImage(data: png), thumbnail: Image(uiImage: image))
            } else {
                shareContent = .text(review.shareText)
            }
        }
    }

    private var intro: some View {
        page(0) { motion in
            ReviewMovingWindow(icon: "sparkle", palette: .plum, gesture: .twirl, motion: motion)
                .frame(width: 170, height: 190)
            VStack(spacing: 8) {
                Text("\(review.period.year.formatted(.number.grouping(.never))) with \(profileName)")
                    .font(.headline)
                    .foregroundStyle(ReviewPalette.plum.accent)
                Text("A year of little things")
                    .font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(review.period.coverageLabel)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .reviewReveal(motion, after: 0.08)
            VStack(spacing: 12) {
                ReviewMonthWindows(days: review.daysByMonth, monthLabels: review.period.calendar.shortMonthSymbols, motion: motion)
                Text("\(review.loggedDays.formatted()) \(review.loggedDays == 1 ? "day" : "days") captured")
                    .font(.subheadline.weight(.semibold))
            }
            .reviewReveal(motion, after: 0.35)
        }
    }

    private func storyPage(_ story: YearInReview.Story, pageIndex: Int) -> some View {
        let artwork = story.id.artwork
        let theme = artwork.palette
        return page(pageIndex) { motion in
            ReviewMovingWindow(icon: artwork.icon, palette: theme, gesture: story.id.gesture, motion: motion)
                .frame(width: 140, height: 156)
            VStack(spacing: 8) {
                Text(artwork.title)
                    .font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .reviewReveal(motion, after: 0.05)
                Text(story.hero.count.map { motion.tally($0).formatted() } ?? story.hero.value)
                    .font(.system(size: heroSize, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                    .reviewReveal(motion, after: 0.16)
                Text(story.hero.label)
                    .font(.title3.weight(.semibold))
                    .accessibilityLabel("\(story.hero.value), \(story.hero.label)")
                    .reviewReveal(motion, after: 0.22)
            }
            if let detail = story.detail {
                Text(detail)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.86))
                    .reviewReveal(motion, after: 0.31)
            }
            Text(artwork.punchline)
                .font(.system(.subheadline, design: .serif).italic().weight(.semibold))
                .foregroundStyle(theme.accent)
                .reviewReveal(motion, after: 0.42)
            if !story.metrics.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(story.metrics.enumerated()), id: \.offset) { index, metric in
                        ReviewMetricRow(metric: metric, accent: theme.accent, showsTitleFirst: story.id == .milestones)
                            .reviewReveal(motion, after: 0.52 + Double(index) * 0.06)
                    }
                }
                .padding(.horizontal, 14)
                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
                .opacity(motion.reveal(after: 0.37))
            }
        }
    }

    private var finale: some View {
        page(lastPage) { motion in
            ReviewMovingWindow(icon: "heart.fill", palette: .berry, gesture: .bounce, motion: motion)
                .frame(width: 108, height: 120)
            VStack(spacing: 8) {
                Text("Look how it all added up")
                    .font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text("Roll credits. Cue the next snack.")
                    .font(.body.italic())
                    .foregroundStyle(ReviewPalette.berry.accent)
                Text(review.period.coverageLabel)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .reviewReveal(motion, after: 0.08)
            VStack(spacing: 0) {
                ForEach(Array(review.highlights.enumerated()), id: \.element.label) { index, metric in
                    ReviewMetricRow(metric: metric, accent: ReviewPalette.berry.accent)
                        .reviewReveal(motion, after: 0.24 + Double(index) * 0.08)
                }
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
            .opacity(motion.reveal(after: 0.16))
            shareAction
                .reviewReveal(motion, after: 0.65)
        }
    }

    @ViewBuilder private var shareAction: some View {
        switch shareContent {
        case .image(let image, let thumbnail):
            ShareLink(item: image, preview: SharePreview("Little Things, Big Year", image: thumbnail)) {
                shareLabel
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("yearInReviewShare")
        case .text(let text):
            ShareLink(item: text) { shareLabel }
                .buttonStyle(.plain)
                .accessibilityIdentifier("yearInReviewShare")
        case nil:
            ProgressView()
                .tint(ReviewPalette.berry.accent)
                .frame(height: 44)
                .accessibilityLabel("Preparing recap to share")
        }
    }

    private var shareLabel: some View {
        Label("Share recap", systemImage: "square.and.arrow.up")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ReviewPalette.berry.accent)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func page<Content: View>(
        _ index: Int, @ViewBuilder content: @escaping (ReviewMotionFrame) -> Content
    ) -> some View {
        ReviewPageEntrance(isSelected: selection == index) { motion in
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 18) { content(motion) }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .frame(minHeight: geometry.size.height)
                        .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .accessibilityHidden(selection != index)
    }

    private var navigation: some View {
        HStack(spacing: 12) {
            if selection > 0 {
                Button {
                    move(to: selection - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.headline)
                        .frame(width: 48, height: 48)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .accessibilityLabel("Previous story")
                .accessibilityIdentifier("yearInReviewPrevious")
            }

            Button {
                if selection == lastPage {
                    dismiss()
                } else {
                    move(to: selection + 1)
                }
            } label: {
                Text(selection == lastPage ? "Done" : selection == 0 ? "Start recap" : "Next story")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.horizontal, 16)
                    .foregroundStyle(palette.background)
                    .background(palette.accent, in: Capsule())
            }
            .accessibilityIdentifier("yearInReviewAdvance")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 460)
    }

    private func move(to page: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            selection = page
        }
    }
}

private struct ReviewMotionFrame {
    static let duration: TimeInterval = 1.25
    static let settled = Self(elapsed: duration)

    let elapsed: TimeInterval

    func progress(after delay: TimeInterval = 0, over length: TimeInterval) -> Double {
        min(1, max(0, (elapsed - delay) / length))
    }

    func reveal(after delay: TimeInterval = 0) -> Double {
        let remaining = 1 - progress(after: delay, over: 0.38)
        return 1 - remaining * remaining * remaining
    }

    func tally(_ count: Int) -> Int {
        let progress = progress(after: 0.16, over: 0.72)
        guard progress < 1 else { return count }
        let eased = progress * progress * (3 - 2 * progress)
        return Int((Double(count) * eased).rounded(.down))
    }
}

private struct ReviewPageEntrance<Content: View>: View {
    private enum Playback {
        case ready, playing(ContinuousClock.Instant), finished

        var isPlaying: Bool {
            if case .playing = self { return true }
            return false
        }

        var frame: ReviewMotionFrame {
            switch self {
            case .ready: return .init(elapsed: 0)
            case .playing(let start):
                let time = start.duration(to: .now).components
                return .init(elapsed: Double(time.seconds) + Double(time.attoseconds) / 1e18)
            case .finished: return .settled
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback = Playback.ready

    let isSelected: Bool
    @ViewBuilder let content: (ReviewMotionFrame) -> Content

    private var playsEntrance: Bool { isSelected && !reduceMotion }

    var body: some View {
        let current = playsEntrance ? playback : .finished
        TimelineView(.animation(paused: !current.isPlaying)) { _ in
            content(current.frame)
        }
        .task(id: playsEntrance) {
            guard playsEntrance else {
                playback = .ready
                return
            }
            playback = .playing(.now)
            do {
                try await Task.sleep(for: .seconds(ReviewMotionFrame.duration))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            playback = .finished
        }
    }
}

private extension View {
    func reviewReveal(_ motion: ReviewMotionFrame, after delay: TimeInterval) -> some View {
        let progress = motion.reveal(after: delay)
        return opacity(progress)
            .offset(y: (1 - progress) * 10)
    }
}

private enum ReviewArtworkGesture {
    case float, bounce, sway, twirl
}

private struct ReviewMovingWindow: View {
    let icon: String
    let palette: ReviewPalette
    let gesture: ReviewArtworkGesture
    let motion: ReviewMotionFrame

    var body: some View {
        let reveal = motion.reveal()
        let phase = motion.progress(after: 0.02, over: 0.85)
        let pulse = sin(.pi * phase)
        let sway = sin(2 * .pi * phase) * (1 - phase)

        ReviewWindow(icon: icon, palette: palette)
            .rotationEffect(.degrees(rotation(sway: sway, reveal: reveal)))
            .scaleEffect(0.78 + 0.22 * reveal + pulse * (gesture == .bounce ? 0.13 : 0.045))
            .offset(y: (1 - reveal) * 14 - pulse * (gesture == .float ? 12 : 6))
            .opacity(reveal)
            .overlay {
                GeometryReader { geometry in
                    let flight = motion.progress(after: 0.19, over: 0.68)
                    ForEach(0..<3) { index in
                        let angle = Double(index) * 1.8 - 0.8
                        let radius = geometry.size.width * (0.28 + 0.30 * flight)
                        Image(systemName: "sparkle")
                            .font(.system(size: 11 + Double(index) * 2, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .rotationEffect(.degrees(flight * 55))
                            .scaleEffect(0.7 + flight * 0.5)
                            .opacity(sin(.pi * flight) * 0.86)
                            .position(x: geometry.size.width / 2 + cos(angle) * radius,
                                      y: geometry.size.height / 2 + sin(angle) * radius)
                    }
                }
            }
            .accessibilityHidden(true)
    }

    private func rotation(sway: Double, reveal: Double) -> Double {
        switch gesture {
        case .float: return -4 * (1 - reveal)
        case .bounce: return sway * 7
        case .sway: return sway * 22
        case .twirl: return -24 * (1 - reveal) + sway * 11
        }
    }
}

private struct ReviewCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close year in review")
        .accessibilityIdentifier("yearInReviewClose")
    }
}

private struct ReviewMetricRow: View {
    let metric: YearInReview.Metric
    let accent: Color
    var showsTitleFirst = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                value
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                label
            }
            VStack(alignment: .leading, spacing: 3) {
                value
                    .fixedSize(horizontal: false, vertical: true)
                label
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var value: some View {
        Text(metric.value)
            .font(.headline)
            .foregroundStyle(accent)
    }

    private var label: some View {
        Text(metric.label)
            .font(showsTitleFirst ? .subheadline : .body)
            .foregroundStyle(.white.opacity(0.87))
    }
}

private struct ReviewMonthWindows: View {
    let days: [Int]
    let monthLabels: [String]
    let motion: ReviewMotionFrame

    private var accent: Color { ReviewPalette.plum.accent }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                ForEach(days.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(accent.opacity(0.12 + 0.88 * Double(days[index]) / 31))
                        .frame(height: 22)
                        .overlay {
                            if days[index] > 0 {
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(accent.opacity(0.7), lineWidth: 1)
                            }
                        }
                        .scaleEffect(0.65 + 0.35 * motion.reveal(after: 0.25 + Double(index) * 0.04))
                        .opacity(motion.reveal(after: 0.25 + Double(index) * 0.04))
                }
            }
            HStack {
                Text(monthLabels.first ?? "Jan")
                Spacer()
                Text(monthLabels.last ?? "Dec")
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: 300)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Days captured by month")
        .accessibilityValue(zip(monthLabels, days).map { "\($0) \($1.formatted())" }.joined(separator: ", "))
    }
}

private struct ReviewShareImage: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
            .suggestedFileName("Little Windows Year in Review")
    }
}

private struct ReviewShareCard: View {
    let period: YearInReviewPeriod
    let highlights: [YearInReview.Metric]

    var body: some View {
        VStack(spacing: 16) {
            Text("LITTLE WINDOWS")
                .font(.caption.weight(.bold))
                .tracking(4)
                .foregroundStyle(ReviewPalette.berry.accent)
            ReviewWindow(icon: "heart.fill", palette: .berry)
                .frame(width: 90, height: 100)
            Text("\(period.year.formatted(.number.grouping(.never))) in little things")
                .font(.system(size: 34, weight: .bold, design: .serif))
                .multilineTextAlignment(.center)
            Text(period.coverageLabel)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
            VStack(spacing: 0) {
                ForEach(highlights, id: \.label) { metric in
                    ReviewMetricRow(metric: metric, accent: ReviewPalette.berry.accent)
                }
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        }
        .padding(26)
        .frame(width: 360, height: 640)
        .foregroundStyle(.white)
        .background { ReviewBackdrop(palette: .berry) }
    }
}

private struct ReviewBackdrop: View {
    let palette: ReviewPalette

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                palette.background
                RadialGradient(
                    colors: [palette.glow.opacity(0.7), palette.background],
                    center: .topTrailing, startRadius: 0, endRadius: max(geometry.size.width, 240)
                )
                ForEach(0..<3) { ring in
                    Circle()
                        .strokeBorder(palette.accent.opacity(0.13), lineWidth: 1)
                        .frame(width: 240 + CGFloat(ring) * 44, height: 240 + CGFloat(ring) * 44)
                        .position(x: geometry.size.width * 0.88, y: geometry.size.height * 0.13)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct ReviewWindow: View {
    let icon: String
    let palette: ReviewPalette

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack {
                UnevenRoundedRectangle(topLeadingRadius: width / 2, bottomLeadingRadius: width * 0.17,
                                       bottomTrailingRadius: width * 0.17, topTrailingRadius: width / 2)
                    .fill(.linearGradient(colors: [palette.glow, palette.background], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .strokeBorder(palette.accent, lineWidth: max(1, width * 0.014))
                    .frame(width: width * 0.78, height: height * 0.85)
                    .rotationEffect(.degrees(-9))
                    .offset(x: -width * 0.055)
                UnevenRoundedRectangle(topLeadingRadius: width / 2, bottomLeadingRadius: width * 0.17,
                                       bottomTrailingRadius: width * 0.17, topTrailingRadius: width / 2)
                    .fill(.linearGradient(colors: [palette.accent, palette.glow], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: width * 0.74, height: height * 0.84)
                    .rotationEffect(.degrees(9))
                    .offset(x: width * 0.07, y: height * 0.035)
                Ellipse()
                    .strokeBorder(.white.opacity(0.7), lineWidth: max(1, width * 0.01))
                    .frame(width: width, height: height * 0.26)
                    .rotationEffect(.degrees(-29))
                Image(systemName: icon)
                    .font(.system(size: width * 0.30, weight: .semibold))
                    .foregroundStyle(palette.background)
                    .shadow(color: palette.accent.opacity(0.8), radius: 8)
                Image(systemName: "sparkle")
                    .font(.system(size: width * 0.20, weight: .medium))
                    .foregroundStyle(.white)
                    .position(x: width * 0.87, y: height * 0.18)
            }
            .frame(width: width, height: height)
        }
    }
}

private struct ReviewPalette {
    let background: Color
    let glow: Color
    let accent: Color

    static let plum = Self(background: Color(red: 0.12, green: 0.07, blue: 0.22),
                           glow: Color(red: 0.44, green: 0.24, blue: 0.61),
                           accent: Color(red: 0.86, green: 0.76, blue: 1))
    static let midnight = Self(background: Color(red: 0.06, green: 0.12, blue: 0.25),
                               glow: Color(red: 0.25, green: 0.39, blue: 0.77),
                               accent: Color(red: 0.65, green: 0.83, blue: 1))
    static let marmalade = Self(background: Color(red: 0.20, green: 0.10, blue: 0.06),
                                 glow: Color(red: 0.64, green: 0.34, blue: 0.13),
                                 accent: Color(red: 1, green: 0.78, blue: 0.52))
    static let pine = Self(background: Color(red: 0.05, green: 0.18, blue: 0.15),
                           glow: Color(red: 0.22, green: 0.50, blue: 0.35),
                           accent: Color(red: 0.71, green: 0.93, blue: 0.63))
    static let iris = Self(background: Color(red: 0.08, green: 0.15, blue: 0.24),
                           glow: Color(red: 0.19, green: 0.45, blue: 0.59),
                           accent: Color(red: 0.58, green: 0.92, blue: 0.98))
    static let berry = Self(background: Color(red: 0.23, green: 0.07, blue: 0.17),
                            glow: Color(red: 0.58, green: 0.24, blue: 0.40),
                            accent: Color(red: 1, green: 0.73, blue: 0.82))
}

private extension YearInReview.Story.Kind {
    var gesture: ReviewArtworkGesture {
        switch self {
        case .sleep, .naps, .rest: .float
        case .night, .books, .walks, .grooming: .sway
        case .foodEncore, .diaperPeak, .milestones: .twirl
        default: .bounce
        }
    }

    var artwork: (title: String, punchline: String, icon: String, palette: ReviewPalette) {
        switch self {
        case .sleep:
            ("Snooze You Can Use", "A rare win for Team Pillow.", "moon.stars.fill", .midnight)
        case .naps:
            ("Naps on Naps", "Tiny human. Big nap energy.", "bed.double.fill", .iris)
        case .night:
            ("The Midnight Shift", "The night crew would like a word with scheduling.", "moon.zzz.fill", .plum)
        case .meals:
            ("The Tiny Taste Tester", "The high chair has a tasting menu now.", "fork.knife", .marmalade)
        case .foodEncore:
            ("The Greatest Bites", "The high chair asked for an encore.", "music.note", .berry)
        case .milk:
            ("Dear Milk Diary", "The tiny café kept very irregular hours.", "waterbottle.fill", .iris)
        case .diapers:
            ("Diaper Duty Calls", "Quick changes. Zero costume rehearsals.", "arrow.triangle.2.circlepath", .pine)
        case .diaperPeak:
            ("Code Brown", "An excellent day to buy wipes in bulk.", "exclamationmark.triangle.fill", .marmalade)
        case .play:
            ("Play It Again, Tiny Human", "The toys would like to thank the floor.", "figure.play", .berry)
        case .books:
            ("One More Page (Again)", "Same plot twist. Still a banger.", "book.fill", .plum)
        case .tummyTime:
            ("Abs of Babble", "The floor was the gym. The floor was also the audience.", "figure.core.training", .pine)
        case .baths:
            ("Splish Happens", "The bathwater took a field trip.", "bathtub.fill", .iris)
        case .walks:
            ("Paws and Rewind", "Every lamppost had breaking news.", "pawprint.fill", .pine)
        case .treats:
            ("Snack by Pawpular Demand", "The crunch got a standing ovation.", "carrot.fill", .marmalade)
        case .training:
            ("Sit Happens", "Diploma pending. Snacks accepted.", "graduationcap.fill", .plum)
        case .rest:
            ("Napping on the Job", "It’s a full-time job holding down a couch.", "zzz", .midnight)
        case .grooming:
            ("Fur Real, Look at That Floof", "No paparazzi, please.", "comb.fill", .berry)
        case .dogDays:
            ("The Daily Pupdates", "An excellent year for sniffing the same patch of grass.", "dog.fill", .marmalade)
        case .milestones:
            ("Little Legend Energy", "Big enough for a victory lap around the living room.", "star.fill", .plum)
        }
    }
}
