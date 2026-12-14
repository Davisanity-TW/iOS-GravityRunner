import SpriteKit
import SwiftUI
import UIKit

struct MultiplayerMenuView: View {
    var body: some View {
        MultiplayerMenu(title: "Multi Run") {
            Button {} label: {
                MainMenuButtonLabel("VS CPU")
                    .opacity(0.5)
            }
            .disabled(true)
            .accessibilityHint("尚未開放")

            NavigationLink {
                LocalPlayerCountView()
            } label: {
                MainMenuButtonLabel("VS Local Player")
            }
        }
    }
}

private struct LocalPlayerCountView: View {
    var body: some View {
        MultiplayerMenu(title: "選擇玩家人數") {
            ForEach(2...4, id: \.self) { playerCount in
                NavigationLink {
                    RandomRunView(localPlayerCount: playerCount)
                } label: {
                    MainMenuButtonLabel("\(playerCount) 人")
                }
            }
        }
    }
}

private struct MultiplayerMenu<Actions: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        GeometryReader { viewport in
            let availableWidth = max(1, viewport.size.width - 32)
            VStack(spacing: 8) {
                Text(title)
                    .font(.title2.monospaced().bold())
                    .accessibilityAddTraits(.isHeader)

                HStack(spacing: 4) {
                    ForEach(RunnerPalette.allCases) { palette in
                        RunnerPalettePreview(palette: palette)
                            .background {
                                if palette == .computer {
                                    RadialGradient(colors: [.white.opacity(0.35), .clear],
                                                   center: .center, startRadius: 4, endRadius: 56)
                                }
                            }
                    }
                }
                .frame(width: min(560, availableWidth),
                       height: min(145, viewport.size.height * 0.42))
                .accessibilityHidden(true)

                HStack(spacing: 8, content: actions)
                    .buttonStyle(PressFeedbackStyle(showGlow: false))
                    .frame(maxWidth: min(440, availableWidth))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            Color(red: 0.02, green: 0.05, blue: 0.09)
                .overlay {
                    GeometryReader { viewport in
                        Image("PracticeBackground")
                            .resizable()
                            .scaledToFill()
                            .frame(width: viewport.size.width, height: viewport.size.height)
                            .clipped()
                            .overlay(.black.opacity(0.47))
                    }
                }
                .ignoresSafeArea()
        }
        .overlay(alignment: .topLeading) {
            BackButton { dismiss() }.padding(16)
        }
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
    }
}

private var raceMenuBackground: some View {
    Color(red: 0.02, green: 0.05, blue: 0.09).ignoresSafeArea()
}

struct LocalRaceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.returnToMainScreen) private var returnToMainScreen
    @State private var pauseMode = RunPauseMode.playing
    @State private var scene: LocalRaceScene?
    @State private var phase = LocalRace.Phase.waiting
    @State private var ready: Set<Int> = []
    let level: LevelDocument
    let playerCount: Int

    init(level: LevelDocument, starts: [StartConfiguration]) {
        self.level = level
        self.playerCount = starts.count
        _scene = State(initialValue: (try? LocalRace(level: level, starts: starts)).map(LocalRaceScene.init))
    }

    private var simulationActive: Bool { scenePhase == .active && pauseMode.isPlaying }

    var body: some View {
        ZStack {
            if let scene {
                GeometryReader { proxy in
                    SpriteView(scene: scene)
                        .onAppear { scene.resizeViewport(proxy.size) }
                        .onChange(of: proxy.size) { _, size in scene.resizeViewport(size) }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                VStack(spacing: 6) {
                    HStack {
                        RunPauseButton {
                            scene.setActive(false)
                            pauseMode = .menu
                        }
                        Text(level.name)
                            .font(.caption.bold())
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.75), in: Capsule())
                        Spacer()
                    }
                    if case .finished = phase {
                        Spacer()
                    } else {
                        touchBoard(scene)
                    }
                }
                // 區域位於安全區內，並留出額外邊緣，避免遊戲點擊與 iOS 邊緣手勢重疊。
                .padding(12)

                switch phase {
                case .countdown(let remaining):
                    Text("\(remaining)")
                        .font(.system(size: 76, weight: .black, design: .monospaced))
                        .padding(.horizontal, 28)
                        .background(.black.opacity(0.8), in: Capsule())
                        .allowsHitTesting(false)
                        .opacity(pauseMode.isPlaying ? 1 : 0)
                case .finished(let winners):
                    VStack(spacing: 12) {
                        Text(resultTitle(winners)).font(.title2.bold())
                        Button("重賽") { scene.restart() }.buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                    .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 14))
                case .waiting, .running:
                    EmptyView()
                }
            } else {
                raceMenuBackground
                Text("無法開始這場比賽")
                VStack {
                    HStack {
                        BackButton { dismiss() }
                        Spacer()
                    }
                    Spacer()
                }
                .padding(16)
            }
        }
        .allowsHitTesting(pauseMode.isPlaying)
        .accessibilityHidden(!pauseMode.isPlaying)
        .overlay {
            RunPauseOverlay(mode: $pauseMode,
                            restartFromStart: { scene?.restart(readyToStart: true) },
                            returnHome: { if let returnToMainScreen { returnToMainScreen() } else { dismiss() } },
                            countdownCompleted: { scene?.completeStartCountdown() })
        }
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
        .defersSystemGestures(on: phase == .running ? .bottom : [])
        .onAppear {
            scene?.onChange = { phase, ready in
                self.phase = phase
                self.ready = ready
            }
            scene?.setActive(simulationActive)
        }
        .onChange(of: simulationActive) { _, active in scene?.setActive(active) }
        .onDisappear {
            scene?.onChange = nil
            scene?.setActive(false)
        }
    }

    private func touchBoard(_ scene: LocalRaceScene) -> some View {
        GeometryReader { proxy in
            let layout = LocalRaceTouchLayout(size: proxy.size, playerCount: playerCount)
            ZStack(alignment: .topLeading) {
                if phase != .running {
                    ForEach(0..<layout.slotCount, id: \.self) { index in
                        let rect = layout.rect(for: index)
                        zone(index, rect: rect)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                LocalRaceTouchView(playerCount: playerCount, phase: phase, ready: ready, onPress: scene.press)
            }
        }
    }

    private func zone(_ index: Int, rect: CGRect) -> some View {
        let active = index < playerCount
        let colors: [Color] = [.cyan, .red, .yellow, .green]
        let color = active ? colors[index] : Color.gray
        let waiting = phase == .waiting
        return ZStack(alignment: waiting ? .center : .bottomLeading) {
            Rectangle()
                .fill(color.opacity(waiting ? 0.18 : 0.035))
                .overlay {
                    Rectangle().strokeBorder(color.opacity(waiting ? 0.7 : 0.32), lineWidth: 1)
                }
            if active {
                VStack(spacing: 4) {
                    Text(playerTitle(index))
                        .font(waiting ? .headline : .caption.bold())
                    if waiting {
                        Text(ready.contains(index) ? "已就緒" : "點此準備")
                            .font(.caption.bold())
                    }
                }
                .padding(.horizontal, waiting ? 14 : 7)
                .padding(.vertical, waiting ? 8 : 3)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(color)
                .rotationEffect(.degrees(playerCount == 4 && index < 2 ? 180 : 0))
                .padding(5)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }

    private func resultTitle(_ winners: [Int]) -> String {
        if winners.isEmpty { return "全員淘汰" }
        let names = winners.map(playerTitle).joined(separator: "、")
        return winners.count == 1 ? "\(names) 獲勝" : "\(names) 並列獲勝"
    }
}

private func playerTitle(_ index: Int) -> String {
    "P\(index + 1) \(RunnerPalette.playerChoices[index].label)"
}

struct LocalRaceTouchLayout {
    let size: CGSize
    let playerCount: Int

    var slotCount: Int { playerCount == 2 ? 2 : 4 }

    func rect(for index: Int) -> CGRect {
        let width = size.width / 2
        let height = size.height / CGFloat(slotCount / 2)
        return CGRect(x: CGFloat(index % 2) * width, y: CGFloat(index / 2) * height,
                      width: width, height: height)
    }

    func players(at points: [CGPoint]) -> [Int] {
        // 每根手指依落點分派；就緒及空中翻轉各自由遊戲規則判斷。
        points.compactMap { point in (0..<playerCount).first { rect(for: $0).contains(point) } }.sorted()
    }
}

private struct LocalRaceTouchView: UIViewRepresentable {
    let playerCount: Int
    let phase: LocalRace.Phase
    let ready: Set<Int>
    let onPress: ([Int]) -> Void

    func makeUIView(context: Context) -> TouchSurface {
        let view = TouchSurface()
        view.isMultipleTouchEnabled = true
        return view
    }

    func updateUIView(_ view: TouchSurface, context: Context) {
        view.playerCount = playerCount
        view.phase = phase
        view.ready = ready
        view.onPress = onPress
        view.updateAccessibility()
    }

    final class TouchSurface: UIView {
        var playerCount = 2
        var phase = LocalRace.Phase.waiting
        var ready: Set<Int> = []
        var onPress: (([Int]) -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            let layout = LocalRaceTouchLayout(size: bounds.size, playerCount: playerCount)
            let players = layout.players(at: touches.map { $0.location(in: self) })
            guard !players.isEmpty else { return }
            onPress?(players)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateAccessibility()
        }

        func updateAccessibility() {
            let layout = LocalRaceTouchLayout(size: bounds.size, playerCount: playerCount)
            accessibilityElements = (0..<playerCount).map { index in
                let element = PlayerControl(accessibilityContainer: self)
                element.accessibilityLabel = playerTitle(index)
                element.accessibilityValue = phase == .waiting
                    ? (ready.contains(index) ? "已就緒" : "點此準備")
                    : (phase == .running ? "翻轉重力" : nil)
                element.accessibilityIdentifier = "local-race-player-\(index + 1)"
                element.accessibilityTraits = .button
                element.accessibilityFrameInContainerSpace = layout.rect(for: index)
                element.activate = { [weak self] in self?.onPress?([index]) }
                return element
            }
        }
    }

    final class PlayerControl: UIAccessibilityElement {
        var activate: (() -> Void)?

        override func accessibilityActivate() -> Bool {
            activate?()
            return true
        }
    }
}

private final class LocalRaceScene: SKScene {
    var onChange: ((LocalRace.Phase, Set<Int>) -> Void)?
    private let initialRace: LocalRace
    private var race: LocalRace
    private let followCamera = SKCameraNode()
    private let runners: [RunnerNode]
    private var animationPhases: [TimeInterval]
    private var lastUpdate: TimeInterval?
    private var active = true

    init(race: LocalRace) {
        self.initialRace = race
        self.race = race
        runners = race.players.map { _ in RunnerNode() }
        animationPhases = Array(repeating: 0, count: race.players.count)
        super.init(size: CGSize(width: 850, height: race.level.canvasHeight))
        scaleMode = .aspectFit
        backgroundColor = SKColor(red: 0.02, green: 0.05, blue: 0.09, alpha: 1)
    }

    required init?(coder: NSCoder) { nil }

    override func didMove(to view: SKView) {
        guard followCamera.parent == nil else { return }
        addChild(followCamera)
        camera = followCamera
        addLevelGeometry(race.level)
        for index in runners.indices {
            let runner = runners[index]
            runner.setPalette(RunnerPalette.playerChoices[index])
            addChild(runner)
        }
        resizeViewport(view.bounds.size)
    }

    func resizeViewport(_ viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        size.width = viewport.width * size.height / viewport.height
        race.setViewportWidth(size.width)
        render()
    }

    func setActive(_ active: Bool) {
        self.active = active
        lastUpdate = nil
    }

    func press(_ players: [Int]) {
        guard active else { return }
        let phase = race.phase
        let ready = race.ready
        let time = CACurrentMediaTime()
        advance(to: time)
        for player in players { race.press(player: player) }
        if phase != race.phase || ready != race.ready { onChange?(race.phase, race.ready) }
        render()
    }

    func restart(readyToStart: Bool = false) {
        race = initialRace
        if readyToStart {
            for player in race.players.indices { race.press(player: player) }
        }
        race.setViewportWidth(size.width)
        animationPhases = Array(repeating: 0, count: runners.count)
        lastUpdate = nil
        onChange?(race.phase, race.ready)
        render()
    }

    func completeStartCountdown() {
        guard case .countdown = race.phase else { return }
        race.advance(3)
        onChange?(race.phase, race.ready)
        render()
    }

    override func update(_ currentTime: TimeInterval) {
        guard active else { return }
        let phase = race.phase
        advance(to: CACurrentMediaTime())
        if phase != race.phase { onChange?(race.phase, race.ready) }
        render()
    }

    private func advance(to time: TimeInterval) {
        defer { lastUpdate = time }
        guard let lastUpdate else { return }
        let elapsed = time - lastUpdate
        let wasRunning = race.phase == .running
        race.advance(elapsed)
        guard wasRunning else { return }
        for index in runners.indices {
            let player = race.players[index]
            guard player.status == .running, player.grounded || player.isBlocked else { continue }
            animationPhases[index] = (animationPhases[index] + min(elapsed, 0.1) * Double(player.speed) / 15)
                .truncatingRemainder(dividingBy: Double(RunnerArt.runningFrames.count))
        }
    }

    private func render() {
        followCamera.position = CGPoint(x: race.worldProgress + size.width / 2, y: size.height / 2)
        for index in runners.indices {
            let player = race.players[index]
            runners[index].isHidden = player.status == .dead
            runners[index].render(player, animationPhase: animationPhases[index])
        }
    }
}
