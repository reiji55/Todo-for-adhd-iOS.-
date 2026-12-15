import SwiftUI
import UIKit

/// The month at a glance, after the paper-like calendars people already use: no lines between the days,
/// each day's number with the names of what is on it below in thin colored lines, the days of the months
/// either side in pale, and the chosen day lifted on a card. Under the month, the chosen day's things (see
/// MonthDayList). A day tapped is chosen (or, while copying, gets a copy); a swipe sideways turns the month.
@MainActor
struct MonthCalendarView: View {
    @EnvironmentObject private var store: TaskStore
    /// The first day of the month shown.
    @Binding var month: Date
    let now: Date
    /// The day chosen (lifted), if any.
    var selected: Date?
    var cellHeight: CGFloat = 76
    /// Copying a thing to other days: the days tapped get a copy, so they are not chosen.
    var copying = false
    let onPick: (Date) -> Void
    /// The month already turned in this swipe.
    @State private var turned = false

    static func firstOfMonth(_ date: Date) -> Date {
        let calendar = Calendar.current
        return calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? calendar.startOfDay(for: date)
    }

    /// The month as whole weeks from Monday, the days before the first and after the last included.
    static func weeks(of month: Date) -> [[Date]] {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let count = calendar.range(of: .day, in: .month, for: month)?.count else { return [] }
        let lead = (calendar.component(.weekday, from: interval.start) + 5) % 7
        let total = Int((Double(lead + count) / 7).rounded(.up)) * 7
        let cells = (0..<total).compactMap { calendar.date(byAdding: .day, value: $0 - lead, to: interval.start) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min(cells.count, $0 + 7)]) }
    }

    func turn(_ months: Int) {
        guard let next = Calendar.current.date(byAdding: .month, value: months, to: month) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.easeOut(duration: 0.12)) { month = Self.firstOfMonth(next) }
    }

    var body: some View {
        let weeks = Self.weeks(of: month)
        let calendar = Calendar.current
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(Array(["月", "火", "水", "木", "金", "土", "日"].enumerated()), id: \.offset) { index, name in
                    Text(name).font(.caption2.weight(.bold))
                        .foregroundStyle(index == 5 ? Color.orange : (index == 6 ? Color.red.opacity(0.8) : Color.secondary))
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 2)
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 2) {
                    ForEach(week, id: \.self) { day in
                        MonthCell(day: day, now: now,
                                  inMonth: calendar.isDate(day, equalTo: month, toGranularity: .month),
                                  isChosen: !copying && (selected.map { calendar.isDate($0, inSameDayAs: day) } ?? false),
                                  height: cellHeight) { onPick(day) }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        // The month turns as soon as the finger has gone far enough sideways, without waiting for it to lift;
        // a quick flick that stops short turns it too.
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    guard !turned else { return }
                    let dx = value.translation.width
                    if abs(dx) > 36, abs(dx) > abs(value.translation.height) * 1.2 {
                        turned = true
                        turn(dx < 0 ? 1 : -1)
                    }
                }
                .onEnded { value in
                    defer { turned = false }
                    guard !turned else { return }
                    let thrown = value.predictedEndTranslation.width
                    if abs(thrown) > 70, abs(value.translation.width) > abs(value.translation.height) { turn(thrown < 0 ? 1 : -1) }
                }
        )
        .accessibilityAction(named: "次の月") { turn(1) }
        .accessibilityAction(named: "前の月") { turn(-1) }
    }
}

/// One day: its number, and the names of what is on it in thin lines.
@MainActor
private struct MonthCell: View {
    @EnvironmentObject private var store: TaskStore
    let day: Date
    let now: Date
    /// A day of the month shown, not of the one before or after.
    let inMonth: Bool
    let isChosen: Bool
    let height: CGFloat
    let onTap: () -> Void

    var body: some View {
        let calendar = Calendar.current
        // Routines would fill every day of the month; the month is for what happens on particular days.
        let items = Agenda.calendarItems(on: day, now: now, book: store.notebook)
            .filter { !$0.isBlock && !$0.isRoutine }
        let today = calendar.isDate(day, inSameDayAs: now)
        let weekday = calendar.component(.weekday, from: day)
        let room = max(1, Int((height - 26) / 13))
        let shown = items.count > room ? room - 1 : room
        Button(action: onTap) {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 15, weight: today ? .heavy : .semibold, design: .rounded))
                    .foregroundStyle(today ? Color.white : (weekday == 1 ? Color.red.opacity(0.8) : (weekday == 7 ? Color.orange : Color.primary)))
                    .frame(width: 26, height: 22)
                    .background { if today { Capsule().fill(Palette.accent) } }
                ForEach(items.prefix(shown)) { item in MonthLine(item: item) }
                if items.count > shown {
                    Text("+\(items.count - shown)").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 3)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2).padding(.top, 3)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background {
                if isChosen {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                }
            }
            .opacity(inMonth ? 1 : 0.35)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(calendar.component(.month, from: day))月\(calendar.component(.day, from: day))日 \(items.count)件")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// A name in a day of the month: a short bar in its project's color and the name on a light tint of it,
/// cut at the edge. Things without a time get no tint.
@MainActor
private struct MonthLine: View {
    @EnvironmentObject private var store: TaskStore
    let item: AgendaItem

    var body: some View {
        let color = ProjectColor.color(for: store.colorName(for: item)) ?? Palette.accent
        HStack(spacing: 2) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 2, height: 10)
            // Over a frame of the day's width, so a long name never widens the day.
            Color.clear.frame(maxWidth: .infinity).frame(height: 11)
                .overlay(alignment: .leading) {
                    Text((item.isMust ? "★" : "") + item.title)
                        .font(.system(size: 8.5, weight: .semibold))
                        .lineLimit(1).fixedSize()
                        .strikethrough(item.isDone)
                        .foregroundStyle(item.isEvent ? color : Color.primary)
                }
                .clipped()
        }
        .padding(.trailing, 1)
        .background(item.slot == nil && !item.isEvent ? Color.clear : color.opacity(0.14), in: RoundedRectangle(cornerRadius: 2))
        .opacity(item.isDone ? 0.45 : 1)
    }
}

/// The chosen day under the month: its date large, its things (a tap opens one; held, it can be moved to
/// another day, copied to several, or deleted), and 新しい予定.
@MainActor
struct MonthDayList: View {
    @EnvironmentObject private var store: TaskStore
    let day: Date
    let now: Date
    let onOpen: (AgendaItem) -> Void
    let onAdd: (Date) -> Void
    /// 複数の日付にコピー: the days tapped next get a copy.
    let onCopy: (AgendaItem) -> Void
    /// 日付を変更: the next day tapped in the calendar above is where it goes.
    var onMove: ((AgendaItem) -> Void)? = nil
    @State private var moving: AgendaItem?
    /// The day as a list, or hour by hour.
    @AppStorage("horme.dayPanelTimetable") private var asTimetable = false

    var body: some View {
        let all = Agenda.calendarItems(on: day, now: now, book: store.notebook)
        // Held time (sleep, work) stays off the calendar's list; the timetable lays it out as bands, as on 今日.
        let items = all.filter { !$0.isBlock }
        let held = all.filter { $0.isBlock && $0.slot != nil }
        let isToday = Calendar.current.isDate(day, inSameDayAs: now)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(day.formatted(.dateTime.year().month().day().weekday(.abbreviated))).font(.title3.weight(.heavy))
                    .lineLimit(1).minimumScaleFactor(0.8)
                if isToday {
                    Text("今日").font(.caption.weight(.bold)).foregroundStyle(Palette.accent)
                }
                Spacer(minLength: 4)
                Picker("表示", selection: $asTimetable) {
                    Image(systemName: "list.bullet").tag(false).accessibilityLabel("一覧")
                    Image(systemName: "clock").tag(true).accessibilityLabel("時間割")
                }
                .pickerStyle(.segmented).frame(width: 96)
            }
            if items.isEmpty && (!asTimetable || held.isEmpty) {
                Text("予定はありません").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            if asTimetable {
                // The 今日 tab's timetable, the same layout: held time as bands, and today the free time between
                // things, with a suggestion in it when 空き時間に候補 is on.
                let timed = items.filter { $0.slot != nil }
                let untimed = items.filter { $0.slot == nil }
                if isToday {
                    HStack {
                        Spacer()
                        GapSuggestionToggle()
                    }
                }
                if !timed.isEmpty || !held.isEmpty {
                    TimedSchedule(items: timed, held: held, now: now, showsNow: isToday, onOpen: onOpen,
                                  suggestions: isToday ? TodayView.gapSuggestions(store.notebook, now: now) : nil, allHeld: true)
                        .padding(.bottom, 6)
                }
                if !untimed.isEmpty {
                    Text("時間を決めていない").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.top, timed.isEmpty && held.isEmpty ? 0 : 8)
                    ForEach(untimed) { item in UntimedAgendaRow(item: item, onOpen: onOpen) }
                }
            } else {
                ForEach(items) { item in
                    AgendaRow(item: item, onOpen: onOpen)
                }
            }
            HStack(spacing: 8) {
                Button { onAdd(day) } label: {
                    Label("新しい予定", systemImage: "plus").font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            Text("長押しで、日付の変更・複数の日付へのコピー・削除ができます。").font(.caption2).foregroundStyle(.secondary).onlyInDemo()
        }
        .environment(\.agendaRowActions, AgendaRowActions(onMove: { item in if let onMove { onMove(item) } else { moving = item } },
                                                          onCopy: onCopy, offersDelete: true))
        .sheet(item: $moving) { item in
            MoveToDaySheet(item: item, from: day)
                .presentationDetents([.medium, .large])
        }
    }
}

/// 日付を変更: a calendar to pick the new day; the time stays.
@MainActor
private struct MoveToDaySheet: View {
    @EnvironmentObject private var store: TaskStore
    @Environment(\.dismiss) private var dismiss
    let item: AgendaItem
    let from: Date
    @State private var day = Date()

    var body: some View {
        NavigationStack {
            DatePicker("日付", selection: $day, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding(.horizontal)
                .navigationTitle("日付を変更")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("移す") {
                            if store.move(item, to: day, slot: item.slot) { store.offerUndo("「\(item.title)」を移しました") }
                            dismiss()
                        }
                    }
                }
        }
        .onAppear { day = from }
    }
}

/// While copying (or moving): which thing, and 完了 (やめる).
struct CopyBanner: View {
    let title: String
    let count: Int
    /// Moving: one day tapped and it goes there.
    var moving = false
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("「\(title)」を\(moving ? "移す" : "コピーする")日をタップ").font(.subheadline.weight(.bold)).lineLimit(1)
                Text(moving ? "時間はそのまま。ほかの月は左右にめくれます"
                            : count == 0 ? "何日でも続けて選べます" : "\(count)日にコピーしました").font(.caption).opacity(0.85)
            }
            Spacer(minLength: 4)
            Button(moving ? "やめる" : "完了", action: onDone).font(.subheadline.weight(.heavy))
                .padding(.horizontal, 14).frame(minHeight: 34)
                .background(Color.white, in: Capsule())
                .foregroundStyle(Palette.accent)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
    }
}

/// The calendar tab on iPad: the week as it was, or the month with the chosen day's things beside it.
@MainActor
struct TabletCalendarView: View {
    @EnvironmentObject private var store: TaskStore
    @AppStorage("horme.calendarMonth") private var monthMode = false
    @State private var month = MonthCalendarView.firstOfMonth(Date())
    @State private var chosen = Calendar.current.startOfDay(for: Date())
    @State private var weekDay: Date?
    @State private var copying: AgendaItem?
    @State private var copiedCount = 0
    @State private var moving: AgendaItem?
    #if DEBUG
    init(onOpen: @escaping (AgendaItem) -> Void, onAdd: @escaping (Date) -> Void) {
        self.onOpen = onOpen
        self.onAdd = onAdd
        if ProcessInfo.processInfo.arguments.contains("-uiCalendarMonth") { UserDefaults.standard.set(true, forKey: "horme.calendarMonth") }
    }
    #endif
    let onOpen: (AgendaItem) -> Void
    let onAdd: (Date) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if monthMode {
                    MonthTitle(month: $month)
                }
                Spacer()
                CalendarModePicker(monthMode: $monthMode)
            }
            .padding(.horizontal, 12).padding(.top, 6)
            if monthMode {
                HStack(alignment: .top, spacing: 16) {
                    ScrollView {
                        MonthCalendarView(month: $month, now: Date(), selected: chosen, cellHeight: 110,
                                          copying: copying != nil || moving != nil) { tap($0) }
                            .padding(.bottom, 90)
                    }
                    ScrollView {
                        MonthDayList(day: chosen, now: Date(), onOpen: onOpen, onAdd: onAdd,
                                     onCopy: { item in moving = nil; copiedCount = 0; copying = item },
                                     onMove: { item in copying = nil; moving = item })
                            .padding(.bottom, 90)
                    }
                    .frame(width: 320)
                }
                .padding(.horizontal, 12).padding(.top, 8)
                .overlay(alignment: .bottom) {
                    if let copying {
                        CopyBanner(title: copying.title, count: copiedCount) { self.copying = nil }
                            .frame(maxWidth: 520).padding(.bottom, 12)
                    } else if let moving {
                        CopyBanner(title: moving.title, count: 0, moving: true) { self.moving = nil }
                            .frame(maxWidth: 520).padding(.bottom, 12)
                    }
                }
            } else {
                WeekView(onOpen: onOpen, onAdd: onAdd, initialDay: weekDay).id(weekDay)
            }
        }
        .background(Palette.paper)
    }

    private func tap(_ day: Date) {
        if let moving {
            if store.move(moving, to: day, slot: moving.slot) {
                store.offerUndo("「\(moving.title)」を\(day.formatted(.dateTime.month(.defaultDigits).day()))へ移しました")
            }
            self.moving = nil
            withAnimation(.snappy(duration: 0.25)) { chosen = Calendar.current.startOfDay(for: day) }
            return
        }
        if let copying, case .task(let id) = copying.source {
            if store.copyTask(id, to: day) { copiedCount += 1 }
            return
        }
        withAnimation(.snappy(duration: 0.25)) { chosen = Calendar.current.startOfDay(for: day) }
    }
}

/// ‹ 2026年12月 › and 今月.
struct MonthTitle: View {
    @Binding var month: Date

    var body: some View {
        let calendar = Calendar.current
        let isThisMonth = calendar.isDate(month, equalTo: Date(), toGranularity: .month)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            // The month large, the year small beside it, as on a paper calendar.
            Text("\(calendar.component(.month, from: month))")
                .font(.system(size: 34, weight: .heavy, design: .rounded)).monospacedDigit()
                .padding(.leading, 6)
            VStack(alignment: .leading, spacing: 0) {
                Text("月").font(.subheadline.weight(.bold))
                Text(String(calendar.component(.year, from: month))).font(.caption2).foregroundStyle(.secondary)
            }
            Button { turn(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 36) }
                .accessibilityLabel("前の月")
            Button { turn(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 36) }
                .accessibilityLabel("次の月")
            if !isThisMonth {
                Button("今月") { withAnimation(.snappy) { month = MonthCalendarView.firstOfMonth(Date()) } }
                    .font(.subheadline).padding(.leading, 6)
            }
        }
    }

    private func turn(_ months: Int) {
        guard let next = Calendar.current.date(byAdding: .month, value: months, to: month) else { return }
        withAnimation(.snappy) { month = MonthCalendarView.firstOfMonth(next) }
    }
}

/// 週 | 月.
struct CalendarModePicker: View {
    @Binding var monthMode: Bool

    var body: some View {
        Picker("表示", selection: $monthMode) {
            Text("週").tag(false)
            Text("月").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 100)
        .accessibilityIdentifier("calendarMode")
    }
}
