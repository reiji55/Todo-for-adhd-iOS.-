import SwiftUI
import UIKit

/// The month at a glance: a grid from Monday, each day with the names of what is on it (up to three, then
/// ＋n), so a month reads like a paper calendar. A day tapped opens its hours; a swipe sideways turns the month.
@MainActor
struct MonthCalendarView: View {
    @EnvironmentObject private var store: TaskStore
    /// The first day of the month shown.
    @Binding var month: Date
    let now: Date
    /// The day chosen (outlined), if any.
    var selected: Date?
    var cellHeight: CGFloat = 92
    let onPick: (Date) -> Void

    static func firstOfMonth(_ date: Date) -> Date {
        let calendar = Calendar.current
        return calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? calendar.startOfDay(for: date)
    }

    /// The month as weeks from Monday, with nil before the first and after the last day.
    static func weeks(of month: Date) -> [[Date?]] {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let count = calendar.range(of: .day, in: .month, for: month)?.count else { return [] }
        let lead = (calendar.component(.weekday, from: interval.start) + 5) % 7
        var cells: [Date?] = Array(repeating: nil, count: lead)
        for offset in 0..<count { cells.append(calendar.date(byAdding: .day, value: offset, to: interval.start)) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }

    func turn(_ months: Int) {
        guard let next = Calendar.current.date(byAdding: .month, value: months, to: month) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy) { month = Self.firstOfMonth(next) }
    }

    var body: some View {
        let weeks = Self.weeks(of: month)
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(Array(["月", "火", "水", "木", "金", "土", "日"].enumerated()), id: \.offset) { index, name in
                    Text(name).font(.caption2.weight(.bold))
                        .foregroundStyle(index == 5 ? Color.orange : (index == 6 ? Color.red.opacity(0.8) : Color.secondary))
                        .frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: 1) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 1) {
                        ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                            if let day {
                                MonthCell(day: day, now: now, isChosen: selected.map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false,
                                          height: cellHeight) { onPick(day) }
                            } else {
                                Color(uiColor: .systemGroupedBackground).frame(maxWidth: .infinity).frame(height: cellHeight)
                            }
                        }
                    }
                }
            }
            .background(Color.primary.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    let dx = value.translation.width
                    guard abs(dx) > 60, abs(dx) > abs(value.translation.height) * 1.5 else { return }
                    turn(dx < 0 ? 1 : -1)
                }
        )
        .accessibilityAction(named: "次の月") { turn(1) }
        .accessibilityAction(named: "前の月") { turn(-1) }
    }
}

/// One day: its number, and the names of what is on it.
@MainActor
private struct MonthCell: View {
    @EnvironmentObject private var store: TaskStore
    let day: Date
    let now: Date
    let isChosen: Bool
    let height: CGFloat
    let onTap: () -> Void

    var body: some View {
        let calendar = Calendar.current
        // Routines would fill every day of the month; the month is for what happens on particular days.
        let items = Agenda.items(on: day, tasks: store.notebook.tasks, routines: store.notebook.routines)
            .filter { !$0.isBlock && !$0.isRoutine }
        let today = calendar.isDate(day, inSameDayAs: now)
        let past = calendar.startOfDay(for: day) < calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: day)
        let room = max(1, Int((height - 22) / 16))
        let shown = items.count > room ? room - 1 : room
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(today ? Color.white : (weekday == 1 ? Color.red.opacity(0.8) : (weekday == 7 ? Color.orange : Color.primary)))
                    .padding(.horizontal, today ? 5 : 1)
                    .background { if today { Capsule().fill(Palette.accent) } }
                ForEach(items.prefix(shown)) { item in MonthChip(item: item) }
                if items.count > shown {
                    Text("+\(items.count - shown)").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2).padding(.top, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .overlay {
                if isChosen { Rectangle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 2) }
            }
            .opacity(past ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(calendar.component(.month, from: day))月\(calendar.component(.day, from: day))日 \(items.count)件")
        .accessibilityHint("この日の時間割を開きます")
    }
}

/// A name in a day of the month, in its project's color: outlined for an event, dashed when it has no time.
@MainActor
private struct MonthChip: View {
    @EnvironmentObject private var store: TaskStore
    let item: AgendaItem

    var body: some View {
        let color = ProjectColor.color(for: store.colorName(forProject: item.project)) ?? Palette.accent
        // Cut at the edge rather than ending in …, so a narrow day shows as much of the name as fits. The name
        // sits over a frame of the day's width, so its own width never widens the day.
        Color.clear
            .frame(maxWidth: .infinity).frame(height: 14)
            .overlay(alignment: .leading) {
                Text((item.isMust ? "★" : "") + item.title)
                    .font(.system(size: 9.5, weight: .bold))
                    .lineLimit(1)
                    .fixedSize()
                    .strikethrough(item.isDone)
                    .padding(.horizontal, 2)
            }
            .clipped()
            .foregroundStyle(item.isEvent ? color : Color.primary)
            .background {
                if item.isEvent {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(color, lineWidth: 1)
                } else if item.slot == nil {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(color.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                } else {
                    RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.28))
                }
            }
            .opacity(item.isDone ? 0.5 : 1)
    }
}

/// The calendar tab on iPad: the week as it was, or the month; a day tapped in the month opens its week.
@MainActor
struct TabletCalendarView: View {
    @AppStorage("horme.calendarMonth") private var monthMode = false
    @State private var month = MonthCalendarView.firstOfMonth(Date())
    @State private var weekDay: Date?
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
                ScrollView {
                    MonthCalendarView(month: $month, now: Date(), cellHeight: 118) { day in
                        weekDay = day
                        withAnimation(.snappy) { monthMode = false }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 90)
                }
                .background(Palette.paper)
            } else {
                WeekView(onOpen: onOpen, onAdd: onAdd, initialDay: weekDay).id(weekDay)
            }
        }
        .background(Palette.paper)
    }
}

/// ‹ 2026年12月 › and 今月.
struct MonthTitle: View {
    @Binding var month: Date

    var body: some View {
        let calendar = Calendar.current
        let isThisMonth = calendar.isDate(month, equalTo: Date(), toGranularity: .month)
        HStack(spacing: 4) {
            Button { turn(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 40) }
                .accessibilityLabel("前の月")
            Text("\(String(calendar.component(.year, from: month)))年\(calendar.component(.month, from: month))月")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
            Button { turn(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 40) }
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
