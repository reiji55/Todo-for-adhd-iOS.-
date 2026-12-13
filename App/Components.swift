import SwiftUI
import UIKit

/// The task-3days palette. A name always gets the same color, so a project's tag, its board card
/// and its blocks on the week grid read as one thing.
enum ProjectColor {
    private static let light = ProjectPalette.light
    private static let dark = ProjectPalette.dark

    /// FNV-1a over the normalized name: stable across launches and devices, unlike `hashValue`.
    static func index(for name: String) -> Int? {
        let key = BoardLink.normalized(name)
        guard !key.isEmpty else { return nil }
        var hash: UInt32 = 2_166_136_261
        for scalar in key.unicodeScalars { hash = (hash ^ scalar.value) &* 16_777_619 }
        return Int(hash % UInt32(Self.light.count))
    }

    /// Colors picked for projects, by normalized name; the store keeps this in step with the notebook.
    static var hues: [String: Double] = [:]

    static func hues(in book: Notebook) -> [String: Double] {
        var result: [String: Double] = [:]
        for project in book.projects { if let hue = project.hue { result[BoardLink.normalized(project.name)] = hue } }
        return result
    }

    /// The hue picked for a project, when one was.
    static func hue(for name: String, in hues: [String: Double] = hues) -> Double? {
        let key = BoardLink.normalized(name)
        guard !key.isEmpty else { return nil }
        return hues[key]
    }

    static func key(for item: AgendaItem) -> String {
        if !item.project.isEmpty { return item.project }
        return item.isEvent ? "予定:" + item.title : ""
    }

    static func color(for name: String) -> Color? {
        if let hue = hue(for: name) { return ProjectPalette.color(hue: hue) }
        guard let i = index(for: name) else { return nil }
        return Color(UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? Self.dark[i] : Self.light[i])
        })
    }

    /// The project color softened toward the background, as task-3days did for its cards (34% color).
    static func tint(for name: String, amount: Double = 0.34) -> Color {
        let hue = hue(for: name)
        guard let i = index(for: name) else { return Color(uiColor: .secondarySystemGroupedBackground) }
        return Color(UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let base = hue.map { ProjectPalette.rgb(hue: $0, dark: isDark) } ?? UIColor(rgb: isDark ? Self.dark[i] : Self.light[i])
            let paper = isDark ? UIColor(rgb: 0x1c1c1a) : UIColor.white
            return base.mixed(with: paper, amount: isDark ? amount * 0.8 : amount)
        })
    }
}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                  blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
    func mixed(with other: UIColor, amount: Double) -> UIColor {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = CGFloat(amount)
        return UIColor(red: r1 * t + r2 * (1 - t), green: g1 * t + g2 * (1 - t), blue: b1 * t + b2 * (1 - t), alpha: 1)
    }
}

extension TaskStore {
    /// Tasks linked to a board card take the card's color, so "TOEIC" and "TOEIC対策" match.
    func colorName(forProject project: String) -> String {
        project
    }

    /// The color of a thing: its project's; an event in no project takes one from its own name, so 休日 and
    /// 歯医者 differ in the month while every 休日 looks alike.
    func colorName(for item: AgendaItem) -> String { ProjectColor.key(for: item) }
}

extension View {
    /// Hands the store to a pushed screen itself. On iPad, when the window changes size (rotating, going to
    /// the app switcher) a navigation destination can be rebuilt without the environment of the screen
    /// that pushed it, and reading the store there would crash.
    func keepsStore() -> some View { environmentObject(TaskStore.shared) }
}

/// Time held for something else (sleep, work): a gray a step darker than what is around it, with fine
/// diagonal lines. Light and dark each have their own shades, so it reads the same on both.
struct HeldFill: View {
    var cornerRadius: CGFloat = 6

    static let base = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.21, green: 0.22, blue: 0.24, alpha: 1)
            : UIColor(red: 0.89, green: 0.90, blue: 0.92, alpha: 1)
    })
    static let line = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.09)
            : UIColor(red: 0.43, green: 0.46, blue: 0.50, alpha: 0.18)
    })
    /// Its name and time, written on it.
    static let label = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.78, green: 0.80, blue: 0.83, alpha: 1)
            : UIColor(red: 0.29, green: 0.31, blue: 0.35, alpha: 1)
    })

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Self.base)
            .overlay(Hatch(spacing: 7).stroke(Self.line, lineWidth: 2.5).clipShape(shape))
            .accessibilityHidden(true)
    }
}

/// Diagonal lines, used for finished blocks and for time held for something else (sleep, work).
struct Hatch: Shape {
    var spacing: CGFloat = 6
    var reversed = false
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = -rect.height
        while x < rect.width {
            if reversed {
                path.move(to: CGPoint(x: x + rect.height, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
            } else {
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x + rect.height, y: rect.maxY))
            }
            x += spacing
        }
        return path
    }
}

struct ProjectTag: View {
    @EnvironmentObject private var store: TaskStore
    let name: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(ProjectColor.color(for: store.colorName(forProject: name)) ?? .secondary).frame(width: 7, height: 7)
            Text(name).lineLimit(1)
        }.font(.caption).foregroundStyle(.secondary)
    }
}

extension Font {
    /// Times use the rounded face, a step bolder, so they stand out from titles as in task-3days.
    static let clock = Font.system(.caption, design: .rounded).weight(.semibold).monospacedDigit()
}

/// One compact row for a task or a day of a routine. Same shape for both, as asked.
@MainActor
/// More for a row's long press, from the screen it is on.
struct AgendaRowActions {
    var onMove: ((AgendaItem) -> Void)?
    var onCopy: ((AgendaItem) -> Void)?
    var offersDelete = false
}

private struct AgendaRowActionsKey: EnvironmentKey { static let defaultValue: AgendaRowActions? = nil }

extension EnvironmentValues {
    var agendaRowActions: AgendaRowActions? {
        get { self[AgendaRowActionsKey.self] }
        set { self[AgendaRowActionsKey.self] = newValue }
    }
}

struct AgendaRow: View {
    /// card: a filled card. timeline: no surface of its own, for the raised timeline panel.
    /// loose: a dotted outline, for things without a time that are not placed yet.
    /// raised: a card lifted off the page, for today's things in longer lists.
    enum Style { case card, timeline, loose, raised }
    @EnvironmentObject private var store: TaskStore
    @Environment(\.openGuide) private var openGuide
    @Environment(\.agendaRowActions) private var rowActions
    let item: AgendaItem
    var reason: String? = nil
    var showsTime = true
    var style: Style = .card
    var showsCheck = true
    var showsChildProgress = false
    /// In lists not split by day: the day it is planned for, as a small mark.
    var showsDay = false
    /// The task before and after it in its つながり, as arrows over its name (in place of the hint under it).
    var showsChainAround = false
    /// 今日へ at the end of the row, for a task not on today yet.
    var onToday: (() -> Void)? = nil
    let onOpen: (AgendaItem) -> Void

    private var task: TaskItem? {
        if case .task(let id) = item.source { return store.task(id) }
        return nil
    }

    /// The board card for the item's project, when there is a way to open it from here.
    private var guide: BoardCard? { openGuide == nil ? nil : store.linkedCard(forProject: item.project) }

    var body: some View {
        let done = item.isDone
        let task = self.task
        HStack(alignment: .center, spacing: 8) {
            if showsCheck { AgendaCheck(item: item) }
            RowButton { onOpen(item) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    if let reason {
                        Text(reason).font(.caption2.weight(.semibold)).foregroundStyle(Palette.accent)
                    }
                    HStack(spacing: 6) {
                        if showsTime, let slot = item.slot { Text(slot.label).font(.clock).foregroundStyle(.primary) }
                        if item.isRoutine {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.caption2).foregroundStyle(.secondary)
                                .accessibilityLabel("ルーティン")
                        }
                        if item.isEvent {
                            Image(systemName: "calendar").font(.caption2).foregroundStyle(Palette.accent)
                                .accessibilityLabel("イベント")
                            if item.slot == nil { Text("終日").font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
                        }
                        if item.isMust {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(Palette.must).accessibilityLabel("必須")
                        }
                        if showsDay, !done, let day = task?.plannedAt {
                            Text(DayMark.text(day)).font(.caption2.weight(.semibold)).foregroundStyle(Palette.accent)
                                .monospacedDigit()
                        }
                        if let period = task?.period, !done {
                            Text("期間 \(period.text())").font(.caption2.weight(.semibold)).foregroundStyle(Palette.accent)
                                .monospacedDigit()
                        } else if let deadline = task?.deadline, !done {
                            Text("締切 \(deadline.shortDay)").font(.caption2.weight(.semibold)).foregroundStyle(Palette.must)
                        }
                        if !item.project.isEmpty { ProjectTag(name: item.project) }
                        // An event with 関連タスク: how many are done.
                        if item.isEvent, let task {
                            let related = store.notebook.relatedTasks(of: task.id)
                            if !related.isEmpty {
                                Text("関連タスク \(related.filter(\.isComplete).count)/\(related.count)")
                                    .font(.caption2.weight(.bold)).foregroundStyle(Palette.accent).monospacedDigit()
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Capsule().fill(Palette.accent.opacity(0.12)))
                            }
                        }
                        if let task, let progress = store.notebook.listProgress(of: task) {
                            Label("\(progress.done)/\(progress.total)", systemImage: "checklist")
                                .font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.accent)
                                .accessibilityLabel("リスト \(progress.done)/\(progress.total)")
                        }
                    }
                    // A task for an event says which: "京都旅行のタスク".
                    if let task, let event = store.notebook.event(of: task) {
                        Label("\(event.title)のタスク", systemImage: "calendar")
                            .font(.caption2.weight(.semibold)).foregroundStyle(Palette.accent).lineLimit(1)
                    }
                    // A piece of a bigger task says which, and how far that task has come.
                    if let parent = task?.parentID.flatMap({ store.task($0) }) {
                        let pieces = store.children(of: parent.id)
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.turn.down.right")
                            Text(parent.title).lineLimit(1)
                            if parent.isMust {
                                Image(systemName: "star.fill").foregroundStyle(Palette.must).accessibilityLabel("必須")
                            }
                            if !showsChildProgress { Text("\(pieces.filter(\.isComplete).count)/\(pieces.count)").monospacedDigit() }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ProjectColor.color(for: store.colorName(forProject: parent.project)) ?? Palette.accent)
                    }
                    if showsChainAround, let task, task.parentID == nil { ChainAround(task: task) }
                    // ★ (something that cannot be dropped) in bold, in the color of must.
                    Text(item.title).font(.body.weight(item.isMust && !done ? .bold : .medium))
                        .strikethrough(done).foregroundStyle(done ? Color.secondary : item.isMust ? Palette.must : Color.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if showsChildProgress, let task {
                        let parentID = task.parentID ?? task.id
                        let children = store.children(of: parentID)
                        if !children.isEmpty { ChildProgressView(children: children).padding(.top, 3) }
                    }
                    if !done, let task, let next = store.notebook.nextChild(of: task.id) {
                        Text("次：\(next.title)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !showsChainAround, let task, task.parentID == nil { ChainHint(task: task) }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            // The method of a routine (or a task) one tap away, at the end of its row.
            if let card = guide, let openGuide { GuideBookButton(card: card) { openGuide(card.id) } }
            if let onToday, !done {
                Button(action: onToday) {
                    Text("今日へ").font(.caption.weight(.bold)).foregroundStyle(Palette.accent)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .overlay(Capsule().strokeBorder(Palette.accent, lineWidth: 1.2))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("「\(item.title)」を今日に入れる")
                .accessibilityIdentifier("toToday")
            }
        }
        .padding(.vertical, 9).padding(.leading, style == .timeline ? 0 : showsCheck ? 6 : 12)
        .padding(.trailing, style == .timeline || guide != nil ? 4 : 10)
        .background { surface }
        .overlay(alignment: .leading) {
            if style != .timeline, let color = ProjectColor.color(for: store.colorName(for: item)) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3).padding(.vertical, 10)
            }
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14))
        .opacity(done ? 0.5 : 1)
        .animation(.easeOut(duration: 0.2), value: done)
        .contextMenu { menu }
        // Any task or event, done or not, slides aside to delete (with 取り消す after). Not a routine row
        // (one day of something that repeats), and not in a day's timetable, where the day is laid out.
        .swipeToDelete(enabled: task != nil && style != .timeline && style != .loose) { if let task { store.delete(task.id) } }
    }

    @ViewBuilder private var surface: some View {
        switch style {
        case .card: RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .secondarySystemGroupedBackground))
        case .raised: RaisedCardBackground()
        case .timeline: Color.clear
        case .loose:
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Palette.accent.opacity(0.4), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
        }
    }

    /// A long press offers checking off (or undoing it); opening is a tap, deleting a slide. Where the screen
    /// offers more (the month: another day, copies, deleting), those come after.
    @ViewBuilder private var menu: some View {
        if item.isRoutine && store.isTiming(item) {
            Button("計測をやめる（完了にしない）", systemImage: "stop") { store.cancelRoutineTimer() }
        }
        if !item.isBlock {
            Button(item.isDone ? "未完了に戻す" : "完了にする", systemImage: item.isDone ? "arrow.uturn.backward" : "checkmark") {
                store.toggle(item)
            }
        }
        if item.isRoutine && !item.isDone {
            Button("この日だけ休む", systemImage: "moon.zzz") { store.skipRoutine(item) }
        }
        if let onMove = rowActions?.onMove {
            Button("日付を変更", systemImage: "calendar") { onMove(item) }
        }
        if let task, let onCopy = rowActions?.onCopy {
            Button("複数の日付にコピー", systemImage: "plus.square.on.square") { onCopy(item) }
            if rowActions?.offersDelete == true {
                Button("削除", systemImage: "trash", role: .destructive) { store.delete(task.id) }
            }
        }
    }
}

/// Existing completion/start control shared by list rows and the timetable rail. Moving the same
/// control onto the rail removes duplicate markers without changing its behavior or 44pt hit area.
@MainActor
struct AgendaCheck: View {
    @EnvironmentObject private var store: TaskStore
    @Environment(\.startRoutine) private var startRoutine
    let item: AgendaItem
    private var task: TaskItem? {
        if case .task(let id) = item.source { return store.task(id) }
        return nil
    }

    @ViewBuilder var body: some View {
        if item.isEvent {
            // A square box tells an event from a task; checking it only records that it happened.
            RowButton { store.toggle(item) } label: {
                Image(systemName: item.isDone ? "checkmark.square.fill" : "square").font(.title2).frame(width: 44, height: 44)
            }.buttonStyle(.plain).foregroundStyle(Palette.accent)
                .accessibilityLabel(item.isDone ? "\(item.title)の済んだ印を外す" : "\(item.title)に済んだ印を付ける")
        } else if item.isBlock {
            Hatch(spacing: 4).stroke(Color.secondary.opacity(0.6), lineWidth: 1)
                .frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: 5))
                .frame(width: 44, height: 44).accessibilityLabel("時間を押さえているだけの予定")
        } else if item.isRoutine && !item.isDone {
            // ▶ starts the routine's timer and opens its focus screen; while it runs, the dial reopens it.
            if store.isTiming(item), let run = store.routineRun {
                RowButton { if let startRoutine { startRoutine(item) } else { store.finishRoutineTimer() } } label: {
                    ElapsedTimer(start: run.startedAt, minutes: plannedMinutes(item.slot), size: 30).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.title)を計測中。集中画面を開く")
            } else {
                RowButton { if let startRoutine { startRoutine(item) } else { store.startRoutineTimer(item) } } label: { playMark }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.title)を始める")
            }
        } else if let task, store.hasChildren(task.id) {
            // A task in pieces is finished through its pieces; here it only shows how far it has come.
            let pieces = store.children(of: task.id)
            ProgressRing(done: pieces.filter(\.isComplete).count, total: pieces.count, size: 28)
                .frame(width: 44, height: 44)
        } else {
            RowButton { store.toggle(item) } label: {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle").font(.title2).frame(width: 44, height: 44)
            }.buttonStyle(.plain).foregroundStyle(Palette.accent)
                .accessibilityLabel(item.isDone ? "\(item.title)を未完了に戻す" : "\(item.title)を完了")
        }
    }

    private var playMark: some View {
        Image(systemName: "play.fill").font(.subheadline.weight(.bold)).foregroundStyle(Palette.accent)
            .frame(width: 32, height: 32).background(Circle().fill(Palette.accent.opacity(0.14)))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

}

/// Starting a routine from a row: its timer starts and its focus screen opens.
struct StartRoutineAction {
    let handler: (AgendaItem) -> Void
    func callAsFunction(_ item: AgendaItem) { handler(item) }
}

private struct StartRoutineKey: EnvironmentKey { static let defaultValue: StartRoutineAction? = nil }
extension EnvironmentValues {
    var startRoutine: StartRoutineAction? {
        get { self[StartRoutineKey.self] }
        set { self[StartRoutineKey.self] = newValue }
    }
}

/// A button in a row that can be slid aside: the finger lifting after a slide must not press it.
struct RowButton<Label: View>: View {
    @Environment(\.rowSwiping) private var swiping
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: { if !swiping { action() } }, label: label)
    }
}

/// A card lifted off the page, lit from the top left (the soft, raised look of the timeline panel).
struct RaisedCardBackground: View {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = 14

    var body: some View {
        let dark = scheme == .dark
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .shadow(color: dark ? .black.opacity(0.65) : Color(red: 0.36, green: 0.42, blue: 0.48).opacity(0.34), radius: 8, x: 4, y: 5)
            .shadow(color: dark ? Color.white.opacity(0.07) : .white, radius: 6, x: -3, y: -3)
    }
}

/// The small round ⊕ in the lower right. It first asks which kind of thing to add.
struct FloatingAddButton: View {
    let onPick: (AddKind) -> Void
    var body: some View {
        Menu {
            ForEach(AddKind.allCases) { kind in
                Button { onPick(kind) } label: {
                    Label { Text(kind.title); Text(kind.detail) } icon: { Image(systemName: kind.icon) }
                }
            }
        } label: {
            // Lighter and see-through, so a block or row underneath still shows.
            Image(systemName: "plus").font(.title3.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Palette.accent.opacity(0.7)))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("追加する")
        .accessibilityHint("タスク・イベント・ルーティン・アイデアから選びます")
    }
}

extension View {
    /// Keeps the add button clear of the last row by reserving its space at the bottom.
    func floatingAdd(_ onPick: @escaping (AddKind) -> Void) -> some View {
        safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
            FloatingAddButton(onPick: onPick).tutorialSpot(.addButton, circle: true)
                .padding(.trailing, 20).padding(.bottom, 10)
        }
    }
}

/// Mood for suggestions, kept for the rest of the day and reset the next morning.
enum EnergyMemory {
    static func load(now: Date = Date()) -> Energy {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "energyDay") == DayKey.of(now),
              let raw = defaults.string(forKey: "energy"), let energy = Energy(rawValue: raw) else { return .any }
        return energy
    }
    static func save(_ energy: Energy, now: Date = Date()) {
        UserDefaults.standard.set(energy.rawValue, forKey: "energy")
        UserDefaults.standard.set(DayKey.of(now), forKey: "energyDay")
    }

    /// The free stretch (`FreeStretch.key`) the condition was last chosen in. The key holds the day, so
    /// the next morning asks again.
    static func chosenFor() -> String? { UserDefaults.standard.string(forKey: "energyChosenFor") }
    static func markChosen(_ key: String) { UserDefaults.standard.set(key, forKey: "energyChosenFor") }
}

/// A row that slides left to show a delete button behind it, for things that are finished and only
/// in the way. A tap on the slid row slides it back.
private struct RowSwipingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var rowSwiping: Bool {
        get { self[RowSwipingKey.self] }
        set { self[RowSwipingKey.self] = newValue }
    }
}

private struct SwipeToDelete: ViewModifier {
    var enabled = true
    let onDelete: () -> Void
    @State private var offset: CGFloat = 0
    @State private var settled: CGFloat = 0
    @State private var swiping = false
    private let reveal: CGFloat = 80

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { slidable(content) } else { content }
    }

    private func slidable(_ content: Content) -> some View {
        content
            // The whole row answers a swipe, its empty stretches included, not only its text and buttons.
            .contentShape(Rectangle())
            .environment(\.rowSwiping, swiping || settled < 0)
            .overlay {
                if settled < 0 {
                    Color.clear.contentShape(Rectangle()).onTapGesture { close() }
                }
            }
            .offset(x: offset)
            .background(alignment: .trailing) {
                Button(role: .destructive) {
                    close()
                    onDelete()
                } label: {
                    Image(systemName: "trash.fill").font(.title3).foregroundStyle(.white)
                        .frame(width: reveal - 10).frame(maxHeight: .infinity)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .opacity(min(1, -offset / 30))
                .accessibilityLabel("完全に削除")
            }
            // Alongside the scroll view's own drag, and only for sideways movement.
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard swiping || abs(value.translation.width) > abs(value.translation.height) * 1.1 else { return }
                        swiping = true
                        offset = min(0, max(-reveal * 1.5, settled + value.translation.width))
                    }
                    .onEnded { value in
                        let end = settled + value.predictedEndTranslation.width
                        withAnimation(.snappy(duration: 0.25)) { offset = end < -reveal / 2 ? -reveal : 0 }
                        settled = offset
                        // The row's own tap lands as the finger lifts; keep it held off until then.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { swiping = false }
                    }
            )
            .accessibilityAction(named: "完全に削除", onDelete)
    }

    private func close() {
        withAnimation(.snappy(duration: 0.25)) { offset = 0 }
        settled = 0
    }
}

/// A button inside a row that slides to delete: a swipe across it does not count as a tap.
struct SwipeAwareButton<Label: View>: View {
    @Environment(\.rowSwiping) private var swiping
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button { if !swiping { action() } } label: { label() }
            .buttonStyle(.plain)
    }
}

extension View {
    func swipeToDelete(enabled: Bool = true, _ onDelete: @escaping () -> Void) -> some View {
        modifier(SwipeToDelete(enabled: enabled, onDelete: onDelete))
    }
}

/// A sentence on how a screen or a field works. It shows only in demo mode, where someone is learning
/// the app with samples; in everyday use the screens stay quiet. Empty states, warnings, confirmations
/// and the settings screen keep their text.
private struct OnlyInDemo: ViewModifier {
    @EnvironmentObject private var store: TaskStore

    @ViewBuilder func body(content: Content) -> some View {
        if store.isDemo { content }
    }
}

extension View {
    func onlyInDemo() -> some View { modifier(OnlyInDemo()) }
}

/// A day as a small mark on a row: 今日, 明日, or "11/18（水）".
enum DayMark {
    static func text(_ day: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(day) { return "今日" }
        if calendar.isDateInTomorrow(day) { return "明日" }
        if calendar.isDateInYesterday(day) { return "昨日" }
        return day.formatted(.dateTime.month(.defaultDigits).day().weekday(.abbreviated))
    }
}
