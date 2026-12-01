import SwiftUI

/// The guided first run: three pictures of what Horme is for, then, in demo mode with a few practice tasks
/// whose names say what to do with them, the screen dims around the place to try and a balloon beside it says
/// what to do. The step moves on by itself once it has been done (or with 次へ). It starts by itself the first
/// time Horme opens with nothing in it, picks up where it was left if Horme was closed half way, and スキップ ends
/// it at once, demo and all.
@MainActor
final class Tutorial: ObservableObject {
    static let shared = Tutorial()

    enum Step: Int, CaseIterable {
        case add, now, timetable, week, pieces, idea, list, project, finish

        var tab: RootView.Tab {
            switch self {
            case .add, .now, .timetable, .finish: return .today
            case .week: return .week
            case .pieces: return .all
            case .idea, .list: return .ideas
            case .project: return .board
            }
        }

        /// What glows once the person is on the step's tab.
        var spot: Spot? {
            switch self {
            case .add: return .addButton
            case .now: return .nowCard
            case .timetable: return .timetableLink
            case .idea, .list, .project: return .contextAdd
            default: return nil
            }
        }

        var title: String {
            switch self {
            case .add: return "⊕ からタスクを足す"
            case .now: return "「いま」の1つに取りかかる"
            case .timetable: return "今日の時間割を見る"
            case .week: return "週の画面で予定を動かす"
            case .pieces: return "大きいことは小さく分ける"
            case .idea: return "思いつきはアイデアに"
            case .list: return "具体的なものはリストに"
            case .project: return "目標はプロジェクトに"
            case .finish: return "これで一通りです"
            }
        }

        var detail: String {
            switch self {
            case .add: return "右下の ⊕ をタップして、やることを1つ書いてみましょう。タイトルだけで足せます。"
            case .now: return "「いま」には、次にやることが1つだけ出ます。「始める」を押して、終わったら完了にしてみましょう。"
            case .timetable: return "「今日の流れ」をタップすると、一日の予定と空き時間が時間割で見えます。"
            case .week: return "「練習：長押しして別の日へ動かす」を長押しして、別の日や時間帯の棚へ動かしてみましょう。"
            case .pieces: return "「練習：開いて子タスクに分ける」をタップして開き、子タスクを1つ書いてみましょう。何から始めるかがはっきりします。"
            case .idea: return "右下の ＋ から、思いついたことを1つ書き留めましょう。やると決めたらタスクにできます。"
            case .list: return "上で「リスト」に切り替えて、右下の ＋ からリストを作り、項目を1つ足してみましょう。"
            case .project: return "「ボード」の右下の ＋ からプロジェクトを作ってみましょう。目標までの道のりが山で見えます。"
            case .finish: return "「はじめる」で、ここで試した内容は消えて、まっさらな状態から始まります。もう少し触りたいときは、このまま続けられます。"
            }
        }
    }

    enum Spot: Hashable {
        case addButton, nowCard, timetableLink
        /// The ＋ at the lower right of ストック and ボード.
        case contextAdd
        case tab(RootView.Tab)
    }

    /// Things the screens tell the tutorial about; changes to the data it sees for itself.
    enum Event { case timetableOpened, projectOpened }

    /// The step shown, nil while the tutorial is not running.
    @Published private(set) var step: Step?
    /// A moment of "できました" before the next step comes.
    @Published private(set) var done = false
    /// The three pictures before the first step.
    @Published var showsIntro = false
    /// Where on the screen each place to try is, as the screens report it while it is lit.
    @Published private(set) var spotFrames: [Spot: CGRect] = [:]

    func place(_ spot: Spot, at frame: CGRect?) {
        guard spotFrames[spot] != frame else { return }
        if let frame { spotFrames[spot] = frame } else { spotFrames[spot] = nil }
    }

    private var baseline = Counts()
    private static let stepKey = "horme.tutorial.step"
    private static let finishedKey = "horme.tutorial.finished"

    var isRunning: Bool { step != nil }

    /// What glows on the screen now: the tab to go to, or, on that tab, the place to try.
    func spot(on tab: Int) -> Spot? {
        guard let step, !done, step != .finish else { return nil }
        // The ⊕ is on すべて, 週 and 今日 alike: whichever of them is in front, it is the ⊕ that glows.
        if step == .add, [RootView.Tab.all, .week, .today].map(\.rawValue).contains(tab) { return .addButton }
        return tab == step.tab.rawValue ? step.spot : .tab(step.tab)
    }

    /// A tab to bring to the front, asked of the screen when the tutorial starts.
    @Published var tabRequest: RootView.Tab?

    /// The first time Horme opens with nothing in it, or when it was closed half way through.
    func startIfNeeded(store: TaskStore) {
        let defaults = UserDefaults.standard
        #if DEBUG
        // For the screenshot of the first step.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiTutorialIntro") { begin(at: .add, store: store); showsIntro = true; return }
        if let index = arguments.firstIndex(of: "-uiTutorialStep"), index + 1 < arguments.count,
           let number = Int(arguments[index + 1]), let step = Step(rawValue: number) {
            begin(at: step, store: store); return
        }
        if arguments.contains("-uiTutorial") { begin(at: .add, store: store); return }
        #endif
        guard !isRunning, !defaults.bool(forKey: Self.finishedKey), !store.loadFailed else { return }
        // Tests and screenshots start Horme with their own arguments and their own data.
        guard !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-ui") }) else { return }
        guard store.realNotebook.isEmpty else {
            // Someone who already has their own things does not need the samples.
            defaults.set(true, forKey: Self.finishedKey)
            return
        }
        let saved = Step(rawValue: defaults.integer(forKey: Self.stepKey)) ?? .add
        begin(at: saved, store: store)
        // The pictures come first, the first time only; picking up half way goes straight on.
        if saved == .add { showsIntro = true }
    }

    /// From the start, from 設定.
    func restart(store: TaskStore) {
        begin(at: .add, store: store)
        showsIntro = true
        // After begin: ending a demo already running marks the tutorial finished on the way.
        UserDefaults.standard.set(false, forKey: Self.finishedKey)
    }

    private func begin(at first: Step, store: TaskStore) {
        // Empty, not the samples: a sample event or routine at this hour would hold the いま card.
        if store.isDemo { store.endDemo() }
        store.startDemo(samples: false)
        store.addPracticeTasks(Self.practice(now: Date()))
        tabRequest = first.tab
        show(first, book: store.notebook)
    }

    /// Practice tasks whose names say what to try with them: one with a time today to move to another day
    /// (the week step), and one to split into pieces (the すべて step).
    static func practice(now: Date) -> [TaskItem] {
        let calendar = Calendar.current
        let hour = min(21, calendar.component(.hour, from: now) + 2)
        return [
            TaskItem(title: "練習：長押しして別の日へ動かす", plannedAt: now, scheduledTime: "\(hour):00-\(hour):30", effort: .light),
            TaskItem(title: "練習：開いて子タスクに分ける", effort: .medium)
        ]
    }

    /// スキップ, or demo mode ended another way: the tutorial is over and does not come back by itself.
    func stop(store: TaskStore) {
        guard isRunning else { return }
        finish()
        store.endDemo()
    }

    /// はじめる on the last card: the samples go and the person's own Horme starts.
    func complete(store: TaskStore) {
        finish()
        store.endDemo()
    }

    /// もう少し触る: the card goes; demo mode stays until it is ended as usual.
    func keepPlaying() { finish() }

    /// 次へ, for a step the person would rather not try.
    func next(book: Notebook) {
        guard let step, let following = Step(rawValue: step.rawValue + 1) else { return }
        show(following, book: book)
    }

    /// Demo mode was ended from its own bar or from 設定.
    func demoEnded() {
        if isRunning { finish() }
    }

    func report(_ event: Event) {
        switch (step, event) {
        case (.timetable?, .timetableOpened), (.project?, .projectOpened): markDone()
        default: break
        }
    }

    /// Every change to the data: does it show the step was done?
    func notebookChanged(_ book: Notebook) {
        guard let step, !done else { return }
        let now = Counts(book)
        let achieved: Bool
        switch step {
        case .add: achieved = now.tasks > baseline.tasks
        case .now: achieved = now.completed > baseline.completed
        case .week: achieved = now.moved(from: baseline)
        case .pieces: achieved = now.pieces > baseline.pieces
        case .idea: achieved = now.ideas > baseline.ideas
        case .list: achieved = now.items > baseline.items
        case .project: achieved = now.projects > baseline.projects
        case .timetable, .finish: achieved = false
        }
        if achieved { markDone() } else { baseline.keepUp(with: now, during: step) }
    }

    private func markDone() {
        guard let step, !done else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.snappy) { done = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            guard let self, self.step == step, self.done else { return }
            guard let following = Step(rawValue: step.rawValue + 1) else { self.finish(); return }
            self.show(following, book: TaskStore.shared.notebook)
        }
    }

    private func show(_ next: Step, book: Notebook) {
        baseline = Counts(book)
        // Moving a thing is done on the week's shelves, not in the month.
        if next == .week { UserDefaults.standard.set(false, forKey: "horme.calendarMonth") }
        UserDefaults.standard.set(next.rawValue, forKey: Self.stepKey)
        withAnimation(.snappy) {
            done = false
            step = next
        }
    }

    private func finish() {
        showsIntro = false
        UserDefaults.standard.set(true, forKey: Self.finishedKey)
        UserDefaults.standard.removeObject(forKey: Self.stepKey)
        withAnimation(.snappy) {
            step = nil
            done = false
        }
    }

    /// What a step looks for, counted when it begins.
    private struct Counts {
        var tasks = 0, completed = 0, pieces = 0, ideas = 0, items = 0, projects = 0
        /// Each task's day and time, to see one moved.
        var places: [UUID: String] = [:]

        init() {}
        init(_ book: Notebook) {
            tasks = book.tasks.count
            completed = book.tasks.filter(\.isComplete).count
            pieces = book.tasks.filter { $0.parentID != nil }.count
            ideas = book.ideas.count
            items = book.listItems.count
            projects = book.projects.count
            places = Dictionary(uniqueKeysWithValues: book.tasks.map { ($0.id, Self.place($0)) })
        }

        static func place(_ task: TaskItem) -> String {
            "\(task.plannedAt.map { DayKey.of($0) } ?? "-") \(task.scheduledTime)"
        }

        /// A task that was already there now has another day or time.
        func moved(from before: Counts) -> Bool {
            places.contains { id, place in before.places[id].map { $0 != place } ?? false }
        }

        /// Things removed along the way (a deleted task, an idea made into a task) lower the counts the step
        /// is waiting to see rise.
        mutating func keepUp(with now: Counts, during step: Step) {
            tasks = min(tasks, now.tasks); completed = min(completed, now.completed); pieces = min(pieces, now.pieces)
            ideas = min(ideas, now.ideas); items = min(items, now.items); projects = min(projects, now.projects)
            if step == .week {
                // A task added during the step is not a move.
                for (id, place) in now.places where places[id] == nil { places[id] = place }
            }
        }
    }
}

/// The strip under the title bar while the tutorial runs, in place of the demo-mode bar: how far along it is,
/// 次へ and スキップ. What to do is said in a balloon beside the place to try (TutorialSpotlight).
@MainActor
struct TutorialCard: View {
    @EnvironmentObject private var store: TaskStore
    @ObservedObject var tutorial = Tutorial.shared
    let step: Tutorial.Step

    var body: some View {
        let total = Tutorial.Step.allCases.count - 1
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(0..<total, id: \.self) { index in
                    Capsule().fill(Color.white.opacity(index < step.rawValue || (index == step.rawValue && tutorial.done) ? 0.95
                                                       : (index == step.rawValue ? 0.6 : 0.28)))
                        .frame(width: 14, height: 4)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(step == .finish ? "チュートリアル" : "チュートリアル \(step.rawValue + 1)/\(total)")
            Text("試した内容は保存されません").font(.caption2).foregroundStyle(.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            if step != .finish {
                Button { tutorial.next(book: store.notebook) } label: {
                    Text("次へ").font(.caption.weight(.bold)).padding(.horizontal, 12).frame(minHeight: 28)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.7)))
                }
                .foregroundStyle(.white)
                .accessibilityHint("この手順を飛ばします")
                .accessibilityIdentifier("tutorialNext")
                Button("スキップ") { tutorial.stop(store: store) }
                    .font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .accessibilityHint("チュートリアルとデモモードを終えます")
                    .accessibilityIdentifier("tutorialSkip")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tutorialCard")
    }
}

/// A glowing ring around the place the tutorial points at.
private struct TutorialSpotRing: ViewModifier {
    @ObservedObject private var tutorial = Tutorial.shared
    @Environment(\.selectedTab) private var selectedTab
    let spot: Tutorial.Spot
    var cornerRadius: CGFloat = 16
    /// Round things (the 今日 button, ⊕) get a round ring that follows their outline.
    var circle = false
    /// The tab in front, for views outside the tabs (the tab bar), where the environment does not say.
    var tab: Int?
    @State private var pulse = false

    func body(content: Content) -> some View {
        let lit = tutorial.spot(on: tab ?? selectedTab) == spot
        content
        // Where it is, for the dimming around it and the balloon beside it.
        .background {
            if lit {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { tutorial.place(spot, at: geometry.frame(in: .global)) }
                        .onChange(of: geometry.frame(in: .global)) { _, frame in tutorial.place(spot, at: frame) }
                        .onDisappear { tutorial.place(spot, at: nil) }
                }
            }
        }
        .overlay {
            if lit {
                Group {
                    if circle { Circle().strokeBorder(Palette.accent, lineWidth: 3) }
                    else { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Palette.accent, lineWidth: 3) }
                }
                    .padding(-5)
                    .scaleEffect(pulse ? 1.04 : 0.98)
                    .opacity(pulse ? 0.45 : 1)
                    .shadow(color: Palette.accent.opacity(0.5), radius: 6)
                    .allowsHitTesting(false)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
                    }
                    .onDisappear { pulse = false }
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func tutorialSpot(_ spot: Tutorial.Spot, cornerRadius: CGFloat = 16, circle: Bool = false, tab: Int? = nil) -> some View {
        modifier(TutorialSpotRing(spot: spot, cornerRadius: cornerRadius, circle: circle, tab: tab))
    }
}
