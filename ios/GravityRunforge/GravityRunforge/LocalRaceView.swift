import SpriteKit
import SwiftUI
import UIKit

extension LocalRace.Phase {
    var touchLayout: LocalRaceTouchLayout.Mode {
        switch self {
        case .waiting: .ready
        case .countdown, .running: .perimeter
        case .finished: .hidden
        }
    }
}

struct MultiplayerMenuView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var slots = Array(repeating: LocalRaceSlot.human, count: 4)

    var body: some View {
        GeometryReader { viewport in
            let participants = LocalRaceParticipant.configured(from: slots)
            VStack(spacing: 12) {
                Text("Multi Run")
                    .font(.title2.monospaced().bold())
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 10) {
                    ForEach(slots.indices, id: \.self) { index in
                        let palette = RunnerPalette.playerChoices[index]
                        let state = slots[index]
                        let kind = switch state {
                        case .human: palette.label
                        case .computer: "電腦"
                        case .empty: "空位"
                        }

                        Button {
                            slots[index] = state.next
                        } label: {
                            VStack(spacing: 4) {
                                Group {
                                    if state == .empty {
                                        EmptyRunnerOutline()
                                    } else {
                                        RunnerPalettePreview(palette: state == .computer ? .computer : palette)
                                            .id(state)
                                    }
                                }
                                .frame(height: min(94, viewport.size.height * 0.26))
                                Text("P\(index + 1) · \(kind)")
                                    .font(.caption.bold())
                                    .lineLimit(1)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity)
                            .modifier(MapPickerCardSurface(isSelected: state != .empty))
                        }
                        .accessibilityLabel("玩家 \(index + 1)")
                        .accessibilityValue(kind)
                        .accessibilityHint("切換真人、電腦或空位")
                    }
                }
                .frame(maxWidth: 560)

                let valid = LocalRaceParticipant.canStart(participants)
                HStack(spacing: 12) {
                    Button("重新設定") { slots = Array(repeating: .human, count: 4) }
                        .buttonStyle(.bordered)
                    NavigationLink {
                        RunMapPicker(participants: participants)
                    } label: {
                        MainMenuButtonLabel("選地圖")
                    }
                    .disabled(!valid)
                    .opacity(valid ? 1 : 0.45)
                }
                .frame(maxWidth: 390)
            }
            .buttonStyle(PressFeedbackStyle(showGlow: false))
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { MapPickerBackdrop() }
        .overlay(alignment: .topLeading) {
            BackButton { dismiss() }.padding(16)
        }
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct EmptyRunnerOutline: View {
    var body: some View {
        let sprite = Image(uiImage: UIImage(cgImage: RunnerArt.runningFrames[0].cgImage()))
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .padding(6)

        ZStack {
            ForEach(0..<8) { index in
                let angle = Double(index) * .pi / 4
                sprite.offset(x: cos(angle) * 1.5, y: sin(angle) * 1.5)
            }
            sprite.blendMode(.destinationOut)
        }
        .compositingGroup()
        .foregroundStyle(.white)
        .opacity(0.8)
        .accessibilityHidden(true)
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
    let participants: [LocalRaceParticipant]
    private let makeScene: () -> LocalRaceScene?

    init(level: LevelDocument, starts: [StartConfiguration], participants: [LocalRaceParticipant],
         parameters: GameParameters = .load()) {
        self.level = level
        self.participants = participants
        makeScene = {
            guard let race = try? LocalRace(level: level, starts: starts, participants: participants,
                                            parameters: parameters) else { return nil }
            return LocalRaceScene(race: race)
        }
    }

    init(level: LevelDocument, humanCandidates: [StartConfiguration], computerCandidates: [StartConfiguration],
         participants: [LocalRaceParticipant], parameters: GameParameters = .load()) {
        self.level = level
        self.participants = participants
        makeScene = {
            let makeRace = {
                let starts = LocalRaceParticipant.assignStarts(to: participants, human: humanCandidates,
                                                               computer: computerCandidates)
                return try? LocalRace(level: level, starts: starts, participants: participants, parameters: parameters)
            }
            guard let race = makeRace() else { return nil }
            return LocalRaceScene(race: race, makeRace: makeRace)
        }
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

                switch phase {
                case .waiting, .countdown, .running:
                    touchBoard(scene)
                        .ignoresSafeArea()
                case .finished:
                    EmptyView()
                }

                VStack {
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
                            .allowsHitTesting(false)
                        Spacer()
                    }
                    Spacer()
                }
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
            GameAudio.shared.select(.race)
            // State 持有場景；View 初始化及 body 重繪都不抽選。
            if scene == nil {
                scene = makeScene()
            }
            scene?.onChange = { phase, ready in
                self.phase = phase
                self.ready = ready
            }
            ready = scene?.readyPlayers ?? []
            scene?.setActive(simulationActive)
        }
        .onChange(of: simulationActive) { _, active in scene?.setActive(active) }
        .onDisappear {
            GameAudio.shared.select(.menu)
            scene?.onChange = nil
            scene?.setActive(false)
        }
    }

    private func touchBoard(_ scene: LocalRaceScene) -> some View {
        GeometryReader { proxy in
            let layout = LocalRaceTouchLayout(size: proxy.size, participants: participants)
            let touchLayout = phase.touchLayout
            ZStack(alignment: .topLeading) {
                if touchLayout == .perimeter {
                    ForEach(0..<layout.slotCount, id: \.self) { zoneIndex in
                        if let index = layout.playerIndex(for: zoneIndex) {
                            layout.perimeterPath(for: zoneIndex, inset: LocalRaceTouchLayout.runningBorderWidth / 2)
                                .stroke(zoneColor(index).opacity(0.7), lineWidth: LocalRaceTouchLayout.runningBorderWidth)
                                .accessibilityHidden(true)
                                .allowsHitTesting(false)
                        }
                    }
                } else if touchLayout == .ready {
                    ForEach(0..<layout.slotCount, id: \.self) { zoneIndex in
                        let index = layout.playerIndex(for: zoneIndex)
                        zone(index, rect: layout.rect(for: zoneIndex),
                             upsideDown: layout.humanPlayerIndices.count == 4 && zoneIndex < 2)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                LocalRaceTouchView(participants: participants, phase: phase, ready: ready, onPress: scene.press)
            }
        }
    }

    private func zoneColor(_ index: Int?) -> Color {
        let colors: [Color] = [.cyan, .red, .yellow, .green]
        return index.map { colors[participants[$0].slot] } ?? .gray
    }

    private func zone(_ index: Int?, rect: CGRect, upsideDown: Bool) -> some View {
        let color = zoneColor(index)
        let waiting = phase == .waiting
        return ZStack(alignment: waiting ? .center : .bottomLeading) {
            Rectangle()
                .fill(color.opacity(waiting ? 0.18 : 0.035))
                .overlay {
                    Rectangle().strokeBorder(color.opacity(waiting ? 0.7 : 0.32), lineWidth: 1)
                }
            if let index {
                VStack(spacing: 4) {
                    Text(participants[index].title)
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
                .rotationEffect(.degrees(upsideDown ? 180 : 0))
                .padding(5)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }

    private func resultTitle(_ winners: [Int]) -> String {
        if winners.isEmpty { return "全員淘汰" }
        let names = winners.map { participants[$0].title }.joined(separator: "、")
        return winners.count == 1 ? "\(names) 獲勝" : "\(names) 並列獲勝"
    }
}

private extension LocalRaceParticipant {
    var palette: RunnerPalette { isComputer ? .computer : RunnerPalette.playerChoices[slot] }
    var title: String { "P\(slot + 1) \(palette.label)" }
}

struct LocalRaceTouchLayout {
    enum Mode: Equatable {
        case ready, perimeter, hidden
    }

    static let runningBorderWidth: CGFloat = 6

    let size: CGSize
    let humanPlayerIndices: [Int]

    init(size: CGSize, participants: [LocalRaceParticipant]) {
        self.size = size
        // 版面壓縮空位及電腦格，但保留實際比賽的玩家索引。
        humanPlayerIndices = participants.indices.filter { !participants[$0].isComputer }
    }

    var slotCount: Int { humanPlayerIndices.count <= 2 ? humanPlayerIndices.count : 4 }

    func playerIndex(for zoneIndex: Int) -> Int? {
        humanPlayerIndices.indices.contains(zoneIndex) ? humanPlayerIndices[zoneIndex] : nil
    }

    func rect(for index: Int) -> CGRect {
        if slotCount <= 1 { return CGRect(origin: .zero, size: size) }
        let width = size.width / 2
        let height = size.height / CGFloat(slotCount / 2)
        return CGRect(x: CGFloat(index % 2) * width, y: CGFloat(index / 2) * height,
                      width: width, height: height)
    }

    func perimeterPath(for index: Int, inset: CGFloat) -> Path {
        let zone = rect(for: index)
        let frame = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let visible = zone.intersection(frame)
        guard !visible.isEmpty else { return Path() }

        // 沿真人觸控區與螢幕外緣的交集畫線，中央分界不畫。
        return Path { path in
            if zone.minY == 0 {
                path.move(to: CGPoint(x: visible.minX, y: frame.minY))
                path.addLine(to: CGPoint(x: visible.maxX, y: frame.minY))
            }
            if zone.maxY == size.height {
                path.move(to: CGPoint(x: visible.minX, y: frame.maxY))
                path.addLine(to: CGPoint(x: visible.maxX, y: frame.maxY))
            }
            if zone.minX == 0 {
                path.move(to: CGPoint(x: frame.minX, y: visible.minY))
                path.addLine(to: CGPoint(x: frame.minX, y: visible.maxY))
            }
            if zone.maxX == size.width {
                path.move(to: CGPoint(x: frame.maxX, y: visible.minY))
                path.addLine(to: CGPoint(x: frame.maxX, y: visible.maxY))
            }
        }
    }

    func players(at points: [CGPoint]) -> [Int] {
        // 每根手指依落點分派；就緒及空中翻轉各自由遊戲規則判斷。
        points.compactMap { point in
            guard let zoneIndex = humanPlayerIndices.indices.first(where: { rect(for: $0).contains(point) }) else {
                return nil
            }
            return humanPlayerIndices[zoneIndex]
        }.sorted()
    }
}

private struct LocalRaceTouchView: UIViewRepresentable {
    let participants: [LocalRaceParticipant]
    let phase: LocalRace.Phase
    let ready: Set<Int>
    let onPress: ([Int]) -> Void

    func makeUIView(context: Context) -> TouchSurface {
        let view = TouchSurface()
        view.isMultipleTouchEnabled = true
        return view
    }

    func updateUIView(_ view: TouchSurface, context: Context) {
        view.participants = participants
        view.phase = phase
        view.ready = ready
        view.onPress = onPress
        view.updateAccessibility()
    }

    final class TouchSurface: UIView {
        var participants: [LocalRaceParticipant] = []
        var phase = LocalRace.Phase.waiting
        var ready: Set<Int> = []
        var onPress: (([Int]) -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            let layout = LocalRaceTouchLayout(size: bounds.size, participants: participants)
            let players = layout.players(at: touches.map { $0.location(in: self) })
            guard !players.isEmpty else { return }
            onPress?(players)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateAccessibility()
        }

        func updateAccessibility() {
            let layout = LocalRaceTouchLayout(size: bounds.size, participants: participants)
            accessibilityElements = layout.humanPlayerIndices.enumerated().map { zoneIndex, index in
                let element = PlayerControl(accessibilityContainer: self)
                element.accessibilityLabel = participants[index].title
                element.accessibilityValue = phase == .waiting
                    ? (ready.contains(index) ? "已就緒" : "點此準備")
                    : (phase == .running ? "翻轉重力" : nil)
                element.accessibilityIdentifier = "local-race-player-\(index + 1)"
                element.accessibilityTraits = .button
                element.accessibilityFrameInContainerSpace = layout.rect(for: zoneIndex)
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

final class LocalRaceScene: SKScene {
    var onChange: ((LocalRace.Phase, Set<Int>) -> Void)?
    private let initialRace: LocalRace
    private let makeRace: (() -> LocalRace?)?
    private var race: LocalRace
    var readyPlayers: Set<Int> { race.ready }
    var presentedPhase: LocalRace.Phase {
        // 名次由物理當下決定，等仍在畫面上的離場動畫播完才公布。
        if case .finished = race.phase, exitAnimations.contains(where: { $0?.isComplete == false }) {
            return .running
        }
        return race.phase
    }
    private let followCamera = SKCameraNode()
    private let backdropLayer: RunBackdropLayer
    private let runners: [RunnerNode]
    private var animationPhases: [TimeInterval]
    private(set) var exitAnimations: [RunnerExitAnimation?]
    private var lastUpdate: TimeInterval?
    private var active = true

    init(race: LocalRace, makeRace: (() -> LocalRace?)? = nil) {
        self.initialRace = race
        self.makeRace = makeRace
        self.race = race
        backdropLayer = RunBackdropLayer(choice: race.level.backdrop)
        runners = race.players.map { _ in RunnerNode() }
        animationPhases = Array(repeating: 0, count: race.players.count)
        exitAnimations = Array(repeating: nil, count: race.players.count)
        super.init(size: CGSize(width: 850, height: race.level.canvasHeight))
        scaleMode = .aspectFit
        backgroundColor = SKColor(red: 0.02, green: 0.05, blue: 0.09, alpha: 1)
    }

    required init?(coder: NSCoder) { nil }

    override func didMove(to view: SKView) {
        guard followCamera.parent == nil else { return }
        addChild(followCamera)
        camera = followCamera
        followCamera.addChild(backdropLayer)
        addLevelGeometry(race.level)
        for index in runners.indices {
            let runner = runners[index]
            runner.setPalette(race.participants[index].palette)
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

    func press(_ players: [Int]) { press(players, at: CACurrentMediaTime()) }

    func press(_ players: [Int], at time: TimeInterval) {
        guard active else { return }
        let phase = presentedPhase
        let ready = race.ready
        advance(to: time)
        for player in players { race.press(player: player) }
        render()
        if phase != presentedPhase || ready != race.ready { onChange?(presentedPhase, race.ready) }
    }

    func restart(readyToStart: Bool = false) {
        if let makeRace {
            guard let freshRace = makeRace() else { return }
            race = freshRace
        } else {
            race = initialRace
        }
        if readyToStart {
            for player in race.players.indices { race.press(player: player) }
        }
        race.setViewportWidth(size.width)
        animationPhases = Array(repeating: 0, count: runners.count)
        exitAnimations = Array(repeating: nil, count: runners.count)
        lastUpdate = nil
        render()
        onChange?(presentedPhase, race.ready)
    }

    func completeStartCountdown() {
        guard case .countdown = race.phase else { return }
        race.advance(3)
        onChange?(race.phase, race.ready)
        render()
    }

    override func update(_ currentTime: TimeInterval) {
        guard active else { return }
        let phase = presentedPhase
        advance(to: CACurrentMediaTime())
        render()
        if phase != presentedPhase { onChange?(presentedPhase, race.ready) }
    }

    // 同一幀多人同時踩到方塊或抵達終點，合併成一次音效。
    private var raceSounds: RunSimulation.SoundEvents {
        race.players.reduce(into: RunSimulation.SoundEvents()) { result, player in
            result.boosts += player.soundEvents.boosts
            result.finishes += player.soundEvents.finishes
        }
    }

    func advance(to time: TimeInterval) {
        guard active, time.isFinite, time >= (lastUpdate ?? time) else { return }
        defer { lastUpdate = time }
        guard let lastUpdate else { return }
        let elapsed = time - lastUpdate
        let wasRunning = race.phase == .running
        let previous = raceSounds
        race.advance(elapsed)
        if wasRunning { GameAudio.shared.playChanges(from: previous, to: raceSounds) }
        let animationElapsed = min(elapsed, 0.1)
        for index in runners.indices {
            let player = race.players[index]
            if exitAnimations[index] != nil {
                exitAnimations[index]?.advance(animationElapsed, viewportHeight: size.height)
            } else if wasRunning {
                exitAnimations[index] = RunnerExitAnimation(player)
            }
            guard wasRunning, player.status == .running, player.grounded || player.isBlocked else { continue }
            animationPhases[index] = (animationPhases[index] + animationElapsed * Double(player.speed) / 15)
                .truncatingRemainder(dividingBy: Double(RunnerArt.runningFrames.count))
        }
    }

    private func render() {
        followCamera.position = CGPoint(x: race.worldProgress + size.width / 2, y: size.height / 2)
        backdropLayer.update(viewport: size, progress: race.worldProgress)
        for index in runners.indices {
            runners[index].render(race.players[index], animationPhase: animationPhases[index],
                                  exitAnimation: exitAnimations[index], hidesOtherDeaths: true)
        }
    }
}
