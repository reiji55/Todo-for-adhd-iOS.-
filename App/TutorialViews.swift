import SwiftUI

/// Over the whole screen while the tutorial runs: the screen dims around the place to try, and a balloon beside
/// it says what to do. Taps go straight through to the screen below; only the last card has buttons.
@MainActor
struct TutorialSpotlight: View {
    @EnvironmentObject private var store: TaskStore
    @ObservedObject private var tutorial = Tutorial.shared
    let selectedTab: Int

    var body: some View {
        GeometryReader { geometry in
            layer(origin: geometry.frame(in: .global).origin, size: geometry.size)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.25), value: tutorial.step)
        .animation(.easeInOut(duration: 0.25), value: tutorial.done)
    }

    @ViewBuilder private func layer(origin: CGPoint, size: CGSize) -> some View {
        if let step = tutorial.step, !tutorial.showsIntro {
            if step == .finish {
                finishCard(size: size)
            } else {
                pointing(step: step, spot: tutorial.spot(on: selectedTab), origin: origin, size: size)
            }
        }
    }

    /// The place to try, in this view's own coordinates, when it is on the screen.
    private func frame(of spot: Tutorial.Spot?, origin: CGPoint, size: CGSize) -> CGRect? {
        guard let spot, let frame = tutorial.spotFrames[spot] else { return nil }
        let local = frame.offsetBy(dx: -origin.x, dy: -origin.y)
        guard local.width > 1, local.height > 1, local.maxY > 0, local.minY < size.height else { return nil }
        return local
    }

    private func pointing(step: Tutorial.Step, spot: Tutorial.Spot?, origin: CGPoint, size: CGSize) -> some View {
        let target = frame(of: spot, origin: origin, size: size)
        return ZStack(alignment: .topLeading) {
            if let target, !tutorial.done {
                Dimming(hole: target.insetBy(dx: -8, dy: -8), round: Self.isRound(spot))
                    .transition(.opacity)
            }
            balloon(step: step, spot: spot, target: target, size: size)
        }
        .allowsHitTesting(false)
    }

    private static func isRound(_ spot: Tutorial.Spot?) -> Bool {
        switch spot {
        case .addButton?, .contextAdd?, .tab(.today)?: return true
        default: return false
        }
    }

    /// Below the place when it is in the upper half of the screen, above it otherwise; at the bottom of the
    /// screen when there is no one place to point at.
    @ViewBuilder private func balloon(step: Tutorial.Step, spot: Tutorial.Spot?, target: CGRect?, size: CGSize) -> some View {
        let width = min(320, size.width - 32)
        let card = TutorialBalloon(step: step, spot: spot, done: tutorial.done)
        if let target {
            let above = target.midY > size.height * 0.55
            let x = min(max(target.midX, width / 2 + 16), size.width - width / 2 - 16)
            VStack(spacing: 0) {
                if above {
                    Spacer(minLength: 0)
                    card
                    Color.clear.frame(height: max(0, size.height - target.minY + 16))
                } else {
                    Color.clear.frame(height: max(0, target.maxY + 16))
                    card
                    Spacer(minLength: 0)
                }
            }
            .frame(width: width, height: size.height)
            .position(x: x, y: size.height / 2)
        } else {
            VStack {
                Spacer(minLength: 0)
                card.frame(width: width)
                Color.clear.frame(height: 150)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    /// これで一通りです: the screen dims and the card asks whether to begin for real.
    private func finishCard(size: CGSize) -> some View {
        ZStack {
            Color.black.opacity(0.5)
            VStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(Palette.accent)
                Text(Tutorial.Step.finish.title).font(.title3.weight(.heavy))
                Text(Tutorial.Step.finish.detail).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button { tutorial.complete(store: store) } label: {
                    Text("はじめる").font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.white)
                }
                .accessibilityIdentifier("tutorialBegin")
                Button("もう少し触る") { tutorial.keepPlaying() }.font(.subheadline.weight(.semibold))
            }
            .padding(22)
            .frame(width: min(340, size.width - 40))
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
        }
        .frame(width: size.width, height: size.height)
        .transition(.opacity)
    }
}

/// The spotlight over everything, and the pictures before the first step.
@MainActor
struct TutorialLayer: ViewModifier {
    @ObservedObject private var tutorial = Tutorial.shared
    let selectedTab: Int
    /// The opening sprout is still showing; the pictures wait for it.
    let splashing: Bool

    func body(content: Content) -> some View {
        content
            .overlay { TutorialSpotlight(selectedTab: selectedTab) }
            .fullScreenCover(isPresented: Binding(get: { tutorial.showsIntro && !splashing },
                                                  set: { if !$0 { tutorial.showsIntro = false } })) { TutorialIntro() }
    }
}

/// The screen darkened, with a hole where the place to try is.
private struct Dimming: View {
    let hole: CGRect
    let round: Bool

    var body: some View {
        Path { path in
            path.addRect(CGRect(x: -2000, y: -2000, width: 6000, height: 6000))
            if round {
                let side = max(hole.width, hole.height)
                path.addEllipse(in: CGRect(x: hole.midX - side / 2, y: hole.midY - side / 2, width: side, height: side))
            } else {
                path.addRoundedRect(in: hole, cornerSize: CGSize(width: 18, height: 18), style: .continuous)
            }
        }
        .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
        .accessibilityHidden(true)
    }
}

/// What to do, in a few words, with the gesture as a picture.
private struct TutorialBalloon: View {
    let step: Tutorial.Step
    let spot: Tutorial.Spot?
    let done: Bool

    var body: some View {
        VStack(spacing: 6) {
            if done {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(Palette.accent)
                    .transition(.scale.combined(with: .opacity))
                Text("できました").font(.headline)
            } else {
                Image(systemName: symbol).font(.system(size: 24, weight: .semibold)).foregroundStyle(Palette.accent)
                    .symbolEffect(.pulse)
                Text(heading).font(.subheadline.weight(.heavy)).multilineTextAlignment(.center)
                Text(step.detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        .accessibilityElement(children: .combine)
    }

    /// On another tab, first: go there.
    private var heading: String {
        if case .tab(let tab)? = spot { return "下の「\(tab.title)」を開きましょう" }
        return step.title
    }

    private var symbol: String {
        if case .tab? = spot { return "hand.tap" }
        switch step {
        case .week: return "hand.draw"
        case .pieces: return "list.bullet.indent"
        case .timetable: return "clock"
        default: return "hand.tap"
        }
    }
}

// MARK: - The pictures before the first step

/// Three pages of what Horme is for, each a small moving picture, before the hands-on part.
@MainActor
struct TutorialIntro: View {
    @EnvironmentObject private var store: TaskStore
    @ObservedObject private var tutorial = Tutorial.shared
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("スキップ") { tutorial.stop(store: store) }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("introSkip")
            }
            .padding(.horizontal, 20).padding(.top, 8)
            TabView(selection: $page) {
                IntroPage(title: "思いついたことが、\nそのまま消えていく。",
                          detail: "Hormeは、浮かんだことを書き留めて、今日の「いま」の1つにして、やり終えるまでを支えます。") { NotesIntoNow() }
                    .tag(0)
                IntroPage(title: "やることは、\n次の1つだけ。",
                          detail: "やることが山ほどあっても、「いま」には1つだけ。締切や予定、今の調子に合わせて選ばれます。") { ManyIntoOne() }
                    .tag(1)
                IntroPage(title: "あとは、\n触りながら覚えましょう。",
                          detail: "練習用のタスクを入れておきました。名前に書いてあるとおりに触ってみてください。試した内容は保存されません。") { TapHint() }
                    .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            Button {
                if page < 2 { withAnimation(.snappy) { page += 1 } } else { tutorial.showsIntro = false }
            } label: {
                Text(page < 2 ? "次へ" : "試してみる").font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                    .background(Palette.accent, in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(.white)
            }
            .accessibilityIdentifier("introNext")
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .background(Palette.paper.ignoresSafeArea())
    }
}

private struct IntroPage<Picture: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let picture: () -> Picture

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 26, weight: .heavy)).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            picture().frame(maxWidth: .infinity)
            Spacer(minLength: 40)
        }
        .padding(.horizontal, 28).padding(.top, 24)
        .frame(maxWidth: 520)
    }
}

/// A small いま card, as on the 今日 screen.
private struct MiniNowCard: View {
    let kicker: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("いま", systemImage: "leaf.fill").font(.caption.weight(.bold)).foregroundStyle(Palette.accent)
            if !kicker.isEmpty { Text(kicker).font(.caption2).foregroundStyle(.orange) }
            Text(title).font(.headline.weight(.heavy))
            HStack(spacing: 8) {
                Text("▶ 始める").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 32).background(Palette.accent, in: RoundedRectangle(cornerRadius: 10))
                Text("⇄ 入れ替える").font(.caption.weight(.bold)).foregroundStyle(Palette.accent)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.accent, lineWidth: 1.5))
            }
            .padding(.top, 4)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
    }
}

/// Two notes fall into the いま card.
private struct NotesIntoNow: View {
    @State private var landed = false

    var body: some View {
        ZStack(alignment: .bottom) {
            MiniNowCard(kicker: "保険の書類を出す ★・今日が締切", title: "必要なところを記入する")
                .opacity(landed ? 1 : 0.35)
                .scaleEffect(landed ? 1 : 0.96)
            note("部屋の模様替え", color: Color(red: 0.99, green: 0.9, blue: 0.66), angle: -5)
                .offset(x: landed ? -20 : -70, y: landed ? -60 : -230)
                .scaleEffect(landed ? 0.2 : 1)
                .opacity(landed ? 0 : 1)
            note("保険の書類を出す", color: Color(red: 0.81, green: 0.89, blue: 0.96), angle: 4)
                .offset(x: landed ? 20 : 70, y: landed ? -60 : -180)
                .scaleEffect(landed ? 0.2 : 1)
                .opacity(landed ? 0 : 1)
        }
        .frame(height: 300, alignment: .bottom)
        .onAppear { loop() }
        .onDisappear { landed = false }
        .accessibilityHidden(true)
    }

    private func note(_ text: String, color: Color, angle: Double) -> some View {
        Text(text).font(.subheadline.weight(.bold)).foregroundStyle(.black.opacity(0.8))
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(color, in: RoundedRectangle(cornerRadius: 6))
            .rotationEffect(.degrees(angle))
            .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
    }

    private func loop() {
        landed = false
        withAnimation(.easeIn(duration: 0.9).delay(0.6)) { landed = true }
    }
}

/// Four things in a stack fold into one.
private struct ManyIntoOne: View {
    @State private var folded = false
    private let titles = ["企画書をつくる", "美容院の予約", "過去問を解く", "必要なところを記入する"]

    var body: some View {
        ZStack {
            ForEach(Array(titles.dropLast().enumerated()), id: \.offset) { index, title in
                HStack {
                    Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1.5).frame(width: 18, height: 18)
                    Text(title).font(.subheadline.weight(.bold))
                    Spacer()
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .offset(y: folded ? 0 : CGFloat(index) * 56 - 120)
                .opacity(folded ? 0 : 1)
                .scaleEffect(folded ? 0.9 : 1)
            }
            MiniNowCard(kicker: "", title: titles[3])
                .offset(y: folded ? 0 : 60)
                .opacity(folded ? 1 : 0.5)
        }
        .frame(height: 300)
        .onAppear {
            folded = false
            withAnimation(.spring(response: 0.7, dampingFraction: 0.8).delay(0.7)) { folded = true }
        }
        .accessibilityHidden(true)
    }
}

/// A finger tapping a practice task.
private struct TapHint: View {
    @State private var pressed = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            HStack {
                Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1.5).frame(width: 18, height: 18)
                Text("練習：長押しして別の日へ動かす").font(.subheadline.weight(.bold))
                Spacer()
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.accent, lineWidth: pressed ? 3 : 1))
            .scaleEffect(pressed ? 1.03 : 1)
            Image(systemName: "hand.point.up.left.fill").font(.system(size: 40)).foregroundStyle(Palette.accent)
                .offset(x: -20, y: pressed ? 34 : 50)
        }
        .frame(height: 220)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pressed = true }
        }
        .accessibilityHidden(true)
    }
}
