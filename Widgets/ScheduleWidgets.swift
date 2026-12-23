import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Timeline

struct ScheduleEntry: TimelineEntry {
    let date: Date
    let snapshot: ScheduleSnapshot?
    /// The month widget: the month shown (0 this month, -1 the one before, 1 the next) and the day tapped in it.
    var monthOffset = 0
    var chosenDay: String? = nil
}

/// What was tapped on the month widget, kept in the extension. A choice from an earlier day is let go, so each
/// morning the widget starts again from today.
enum MonthWidgetState {
    private static let dayKey = "monthWidget.day", offsetKey = "monthWidget.offset", setOnKey = "monthWidget.setOn"

    static func read(now: Date = Date()) -> (offset: Int, day: String?) {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: setOnKey) == ScheduleSnapshot.key(now) else { return (0, nil) }
        return (defaults.integer(forKey: offsetKey), defaults.string(forKey: dayKey))
    }

    static func write(offset: Int, day: String?, now: Date = Date()) {
        let defaults = UserDefaults.standard
        defaults.set(offset, forKey: offsetKey)
        defaults.set(day, forKey: dayKey)
        defaults.set(ScheduleSnapshot.key(now), forKey: setOnKey)
    }
}

/// A day tapped on the month widget: its things show under the month; tapped again, the next days show again.
struct ChooseMonthDayIntent: AppIntent {
    static let title: LocalizedStringResource = "月の予定で日を選ぶ"
    static let isDiscoverable = false
    @Parameter(title: "日") var day: String

    init() {}
    init(day: String) { self.day = day }

    func perform() async throws -> some IntentResult {
        let state = MonthWidgetState.read()
        MonthWidgetState.write(offset: state.offset, day: state.day == day || day.isEmpty ? nil : day)
        return .result()
    }
}

/// ‹ and › on the month widget: the month before or after (as far as the widget has the days).
struct TurnMonthWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "月の予定で月を移る"
    static let isDiscoverable = false
    @Parameter(title: "向き") var by: Int

    init() {}
    init(by: Int) { self.by = by }

    func perform() async throws -> some IntentResult {
        let state = MonthWidgetState.read()
        MonthWidgetState.write(offset: max(-1, min(1, state.offset + by)), day: nil)
        return .result()
    }
}

/// A tap on the month widget away from its days and arrows: nothing happens (only 「Hormeを開く」 opens the app).
struct StayOnMonthWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "月の予定にとどまる"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult { .result() }
}

/// Redrawn when an item starts or ends (so "next" moves on) and at midnight; the app asks for a redraw
/// whenever the schedule changes.
struct ScheduleProvider: TimelineProvider {
    func placeholder(in context: Context) -> ScheduleEntry { ScheduleEntry(date: Date(), snapshot: .sample(now: Date())) }

    func getSnapshot(in context: Context, completion: @escaping (ScheduleEntry) -> Void) {
        let now = Date()
        let saved = ScheduleSnapshot.read()
        // In the widget gallery, an empty Horme still shows what the widget looks like.
        completion(ScheduleEntry(date: now, snapshot: context.isPreview && (saved?.days.isEmpty ?? true) ? .sample(now: now) : saved))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ScheduleEntry>) -> Void) {
        let now = Date()
        let calendar = Calendar.current
        let snapshot = ScheduleSnapshot.read()
        let today = calendar.startOfDay(for: now)
        let midnight = calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(86_400)
        var moments: Set<Date> = [now]
        for item in snapshot?.items(on: today) ?? [] {
            for minute in [item.start, item.end].compactMap({ $0 }) {
                let moment = today.addingTimeInterval(TimeInterval(minute * 60))
                if moment > now && moment < midnight { moments.insert(moment) }
            }
        }
        let state = MonthWidgetState.read(now: now)
        let entries = moments.sorted().prefix(40).map {
            ScheduleEntry(date: $0, snapshot: snapshot, monthOffset: state.offset, chosenDay: state.day)
        }
        completion(Timeline(entries: Array(entries), policy: .after(midnight)))
    }
}

// MARK: - Widgets

/// 予定: today's things (small), today and tomorrow (medium), and the next one on the lock screen.
struct ScheduleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HormeID.base + ".schedule", provider: ScheduleProvider()) { entry in
            ScheduleWidgetView(entry: entry)
        }
        .configurationDisplayName("予定")
        .description("今日の予定。中サイズは今日と明日、ロック画面は次の予定を出します。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

/// 週と次の予定: the week as a strip of days with dots, and the next thing large.
struct WeekScheduleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HormeID.base + ".schedule.week", provider: ScheduleProvider()) { entry in
            WeekStripWidgetView(entry: entry)
        }
        .configurationDisplayName("週と次の予定")
        .description("1週間の予定の有無と、次の予定。")
        .supportedFamilies([.systemMedium])
    }
}

/// 月の予定: the month with dots, and the things coming up.
struct MonthScheduleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HormeID.base + ".schedule.month", provider: ScheduleProvider()) { entry in
            MonthWidgetView(entry: entry)
        }
        .configurationDisplayName("月の予定")
        .description("今月の予定の有無と、これからの予定。")
        .supportedFamilies([.systemLarge])
        // The view pads itself, so the tap-catcher behind it reaches the edges and a slip there doesn't open Horme.
        .contentMarginsDisabled()
    }
}

// MARK: - Reading the snapshot

/// One thing on a given day, for lists that run over more than one day.
struct DatedItem: Identifiable {
    let day: Date
    let item: ScheduleSnapshot.Item
    let index: Int
    var id: String { "\(ScheduleSnapshot.key(day))-\(index)" }
}

extension ScheduleSnapshot {
    /// Still to come on the day: not done, and (today) not over yet. Untimed ones stay all day.
    func remaining(on day: Date, now: Date, calendar: Calendar = .current) -> [Item] {
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        return items(on: day, calendar: calendar).filter { item in
            guard !item.isDone else { return false }
            guard isToday, let start = item.start else { return true }
            return (item.end ?? start + 60) > minute
        }
    }

    /// Things from now on, over the next days, timed ones of today first.
    func upcoming(from now: Date, days: Int, calendar: Calendar = .current) -> [DatedItem] {
        let today = calendar.startOfDay(for: now)
        var result: [DatedItem] = []
        for offset in 0..<days {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            for (index, item) in remaining(on: day, now: now, calendar: calendar).enumerated() {
                result.append(DatedItem(day: day, item: item, index: index))
            }
        }
        return result
    }

    /// The next timed thing: on now, or the first to start.
    func next(from now: Date, calendar: Calendar = .current) -> DatedItem? {
        upcoming(from: now, days: 8, calendar: calendar).first { $0.item.start != nil }
    }

    /// What the widget gallery shows before Horme has anything in it.
    static func sample(now: Date, calendar: Calendar = .current) -> ScheduleSnapshot {
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        var snapshot = ScheduleSnapshot(made: now)
        snapshot.days[key(day(0))] = [Item(title: "友達とランチ", start: 12 * 60, end: 13 * 60 + 30, isEvent: true),
                                      Item(title: "企画書をつくる", start: 15 * 60, end: 16 * 60, color: 1),
                                      Item(title: "テキストを1節進める", start: 19 * 60 + 30, end: 20 * 60, color: 4)]
        snapshot.days[key(day(1))] = [Item(title: "打ち合わせ", start: 10 * 60, end: 11 * 60, isEvent: true),
                                      Item(title: "見出しを3つ書く", start: 14 * 60, end: 15 * 60, color: 1)]
        snapshot.days[key(day(3))] = [Item(title: "歯医者", start: 18 * 60, end: 19 * 60, isEvent: true)]
        snapshot.days[key(day(5))] = [Item(title: "週末の旅行", isEvent: true)]
        return snapshot
    }
}

private let weekdayNames = ["日", "月", "火", "水", "木", "金", "土"]

private func weekdayColor(_ day: Date) -> Color {
    switch Calendar.current.component(.weekday, from: day) {
    case 1: return .red.opacity(0.85)
    case 7: return .orange
    default: return .primary
    }
}

/// "今日", "明日" or "12/5".
private func dayLabel(_ day: Date, now: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDate(day, inSameDayAs: now) { return "今日" }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(day, inSameDayAs: tomorrow) { return "明日" }
    let c = calendar.dateComponents([.month, .day], from: day)
    return "\(c.month ?? 0)/\(c.day ?? 0)"
}

// MARK: - Pieces

/// A row: start time, the project's color bar, and the name (in the color, for an event).
struct ScheduleRow: View {
    let item: ScheduleSnapshot.Item
    var lead: String? = nil
    var font: Font = .system(size: 12, weight: .semibold)
    /// Narrower time and gaps, for half-width columns.
    var compact = false

    var body: some View {
        let color = ProjectPalette.color(item.color, hue: item.hue)
        HStack(spacing: compact ? 4 : 5) {
            if let lead {
                Text(lead).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 28, alignment: .leading)
            }
            Text(item.timeLabel).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: compact ? 28 : 30, alignment: .leading)
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3.5, height: 15)
            Text((item.isMust ? "★" : "") + item.title).font(font).lineLimit(1)
                .foregroundStyle(item.isEvent ? color : Color.primary)
            Spacer(minLength: 0)
        }
    }
}

/// The big date and its weekday, with 今日 or 明日 at the right.
struct DayHeading: View {
    let day: Date
    let label: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundStyle(ProjectPalette.green)
            Text(weekdayNames[Calendar.current.component(.weekday, from: day) - 1])
                .font(.system(size: 11, weight: .bold)).foregroundStyle(ProjectPalette.green)
            Spacer(minLength: 0)
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

/// A day over its things in the month widget's list: 今日 12/23 水, 明日 12/24 木, or 12/26 土, in bold.
struct UpcomingDayHeading: View {
    let day: Date
    let now: Date

    var body: some View {
        let calendar = Calendar.current
        let label = dayLabel(day, now: now)
        let c = calendar.dateComponents([.month, .day, .weekday], from: day)
        let weekday = weekdayNames[(c.weekday ?? 1) - 1]
        let detail = label.contains("/") ? weekday : "\(c.month ?? 0)/\(c.day ?? 0) \(weekday)"
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label).font(.system(size: 11.5, weight: .heavy))
            Text(detail).font(.system(size: 9.5, weight: .bold)).opacity(0.75)
        }
        .foregroundStyle(ProjectPalette.green)
        .frame(height: 15)
    }
}

/// One day's list in a column, as many rows as fit, then ほか○件.
struct DayColumn: View {
    let day: Date
    let label: String
    let items: [ScheduleSnapshot.Item]
    let rows: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DayHeading(day: day, label: label)
            if items.isEmpty {
                Text("予定はありません").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 2)
            }
            ForEach(Array(items.prefix(rows).enumerated()), id: \.offset) { _, item in ScheduleRow(item: item) }
            if items.count > rows {
                Text("ほか\(items.count - rows)件").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct Dots: View {
    let items: [ScheduleSnapshot.Item]
    var size: CGFloat = 4

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { _, item in
                Circle().fill(ProjectPalette.color(item.color, hue: item.hue)).frame(width: size, height: size)
            }
        }
        .frame(height: size)
    }
}

// MARK: - 予定

struct ScheduleWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ScheduleEntry

    private var snapshot: ScheduleSnapshot { entry.snapshot ?? ScheduleSnapshot() }
    private var today: Date { Calendar.current.startOfDay(for: entry.date) }
    private var tomorrow: Date { Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today }

    var body: some View {
        content
            .widgetURL(ScheduleSnapshot.openURL)
            .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .systemMedium:
            HStack(spacing: 12) {
                DayColumn(day: today, label: "今日", items: snapshot.remaining(on: today, now: entry.date), rows: 4)
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1)
                DayColumn(day: tomorrow, label: "明日", items: snapshot.remaining(on: tomorrow, now: entry.date), rows: 4)
            }
        case .accessoryRectangular:
            nextRectangle
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("\(snapshot.remaining(on: today, now: entry.date).count)")
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                    Text("予定").font(.system(size: 9, weight: .semibold))
                }
            }
            .accessibilityLabel("今日の残りの予定 \(snapshot.remaining(on: today, now: entry.date).count)件")
        case .accessoryInline:
            if let next = snapshot.next(from: entry.date) {
                Label("\(dayLabel(next.day, now: entry.date)) \(next.item.timeLabel) \(next.item.title)", systemImage: "calendar")
            } else {
                Label("予定はありません", systemImage: "calendar")
            }
        default:
            DayColumn(day: today, label: "今日", items: snapshot.remaining(on: today, now: entry.date), rows: 4)
        }
    }

    /// 次の予定 · 12:00 / name / そのあと…
    @ViewBuilder private var nextRectangle: some View {
        let upcoming = snapshot.upcoming(from: entry.date, days: 8).filter { $0.item.start != nil }
        if let next = upcoming.first {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(dayLabel(next.day, now: entry.date)) \(next.item.timeLabel)").font(.system(size: 12, weight: .semibold))
                    .widgetAccentable()
                Text(next.item.title).font(.system(size: 16, weight: .bold)).lineLimit(1)
                if upcoming.count > 1 {
                    let after = upcoming[1]
                    Text("そのあと \(after.item.timeLabel) \(after.item.title)").font(.system(size: 11)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text("Horme").font(.system(size: 12, weight: .semibold)).widgetAccentable()
                Text("予定はありません").font(.system(size: 15, weight: .bold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 週と次の予定

struct WeekStripWidgetView: View {
    let entry: ScheduleEntry

    var body: some View {
        let calendar = Calendar.current
        let snapshot = entry.snapshot ?? ScheduleSnapshot()
        let today = calendar.startOfDay(for: entry.date)
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let upcoming = snapshot.upcoming(from: entry.date, days: 8).filter { $0.item.start != nil }
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    let isToday = calendar.isDate(day, inSameDayAs: today)
                    VStack(spacing: 2) {
                        Text(weekdayNames[calendar.component(.weekday, from: day) - 1])
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                        Text("\(calendar.component(.day, from: day))")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(isToday ? Color.white : weekdayColor(day))
                            .frame(width: 22, height: 22)
                            .background { if isToday { Circle().fill(ProjectPalette.green) } }
                        Dots(items: snapshot.items(on: day).filter { !$0.isDone && $0.routine != true })
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            if let next = upcoming.first {
                HStack(spacing: 8) {
                    Text("次の予定").font(.system(size: 10, weight: .bold)).foregroundStyle(ProjectPalette.green)
                    Text("\(dayLabel(next.day, now: entry.date)) \(next.item.timeLabel)")
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    Text(next.item.title).font(.system(size: 14, weight: .heavy)).lineLimit(1)
                        .foregroundStyle(next.item.isEvent ? ProjectPalette.color(next.item.color, hue: next.item.hue) : Color.primary)
                    Spacer(minLength: 0)
                    if let left = minutesLeft(until: next) {
                        Text(left).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(ProjectPalette.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
                if upcoming.count > 1 {
                    ScheduleRow(item: upcoming[1].item, lead: dayLabel(upcoming[1].day, now: entry.date))
                }
            } else {
                Text("この先1週間、時間の決まった予定はありません").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .widgetURL(ScheduleSnapshot.openURL)
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    /// あと25分 / 開催中, today only.
    private func minutesLeft(until next: DatedItem) -> String? {
        let calendar = Calendar.current
        guard calendar.isDate(next.day, inSameDayAs: entry.date), let start = next.item.start else { return nil }
        let now = calendar.component(.hour, from: entry.date) * 60 + calendar.component(.minute, from: entry.date)
        if start <= now { return "開催中" }
        let left = start - now
        return left < 60 ? "あと\(left)分" : "あと\(left / 60)時間\(left % 60 == 0 ? "" : "\(left % 60)分")"
    }
}

// MARK: - 月の予定

struct MonthWidgetView: View {
    @Environment(\.widgetContentMargins) private var margins
    let entry: ScheduleEntry

    var body: some View {
        let calendar = Calendar.current
        let snapshot = entry.snapshot ?? ScheduleSnapshot()
        let today = calendar.startOfDay(for: entry.date)
        let shown = calendar.date(byAdding: .month, value: entry.monthOffset, to: today) ?? today
        let weeks = Self.weeks(of: shown)
        let chosen = entry.chosenDay.flatMap { key in weeks.joined().compactMap { $0 }.first { ScheduleSnapshot.key($0) == key } }
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 4) {
                Text("\(calendar.component(.month, from: shown))月").font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(ProjectPalette.green)
                Button(intent: TurnMonthWidgetIntent(by: -1)) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)).frame(width: 26, height: 20)
                }
                .buttonStyle(.plain).foregroundStyle(entry.monthOffset > -1 ? ProjectPalette.green : Color.secondary.opacity(0.3))
                .disabled(entry.monthOffset <= -1)
                Button(intent: TurnMonthWidgetIntent(by: 1)) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).frame(width: 26, height: 20)
                }
                .buttonStyle(.plain).foregroundStyle(entry.monthOffset < 1 ? ProjectPalette.green : Color.secondary.opacity(0.3))
                .disabled(entry.monthOffset >= 1)
                Spacer()
                Link(destination: ScheduleSnapshot.openURL) {
                    HStack(spacing: 3) {
                        Text("Hormeを開く").font(.system(size: 11, weight: .bold))
                        Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .heavy))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(ProjectPalette.green, in: Capsule())
                    .padding(.vertical, 2).padding(.leading, 8).contentShape(Rectangle())
                }
            }
            HStack(spacing: 0) {
                ForEach(["月", "火", "水", "木", "金", "土", "日"], id: \.self) { name in
                    Text(name).font(.system(size: 9)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                        if let day {
                            dayCell(day, today: today, chosen: chosen, snapshot: snapshot)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
            Divider().padding(.vertical, 2)
            if let chosen {
                chosenDay(chosen, snapshot: snapshot)
            } else {
                let upcoming = snapshot.upcoming(from: entry.date, days: 14)
                Text("今後の予定").font(.system(size: 12, weight: .heavy)).foregroundStyle(ProjectPalette.green)
                if upcoming.isEmpty {
                    Text("この先2週間、予定はありません").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                } else {
                    // As many lines as the space left holds, in two columns, each day under its own heading.
                    GeometryReader { space in
                        let columns = Self.columns(upcoming, lines: Self.lines(in: space.size.height))
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(0..<2, id: \.self) { side in
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(Array(columns[side].enumerated()), id: \.offset) { _, line in
                                        switch line {
                                        case .heading(let day): UpcomingDayHeading(day: day, now: entry.date)
                                        case .item(let item): ScheduleRow(item: item, font: .system(size: 11.5, weight: .semibold), compact: true)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .padding(margins)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Taps that miss the days and arrows land here and do nothing, so only 「Hormeを開く」 opens the app.
        .background {
            Button(intent: StayOnMonthWidgetIntent()) {
                Rectangle().fill(Color.clear).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    /// A day: a tap shows its things under the month (and a second tap goes back to what is coming up).
    private func dayCell(_ day: Date, today: Date, chosen: Date?, snapshot: ScheduleSnapshot) -> some View {
        let calendar = Calendar.current
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let isChosen = chosen.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        return Button(intent: ChooseMonthDayIntent(day: ScheduleSnapshot.key(day))) {
            VStack(spacing: 1) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(isToday ? Color.white : weekdayColor(day))
                    .frame(width: 20, height: 20)
                    .background { if isToday { Circle().fill(ProjectPalette.green) } }
                Dots(items: snapshot.items(on: day).filter { !$0.isDone && $0.routine != true })
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 1)
            .background {
                if isChosen {
                    RoundedRectangle(cornerRadius: 6).fill(ProjectPalette.green.opacity(0.3))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ProjectPalette.green, lineWidth: 1.5))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The tapped day's things, timed ones first, in two columns, with a large 閉じる to go back.
    @ViewBuilder private func chosenDay(_ day: Date, snapshot: ScheduleSnapshot) -> some View {
        let items = snapshot.items(on: day).filter { !$0.isDone }
        HStack(spacing: 0) {
            Text(day.formatted(.dateTime.month().day().weekday(.abbreviated))).font(.system(size: 12, weight: .heavy))
                .foregroundStyle(ProjectPalette.green)
            Spacer(minLength: 0)
            Button(intent: ChooseMonthDayIntent(day: "")) {
                HStack(spacing: 4) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                    Text("閉じる").font(.system(size: 11.5, weight: .bold))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11).frame(height: 28)
                .background(Color.secondary.opacity(0.16), in: Capsule())
                // The whole area around it answers too, so a slightly-off tap still closes.
                .padding(.vertical, 4).padding(.leading, 24).padding(.trailing, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, -4)
        if items.isEmpty {
            Text("予定はありません").font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        } else {
            GeometryReader { space in
                let lines = Self.lines(in: space.size.height)
                let room = lines * 2
                let shown = items.count > room ? Array(items.prefix(room - 1)) : items
                let left = min(lines, (shown.count + 1) / 2)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(shown.prefix(left).enumerated()), id: \.offset) { _, item in
                            ScheduleRow(item: item, font: .system(size: 11.5, weight: .semibold), compact: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(shown.dropFirst(left).enumerated()), id: \.offset) { _, item in
                            ScheduleRow(item: item, font: .system(size: 11.5, weight: .semibold), compact: true)
                        }
                        if items.count > shown.count {
                            Text("ほか\(items.count - shown.count)件").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// A line of the two-column list: a day's heading, or one thing under it.
    enum Line {
        case heading(Date)
        case item(ScheduleSnapshot.Item)
    }

    /// How many lines (a row and the gap after it) fit in this height.
    static func lines(in height: CGFloat) -> Int { max(1, Int((height + 3) / 18)) }

    /// The things coming up laid into two columns of at most `lines` lines: a heading wherever the day changes
    /// and at the top of the right column, and never a heading alone at the foot of a column.
    static func columns(_ items: [DatedItem], lines: Int) -> [[Line]] {
        var columns: [[Line]] = [[], []]
        var side = 0
        var last: Date? = nil
        for dated in items {
            while true {
                let needsHeading = columns[side].isEmpty || last != dated.day
                if columns[side].count + (needsHeading ? 2 : 1) <= lines {
                    if needsHeading { columns[side].append(.heading(dated.day)) }
                    columns[side].append(.item(dated.item))
                    last = dated.day
                    break
                }
                guard side == 0 else { return columns }
                side = 1
                last = nil
            }
        }
        return columns
    }

    /// The month as weeks from Monday, with nil before the first and after the last day.
    static func weeks(of day: Date) -> [[Date?]] {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        guard let month = calendar.dateInterval(of: .month, for: day),
              let count = calendar.range(of: .day, in: .month, for: day)?.count else { return [] }
        let lead = (calendar.component(.weekday, from: month.start) + 5) % 7
        var cells: [Date?] = Array(repeating: nil, count: lead)
        for offset in 0..<count { cells.append(calendar.date(byAdding: .day, value: offset, to: month.start)) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }
}
