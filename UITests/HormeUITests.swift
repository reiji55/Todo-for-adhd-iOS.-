import XCTest
import CoreGraphics

@MainActor
final class HormeUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ scenario: String, dark: Bool = false, tab: Int = 2, arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTab", String(tab), "-uiEnergy", "any", "-uiScenario", scenario,
                               "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launchArguments += arguments
        if dark { app.launchArguments += ["-uiDark"] }
        app.launch()
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func scrollContainer(for element: XCUIElement, in app: XCUIApplication,
                                 preferred: XCUIElement? = nil) -> XCUIElement {
        if let preferred { return preferred }
        let identifier = element.exists ? element.identifier : ""
        if !identifier.isEmpty {
            let matching = app.scrollViews.containing(.any, identifier: identifier).firstMatch
            if matching.exists { return matching }
        }
        return app.scrollViews.firstMatch
    }

    /// An actual user-visible touch point, rather than AX's sometimes offscreen activation point.
    /// A wide last row may have a border under the raised Today circle while its label is fully clear.
    private func visiblePoint(_ element: XCUIElement, in app: XCUIApplication,
                              scroll: XCUIElement) -> CGPoint? {
        guard element.exists, element.isHittable, !element.frame.isEmpty else { return nil }
        var viewport = scroll.frame.intersection(app.frame)
        let scrollBottom = viewport.maxY
        for bar in app.navigationBars.allElementsBoundByIndex where bar.isHittable {
            viewport.origin.y = max(viewport.minY, bar.frame.maxY)
        }
        let tabNames = ["すべて", "カレンダー", "ストック", "ボード"]
        let regularTabs = app.buttons.matching(NSPredicate(format: "label IN %@", tabNames))
            .allElementsBoundByIndex.filter {
            $0.isHittable && $0.frame.height >= 40
                && $0.frame.minY > app.frame.height * 0.65 && $0.frame.maxY > app.frame.maxY - 24
        }
        var bottom = min(scrollBottom, regularTabs.map { $0.frame.minY - 8 }.min() ?? scrollBottom)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists { bottom = min(bottom, keyboard.frame.minY) }
        viewport.size.height = max(0, bottom - viewport.minY)
        viewport = viewport.insetBy(dx: 4, dy: 4)
        let target = element.frame.intersection(viewport)
        guard target.width >= 8, target.height >= 8 else { return nil }
        let raisedToday = app.buttons.matching(NSPredicate(format: "label == %@", "今日"))
            .allElementsBoundByIndex.filter {
                $0.isHittable && $0.frame.height >= 60 && $0.frame.maxY > app.frame.maxY - 24
            }.map { $0.frame.insetBy(dx: -2, dy: -2) }
        let addButtons = app.buttons.matching(NSPredicate(format: "label == %@", "追加する"))
            .allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY > app.frame.height * 0.55 }
            .map { $0.frame.insetBy(dx: -2, dy: -2) }
        let blocked = raisedToday + addButtons
        let points = [CGPoint(x: target.midX, y: target.midY),
                      CGPoint(x: target.minX + target.width * 0.25, y: target.midY),
                      CGPoint(x: target.minX + target.width * 0.75, y: target.midY)]
        return points.first { point in !blocked.contains { $0.contains(point) } }
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, scroll: XCUIElement? = nil) {
        let container = scrollContainer(for: element, in: app, preferred: scroll)
        for attempt in 0..<9 {
            if visiblePoint(element, in: app, scroll: container) != nil { return }
            let viewport = container.frame.intersection(app.frame).insetBy(dx: 4, dy: 24)
            guard viewport.width > 40 && viewport.height > 80 else {
                XCTFail("No scroll viewport for \(element.identifier)")
                return
            }
            let needsEarlierContent = element.exists && element.frame.midY < viewport.minY
            let down = needsEarlierContent || (!element.exists && attempt >= 5)
            let startY = viewport.minY + viewport.height * (down ? 0.3 : 0.7)
            let endY = viewport.minY + viewport.height * (down ? 0.7 : 0.3)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: viewport.midX, dy: startY))
                .press(forDuration: 0.02, thenDragTo: origin.withOffset(CGVector(dx: viewport.midX, dy: endY)))
        }
        XCTFail("Could not reveal \(element.identifier) within the unobstructed viewport")
    }

    private func tapVisible(_ element: XCUIElement, in app: XCUIApplication, scroll: XCUIElement? = nil) {
        let container = scrollContainer(for: element, in: app, preferred: scroll)
        reveal(element, in: app, scroll: container)
        guard let point = visiblePoint(element, in: app, scroll: container) else {
            XCTFail("No unobstructed touch point for \(element.identifier)")
            return
        }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    private func input(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        return app.textFields[identifier].exists ? app.textFields[identifier] : app.textViews[identifier]
    }

    /// The agreed compact card keeps progress below all task text and alternatives outside its frame.
    private func assertCompactNowCard(in app: XCUIApplication, action: XCUIElement) {
        let card = app.descendants(matching: .any).matching(identifier: "nowFocusCard").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let details = card.buttons["nowTaskDetails"]
        let progress = card.descendants(matching: .any).matching(identifier: "nowChildProgress").firstMatch
        let candidates = app.descendants(matching: .any).matching(identifier: "nowOtherCandidates").firstMatch
        XCTAssertTrue(details.exists)
        XCTAssertTrue(progress.exists)
        XCTAssertTrue(candidates.exists)
        XCTAssertGreaterThanOrEqual(progress.frame.minY, details.frame.maxY - 0.5)
        XCTAssertLessThanOrEqual(progress.frame.maxY, action.frame.minY + 0.5)
        XCTAssertGreaterThanOrEqual(candidates.frame.minY, card.frame.maxY - 0.5)
        XCTAssertFalse(card.descendants(matching: .any).matching(identifier: "nowOtherCandidates").firstMatch.exists)
        // Default text size on SE, with a project, memo and ten child tasks; never a product height cap.
        XCTAssertLessThanOrEqual(card.frame.height, 280)
        XCTAssertEqual(card.frame.width, app.frame.width - 32, accuracy: 1)
    }

    func testInlineStartInterruptNoteRestartCompleteUndo() {
        let app = launch("task")
        let start = app.buttons["startNowItem"]
        XCTAssertTrue(start.waitForExistence(timeout: 30))
        reveal(start, in: app)
        assertCompactNowCard(in: app, action: start)
        capture(app, "task-before-start-light")
        tapVisible(start, in: app)
        let interrupt = app.buttons["interruptTask"]
        XCTAssertTrue(interrupt.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["始める"].exists, "work stays inside the existing card")
        assertCompactNowCard(in: app, action: interrupt)
        capture(app, "task-working-light")
        tapVisible(interrupt, in: app)
        let input = app.textFields["taskContinuationInput"]
        // SwiftUI's vertically expanding TextField may be exposed as a text view.
        let editor = input.exists ? input : app.textViews["taskContinuationInput"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        reveal(editor, in: app)
        capture(app, "task-interrupted-note-input")
        tapVisible(editor, in: app)
        editor.typeText("Next: PDF")
        let save = app.buttons["saveTaskContinuation"]
        reveal(save, in: app)
        tapVisible(save, in: app)
        XCTAssertFalse(editor.exists)
        reveal(start, in: app)
        tapVisible(start, in: app)
        XCTAssertTrue(interrupt.waitForExistence(timeout: 5))
        capture(app, "task-restarted-with-note")
        tapVisible(app.buttons["completeActiveTask"], in: app)
        let undo = app.buttons["取り消す"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Next: PDF")).firstMatch.exists)
        capture(app, "task-completion-undone")
    }

    func testEventOnlyOffersDoneAndUndo() {
        let app = launch("event")
        let done = app.buttons["completeEvent"]
        XCTAssertTrue(done.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["startNowItem"].exists)
        XCTAssertFalse(app.buttons["入れ替える"].exists)
        capture(app, "event-done-only")
        tapVisible(done, in: app)
        let undo = app.buttons["取り消す"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
    }

    func testRoutineKeepsExistingFocusAndTimer() {
        let app = launch("routine")
        let start = app.buttons["startNowItem"]
        XCTAssertTrue(start.waitForExistence(timeout: 30))
        tapVisible(start, in: app)
        XCTAssertTrue(app.navigationBars["今やるひとつ"].waitForExistence(timeout: 10))
        capture(app, "routine-existing-focus")
        app.buttons["一覧へ"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(start.label.contains("計測中"))
        tapVisible(start, in: app)
        XCTAssertTrue(app.navigationBars["今やるひとつ"].waitForExistence(timeout: 5))
        app.buttons["中断"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(start.label.contains("始める"))
    }

    func testFiveDatesStayFixedAndShowNotesInDarkMode() {
        let app = launch("memo", dark: true)
        XCTAssertTrue(app.buttons["startNowItem"].waitForExistence(timeout: 30))
        capture(app, "today-with-notes-dark")
        let timetable = app.buttons["openTimetable"]
        reveal(timetable, in: app)
        tapVisible(timetable, in: app)
        // A tap that lands while the page is still settling from the scroll only stops it; tap once more.
        if !app.navigationBars["時間割"].waitForExistence(timeout: 3) { tapVisible(timetable, in: app) }
        let today = app.buttons["timetableDay0"]
        if !today.waitForExistence(timeout: 8) {
            // Show what is on screen instead, to find what hides the dates.
            print("TIMETABLE-TREE-BEGIN\n\(app.debugDescription)\nTIMETABLE-TREE-END")
            XCTFail("The timetable's dates did not appear")
            return
        }
        let center = today.frame.midX
        for offset in -2...2 { XCTAssertTrue(app.buttons["timetableDay\(offset)"].exists) }
        capture(app, "timetable-five-dates-dark")
        app.buttons["timetableDay-2"].tap()
        XCTAssertTrue(app.staticTexts["一昨日の時間割"].waitForExistence(timeout: 5))
        XCTAssertEqual(today.frame.midX, center, accuracy: 1)
        app.buttons["timetableDay2"].tap()
        XCTAssertTrue(app.staticTexts["明後日の時間割"].waitForExistence(timeout: 5))
        XCTAssertEqual(today.frame.midX, center, accuracy: 1)
        app.buttons["timetableDay0"].tap()
        XCTAssertTrue(app.staticTexts["今日の時間割"].waitForExistence(timeout: 5))
    }

    func testIdeaFirstStepKeepsOptionalDetailsAndStartsOnToday() {
        let app = launch("idea", tab: 3, arguments: ["-uiOpenFirstIdea"])
        let convert = app.buttons["convertIdeaToTask"]
        XCTAssertTrue(convert.waitForExistence(timeout: 30))
        reveal(convert, in: app)
        XCTAssertTrue(app.buttons["convertIdeaToProject"].exists, "project conversion remains a separate visible path")
        capture(app, "idea-detail-keeps-project-conversion")
        tapVisible(convert, in: app)
        _ = input("ideaFirstStep", in: app)
        let details = app.buttons["ideaTaskDetails"]
        XCTAssertEqual(details.value as? String, "閉じています")
        XCTAssertFalse(app.switches["アイデアを残す"].exists)
        capture(app, "idea-first-step-simple")
        details.tap()
        XCTAssertTrue(app.switches["アイデアを残す"].waitForExistence(timeout: 5))
        capture(app, "idea-first-step-optional-details")
        details.tap()
        app.buttons["createIdeaTaskAndStart"].tap()
        XCTAssertTrue(app.buttons["interruptTask"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.navigationBars["タスクにする"].exists)
        XCTAssertTrue(app.staticTexts["机を窓際に移したい"].exists)
        capture(app, "idea-first-step-running-on-today")
    }

    func testIdeaCanBecomeProjectAndStartItsFirstTask() {
        let app = launch("idea", tab: 3, arguments: ["-uiOpenFirstIdea"])
        let convert = app.buttons["convertIdeaToProject"]
        XCTAssertTrue(convert.waitForExistence(timeout: 30))
        reveal(convert, in: app)
        tapVisible(convert, in: app)
        XCTAssertTrue(app.textFields["ideaProjectName"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["ideaProjectName"].value as? String, "机を窓際に移したい")
        capture(app, "idea-project-existing-options")
        app.buttons["addIdeaProject"].tap()
        let addStep = app.buttons["addProjectFirstStep"]
        XCTAssertTrue(addStep.waitForExistence(timeout: 15))
        reveal(addStep, in: app)
        capture(app, "new-project-first-step-empty")
        tapVisible(addStep, in: app)
        let field = input("projectFirstStep", in: app)
        field.tap()
        field.typeText("Clear desk")
        capture(app, "project-create-first-step")
        app.buttons["createProjectTaskAndStart"].tap()
        XCTAssertTrue(app.buttons["interruptTask"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Clear desk"].exists)
        XCTAssertFalse(app.navigationBars["一手を追加"].exists)
        capture(app, "new-project-first-step-running")
    }

    func testProjectNextTaskStartsThroughExistingTodayCard() {
        // Leave Today with its timetable pushed. A genuinely new external start must dismiss that
        // destination once, unlike an ordinary return to the Today tab.
        let app = launch("project", arguments: ["-uiOpenFirstProject"])
        let timetable = app.buttons["openTimetable"]
        XCTAssertTrue(timetable.waitForExistence(timeout: 30))
        reveal(timetable, in: app)
        tapVisible(timetable, in: app)
        XCTAssertTrue(app.navigationBars["時間割"].waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label == %@", "ボード")).firstMatch.tap()
        let start = app.buttons["startProjectNextTask"]
        XCTAssertTrue(start.waitForExistence(timeout: 30))
        reveal(start, in: app)
        XCTAssertTrue(app.staticTexts["予想問題を1回分解く"].exists)
        capture(app, "project-mountain-next-step")
        tapVisible(start, in: app)
        XCTAssertTrue(app.buttons["interruptTask"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.navigationBars["時間割"].exists)
        XCTAssertTrue(app.buttons["interruptTask"].isHittable, "the explicitly requested running card must be on screen without a reveal")
        XCTAssertTrue(app.staticTexts["予想問題を1回分解く"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Part7の3問目から")).firstMatch.exists)
        capture(app, "project-next-step-running-on-today")
    }

    func testIdeaAndBoardUseMatchingLowerRightAddEntrances() {
        let ideas = launch("idea", tab: 3)
        let ideaAdd = ideas.buttons["addIdea"]
        XCTAssertTrue(ideaAdd.waitForExistence(timeout: 30))
        XCTAssertGreaterThan(ideaAdd.frame.midX, ideas.frame.width * 0.7)
        XCTAssertGreaterThan(ideaAdd.frame.midY, ideas.frame.height * 0.65)
        capture(ideas, "ideas-common-lower-right-add")
        let ideaPosition = ideaAdd.frame.origin
        ideas.terminate()

        let board = launch("project", tab: 4)
        let boardAdd = board.buttons["addBoardItem"]
        XCTAssertTrue(boardAdd.waitForExistence(timeout: 30))
        XCTAssertEqual(boardAdd.frame.minX, ideaPosition.x, accuracy: 1)
        XCTAssertEqual(boardAdd.frame.minY, ideaPosition.y, accuracy: 1)
        capture(board, "board-common-lower-right-add")
        boardAdd.tap()
        XCTAssertTrue(board.buttons["chooseBoardProject"].waitForExistence(timeout: 5))
        XCTAssertTrue(board.buttons["chooseBoardCard"].exists)
        capture(board, "board-contextual-add-sheet")
    }

    func testTimetableFoldsSecondarySectionsAndAlignsUntimedControl() {
        let app = launch("timetable")
        let timetable = app.buttons["openTimetable"]
        XCTAssertTrue(timetable.waitForExistence(timeout: 30))
        reveal(timetable, in: app)
        tapVisible(timetable, in: app)
        XCTAssertTrue(app.buttons["requiredFolder"].waitForExistence(timeout: 10))
        let schedule = app.scrollViews.containing(.button, identifier: "requiredFolder").firstMatch
        XCTAssertTrue(schedule.exists)
        // What is due today starts open, so it cannot be missed; it still folds and opens again.
        let required = schedule.buttons["requiredFolder"]
        XCTAssertEqual(required.value as? String, "展開中")
        XCTAssertTrue(schedule.staticTexts["提出期限の確認"].waitForExistence(timeout: 5))
        capture(app, "timetable-required-open-light")
        reveal(required, in: app, scroll: schedule)
        tapVisible(required, in: app, scroll: schedule)
        XCTAssertEqual(required.value as? String, "折りたたみ")
        XCTAssertFalse(schedule.staticTexts["提出期限の確認"].exists)
        reveal(required, in: app, scroll: schedule)
        tapVisible(required, in: app, scroll: schedule)
        XCTAssertEqual(required.value as? String, "展開中")

        // The hidden home/candidate view can expose another completion control for the same task.
        // Scope the geometry check to the visible full timetable, rather than accepting a background match.
        let timed = schedule.buttons["時間のあるタスクを完了"].firstMatch
        reveal(timed, in: app, scroll: schedule)
        XCTAssertTrue(timed.exists)
        let railX = timed.frame.midX
        let untimed = schedule.buttons["洗濯物をたたむを完了"].firstMatch
        reveal(untimed, in: app, scroll: schedule)
        XCTAssertTrue(untimed.exists)
        XCTAssertEqual(untimed.frame.midX, railX, accuracy: 1, "untimed controls share the timed rail axis")
        capture(app, "timetable-untimed-control-outside-card")
        // A 期間タスク in its stretch stands under the day, with 今日へ.
        let period = schedule.staticTexts["期間のあるタスク"]
        reveal(period, in: app, scroll: schedule)
        XCTAssertTrue(period.exists)
        capture(app, "timetable-period-section")
        // Upcoming deadlines and ★ live in すべて now; tasks without a day open from the foot of the timetable.
        XCTAssertFalse(schedule.buttons["deadlineFolder"].exists)
        let undated = schedule.buttons["undatedTasks"]
        reveal(undated, in: app, scroll: schedule)
        XCTAssertTrue(undated.exists)
        tapVisible(undated, in: app, scroll: schedule)
        XCTAssertTrue(app.navigationBars["日付未確定のタスク"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["来週の資料"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["toToday"].firstMatch.exists)
        capture(app, "timetable-undated-tasks")
        app.navigationBars["日付未確定のタスク"].buttons["閉じる"].tap()
        XCTAssertTrue(app.navigationBars["時間割"].waitForExistence(timeout: 5), "closing the list stays on the timetable")
        app.terminate()

        let dark = launch("timetable", dark: true)
        let darkTimetable = dark.buttons["openTimetable"]
        XCTAssertTrue(darkTimetable.waitForExistence(timeout: 30))
        reveal(darkTimetable, in: dark)
        tapVisible(darkTimetable, in: dark)
        XCTAssertTrue(dark.buttons["requiredFolder"].waitForExistence(timeout: 10))
        capture(dark, "timetable-folded-sections-dark")
        let darkSchedule = dark.scrollViews.containing(.button, identifier: "requiredFolder").firstMatch
        reveal(darkSchedule.buttons["洗濯物をたたむを完了"].firstMatch, in: dark, scroll: darkSchedule)
        capture(dark, "timetable-untimed-rail-dark")
    }

    func testDayFlowScrollsOpensTimetableWithFreeTimeAndMoreCandidatesFilter() {
        let app = launch("timetable")
        let dayFlow = app.descendants(matching: .any).matching(identifier: "dayFlowTimeline").firstMatch
        XCTAssertTrue(dayFlow.waitForExistence(timeout: 30))
        let home = app.scrollViews.containing(.button, identifier: "openTimetable").firstMatch
        reveal(dayFlow, in: app, scroll: home)
        // Bring the bottom overview clear of the root tabs before capturing and dragging it.
        home.swipeUp()
        reveal(dayFlow, in: app, scroll: home)
        guard let touch = visiblePoint(dayFlow, in: app, scroll: home) else {
            XCTFail("No unobstructed timeline touch point")
            return
        }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let frame = dayFlow.frame
        let left = origin.withOffset(CGVector(dx: frame.minX + frame.width * 0.2, dy: touch.y))
        let right = origin.withOffset(CGVector(dx: frame.minX + frame.width * 0.8, dy: touch.y))
        let before = dayFlow.screenshot().pngRepresentation
        capture(app, "restored-day-flow-before-horizontal-scroll")
        right.press(forDuration: 0.02, thenDragTo: left)
        // At the end of the day the initial position can already be at the rightmost limit.
        if dayFlow.screenshot().pngRepresentation == before {
            left.press(forDuration: 0.02, thenDragTo: right)
        }
        XCTAssertFalse(app.navigationBars["時間割"].exists, "horizontal scrolling must stay on Today")
        XCTAssertNotEqual(dayFlow.screenshot().pngRepresentation, before, "the horizontal time axis must visibly move")
        capture(app, "restored-day-flow-after-horizontal-scroll")
        tapVisible(dayFlow, in: app, scroll: home)
        XCTAssertTrue(app.navigationBars["時間割"].waitForExistence(timeout: 10))

        // Free time in the timetable shows a suggestion, or a thin line once suggestions are turned off.
        let toggle = app.buttons["gapSuggestionToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let wasOn = toggle.value as? String
        tapVisible(toggle, in: app)
        XCTAssertNotEqual(toggle.value as? String, wasOn)
        capture(app, "timetable-free-time-toggled")
        tapVisible(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, wasOn)

        // Back on Today, everything behind ほかの候補 opens from もっと見る, filtered by the condition.
        app.navigationBars["時間割"].buttons.element(boundBy: 0).tap()
        let more = app.buttons["moreCandidates"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        reveal(more, in: app)
        tapVisible(more, in: app)
        let energy = app.segmentedControls["candidateEnergy"].firstMatch
        XCTAssertTrue(energy.waitForExistence(timeout: 5))
        let laundry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "洗濯物をたたむ")).firstMatch
        energy.buttons["軽めから"].tap()
        XCTAssertTrue(energy.buttons["軽めから"].isSelected)
        XCTAssertFalse(laundry.exists, "the medium-effort task must be excluded by the light filter")
        capture(app, "candidates-light-filter")
        energy.buttons["いつも通り"].tap()
        XCTAssertTrue(laundry.waitForExistence(timeout: 5))
        capture(app, "candidates-all")
        laundry.tap()
        // Chosen, it is on the いま card.
        let details = app.buttons["nowTaskDetails"]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        XCTAssertTrue(details.label.contains("洗濯物をたたむ"))
    }
    func testClosedTodayIsNotAutomaticallyReopenedByIdeaStart() {
        // Open Today first so the existing Debug preview closes this day before moving to Ideas.
        let app = launch("idea", arguments: ["-uiDayClosed", "-uiOpenFirstIdea"])
        XCTAssertTrue(app.buttons["再開する"].waitForExistence(timeout: 30))
        let ideasTab = app.buttons.matching(NSPredicate(format: "label == %@", "ストック")).firstMatch
        XCTAssertTrue(ideasTab.exists)
        ideasTab.tap()
        let convert = app.buttons["convertIdeaToTask"]
        XCTAssertTrue(convert.waitForExistence(timeout: 15))
        tapVisible(convert, in: app)
        XCTAssertTrue(app.buttons["createIdeaTaskAndStart"].waitForExistence(timeout: 10))
        tapVisible(app.buttons["createIdeaTaskAndStart"], in: app)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "今日は終了しています")).firstMatch.exists)
        capture(app, "closed-day-start-keeps-existing-reopen-choice")
        alert.buttons["閉じる"].firstMatch.tap()
        let creation = app.navigationBars["タスクにする"]
        XCTAssertTrue(creation.exists, "the saved task must remain available after the rejected start")
        XCTAssertTrue(app.staticTexts["1件のタスクを追加しました"].exists)
        tapVisible(app.buttons["createIdeaTaskAndStart"], in: app)
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "今日は終了しています")).firstMatch.exists)
        alert.buttons["閉じる"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["1件のタスクを追加しました"].exists, "retrying a rejected start must not add a second task")
        creation.buttons["閉じる"].firstMatch.tap()
        let todayTab = app.buttons.matching(NSPredicate(format: "label == %@", "今日")).firstMatch
        XCTAssertTrue(todayTab.waitForExistence(timeout: 10))
        todayTab.tap()
        XCTAssertTrue(app.buttons["再開する"].waitForExistence(timeout: 10), "starting an idea must not silently reopen the closed day")
        XCTAssertFalse(app.buttons["interruptTask"].exists)
        capture(app, "closed-day-remains-closed-after-idea-start")
    }

    func testOrdinaryReturnToTodayKeepsOpenTimetableWhileTaskRuns() {
        let app = launch("task")
        let start = app.buttons["startNowItem"]
        XCTAssertTrue(start.waitForExistence(timeout: 30))
        tapVisible(start, in: app)
        XCTAssertTrue(app.buttons["interruptTask"].waitForExistence(timeout: 5))
        let timetable = app.buttons["openTimetable"]
        reveal(timetable, in: app)
        tapVisible(timetable, in: app)
        XCTAssertTrue(app.navigationBars["時間割"].waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label == %@", "すべて")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["すべて"].waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label == %@", "今日")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["時間割"].waitForExistence(timeout: 10), "ordinary tab restoration must not pop the timetable")
        capture(app, "ordinary-today-return-keeps-timetable-navigation")
        app.navigationBars["時間割"].buttons.element(boundBy: 0).tap()
        let interrupt = app.buttons["interruptTask"]
        XCTAssertTrue(interrupt.waitForExistence(timeout: 10))
        reveal(interrupt, in: app)
        capture(app, "ordinary-today-return-keeps-local-task-work")
    }

}
