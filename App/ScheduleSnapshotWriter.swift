import Foundation
import WidgetKit

/// Keeps the schedule widgets' copy of the days ahead up to date: shortly after the notebook changes, when
/// Horme comes to the front (a new day may have begun), and never from demo mode.
@MainActor
enum ScheduleSnapshotWriter {
    private static var pending: Task<Void, Never>?

    /// A change was made: write a little later, once a burst of changes has settled.
    static func schedule() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            writeNow()
        }
    }

    static func writeNow(now: Date = Date()) {
        let store = TaskStore.shared
        guard !store.loadFailed else { return }
        let snapshot = make(from: store.realNotebook, now: now)
        guard snapshot.days != ScheduleSnapshot.read()?.days else { return }
        if ScheduleSnapshot.write(snapshot) { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// From the first of last month to the end of next month (the month widget turns between them).
    static func make(from book: Notebook, now: Date, calendar: Calendar = .current) -> ScheduleSnapshot {
        let today = calendar.startOfDay(for: now)
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today
        // The month widget can show the month before and after this one too.
        let previousMonth = calendar.date(byAdding: .month, value: -1, to: monthStart) ?? monthStart
        let first = min(previousMonth, calendar.date(byAdding: .day, value: -7, to: today) ?? today)
        let afterNext = calendar.date(byAdding: .month, value: 2, to: monthStart) ?? monthStart
        let last = max(calendar.date(byAdding: .day, value: -1, to: afterNext) ?? today,
                       calendar.date(byAdding: .day, value: 42, to: today) ?? today)
        var snapshot = ScheduleSnapshot(made: now)
        let hues = ProjectColor.hues(in: book)
        var day = first
        while day <= last {
            let items = Agenda.calendarItems(on: day, now: now, book: book, calendar: calendar)
                .filter { !$0.isBlock }
                .map { item in
                    ScheduleSnapshot.Item(title: item.title, start: item.slot?.start, end: item.slot?.end,
                                          isEvent: item.isEvent, isMust: item.isMust, isDone: item.isDone,
                                          color: ProjectColor.index(for: ProjectColor.key(for: item)),
                                          hue: ProjectColor.hue(for: ProjectColor.key(for: item), in: hues), routine: item.isRoutine ? true : nil)
                }
            if !items.isEmpty { snapshot.days[ScheduleSnapshot.key(day, calendar: calendar)] = items }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return snapshot
    }
}
