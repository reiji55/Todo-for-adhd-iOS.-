import SwiftUI

/// A trial, in the developer edition only and behind a switch in 設定: the Eisenhower matrix, made from what
/// Horme already holds (★ for important, a deadline within the 締切・★ window for urgent). Nothing new is
/// saved; turning the switch off puts the screens back as they were.
enum MatrixLab {
    static let key = "horme.lab.matrix"

    static var isOn: Bool { Edition.full && UserDefaults.standard.bool(forKey: key) }

    /// The 締切・★ window of すべて (days; 0 for every deadline), 7 until it is changed there.
    static var windowDays: Int { UserDefaults.standard.object(forKey: "deadlineWindowDays") as? Int ?? 7 }

    /// The box a pick on いま falls in, by its task (a piece goes by the task it is a piece of).
    static func quadrant(of pick: NowPick, in book: Notebook) -> Quadrant? {
        guard case .task(let id) = pick.item.source else { return nil }
        let owner = pick.parentID.flatMap { parentID in book.tasks.first { $0.id == parentID } } ?? book.tasks.first { $0.id == id }
        return owner.map { quadrant(of: $0, in: book, windowDays: windowDays) }
    }

    #if DEBUG
    /// Screenshot runs: -uiMatrix turns the trial on (and -uiAllMatrix shows すべて as the four boxes); any
    /// other run with -ui arguments turns it off again, so the captures after it are as usual.
    static func applyArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains(where: { $0.hasPrefix("-ui") }) else { return }
        let defaults = UserDefaults.standard
        let on = arguments.contains("-uiMatrix")
        defaults.set(on, forKey: key)
        if on && arguments.contains("-uiAllMatrix") { defaults.set("マトリクス", forKey: "allTasksOrder") }
        else if defaults.string(forKey: "allTasksOrder") == "マトリクス" { defaults.set("プロジェクト別", forKey: "allTasksOrder") }
    }
    #endif

    enum Quadrant: Int, CaseIterable, Identifiable {
        case doNow, plan, quick, later
        var id: Int { rawValue }

        var title: String {
            switch self {
            case .doNow: return "すぐやる"
            case .plan: return "計画してやる"
            case .quick: return "さっと片付け"
            case .later: return "あとで・手放す"
            }
        }
        var detail: String {
            switch self {
            case .doNow: return "★あり・締切が近い"
            case .plan: return "★あり・締切まだ"
            case .quick: return "★なし・締切が近い"
            case .later: return "★なし・締切なし"
            }
        }
        var symbol: String {
            switch self {
            case .doNow: return "flame.fill"
            case .plan: return "leaf.fill"
            case .quick: return "bolt.fill"
            case .later: return "cloud"
            }
        }
        var color: Color {
            switch self {
            case .doNow: return Color(red: 0.76, green: 0.34, blue: 0.12)
            case .plan: return Color(red: 0.18, green: 0.48, blue: 0.37)
            case .quick: return Color(red: 0.69, green: 0.54, blue: 0.12)
            case .later: return Color.secondary
            }
        }
        var isImportant: Bool { self == .doNow || self == .plan }
    }

    /// Where a task falls: ★ (its own, or its task's) and a deadline (its own, else its project's) within the window.
    static func quadrant(of task: TaskItem, in book: Notebook, windowDays: Int, now: Date = Date()) -> Quadrant {
        let calendar = Calendar.current
        let due = task.deadline ?? book.projectDeadline(for: task)
        let urgent: Bool
        if let due {
            if windowDays <= 0 { urgent = true } else {
                let limit = calendar.date(byAdding: .day, value: windowDays, to: calendar.startOfDay(for: now)) ?? now
                urgent = calendar.startOfDay(for: due) <= limit
            }
        } else {
            urgent = false
        }
        switch (task.isMust, urgent) {
        case (true, true): return .doNow
        case (true, false): return .plan
        case (false, true): return .quick
        case (false, false): return .later
        }
    }
}

// MARK: - いま: どれから片付ける？

/// In place of 今の調子 while the trial is on: which box to start from. The boxes take the place of 負荷, so
/// nothing is narrowed by it; each choice only puts what is offered in another order (おまかせ: Horme's own).
enum NowApproach: String, CaseIterable, Identifiable {
    case urgent, important, light, auto
    var id: String { rawValue }

    var label: String {
        switch self {
        case .urgent: return "急ぎから"
        case .important: return "大事なことから"
        case .light: return "さっと片付けから"
        case .auto: return "おまかせ"
        }
    }
    var shortLabel: String {
        switch self {
        case .urgent: return "急ぎ"
        case .important: return "大事"
        case .light: return "さっと"
        case .auto: return "おまかせ"
        }
    }
    var detail: String {
        switch self {
        case .urgent: return "締切が近い順"
        case .important: return "★を、締切の前に"
        case .light: return "★なし・締切が近いもの"
        case .auto: return "Hormeが選ぶ"
        }
    }
    var symbol: String {
        switch self {
        case .urgent: return "flame.fill"
        case .important: return "leaf.fill"
        case .light: return "bolt.fill"
        case .auto: return "dice"
        }
    }
    var color: Color {
        switch self {
        case .urgent: return MatrixLab.Quadrant.doNow.color
        case .important: return MatrixLab.Quadrant.plan.color
        case .light: return MatrixLab.Quadrant.quick.color
        case .auto: return Color.secondary
        }
    }
    /// The condition it stands for: none, now that the boxes take the place of 負荷.
    var energy: Energy { .any }

    // Kept for the day, as the condition is.
    static func load(now: Date = Date()) -> NowApproach {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "approachDay") == DayKey.of(now),
              let raw = defaults.string(forKey: "approach"), let approach = NowApproach(rawValue: raw) else { return .auto }
        return approach
    }
    static func save(_ approach: NowApproach, now: Date = Date()) {
        UserDefaults.standard.set(approach.rawValue, forKey: "approach")
        UserDefaults.standard.set(DayKey.of(now), forKey: "approachDay")
    }

    /// What is on now and what must be done stay in front; the free choices behind them are put in this order.
    func ordered(_ picks: [NowPick], in book: Notebook) -> [NowPick] {
        guard self != .auto else { return picks }
        let fixed = picks.filter { $0.kind != .candidate }
        let free = picks.enumerated().filter { $0.element.kind == .candidate }
        func due(_ pick: NowPick) -> Date {
            guard case .task(let id) = pick.item.source, let task = book.tasks.first(where: { $0.id == id }) else { return .distantFuture }
            let parent = pick.parentID.flatMap { parentID in book.tasks.first { $0.id == parentID } }
            return task.deadline ?? parent?.deadline ?? book.projectDeadline(for: parent ?? task) ?? .distantFuture
        }
        // さっと片付けから: the box of small urgent things first, then the others in the matrix's order.
        func box(_ pick: NowPick) -> Int { MatrixLab.quadrant(of: pick, in: book).map { [1, 2, 0, 3][$0.rawValue] } ?? 4 }
        let sorted = free.sorted { a, b in
            if self == .important, a.element.isMust != b.element.isMust { return a.element.isMust }
            if self == .light, box(a.element) != box(b.element) { return box(a.element) < box(b.element) }
            let (da, db) = (due(a.element), due(b.element))
            return da != db ? da < db : a.offset < b.offset
        }
        return fixed + sorted.map(\.element)
    }
}

/// The box a task is in, where 負荷 was shown: its mark and name, in its color.
struct QuadrantBadge: View {
    let quadrant: MatrixLab.Quadrant

    // The same size as the 負荷 badge it stands in for: one line, 30pt high, the mark small beside the name.
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: quadrant.symbol).font(.system(size: 11, weight: .bold))
            Text(quadrant.title).font(.caption.weight(.bold)).lineLimit(1)
        }
        .foregroundStyle(quadrant.color)
        .padding(.horizontal, 11).frame(minHeight: 30)
        .background(quadrant.color.opacity(0.12), in: Capsule())
        .fixedSize()
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("マトリクス：\(quadrant.title)")
    }
}

/// The four ways to start, two to a row.
struct ApproachChoices: View {
    var except: NowApproach? = nil
    let onChoose: (NowApproach) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(NowApproach.allCases.filter { $0 != except }) { approach in
                Button { onChoose(approach) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(approach.label, systemImage: approach.symbol).font(.subheadline.weight(.heavy))
                            .foregroundStyle(approach.color)
                        Text(approach.detail).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                    .padding(.horizontal, 12)
                    .background(approach.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("どれから：\(approach.label)")
            }
        }
    }
}

// MARK: - すべて: the four boxes

/// The open tasks in four boxes. A task held and dropped on the upper row gets ★, on the lower row loses it;
/// its deadline stays as it is.
@MainActor
struct MatrixBoard: View {
    @EnvironmentObject private var store: TaskStore
    let tasks: [TaskItem]
    let windowDays: Int
    let onOpen: (AgendaItem) -> Void
    @State private var targeted: MatrixLab.Quadrant?

    var body: some View {
        let book = store.notebook
        let groups = Dictionary(grouping: tasks) { MatrixLab.quadrant(of: $0, in: book, windowDays: windowDays) }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(windowDays > 0 ? "締切が\(windowDays)日以内" : "締切あり").font(.caption2.weight(.bold))
                Spacer()
                Text("締切まだ・なし").font(.caption2.weight(.bold))
            }
            .foregroundStyle(.secondary).padding(.horizontal, 4)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach([MatrixLab.Quadrant.doNow, .plan, .quick, .later]) { quadrant in
                    box(quadrant, tasks: (groups[quadrant] ?? []).sorted { ($0.deadline ?? .distantFuture, $0.createdAt) < ($1.deadline ?? .distantFuture, $1.createdAt) })
                }
            }
            Text("★と締切から自動で分かれます。上の段へドラッグすると★が付き、下の段へ動かすと外れます。")
                .font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }

    private func box(_ quadrant: MatrixLab.Quadrant, tasks: [TaskItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Label(quadrant.title, systemImage: quadrant.symbol).font(.caption.weight(.heavy)).foregroundStyle(quadrant.color)
                Spacer(minLength: 0)
                Text("\(tasks.count)").font(.caption.weight(.heavy)).foregroundStyle(quadrant.color)
            }
            Text(quadrant.detail).font(.system(size: 9.5)).foregroundStyle(.secondary)
            if tasks.isEmpty {
                Text("なし").font(.caption2).foregroundStyle(.tertiary).padding(.vertical, 6)
            }
            ForEach(tasks) { task in
                Button { onOpen(AgendaItem(task: task)) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: task.isComplete ? "checkmark.circle.fill" : "circle").font(.caption2).foregroundStyle(.secondary)
                        Text((task.isMust ? "★" : "") + task.title).font(.caption.weight(.bold)).lineLimit(2)
                            .strikethrough(task.isComplete)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .draggable(task.id.uuidString)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(quadrant.color.opacity(targeted == quadrant ? 0.24 : 0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if targeted == quadrant {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(quadrant.color, lineWidth: 2)
            }
        }
        .dropDestination(for: String.self) { ids, _ in
            let important = quadrant.isImportant
            for raw in ids {
                guard let id = UUID(uuidString: raw), let task = store.task(id), task.isMust != important else { continue }
                store.change(id) { $0.isMust = important }
            }
            return true
        } isTargeted: { inside in
            targeted = inside ? quadrant : (targeted == quadrant ? nil : targeted)
        }
    }
}
