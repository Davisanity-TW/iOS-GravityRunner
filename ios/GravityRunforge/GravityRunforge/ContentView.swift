import SpriteKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Foundation

// 只裁編輯器連續方塊的透明留白，不改素材或已存地圖的座標／尺寸。
func editorConnectedTile(_ image: CGImage) -> CGImage {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let bounds: CGRect? = pixels.withUnsafeMutableBytes { bytes in
        guard let context = CGContext(
            data: bytes.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where bytes[(y * width + x) * 4 + 3] > 16 {
                // 忽略極淡陰影，讓實體邊緣貼齊相鄰格。
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
    guard let bounds else { return image }
    return image.cropping(to: bounds) ?? image
}

// 每張素材只處理一次，避免拖曳、縮放時重複掃描像素。
let connectedEditorTiles: [String: UIImage] = {
    var tiles: [String: UIImage] = [:]
    for name in ["GroundBlockV3", "SpeedBlockV3", "HazardBlockV3"] {
        guard let image = UIImage(named: name), let cgImage = image.cgImage else { continue }
        tiles[name] = UIImage(cgImage: editorConnectedTile(cgImage), scale: image.scale, orientation: image.imageOrientation)
    }
    return tiles
}()

private struct ReturnToMainScreenKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var returnToMainScreen: (() -> Void)? {
        get { self[ReturnToMainScreenKey.self] }
        set { self[ReturnToMainScreenKey.self] = newValue }
    }
}

struct ContentView: View {
    @State private var navigationID = UUID()

    var body: some View {
        NavigationStack {
            StartScreenView()
                .toolbar(.hidden, for: .navigationBar)
        }
        .id(navigationID)
        .environment(\.returnToMainScreen, { navigationID = UUID() })
    }
}

private struct StartScreenView: View {
    @ObservedObject private var generation = MapGeneration.shared
    @ObservedObject private var audio = GameAudio.shared
    @State private var atHome = false

    var body: some View {
        GeometryReader { proxy in
            let screen = proxy.size
            let artworkAspect = 1672.0 / 941.0
            let artworkWidth = max(screen.width, screen.height * artworkAspect)
            let artworkHeight = artworkWidth / artworkAspect
            let artworkTop = (screen.height - artworkHeight) / 2
            // 選單沿用原圖的位置，裁到畫面底端時保留上方標誌。
            let menuTop = max(0, artworkTop + artworkHeight * 0.405)
            let menuBottom = min(screen.height, artworkTop + artworkHeight * 0.995)
            let menuHeight = max(0, menuBottom - menuTop)
            let menuCenterX = screen.width / 2 + artworkWidth * 0.015

            ZStack {
                Image("StartScreen")
                    .resizable()
                    .frame(width: artworkWidth, height: artworkHeight)
                    .position(x: screen.width / 2, y: screen.height / 2)
                    .accessibilityHidden(true)

                // 主圖內嵌舊按鈕，遮住的範圍跟著主圖縮放。
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: 0.026, green: 0.052, blue: 0.086))
                    .frame(width: artworkWidth * 0.27, height: artworkHeight * 0.47)
                    .position(x: menuCenterX, y: artworkTop + artworkHeight * 0.718)
                    .accessibilityHidden(true)

                let compact = menuHeight < 240
                let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: compact ? 2 : 1)

                LazyVGrid(columns: columns, spacing: 3) {
                    NavigationLink {
                        RunMapPicker()
                    } label: {
                        StartMenuButtonLabel(title: "Single Run")
                    }

                    NavigationLink {
                        MultiplayerMenuView()
                    } label: {
                        StartMenuButtonLabel(title: "Multi Run")
                    }

                    NavigationLink {
                        PracticeView()
                    } label: {
                        StartMenuButtonLabel(title: "Practice")
                    }

                    NavigationLink {
                        EditorView()
                    } label: {
                        StartMenuButtonLabel(title: "Map Editor")
                    }

                    NavigationLink {
                        SettingsView()
                    } label: {
                        StartMenuButtonLabel(title: "Settings")
                    }
                }
                .buttonStyle(PressFeedbackStyle(showGlow: false))
                .frame(width: artworkWidth * (compact ? 0.50 : 0.27), height: menuHeight)
                .position(x: menuCenterX, y: menuTop + menuHeight / 2)
            }
            .clipped()
            .overlay(alignment: .bottom) {
                if atHome, let notice = generation.notices.first {
                    Button {
                        generation.notices.removeFirst()
                    } label: {
                        Label(notice, systemImage: "xmark.circle.fill")
                            .font(.callout.bold())
                            .foregroundStyle(.white)
                            .padding(14)
                            .modifier(MapPickerCardSurface(isSelected: true))
                    }
                    .padding(.horizontal, 60)
                    .padding(.bottom, 24)
                    .accessibilityHint("關閉通知")
                }
            }
            .onAppear { atHome = true }
            .onDisappear { atHome = false }
            .task(id: screen) {
                guard screen.height > 0 else { return }
                MapMetadataCache.shared.preload(ratio: screen.width / screen.height)
            }
        }
        .ignoresSafeArea()
        // 控制鈕放在滿版背景之外，保留系統安全區且不覆蓋中央選單。
        .overlay(alignment: .topTrailing) {
            Button {
                audio.toggleMute()
            } label: {
                Image(systemName: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(.cyan.opacity(0.8), lineWidth: 1)
                    }
            }
            .buttonStyle(PressFeedbackStyle(showGlow: false))
            .accessibilityLabel(audio.isMuted ? "取消靜音" : "全部靜音")
            .accessibilityValue(audio.isMuted ? "已靜音" : "聲音開啟")
            .accessibilityIdentifier("main-audio-mute")
            .padding(12)
        }
    }

}

private struct StartMenuButtonLabel: View {
    let title: String

    var body: some View {
        let outline = StartMenuButtonOutline()
        Text(title)
            .textCase(.uppercase)
            .font(.system(size: 16, weight: .bold))
            .tracking(0.6)
            .minimumScaleFactor(0.7)
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 26)
            .frame(maxWidth: .infinity)
            .frame(height: 39)
            .background {
                outline.fill(LinearGradient(colors: [
                    Color(red: 0.055, green: 0.12, blue: 0.16),
                    Color(red: 0.025, green: 0.055, blue: 0.08)
                ], startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                outline.stroke(.cyan.opacity(0.8), lineWidth: 1.5)
                    .shadow(color: .cyan.opacity(0.4), radius: 3)
            }
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(red: 0.64, green: 0.91, blue: 0.28))
                    .padding(.trailing, 11)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

private struct StartMenuButtonOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let cut: CGFloat = 8
        return Path { path in
            path.addLines([
                CGPoint(x: rect.minX + cut, y: rect.minY),
                CGPoint(x: rect.maxX - cut, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY + cut),
                CGPoint(x: rect.maxX, y: rect.maxY - cut),
                CGPoint(x: rect.maxX - cut, y: rect.maxY),
                CGPoint(x: rect.minX + cut, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY - cut),
                CGPoint(x: rect.minX, y: rect.minY + cut)
            ])
            path.closeSubpath()
        }
    }
}

struct MainMenuButtonLabel: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 17, weight: .bold, design: .monospaced))
            .minimumScaleFactor(0.7)
            .foregroundStyle(.white)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(Color(red: 0.050, green: 0.118, blue: 0.166), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.cyan.opacity(0.7), lineWidth: 1)
            }
            .contentShape(Rectangle())
    }
}

private struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("runner.palette") private var palette = RunnerPalette.blue

    var body: some View {
        VStack(spacing: 16) {
            ZStack(alignment: .leading) {
                Text("SETTINGS")
                    .font(.title2.monospaced().bold())
                    .frame(maxWidth: .infinity)
                BackButton { dismiss() }
            }
            Spacer(minLength: 0)
            Text("角色配色")
                .font(.headline)
            HStack(spacing: 10) {
                ForEach(RunnerPalette.playerChoices) { choice in
                    Button {
                        palette = choice
                    } label: {
                        paletteCard(choice, selected: palette == choice)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.label)
                    .accessibilityAddTraits(palette == choice ? .isSelected : [])
                }
                paletteCard(.computer)
                    .accessibilityLabel(RunnerPalette.computer.label)
            }
            .frame(maxWidth: 700)
            NavigationLink {
                GameParametersView()
            } label: {
                MainMenuButtonLabel("遊戲參數")
            }
            .buttonStyle(PressFeedbackStyle(showGlow: false))
            .frame(width: 220)
            Spacer(minLength: 0)
        }
        .padding(16)
        .foregroundStyle(.white)
        .background {
            Image("PracticeBackground")
                .resizable()
                .scaledToFill()
                .overlay(.black.opacity(0.55))
                .ignoresSafeArea()
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func paletteCard(_ choice: RunnerPalette, selected: Bool = false) -> some View {
        VStack(spacing: 4) {
            RunnerPalettePreview(palette: choice)
                .frame(height: 82)
                .accessibilityHidden(true)
            Text(choice.label)
                .font(.caption.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .background(Color(red: 0.08, green: 0.13, blue: 0.18), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? .cyan : .white.opacity(0.2), lineWidth: selected ? 2 : 1)
        }
    }
}

private struct GameParametersView: View {
    private enum Parameter: String, CaseIterable, Identifiable {
        case player = "玩家基本速度"
        case computer = "電腦基本速度"
        case singleWorld = "單人地圖基本速度"
        case multiplayerWorld = "多人地圖基本速度"
        case strength = "電腦強度"
        case boost = "加速方塊增速"
        case accelerationStart = "基速起算距離"
        case accelerationInterval = "基速增加間距"
        case accelerationIncrement = "每段基速增量"
        case baseSpeedLimit = "基速上限"

        var id: Self { self }

        var key: WritableKeyPath<GameParameters, Int> {
            switch self {
            case .player: \.playerSpeed
            case .computer: \.computerSpeed
            case .singleWorld: \.singleWorldSpeed
            case .multiplayerWorld: \.multiplayerWorldSpeed
            case .strength: \.computerStrength
            case .boost: \.boostIncrement
            case .accelerationStart: \.accelerationStart
            case .accelerationInterval: \.accelerationInterval
            case .accelerationIncrement: \.accelerationIncrement
            case .baseSpeedLimit: \.baseSpeedLimit
            }
        }

        var range: ClosedRange<Int> {
            switch self {
            case .strength: GameParameters.strengthRange
            case .boost: GameParameters.boostRange
            case .accelerationStart: GameParameters.accelerationStartRange
            case .accelerationInterval: GameParameters.accelerationIntervalRange
            case .accelerationIncrement: GameParameters.accelerationIncrementRange
            case .baseSpeedLimit: GameParameters.baseSpeedLimitRange
            default: GameParameters.speedRange
            }
        }

        var unit: String {
            switch self {
            case .strength: "級"
            case .accelerationStart, .accelerationInterval: "點"
            default: "點/秒"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var parameters = GameParameters.load()
    @State private var editing: Parameter?
    @State private var input = ""

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                BackButton { dismiss() }
                Spacer()
                Text("遊戲參數").font(.title2.bold())
                Spacer()
                Button("恢復預設") { parameters = .init() }
                    .buttonStyle(.bordered)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Parameter.allCases) { parameter in
                        parameterRow(parameter)
                    }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .background { MapPickerBackdrop() }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: parameters) { _, value in value.save() }
        .alert(editing?.rawValue ?? "輸入數值", isPresented: Binding(
            get: { editing != nil }, set: { if !$0 { editing = nil } }
        ), presenting: editing) { parameter in
            TextField("數值", text: $input).keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("套用") {
                if let value = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    parameters[keyPath: parameter.key] = GameParameters.clamp(value, to: parameter.range)
                }
            }
        } message: { parameter in
            Text("範圍 \(parameter.range.lowerBound)～\(parameter.range.upperBound) \(parameter.unit)")
        }
    }

    private func stepButton(_ parameter: Parameter, increasing: Bool) -> some View {
        let current = parameters[keyPath: parameter.key]
        let target = GameParameters.stepped(current, increasing: increasing, in: parameter.range)
        return Button {
            parameters[keyPath: parameter.key] = target
        } label: {
            Image(systemName: increasing ? "plus.circle.fill" : "minus.circle.fill")
                .font(.title2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.cyan)
        .disabled(target == current)
        .opacity(target == current ? 0.35 : 1)
        .accessibilityLabel((increasing ? "增加" : "減少") + parameter.rawValue)
        .accessibilityValue(String(target))
    }

    private func parameterRow(_ parameter: Parameter) -> some View {
        let current = parameters[keyPath: parameter.key]
        let range = Double(parameter.range.lowerBound)...Double(parameter.range.upperBound)
        return HStack(spacing: 4) {
            Text(parameter.rawValue)
                .font(.callout.bold())
                .frame(width: 132, alignment: .leading)
            stepButton(parameter, increasing: false)
            Slider(value: Binding(
                get: { Double(parameters[keyPath: parameter.key]) },
                set: { parameters[keyPath: parameter.key] = Int($0) }
            ), in: range, step: 1)
            .tint(.cyan)
            .accessibilityLabel(parameter.rawValue)
            stepButton(parameter, increasing: true)
            Button {
                input = String(current)
                editing = parameter
            } label: {
                Text("\(current) \(parameter.unit)")
                    .font(.callout.monospacedDigit().bold())
                    .frame(minWidth: 74)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("輸入\(parameter.rawValue)")
            .accessibilityValue(String(current))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .modifier(MapPickerCardSurface(isSelected: false))
    }
}

struct RunnerPalettePreview: View {
    @State private var scene: SKScene

    init(palette: RunnerPalette) {
        let preview = SKScene(size: CGSize(width: 104, height: 88))
        preview.scaleMode = .aspectFit
        preview.backgroundColor = .clear
        let runner = SKSpriteNode(texture: RunnerArt.runningFrames[0])
        let height: CGFloat = 72
        runner.size = CGSize(width: height * runner.size.width / max(1, runner.size.height), height: height)
        runner.position = CGPoint(x: preview.size.width / 2, y: preview.size.height / 2)
        runner.shader = palette.makeShader()
        preview.addChild(runner)
        _scene = State(initialValue: preview)
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / scene.size.width, proxy.size.height / scene.size.height)
            SpriteView(scene: scene, options: [.allowsTransparency])
                .frame(width: scene.size.width * scale, height: scene.size.height * scale)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .allowsHitTesting(false)
    }
}

struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("返回", systemImage: "chevron.left")
                .modifier(CompactGameButtonSurface())
        }
        .buttonStyle(PressFeedbackStyle(showGlow: false))
        .accessibilityLabel("返回")
    }
}

private struct CompactGameButtonSurface: ViewModifier {
    var isSelected = false

    func body(content: Content) -> some View {
        content
            .font(.caption.bold())
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? Color(red: 0.08, green: 0.25, blue: 0.32) : .black.opacity(0.65), in: Capsule())
            .overlay {
                Capsule()
                    .stroke(.cyan.opacity(isSelected ? 1 : 0.75), lineWidth: isSelected ? 2 : 1)
            }
    }
}

struct PressFeedbackStyle: ButtonStyle {
    var showGlow = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed && showGlow {
                    Image("ButtonPressedGlow")
                        .resizable()
                        .scaledToFill()
                        .opacity(0.9)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .shadow(color: .cyan.opacity(configuration.isPressed ? 0.8 : 0), radius: 14)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, isPressed in
                guard isPressed else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}

enum RunPauseMode: Equatable {
    case playing, menu, restartOptions, countdown(Int)

    var isPlaying: Bool { self == .playing }
}

struct RunPauseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("暫停", systemImage: "pause.fill")
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.black.opacity(0.65), in: Capsule())
                .overlay { Capsule().strokeBorder(.cyan.opacity(0.7), lineWidth: 1) }
                .frame(minHeight: 44)
        }
        .foregroundStyle(.white)
        .buttonStyle(PressFeedbackStyle(showGlow: false))
    }
}

struct RunPauseOverlay: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var audio = GameAudio.shared
    @Binding var mode: RunPauseMode
    var restartCheckpoint: (() -> Void)? = nil
    var checkpointTitle = "從檢查點開始"
    let restartFromStart: () -> Void
    let returnHome: () -> Void
    var countdownCompleted: () -> Void = {}

    var body: some View {
        if !mode.isPlaying {
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                switch mode {
                case .playing:
                    EmptyView()
                case .menu, .restartOptions:
                    menu
                case .countdown(let seconds):
                    Text("\(seconds)")
                        .font(.system(size: 76, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28)
                        .background(.black.opacity(0.5), in: Capsule())
                        .accessibilityIdentifier("run-pause-countdown")
                        .task(id: scenePhase) {
                            guard scenePhase == .active else { return }
                            do { try await Task.sleep(for: .seconds(1)) }
                            catch { return }
                            guard !Task.isCancelled, mode == .countdown(seconds) else { return }
                            if seconds > 1 {
                                mode = .countdown(seconds - 1)
                            } else {
                                countdownCompleted()
                                mode = .playing
                            }
                        }
                        .id(seconds)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var menu: some View {
        // 小螢幕及放大文字時可捲動，不改變暫停／倒數狀態。
        ViewThatFits(in: .vertical) {
            menuPanel
            ScrollView {
                menuPanel
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: 238)
        }
        .padding(12)
    }

    private var menuPanel: some View {
        VStack(spacing: 8) {
            if mode == .restartOptions, let restartCheckpoint {
                button(checkpointTitle) { restart(restartCheckpoint) }
                button("從頭開始") { restart(restartFromStart) }
                button("返回暫停選單") { mode = .menu }
            } else {
                button("繼續") { mode = .countdown(3) }
                button("重新開始") {
                    if restartCheckpoint != nil { mode = .restartOptions }
                    else { restart(restartFromStart) }
                }
                button("返回主畫面", action: returnHome)
                Toggle("音樂", isOn: $audio.musicEnabled)
                    .accessibilityIdentifier("pause-music-toggle")
                Toggle("音效", isOn: $audio.effectsEnabled)
                    .accessibilityIdentifier("pause-effects-toggle")
            }
        }
        .font(.system(.body, design: .monospaced).bold())
        .foregroundStyle(.white)
        .tint(.cyan)
        .padding(14)
        .frame(maxWidth: 238)
        .background(.black, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.cyan, lineWidth: 1) }
        .compositingGroup()
        .opacity(0.5)
        .accessibilityAddTraits(.isModal)
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { MainMenuButtonLabel(title) }
            .buttonStyle(PressFeedbackStyle(showGlow: false))
    }

    private func restart(_ action: () -> Void) {
        action()
        mode = .countdown(3)
    }
}

struct SingleRunView: View {
    let level: LevelDocument
    var showsMapName = false
    var start: StartConfiguration? = nil
    var parameters: GameParameters = .load()
    var checkedWidth: CGFloat? = nil
    var witnesses: [RunWitness] = []
    var back: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var ready: LevelDocument? = nil
    @State private var launchStart: StartConfiguration? = nil
    @State private var failure: String? = nil

    var body: some View {
        if !level.hasGeneratedCheckpoints {
            GameView(level: level, showsMapName: showsMapName, start: start, parameters: parameters)
        } else {
            GeometryReader { frame in
                let width = frame.size.height > 0 ? frame.size.width * level.canvasHeight / frame.size.height : 0
                Group {
                    if let ready {
                        GameView(level: ready, showsMapName: showsMapName, start: launchStart, parameters: parameters)
                    } else {
                        VStack(spacing: 16) {
                            if let failure {
                                Text(failure).multilineTextAlignment(.center)
                            } else {
                                ProgressView("確認生成檢查點…").tint(.cyan)
                            }
                            BackButton { if let back { back() } else { dismiss() } }
                        }
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .task(id: width) { await prepare(width: width) }
            }
            .ignoresSafeArea()
            .background(.black)
            .foregroundStyle(.white)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func prepare(width: CGFloat) async {
        // 已開跑後由 GameScene resize；不得換掉 scene 或丟失捕獲歷史。
        guard ready == nil, width.isFinite, width > 0, !Task.isCancelled else { return }
        failure = nil
        if width == checkedWidth {
            launchStart = start
            ready = level
            return
        }
        let map = level
        let rules = parameters
        let previousWitnesses = witnesses
        let needsStartCheck = checkedWidth.map { abs($0 - width) >= 0.001 } ?? false
        let isPlaytest = checkedWidth == nil
        let task = Task.detached(priority: .userInitiated) {
            let primary = try map.validatedStartConfiguration(x: LevelDocument.centeredStartX(viewportWidth: width),
                                                               isCancelled: { Task.isCancelled })
            var hints = previousWitnesses
            if needsStartCheck {
                let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: width, bundledMapID: nil,
                                                               parameters: rules, startingWitnesses: hints)
                guard report.verdict == .playable else {
                    throw LevelError.invalid("目前遊戲畫框無法確認可安全起跑及通關。")
                }
                hints = report.witnesses
            } else if isPlaytest {
                let generated = PlayabilityAnalyzer.generatedEntryWitnesses(in: map, viewportWidth: width,
                                                                            parameters: rules, stopped: { Task.isCancelled })
                let report = PlayabilityAnalyzer.analyze(level: map, viewportWidth: width, limits: .forMap(map, compact: true),
                                                         requiresStartRunway: true, startingWitnesses: generated,
                                                         continuingFrom: primary, parameters: rules)
                guard report.verdict == .playable else {
                    throw LevelError.invalid("目前試玩畫框無法確認能從起點抵達生成檢查點及終點。")
                }
                hints = report.witnesses
            }
            return try MapRecipe.preparingCheckpoints(in: map, viewportWidth: width, parameters: rules, witnesses: hints)
        }
        do {
            let prepared = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            launchStart = needsStartCheck ? nil : start
            ready = prepared
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
    }
}

struct GameView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.returnToMainScreen) private var returnToMainScreen
    @AppStorage("runner.palette") private var palette = RunnerPalette.blue
    @State private var scene: GameScene
    @State private var pauseMode = RunPauseMode.playing
    private let mapName: String?
    private let isPractice: Bool
    private let hasPracticeCheckpoint: Bool

    init(level: LevelDocument, isPractice: Bool = false,
         practiceSection: RunSimulation.PracticeSection? = nil, showsMapName: Bool = false,
         start: StartConfiguration? = nil, parameters: GameParameters = .load()) {
        mapName = showsMapName ? level.name : nil
        self.isPractice = isPractice
        hasPracticeCheckpoint = practiceSection != nil
        _scene = State(initialValue: GameScene(level: level, isPractice: isPractice,
                                              practiceSection: practiceSection, start: start, parameters: parameters))
    }

    private var simulationActive: Bool { scenePhase == .active && pauseMode.isPlaying }

    private var restartCheckpoint: (() -> Void)? {
        if !isPractice { return scene.restartFromCheckpoint }
        if hasPracticeCheckpoint { return scene.restartFromPracticeCheckpoint }
        return nil
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GeometryReader { proxy in
                SpriteView(scene: scene)
                    .onAppear {
                        GameAudio.shared.select(.solo)
                        scene.setRunnerPalette(palette)
                        scene.resizeViewport(proxy.size)
                    }
                    .onDisappear { GameAudio.shared.select(.menu) }
                    .onChange(of: proxy.size) { _, size in scene.resizeViewport(size) }
                    .background(.black)
                    .accessibilityLabel("遊戲畫面")
                    .accessibilityAction(named: Text("翻轉重力／重試"), scene.activate)
            }
            .ignoresSafeArea()

            HStack {
                RunPauseButton {
                    scene.setActive(false)
                    pauseMode = .menu
                }
                if let mapName {
                    Text(mapName)
                        .font(.caption.bold())
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.65), in: Capsule())
                        .accessibilityIdentifier("run-map-name")
                }
            }
            .padding(12)
        }
        .allowsHitTesting(pauseMode.isPlaying)
        .accessibilityHidden(!pauseMode.isPlaying)
        .overlay {
            RunPauseOverlay(mode: $pauseMode, restartCheckpoint: restartCheckpoint,
                            checkpointTitle: isPractice ? "從練習檢查點開始" : "從檢查點開始",
                            restartFromStart: { scene.restartFromBeginning(keepingPracticeSection: false) },
                            returnHome: { if let returnToMainScreen { returnToMainScreen() } else { dismiss() } })
        }
        .onChange(of: simulationActive, initial: true) { _, active in scene.setActive(active) }
        .onDisappear { scene.setActive(false) }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct EditorGenerationLock: ViewModifier {
    @ObservedObject var generation: MapGeneration

    func body(content: Content) -> some View {
        content
            .disabled(generation.running)
            .allowsHitTesting(!generation.running)
            .accessibilityHidden(generation.running)
            .overlay {
                if generation.running { generationOverlay }
            }
            .navigationBarBackButtonHidden(generation.running)
    }

    private var generationOverlay: some View {
        ZStack {
            Color.black.opacity(0.7)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(spacing: 16) {
                ProgressView("生成中…")
                    .tint(.cyan)
                    .font(.headline)
                    .accessibilityIdentifier("editor-generation-progress")
                Button(action: { generation.cancel() }) {
                    MainMenuButtonLabel("取消生成")
                }
                .buttonStyle(PressFeedbackStyle(showGlow: false))
                .accessibilityIdentifier("editor-generation-cancel")
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: 250)
            .modifier(MapPickerCardSurface(isSelected: true))
            .padding(.horizontal, 16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

private struct EditorView: View {
    @ObservedObject private var generation = MapGeneration.shared
    @State private var showGenerator = false
    @State private var showGeneratorLimit = false
    @State private var generationHandoff = MapGeneration.EditorHandoff()
    @State private var editorPresent = false
    @State private var showRenamePrompt = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var objects: [EditorObject] = []
    @State private var undoStack: [[EditorObject]] = []
    @State private var redoStack: [[EditorObject]] = []
    @State private var editBaseline: [EditorObject]?
    @State private var savedMaps: [SavedMap] = []
    @State private var storageReady = false
    @State private var editorError: String?
    @State private var playtestMap: SavedMap?
    @State private var analysisTask: Task<(PlayabilityAnalyzer.Report, Int?, String?), Never>?
    @State private var analysisMessage: String?
    @State private var analysisTarget: LevelDocument.DiagnosticTarget?
    @State private var analysisFocus: CGPoint?
    @State private var displayedStart: CGPoint?
    @State private var startTask: Task<(CGPoint?, Int)?, Never>?
    @State private var playerCapacity: Int?
    @State private var verifiedPlayerCapacity: Int?
    @State private var gameViewportSize: CGSize = .zero
    @State private var currentMapID: UUID?
    @State private var unnamedMapID = UUID()
    @State private var lastSavedObjects: [EditorObject] = []
    @State private var lastSavedMapSize: MapSizeOption = .small
    @State private var lastSavedBackdrop: RunBackdrop = .random
    @State private var mapName = "未命名地圖"
    @State private var selectedObjectID: UUID?
    @State private var paintKind: EditorObjectKind?
    @State private var isEraseMode = false
    @State private var showMapLibrary = false
    @State private var showSavePrompt = false
    @State private var showLimitAlert = false
    @State private var showResetConfirmation = false
    @State private var draftMapName = ""
    @State private var mapHeight: CGFloat = 0
    @State private var fitScale: CGFloat = 1
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var mapSizeOption: MapSizeOption = .small
    @State private var backdrop: RunBackdrop = .random
    @State private var generatedDifficulty: MapDifficulty?
    @GestureState private var pinchZoom: CGFloat = 1
    private let scrollBarThickness: CGFloat = 28
    private let scrollBarGap: CGFloat = 6
    private let topScrollBarGap: CGFloat = 16
    private let bottomGestureClearance: CGFloat = 24

    var body: some View {
        GeometryReader { screen in
            let screenHeight = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    BackButton {
                        guard !generation.running else { return }
                        generationHandoff.leave()
                        editorPresent = false
                        dismiss()
                    }

                    Button {
                        draftMapName = mapName
                        showRenamePrompt = true
                    } label: {
                        Text(mapName)
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: 104, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重新命名地圖：\(mapName)")

                    Text(LevelDocument.mapDetailsLabel(size: mapSizeOption, difficulty: generatedDifficulty))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            Text("\(Int((zoom * fitScale * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button {
                                if savedMaps.count >= LocalMapStore.maxMapCount {
                                    showGeneratorLimit = true
                                } else {
                                    showGenerator = true
                                }
                            } label: {
                                EditorToolbarLabel("自動生成", icon: "wand.and.stars")
                            }
                            .disabled(!storageReady)
                            Button {
                                isEraseMode.toggle()
                                paintKind = nil
                                selectedObjectID = nil
                            } label: {
                                EditorToolbarLabel("橡皮擦", icon: isEraseMode ? "eraser.fill" : "eraser", isSelected: isEraseMode)
                            }
                            .accessibilityLabel(isEraseMode ? "關閉橡皮擦" : "開啟橡皮擦")
                            Button {
                                recordChangedEdit()
                                editBaseline = nil
                                guard let previous = undoStack.popLast() else { return }
                                let oldContext = generationContext
                                redoStack.append(objects)
                                objects = previous
                                generationHandoff.contentChanged(from: oldContext, to: generationContext)
                                selectedObjectID = nil
                            } label: {
                                EditorToolbarLabel("復原", icon: "arrow.uturn.backward")
                            }
                            .disabled(undoStack.isEmpty)
                            Button {
                                recordChangedEdit()
                                editBaseline = nil
                                guard let next = redoStack.popLast() else { return }
                                let oldContext = generationContext
                                undoStack.append(objects)
                                objects = next
                                generationHandoff.contentChanged(from: oldContext, to: generationContext)
                                selectedObjectID = nil
                            } label: {
                                EditorToolbarLabel("重做", icon: "arrow.uturn.forward")
                            }
                            .disabled(redoStack.isEmpty)
                            Button {
                                let width = screen.size.width + screen.safeAreaInsets.leading + screen.safeAreaInsets.trailing
                                analyzeMap(viewportWidth: width * mapHeight / screenHeight)
                            } label: {
                                EditorToolbarLabel(analysisTask == nil ? "檢查可玩性" : "分析中", icon: analysisTask == nil ? "checkmark.shield" : "hourglass")
                            }
                            .disabled(analysisTask != nil)
                            .accessibilityLabel(analysisTask == nil ? "檢查可玩性" : "正在分析地圖")
                            Button {
                                let map = SavedMap(name: mapName, objects: objects, mapSize: mapSizeOption, canvasHeight: mapHeight, backdrop: backdrop)
                                do {
                                    if !map.hasGeneratedCheckpoints {
                                        try map.validateForPlay(startX: LevelDocument.centeredStartX(viewportWidth: gameViewportWidth))
                                    }
                                    playtestMap = map
                                } catch { editorError = error.localizedDescription }
                            } label: {
                                EditorToolbarLabel("試玩", icon: "play.fill")
                            }
                            Button {
                                saveMap()
                            } label: {
                                EditorToolbarLabel("儲存", icon: "square.and.arrow.down")
                            }
                            Button {
                                showMapLibrary = true
                            } label: {
                                EditorToolbarLabel("地圖", icon: "folder")
                            }
                            Menu {
                                ForEach(MapSizeOption.allCases) { option in
                                    Button {
                                        mapSizeOption = option
                                        offset = .zero
                                        zoom = 1
                                    } label: {
                                        Label(option.label, systemImage: mapSizeOption == option ? "checkmark" : "")
                                    }
                                }
                            } label: {
                                EditorToolbarLabel("長度 \(mapSizeOption.rawValue)", icon: "rectangle.resize")
                            }
                            Menu {
                                ForEach(RunBackdrop.allCases, id: \.self) { option in
                                    Button {
                                        backdrop = option
                                    } label: {
                                        Label(option.title, systemImage: backdrop == option ? "checkmark" : "")
                                    }
                                }
                            } label: {
                                EditorToolbarLabel("背景 \(backdrop.title)", icon: "photo")
                            }
                            Button(action: requestMapReset) {
                                EditorToolbarLabel("重設", icon: "arrow.counterclockwise")
                            }
                            .disabled(!storageReady)
                            .alert("重設地圖？", isPresented: $showResetConfirmation) {
                                Button("取消", role: .cancel) {}
                                Button("清空方塊", role: .destructive, action: resetMap)
                            } message: {
                                Text("這會清空目前地圖的 \(objects.count) 個方塊並恢復初始視角。清空後可用「復原」取回方塊。")
                            }
                        }
                        .buttonStyle(PressFeedbackStyle(showGlow: false))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.trailing, 4)
                        .padding(.vertical, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .scrollIndicators(.visible)
                    .defaultScrollAnchor(.leading)
                    .accessibilityIdentifier("editor-toolbar")
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(Color(red: 0.026, green: 0.052, blue: 0.086))
                .zIndex(1)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(EditorObjectKind.paletteKinds) { kind in
                            PaletteItem(kind: kind)
                                .onTapGesture {
                                    paintKind = kind
                                    isEraseMode = false
                                    selectedObjectID = nil
                                }
                                .overlay {
                                    if paintKind == kind {
                                        Capsule()
                                            .stroke(.yellow, lineWidth: 2)
                                            .allowsHitTesting(false)
                                    }
                                }
                        }
                        let capacityLabel = verifiedPlayerCapacity.map { LevelDocument.playerCapacityLabel($0) }
                            ?? playerCapacity.map { "起跑緩衝可容納 \($0) 人" }
                        if let capacityLabel {
                            Text(capacityLabel)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .accessibilityIdentifier("editor-player-capacity")
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                .background(Color.black.opacity(0.9))

                GeometryReader { proxy in
                    let canvasOrigin = CGPoint(
                        x: scrollBarThickness + scrollBarGap,
                        y: scrollBarThickness + topScrollBarGap
                    )
                    let editorViewport = CGSize(
                        width: max(proxy.size.width - canvasOrigin.x, 0),
                        height: max(proxy.size.height - canvasOrigin.y - bottomGestureClearance, 0)
                    )
                    let canvasPinch = selectedObjectID == nil ? pinchZoom : 1
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.92)

                        ZStack(alignment: .topLeading) {
                            EditorGrid(
                                objects: $objects,
                                selectedObjectID: $selectedObjectID,
                                viewport: EditorViewport(size: editorViewport, scale: zoom * fitScale * canvasPinch,
                                                         offset: offset),
                                mapSize: mapSizeOption.canvasSize(height: mapHeight),
                                startPosition: displayedStart,
                                startLineX: gameViewportWidth > 0 ? LevelDocument.centeredStartX(viewportWidth: gameViewportWidth) : nil,
                                selectionScale: pinchZoom,
                                onEditStart: beginEdit
                            )
                                .allowsHitTesting(paintKind == nil && !isEraseMode)
                                .simultaneousGesture(
                                    MagnificationGesture()
                                        .updating($pinchZoom) { value, state, _ in
                                            guard paintKind == nil, !isEraseMode else { return }
                                            state = value
                                        }
                                        .onEnded { value in
                                            guard paintKind == nil, !isEraseMode else { return }
                                            if resizeSelection(by: value) { return }
                                            zoom = min(max(zoom * value, 0.5), 2.5)
                                            offset = clampedOffset(
                                                offset,
                                                viewport: editorViewport,
                                                scale: zoom * fitScale
                                            )
                                        }
                                )

                            if paintKind != nil || isEraseMode {
                                EditorPaintOverlay(
                                    zoom: zoom * fitScale * canvasPinch,
                                    contentOffset: offset,
                                    paintKind: paintKind,
                                    isErasing: isEraseMode,
                                    onPaintStart: beginEdit,
                                    onPaint: { kind, points in
                                        let mapSize = mapSizeOption.canvasSize(height: mapHeight)
                                        for point in points {
                                            var object = EditorObject(kind: kind, position: point,
                                                                      size: kind.editorDefaultSize,
                                                                      spansMapHeight: kind.isMarker ? true : nil)
                                            object.position = object.editorPlacement(at: point, in: mapSize)
                                            if !objects.contains(where: { $0.kind == kind && $0.position == object.position &&
                                                $0.isFullHeightMarker == object.isFullHeightMarker }) {
                                                objects.append(object)
                                            }
                                        }
                                    },
                                    onErase: { points in
                                        objects.removeAll { object in
                                            points.contains(where: object.bounds(inMapHeight: mapHeight).contains)
                                        }
                                        selectedObjectID = nil
                                    },
                                    onBlankTap: {
                                        paintKind = nil
                                        isEraseMode = false
                                        selectedObjectID = nil
                                    }
                                )
                                .frame(width: editorViewport.width, height: editorViewport.height, alignment: .topLeading)

                            }
                        }
                        .frame(width: editorViewport.width, height: editorViewport.height, alignment: .topLeading)
                        .clipped()
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            SpatialTapGesture()
                                .onEnded { value in
                                    guard paintKind == nil, !isEraseMode else { return }
                                    let scale = max(zoom * fitScale * canvasPinch, 0.01)
                                    let point = CGPoint(x: (value.location.x - offset.width) / scale,
                                                        y: (value.location.y - offset.height) / scale)
                                    if !objects.contains(where: { $0.bounds(inMapHeight: mapHeight).contains(point) }) {
                                        selectedObjectID = nil
                                    }
                                }
                        )
                        .offset(x: canvasOrigin.x, y: canvasOrigin.y)

                        EditorScrollBars(
                            contentViewportSize: editorViewport,
                            thickness: scrollBarThickness,
                            canvasOrigin: canvasOrigin,
                            mapSize: mapSizeOption.canvasSize(height: mapHeight),
                            zoom: zoom * fitScale * canvasPinch,
                            contentOffset: offset,
                            onOffsetChange: { proposed in
                                offset = clampedOffset(
                                    proposed,
                                    viewport: editorViewport,
                                    scale: zoom * fitScale * canvasPinch
                                )
                            }
                        )
                    }
                    .clipped()
                    .onChange(of: analysisFocus) { _, point in
                        guard let point else { return }
                        let scale = zoom * fitScale
                        offset = clampedOffset(
                            CGSize(width: editorViewport.width / 2 - point.x * scale,
                                   height: editorViewport.height / 2 - point.y * scale),
                            viewport: editorViewport, scale: scale
                        )
                        analysisFocus = nil
                    }
                    .onChange(of: [editorViewport.height, editorViewport.width, screenHeight], initial: true) { _, _ in
                        guard editorViewport.height > 0, screenHeight > 0 else { return }
                        objects = objects.fittingMapHeight(from: mapHeight, to: screenHeight)
                        lastSavedObjects = lastSavedObjects.fittingMapHeight(from: mapHeight, to: screenHeight)
                        undoStack = undoStack.map { $0.fittingMapHeight(from: mapHeight, to: screenHeight) }
                        redoStack = redoStack.map { $0.fittingMapHeight(from: mapHeight, to: screenHeight) }
                        editBaseline = editBaseline?.fittingMapHeight(from: mapHeight, to: screenHeight)
                        mapHeight = screenHeight
                        fitScale = editorViewport.height / screenHeight
                        offset = clampedOffset(offset, viewport: editorViewport, scale: zoom * fitScale)
                    }
                    .overlay(alignment: .topLeading) {
                        Text(selectedObjectID == nil ? "進度條平移 · 雙指縮放畫布" : "雙指縮放物件 · 點空白取消選取")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(10)
                            .offset(x: canvasOrigin.x, y: canvasOrigin.y)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text("安全區")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .padding(8)
                            .background(.black.opacity(0.5), in: Capsule())
                            .padding()
                    }
                }
            }
            .onChange(of: CGSize(width: screen.size.width + screen.safeAreaInsets.leading + screen.safeAreaInsets.trailing,
                                 height: screenHeight), initial: true) { _, size in
                gameViewportSize = size
                analysisTask?.cancel()
                analysisTask = nil
                analysisMessage = nil
                updateDisplayedStart()
            }
        }
        .background(Color.black)
        .foregroundStyle(.white)
        .modifier(EditorGenerationLock(generation: generation))
        .onChange(of: objects, initial: true) { _, _ in
            recordChangedEdit()
            updateDisplayedStart()
        }
        .onChange(of: mapHeight) { _, _ in updateDisplayedStart() }
        .onChange(of: mapSizeOption) { _, _ in
            updateDisplayedStart()
        }
        .onChange(of: generationContext) { old, new in
            generationHandoff.contentChanged(from: old, to: new)
            resumeGeneration()
        }
        .onChange(of: generationAvailable) { _, available in
            if !available { generationHandoff.hideToast() }
            resumeGeneration()
        }
        .onAppear {
            editorPresent = true
            updateDisplayedStart()
            guard !storageReady else { return }
            do {
                savedMaps = try LocalMapStore.shared.load()
                // 草稿還原完成後才開放重設，避免用尚未載入的方塊數判斷。
                defer { storageReady = true }
                editorError = LocalMapStore.shared.recoveryNotice
                if let draft = try LocalMapStore.shared.loadDraft(),
                   !savedMaps.contains(where: { $0.id == draft.id }) {
                    if mapHeight <= 0 { mapHeight = draft.canvasHeight }
                    loadMap(draft, restoringDraft: true)
                }
            }
            catch { editorError = error.localizedDescription }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
                guard !Task.isCancelled else { return }
                autoSaveIfNeeded()
            }
        }
        .fullScreenCover(item: $playtestMap) { map in SingleRunView(level: map) }
        .onDisappear {
            analysisTask?.cancel(); analysisTask = nil; startTask?.cancel(); startTask = nil
            generationHandoff.hideToast()
            // 參數頁與試玩只是暫時覆蓋；返回首頁才撤銷交付資格，不取消背景生成。
            if !showGenerator && playtestMap == nil && !showMapLibrary {
                editorPresent = false
                generationHandoff.leave()
            }
        }
        .alert("可玩性檢查", isPresented: Binding(
            get: { !generation.running && analysisMessage != nil }, set: { if !$0 { analysisMessage = nil } }
        )) {
            if let analysisTarget {
                Button("前往問題位置") { focusAnalysisTarget(analysisTarget) }
            }
            Button("知道了", role: .cancel) { analysisMessage = nil }
        } message: { Text(analysisMessage ?? "") }

        .alert("地圖操作未完成", isPresented: Binding(
            get: { editorError != nil }, set: { if !$0 { editorError = nil } }
        )) {
            Button("知道了", role: .cancel) { editorError = nil }
        } message: { Text(editorError ?? "") }
        .onReceive(generation.saved) { result in
            savedMaps = result.maps
            generationHandoff.receive(result)
            resumeGeneration()
        }
        .onReceive(generation.failed) { failure in
            guard editorPresent, generationHandoff.discardFailedRequest(failure.requestID) else { return }
            failure.claim()
            if !failure.isCancellation { editorError = failure.message }
        }
        .fullScreenCover(isPresented: $showGenerator, onDismiss: resumeGeneration) {
            MapGeneratorForm(recipe: MapRecipe(name: "星軌 " + String(UUID().uuidString.prefix(4))),
                             viewport: gameViewportSize, onGenerate: startGeneration)
        }
        .overlay(alignment: .bottom) {
            if !generation.running, let result = generationHandoff.toast {
                Text(result.message)
                    .font(.caption.bold())
                    .padding(12)
                    .background(.black.opacity(0.85), in: Capsule())
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("editor-generation-saved")
            } else if !generation.running, let result = generationHandoff.openable {
                // 內容變更後不強迫切換；玩家明確選擇才沿用 loadMap 開啟原 ID。
                Button("「\(savedMaps.first(where: { $0.id == result.map.id })?.name ?? result.map.name)」已儲存 · 開啟新圖") {
                    do {
                        let opened = try generation.openGenerated(
                            result.map.id, context: generationContext, currentMapID: currentMapID,
                            storageReady: storageReady, onPreserved: { savedMaps = $0 },
                            load: { loadMap($0) })
                        if !opened { generationHandoff.removed(result.map.id) }
                    } catch { editorError = error.localizedDescription }
                }
                    .font(.caption.bold())
                    .padding(12)
                    .background(.black.opacity(0.85), in: Capsule())
                    .padding(.bottom, 16)
                    .disabled(!generationAvailable)
                    .accessibilityIdentifier("editor-generation-open")
            }
        }
        .task(id: generationHandoff.toast?.requestID) {
            guard let id = generationHandoff.toast?.requestID else { return }
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            generationHandoff.clearToast(id)
        }
        .alert("重新命名地圖", isPresented: $showRenamePrompt) {
            TextField("地圖名稱", text: $draftMapName)
            Button("儲存", action: renameCurrentMap)
            Button("取消", role: .cancel) {}
        }
        .alert("地圖數量已達上限", isPresented: $showGeneratorLimit) {
            Button("知道了", role: .cancel) {}
        } message: { Text(MapGeneration.fullMessage) }
        .sheet(isPresented: $showMapLibrary) {
            MapLibraryView(
                maps: $savedMaps,
                currentMapID: currentMapID,
                viewportRatio: gameViewportSize.height > 0 ? gameViewportSize.width / gameViewportSize.height : 0,
                onLoad: { loadMap($0) },
                onCreateNew: createNewMap,
                onDelete: deleteMap,
                onRename: renameMap
            )
        }
        .alert("儲存地圖", isPresented: $showSavePrompt) {
            TextField("地圖名稱", text: $draftMapName)
            Button("儲存", action: saveNewMap)
            Button("取消", role: .cancel) { }
        } message: {
            Text("最多可在本機保存 \(LocalMapStore.maxMapCount) 張地圖")
        }
        .alert("地圖數量已達上限", isPresented: $showLimitAlert) {
            Button("知道了", role: .cancel) { }
        } message: {
            Text("請先刪除一張地圖，再建立新的地圖。")
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func requestMapReset() {
        guard storageReady else { return }
        if objects.count > 50 {
            showResetConfirmation = true
        } else {
            resetMap()
        }
    }

    private func resetMap() {
        if !objects.isEmpty {
            beginEdit()
            objects.removeAll()
            recordChangedEdit()
        }
        selectedObjectID = nil
        paintKind = nil
        isEraseMode = false
        zoom = 1
        offset = .zero
    }

    private func beginEdit() {
        recordChangedEdit()
        editBaseline = objects
    }

    private func recordChangedEdit() {
        // 空白處擦拭或拖曳沒有改變方塊時，保留既有的重做歷史。
        guard let baseline = editBaseline, baseline != objects else { return }
        undoStack.append(baseline)
        redoStack.removeAll()
        editBaseline = nil
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        editBaseline = nil
    }

    private func resizeSelection(by scale: CGFloat) -> Bool {
        guard let index = objects.firstIndex(where: { $0.id == selectedObjectID }) else { return false }
        let object = objects[index]
        let resized = object.resizedInEditor(by: scale, mapSize: mapSizeOption.canvasSize(height: mapHeight))
        guard resized != object else { return true }
        beginEdit()
        objects[index] = resized
        return true
    }

    private func clampedOffset(_ proposed: CGSize, viewport: CGSize, scale: CGFloat) -> CGSize {
        let scaledMapSize = CGSize(
            width: mapSizeOption.canvasSize(height: mapHeight).width * scale,
            height: mapSizeOption.canvasSize(height: mapHeight).height * scale
        )
        let minX = min(0, viewport.width - scaledMapSize.width)
        let minY = min(0, viewport.height - scaledMapSize.height)
        return CGSize(
            width: min(max(proposed.width, minX), 0),
            height: min(max(proposed.height, minY), 0)
        )
    }

    @discardableResult
    private func persist(_ maps: [SavedMap]) -> Bool {
        guard storageReady else {
            editorError = "存檔尚未成功載入，為保護資料已停止寫入。請返回後重新開啟編輯器。"
            return false
        }
        do {
            try LocalMapStore.shared.save(maps)
            savedMaps = maps
            let ratio = gameViewportSize.height > 0 ? gameViewportSize.width / gameViewportSize.height : 0
            MapMetadataCache.shared.preload(ratio: ratio, savedMaps: maps)
            return true
        } catch { editorError = error.localizedDescription; return false }
    }

    private var gameViewportWidth: CGFloat {
        guard gameViewportSize.height > 0 else { return 0 }
        return gameViewportSize.width * mapHeight / gameViewportSize.height
    }

    private func updateDisplayedStart() {
        analysisTask?.cancel()
        analysisTask = nil
        analysisMessage = nil
        analysisTarget = nil
        startTask?.cancel()
        displayedStart = nil
        playerCapacity = nil
        verifiedPlayerCapacity = nil
        let map = SavedMap(name: mapName, objects: objects, mapSize: mapSizeOption, canvasHeight: mapHeight, backdrop: backdrop)
        let parameters = GameParameters.load()
        let width = gameViewportWidth
        guard width > 0 else { return }
        let task = Task.detached(priority: .utility) { () -> (CGPoint?, Int)? in
            guard let starts = try? map.runwayStarts(viewportWidth: width, parameters: parameters, isCancelled: { Task.isCancelled }) else { return nil }
            return (try? map.startConfiguration(x: LevelDocument.centeredStartX(viewportWidth: width),
                                               isCancelled: { Task.isCancelled }).position,
                    LevelDocument.supportedStarts(from: starts).count)
        }
        startTask = task
        Task { @MainActor in
            let result = await task.value
            guard !task.isCancelled else { return }
            displayedStart = result?.0
            playerCapacity = result?.1
            startTask = nil
        }
    }

    private func analyzeMap(viewportWidth: CGFloat) {
        let map = SavedMap(name: mapName, objects: objects, mapSize: mapSizeOption, canvasHeight: mapHeight, backdrop: backdrop)
        let parameters = GameParameters.load()
        // 與正式試玩共用物理；搜尋放背景，編輯中變更的結果不套回草稿。
        let task = Task.detached(priority: .userInitiated) { () -> (PlayabilityAnalyzer.Report, Int?, String?) in
            let report = PlayabilityAnalyzer.analyze(level: map, viewportWidth: viewportWidth, limits: .forMap(map),
                                                      requiresStartRunway: true, parameters: parameters) { Task.isCancelled }
            guard report.verdict == .playable,
                  let runway = try? map.runwayStarts(viewportWidth: viewportWidth, parameters: parameters, isCancelled: { Task.isCancelled })
            else { return (report, nil, nil) }
            let starts = PlayabilityAnalyzer.verifiedStarts(in: map, runway: runway, viewportWidth: viewportWidth,
                                                              report: report, parameters: parameters)
            let capacity = LevelDocument.supportedStarts(from: starts).count
            do {
                _ = try MapRecipe.preparingCheckpoints(in: map, viewportWidth: viewportWidth, parameters: parameters,
                                                       witnesses: report.witnesses)
                return (report, capacity, nil)
            } catch {
                return (report, capacity, error.localizedDescription)
            }
        }
        analysisTask = task
        Task { @MainActor in
            let (report, capacity, checkpointFailure) = await task.value
            guard !task.isCancelled else { return }
            analysisTask = nil
            guard objects == map.objects, mapHeight == map.canvasHeight, mapSizeOption == map.mapSize,
                  gameViewportSize.height > 0,
                  abs(gameViewportSize.width * mapHeight / gameViewportSize.height - viewportWidth) < 0.001 else {
                analysisTarget = nil
                analysisMessage = "地圖已更動，請重新檢查。"
                return
            }
            let title: String
            switch report.verdict {
            case .playable: title = "可玩：已重播兩條不同地形路線。"
            case .unplayable: title = "不可玩。"
            case .inconclusive: title = "尚未確認可玩性；仍可使用試玩自行測試。"
            }
            verifiedPlayerCapacity = capacity
            analysisTarget = report.diagnosticTarget
            let result = checkpointFailure.map { "單人不可用：\($0)" } ?? title
            analysisMessage = "\(result)\n\(report.reason)\n檢查視窗寬度：\(Int(viewportWidth)) 點；更換裝置或視窗後需重新檢查。"
        }
    }

    private func focusAnalysisTarget(_ target: LevelDocument.DiagnosticTarget) {
        isEraseMode = false
        paintKind = nil
        switch target {
        case .start:
            selectedObjectID = nil
            analysisFocus = displayedStart ?? CGPoint(x: LevelDocument.centeredStartX(viewportWidth: gameViewportWidth), y: mapHeight / 2)
        case .object(let id):
            guard let object = objects.first(where: { $0.id == id }) else { return }
            selectedObjectID = id
            analysisFocus = object.position
        }
    }

    private func saveMap() {
        if let currentMapID,
           let index = savedMaps.firstIndex(where: { $0.id == currentMapID }) {
            saveCurrentMap(at: index)
        } else if savedMaps.count < LocalMapStore.maxMapCount {
            draftMapName = mapName
            showSavePrompt = true
        } else {
            showLimitAlert = true
        }
    }

    private func saveCurrentMap(at index: Int) {
        var maps = savedMaps
        maps[index].name = mapName
        maps[index].objects = objects
        maps[index].mapSize = mapSizeOption
        maps[index].canvasHeight = mapHeight
        maps[index].backdrop = backdrop
        maps[index].generatedDifficulty = generatedDifficulty
        maps[index].updatedAt = Date()
        if persist(maps) { recordSavedContents() }
    }

    private func autoSaveIfNeeded() {
        guard !generation.running, storageReady, mapHeight >= 80,
              objects != lastSavedObjects || mapSizeOption != lastSavedMapSize || backdrop != lastSavedBackdrop else { return }
        if let currentMapID {
            guard let index = savedMaps.firstIndex(where: { $0.id == currentMapID }) else { return }
            saveCurrentMap(at: index)
        } else {
            // 草稿獨立於地圖清單保存，手動儲存時仍可自行命名。
            do {
                try LocalMapStore.shared.saveDraft(unnamedMap(named: mapName))
                recordSavedContents()
            } catch { editorError = error.localizedDescription }
        }
    }

    private func recordSavedContents() {
        lastSavedObjects = objects
        lastSavedMapSize = mapSizeOption
        lastSavedBackdrop = backdrop
    }

    private func unnamedMap(named name: String) -> SavedMap {
        SavedMap(id: unnamedMapID, name: name, objects: objects, mapSize: mapSizeOption,
                 canvasHeight: mapHeight, backdrop: backdrop, generatedDifficulty: generatedDifficulty)
    }

    private func saveNewMap() {
        let name = draftMapName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, savedMaps.count < LocalMapStore.maxMapCount else { return }
        let map = unnamedMap(named: name)
        guard persist(savedMaps + [map]) else { return }
        currentMapID = map.id
        mapName = map.name
        mapSizeOption = map.mapSize
        recordSavedContents()
        do { try LocalMapStore.shared.removeDraft(for: map.id) }
        catch { editorError = error.localizedDescription }
    }

    private func loadMap(_ map: SavedMap, restoringDraft: Bool = false) {
        let oldContext = generationContext
        generationHandoff.opened(map.id)
        analysisTask?.cancel()
        analysisTask = nil
        analysisMessage = nil
        analysisTarget = nil
        analysisFocus = nil
        startTask?.cancel()
        startTask = nil
        objects = map.editorObjects(at: mapHeight)
        zoom = 1
        offset = .zero
        currentMapID = restoringDraft ? nil : map.id
        if restoringDraft { unnamedMapID = map.id }
        mapName = map.name
        mapSizeOption = map.mapSize
        backdrop = map.backdrop
        generatedDifficulty = map.generatedDifficulty
        generationHandoff.contentChanged(from: oldContext, to: generationContext)
        recordSavedContents()
        paintKind = nil
        isEraseMode = false
        selectedObjectID = nil
        clearHistory()
    }

    private func createNewMap() {
        do {
            if storageReady, currentMapID == nil {
                try LocalMapStore.shared.removeDraft(for: unnamedMapID)
            }
            resetToUntitledMap()
        } catch { editorError = error.localizedDescription }
    }

    private func resetToUntitledMap() {
        let oldContext = generationContext
        objects = []
        currentMapID = nil
        unnamedMapID = UUID()
        mapName = "未命名地圖"
        mapSizeOption = .small
        backdrop = .random
        generatedDifficulty = nil
        generationHandoff.contentChanged(from: oldContext, to: generationContext)
        recordSavedContents()
        paintKind = nil
        isEraseMode = false
        selectedObjectID = nil
        clearHistory()
    }

    private func deleteMap(_ map: SavedMap) {
        guard persist(savedMaps.filter { $0.id != map.id }) else { return }
        generationHandoff.removed(map.id)
        if currentMapID == map.id { resetToUntitledMap() }
    }

    private func renameMap(_ map: SavedMap, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard let index = savedMaps.firstIndex(where: { $0.id == map.id }) else { return }
        var maps = savedMaps
        maps[index].name = name
        maps[index].updatedAt = Date()
        guard persist(maps) else { return }
        if currentMapID == map.id { mapName = name }
    }

    private var generationContext: MapGeneration.EditorHandoff.Context {
        .init(mapID: currentMapID ?? unnamedMapID, name: mapName, objects: objects,
              size: mapSizeOption, height: mapHeight, backdrop: backdrop, generatedDifficulty: generatedDifficulty)
    }

    private func startGeneration(_ recipe: MapRecipe) -> Bool {
        do {
            guard try generation.startEditor(recipe, viewport: gameViewportSize, context: generationContext,
                                             currentMapID: currentMapID, storageReady: storageReady,
                                             handoff: &generationHandoff,
                                             onPreserved: { savedMaps = $0 }) else { return false }
            recordSavedContents()
            return true
        } catch {
            editorError = error.localizedDescription
            showGenerator = false
            return false
        }
    }

    private var generationAvailable: Bool {
        editorPresent && scenePhase == .active && !showGenerator && !generation.running
            && playtestMap == nil && !showMapLibrary && !showSavePrompt && !showRenamePrompt
            && !showResetConfirmation && !showLimitAlert && !showGeneratorLimit
            && editorError == nil && analysisMessage == nil && analysisTask == nil
    }

    private func resumeGeneration() {
        guard let result = generationHandoff.resume(context: generationContext,
                                                    available: generationAvailable, maps: savedMaps) else { return }
        // 結果已落盤，不再 save；沿用單一入口重設視角、基準與 undo/redo。
        loadMap(result.map)
    }

    private func renameCurrentMap() {
        let name = draftMapName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let map = savedMaps.first(where: { $0.id == currentMapID }) {
            renameMap(map, to: name)
        } else {
            do {
                try LocalMapStore.shared.saveDraft(unnamedMap(named: name))
                mapName = name
                recordSavedContents()
            } catch { editorError = error.localizedDescription }
        }
    }
}

extension EditorObjectKind {
    var color: Color {
        switch self {
        case .platform: .mint
        case .hazard: .red
        case .speed: .green
        case .spawn: .blue
        // 取自既有光束素材的高彩度區域。
        case .finish: Color(.sRGB, red: 0, green: 224.0 / 255, blue: 40.0 / 255, opacity: Self.beamOpacity)
        case .checkpoint: Color(.sRGB, red: 0, green: 216.0 / 255, blue: 248.0 / 255, opacity: Self.beamOpacity)
        }
    }

    private static let beamOpacity = 0.8

    // 僅縮窄畫出的光束，保留原本的選取與觸發範圍。
    func beamStripes(in bounds: CGRect) -> [(rect: CGRect, color: Color)] {
        let rim = bounds.width * 0.05
        let core = bounds.width * 0.10
        let x = bounds.midX - rim - core / 2
        return [
            (CGRect(x: x, y: bounds.minY, width: rim, height: bounds.height), color),
            (CGRect(x: x + rim, y: bounds.minY, width: core, height: bounds.height), .white.opacity(Self.beamOpacity)),
            (CGRect(x: x + rim + core, y: bounds.minY, width: rim, height: bounds.height), color)
        ]
    }

    func drawBeam(in bounds: CGRect, context: GraphicsContext) {
        for stripe in beamStripes(in: bounds) {
            context.fill(Path(stripe.rect), with: .color(stripe.color))
        }
    }

    var editorImage: Image {
        if let image = connectedEditorTiles[assetName] { return Image(uiImage: image) }
        return Image(assetName)
    }

    var assetName: String {
        switch self {
        case .platform: "GroundBlockV3"
        case .hazard: "HazardBlockV3"
        case .speed: "SpeedBlockV3"
        case .spawn: "GroundBlockV2"
        case .checkpoint: "CheckpointBeamV1"
        case .finish: "FinishBeamV1"
        }
    }

}

private struct EditorToolbarLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let icon: String
    var isSelected: Bool

    init(_ title: String, icon: String, isSelected: Bool = false) {
        self.title = title
        self.icon = icon
        self.isSelected = isSelected
    }

    var body: some View {
        Label(title, systemImage: icon)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.white)
            .lineLimit(1)
            .modifier(CompactGameButtonSurface(isSelected: isSelected))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

private struct MapLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var maps: [SavedMap]
    let currentMapID: UUID?
    let viewportRatio: CGFloat
    let onLoad: (SavedMap) -> Void
    let onCreateNew: () -> Void
    let onDelete: (SavedMap) -> Void
    let onRename: (SavedMap, String) -> Void
    @State private var renameTarget: SavedMap?
    @State private var renameDraft = ""
    @State private var showRenamePrompt = false
    @State private var capacityLabels: [UUID: String] = [:]

    private struct CapacityRequest: Equatable {
        let revisions: [UUID: Date]
        let viewportRatio: CGFloat
    }

    var body: some View {
        let orderedMaps = maps.sorted { $0.updatedAt > $1.updatedAt }
        let request = CapacityRequest(revisions: Dictionary(uniqueKeysWithValues: maps.map { ($0.id, $0.updatedAt) }),
                                      viewportRatio: viewportRatio)
        NavigationStack {
            Group {
                if maps.isEmpty {
                    ContentUnavailableView("尚未儲存地圖", systemImage: "map", description: Text("在編輯器中按下儲存即可建立地圖。"))
                } else {
                    List {
                        ForEach(orderedMaps) { map in
                            HStack(spacing: 12) {
                                Button {
                                    onLoad(map)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(map.name)
                                            .foregroundStyle(.primary)
                                        Text(map.mapDetailsLabel)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text("更新於 \(map.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(map.objects.count) 個方塊")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(capacityLabels[map.id] ?? "檢查遊玩人數中…")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)

                                if currentMapID == map.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }

                                Menu {
                                    Button("重新命名", systemImage: "pencil") {
                                        renameTarget = map
                                        renameDraft = map.name
                                        showRenamePrompt = true
                                    }
                                    Button("刪除", systemImage: "trash", role: .destructive) { onDelete(map) }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.title3)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("我的地圖 (\(maps.count)/\(LocalMapStore.maxMapCount))")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("新增", systemImage: "plus") {
                        onCreateNew()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重新命名地圖", isPresented: $showRenamePrompt) {
                TextField("地圖名稱", text: $renameDraft)
                Button("儲存") {
                    let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, let renameTarget else { return }
                    onRename(renameTarget, name)
                }
                Button("取消", role: .cancel) { }
            }
        }
        .task(id: request) { await refreshCapacities(for: orderedMaps, viewportRatio: request.viewportRatio) }
    }

    private func refreshCapacities(for maps: [SavedMap], viewportRatio: CGFloat) async {
        capacityLabels = [:]
        guard viewportRatio.isFinite, viewportRatio > 0 else { return }

        let parameters = GameParameters.load()
        for map in maps {
            guard !Task.isCancelled else { return }
            let item = await MapMetadataCache.shared.metadata(for: map, ratio: viewportRatio,
                                                             bundled: false, parameters: parameters)
            guard !Task.isCancelled else { return }
            capacityLabels[map.id] = item.label
        }
    }
}

private struct PaletteItem: View {
    let kind: EditorObjectKind

    var body: some View {
        HStack(spacing: 6) {
            kind.editorImage
                .resizable()
                .aspectRatio(kind == .hazard ? 1 : nil, contentMode: .fit)
                .frame(width: 28, height: 28)
            Text(kind.rawValue)
        }
        .font(.caption.bold())
        .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.white.opacity(0.1), in: Capsule())
    }
}

private struct EditorPaintOverlay: View {
    let zoom: CGFloat
    let contentOffset: CGSize
    let paintKind: EditorObjectKind?
    let isErasing: Bool
    let onPaintStart: () -> Void
    let onPaint: (EditorObjectKind, [CGPoint]) -> Void
    let onErase: ([CGPoint]) -> Void
    let onBlankTap: () -> Void
    private var cell: CGFloat { paintKind?.editorGridSpacing ?? 20 }
    @State private var lastPoint: CGPoint?
    @State private var isPainting = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: isErasing ? 0 : 12)
                    .onChanged { value in
                        if !isPainting {
                            isPainting = true
                            onPaintStart()
                        }

                        let points = paintPoints(from: lastPoint ?? value.startLocation, to: value.location)
                        if isErasing {
                            onErase(points)
                        } else if let paintKind {
                            onPaint(paintKind, points)
                        }
                        lastPoint = value.location
                    }
                    .onEnded { _ in
                        lastPoint = nil
                        isPainting = false
                    }
            )
            .simultaneousGesture(
                TapGesture()
                    .onEnded {
                        if !isErasing { onBlankTap() }
                    }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func paintPoints(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        let scale = max(zoom, 0.01)
        let dx = (end.x - start.x) / scale
        let dy = (end.y - start.y) / scale
        let startInMap = CGPoint(x: (start.x - contentOffset.width) / scale,
                                 y: (start.y - contentOffset.height) / scale)
        let distance = max(abs(dx), abs(dy))
        let steps = max(Int(distance / (cell / 2)), 1)
        var seen = Set<String>()

        return (0...steps).compactMap { index in
            let progress = CGFloat(index) / CGFloat(steps)
            let touch = CGPoint(x: startInMap.x + dx * progress, y: startInMap.y + dy * progress)
            let point = isErasing ? touch : touch.snappedToGrid(spacing: cell)
            let key = "\(point.x):\(point.y)"
            guard seen.insert(key).inserted else { return nil }
            return point
        }
    }
}

private struct EditorScrollBars: View {
    let contentViewportSize: CGSize
    let thickness: CGFloat
    let canvasOrigin: CGPoint
    let mapSize: CGSize
    let zoom: CGFloat
    let contentOffset: CGSize
    let onOffsetChange: (CGSize) -> Void

    var body: some View {
        let horizontalTravel = max(0, mapSize.width * zoom - contentViewportSize.width)
        let verticalTravel = max(0, mapSize.height * zoom - contentViewportSize.height)
        ZStack(alignment: .topLeading) {
            Slider(value: progress(offset: contentOffset.width, travel: horizontalTravel) { width in
                onOffsetChange(CGSize(width: width, height: contentOffset.height))
            })
            .tint(.cyan)
            .disabled(horizontalTravel == 0)
            .accessibilityLabel("水平地圖進度")
            .frame(width: contentViewportSize.width, height: thickness)
            .offset(x: canvasOrigin.x)

            Slider(value: progress(offset: contentOffset.height, travel: verticalTravel) { height in
                onOffsetChange(CGSize(width: contentOffset.width, height: height))
            })
            .tint(.cyan)
            .disabled(verticalTravel == 0)
            .accessibilityLabel("垂直地圖進度")
            .frame(width: contentViewportSize.height, height: thickness)
            .rotationEffect(.degrees(90))
            .frame(width: thickness, height: contentViewportSize.height)
            .offset(y: canvasOrigin.y)
        }
    }

    private func progress(offset: CGFloat, travel: CGFloat, update: @escaping (CGFloat) -> Void) -> Binding<Double> {
        Binding(
            get: { travel > 0 ? Double(min(max(-offset / travel, 0), 1)) : 0 },
            set: { update(-CGFloat($0) * travel) }
        )
    }
}

struct EditorViewport {
    let size: CGSize
    let scale: CGFloat
    let offset: CGSize

    var mapBounds: CGRect {
        guard scale > 0 else { return .null }
        return CGRect(x: -offset.width / scale, y: -offset.height / scale,
                      width: size.width / scale, height: size.height / scale)
    }

    func viewPoint(for point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scale + offset.width, y: point.y * scale + offset.height)
    }
}

struct MapGrid: View {
    let mapSize: CGSize
    let startPosition: CGPoint?
    var viewport: EditorViewport? = nil
    private let cell: CGFloat = 20
    private let axisSpacing: CGFloat = 200

    var body: some View {
        Canvas { context, _ in
            let rect = CGRect(origin: .zero, size: mapSize)
            var drawBounds = rect
            if let viewport {
                // 畫布以視窗大小配置；多保留一格主刻度，讓跨進視窗的座標文字仍可繪製。
                drawBounds = viewport.mapBounds.insetBy(dx: -axisSpacing, dy: -axisSpacing).intersection(rect)
                context.translateBy(x: viewport.offset.width, y: viewport.offset.height)
                context.scaleBy(x: viewport.scale, y: viewport.scale)
                context.clip(to: Path(rect))
            }
            guard !drawBounds.isEmpty else { return }
            context.fill(Path(rect), with: .color(Color(red: 0.04, green: 0.08, blue: 0.12)))

            var grid = Path()
            coordinates(from: drawBounds.minX, through: drawBounds.maxX, by: cell).forEach { x in
                grid.move(to: CGPoint(x: x, y: drawBounds.minY))
                grid.addLine(to: CGPoint(x: x, y: drawBounds.maxY))
            }
            coordinates(from: drawBounds.minY, through: drawBounds.maxY, by: cell).forEach { y in
                grid.move(to: CGPoint(x: drawBounds.minX, y: y))
                grid.addLine(to: CGPoint(x: drawBounds.maxX, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 1)

            for x in coordinates(from: drawBounds.minX, through: drawBounds.maxX, by: axisSpacing) {
                var axis = Path()
                axis.move(to: CGPoint(x: x, y: drawBounds.minY))
                axis.addLine(to: CGPoint(x: x, y: drawBounds.maxY))
                context.stroke(axis, with: .color(.cyan.opacity(0.5)), lineWidth: 2.5)
                context.draw(
                    Text("\(Int(x))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8)),
                    at: CGPoint(x: min(x + 18, mapSize.width - 18), y: 12)
                )
            }

            for y in coordinates(from: drawBounds.minY, through: drawBounds.maxY, by: axisSpacing) {
                var axis = Path()
                axis.move(to: CGPoint(x: drawBounds.minX, y: y))
                axis.addLine(to: CGPoint(x: drawBounds.maxX, y: y))
                context.stroke(axis, with: .color(.cyan.opacity(0.5)), lineWidth: 2.5)
                context.draw(
                    Text("\(Int(y))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8)),
                    at: CGPoint(x: 18, y: min(y + 12, mapSize.height - 12))
                )
            }
            // 起跑標記共用正式起點規則，不寫入地圖或攔截編輯操作。
            if let startPosition {
                let radius = RunSimulation.radius
                context.stroke(Path(CGRect(x: startPosition.x - radius, y: startPosition.y - radius,
                                           width: radius * 2, height: radius * 2)),
                               with: .color(.green), lineWidth: 3)
                context.draw(Text("起跑 (\(Int(startPosition.x)), \(Int(startPosition.y)))")
                    .font(.caption.bold()).foregroundStyle(.green),
                    at: CGPoint(x: max(75, startPosition.x), y: max(14, startPosition.y - 30)))
            }

        }
        .frame(width: viewport?.size.width ?? mapSize.width, height: viewport?.size.height ?? mapSize.height)
    }

    private func coordinates(from lower: CGFloat, through upper: CGFloat, by step: CGFloat) -> StrideThrough<CGFloat> {
        stride(from: (lower / step).rounded(.down) * step, through: upper, by: step)
    }
}

private extension EditorObject {
    func editorPlacement(at point: CGPoint, in mapSize: CGSize, horizontalStep: CGFloat? = nil) -> CGPoint {
        var snapped = kind.snappedPlacement(point, tileSize: size, horizontalStep: horizontalStep)
            .clampedToMap(size: mapSize, footprint: footprint)
        if isFullHeightMarker { snapped.y = mapSize.height / 2 }
        return snapped
    }

    func resizedInEditor(by scale: CGFloat, mapSize: CGSize) -> EditorObject {
        guard scale != 1 else { return self }
        let step = kind.editorGridSpacing
        let snappedSize = min(max((size * scale).snappedToGrid(spacing: step), step), 200)
        guard snappedSize != size else { return self }
        var resized = self
        resized.size = snappedSize
        resized.position = resized.editorPlacement(at: position, in: mapSize)
        return resized
    }
}

struct EditorGrid: View {
    struct Handle: Identifiable {
        let index: Int
        let object: EditorObject
        var id: UUID { object.id }
    }

    @Binding var objects: [EditorObject]
    @Binding var selectedObjectID: UUID?
    let viewport: EditorViewport
    let mapSize: CGSize
    let startPosition: CGPoint?
    let startLineX: CGFloat?
    let selectionScale: CGFloat
    let onEditStart: () -> Void
    @State private var connectivity: (objects: [EditorObject], componentIDs: [UUID: Int])? = nil

    var visibleHandles: [Handle] {
        handles(in: viewport.mapBounds)
    }

    private func handles(in bounds: CGRect) -> [Handle] {
        let selection = selectedObjectID
        return objects.enumerated().compactMap { index, object in
            // 拖曳一開始就選取物件，拖出視窗時也保留它的手勢與 @State。
            guard object.id == selection || bounds.intersects(object.bounds(inMapHeight: mapSize.height)) else { return nil }
            return Handle(index: index, object: object)
        }
    }

    var body: some View {
        let visible = viewport.mapBounds
        let nearby = handles(in: visible.insetBy(dx: -TrackConnectivity.displayGap, dy: 0))
        let displayBounds: [UUID: CGRect] = connectivity.flatMap { snapshot in
            guard snapshot.objects == objects else { return nil }
            return TrackConnectivity.displayBounds(in: nearby.map(\.object), componentIDs: snapshot.componentIDs)
        } ?? [:]

        ZStack(alignment: .topLeading) {
            MapGrid(mapSize: mapSize, startPosition: startPosition, viewport: viewport)

            ForEach(nearby.filter {
                $0.id == selectedObjectID || visible.intersects($0.object.bounds(inMapHeight: mapSize.height))
            }) { handle in
                let object = handle.object
                let isSelected = selectedObjectID == object.id
                let preview = isSelected ? object.resizedInEditor(by: selectionScale, mapSize: mapSize) : object
                let bounds = preview.bounds(inMapHeight: mapSize.height)
                let artwork = preview == object ? (displayBounds[object.id] ?? bounds) : bounds
                let origin = viewport.viewPoint(for: bounds.origin)
                EditorObjectHandle(
                    object: binding(for: handle),
                    zoom: viewport.scale,
                    isSelected: isSelected,
                    displayFootprint: bounds.size,
                    artworkWidth: artwork.width,
                    artworkOffsetX: artwork.midX - bounds.midX,
                    mapSize: mapSize,
                    onSelect: {
                        guard liveIndex(for: handle) != nil else { return }
                        selectedObjectID = handle.id
                    },
                    onEditStart: onEditStart
                )
                .scaleEffect(viewport.scale, anchor: .topLeading)
                .offset(x: origin.x, y: origin.y)
                .zIndex(object.isFullHeightMarker ? 1 : 0)
            }
            if let startLineX, (0...mapSize.width).contains(startLineX) {
                Path { line in
                    line.move(to: viewport.viewPoint(for: CGPoint(x: startLineX, y: 0)))
                    line.addLine(to: viewport.viewPoint(for: CGPoint(x: startLineX, y: mapSize.height)))
                }
                .stroke(.green.opacity(0.82), lineWidth: viewport.scale / max(viewport.scale, 0.01))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .zIndex(2)
            }
        }
        .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
        .task(id: objects) { [snapshot = objects] in
            // 捲動、縮放不重建分組；拖曳停頓後才重算變更的地圖。
            if connectivity != nil { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled else { return }
            connectivity = (snapshot, TrackConnectivity.componentIDs(in: snapshot))
        }
    }

    func binding(for handle: Handle) -> Binding<EditorObject> {
        Binding(
            get: { liveIndex(for: handle).map { objects[$0] } ?? handle.object },
            set: { value in
                guard let index = liveIndex(for: handle) else { return }
                objects[index] = value
            }
        )
    }

    private func liveIndex(for handle: Handle) -> Int? {
        // Undo／刪除可能在下一個手勢事件前搬動索引；只允許更新原本的物件。
        if objects.indices.contains(handle.index), objects[handle.index].id == handle.id { return handle.index }
        return objects.firstIndex { $0.id == handle.id }
    }
}

private struct EditorObjectHandle: View {
    @Binding var object: EditorObject
    let zoom: CGFloat
    let isSelected: Bool
    let displayFootprint: CGSize
    let artworkWidth: CGFloat
    let artworkOffsetX: CGFloat
    let mapSize: CGSize
    let onSelect: () -> Void
    let onEditStart: () -> Void
    @State private var dragStart: CGPoint?

    var body: some View {
        Button(action: onSelect) {
            ZStack {
                if object.isFullHeightMarker {
                    Canvas { context, size in
                        object.kind.drawBeam(in: CGRect(origin: .zero, size: size), context: context)
                    }
                } else {
                    object.kind.editorImage
                        .resizable()
                        .aspectRatio(object.kind == .hazard ? 1 : nil, contentMode: .fit)
                        .frame(width: artworkWidth, height: displayFootprint.height)
                        .offset(x: artworkOffsetX)
                }

                if isSelected {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(3)
                                .background(.black.opacity(0.7), in: Circle())
                                .offset(x: 9, y: 9)
                        }
                }
            }
            .frame(width: displayFootprint.width, height: displayFootprint.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(object.kind.rawValue)
        .accessibilityValue("X \(coordinateText(object.position.x))，Y \(coordinateText(object.position.y))，尺寸 \(coordinateText(object.size))")
        .accessibilityIdentifier("editor-object-\(object.id.uuidString)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .highPriorityGesture(
            DragGesture(coordinateSpace: .global)
                .onChanged { value in
                    if dragStart == nil {
                        dragStart = object.position
                        onEditStart()
                        onSelect()
                    }
                    guard let dragStart else { return }
                    let proposed = CGPoint(
                        x: dragStart.x + value.translation.width / max(zoom, 0.01),
                        y: (dragStart.y + value.translation.height / max(zoom, 0.01))
                            .snappedToGrid(spacing: object.kind.editorGridSpacing)
                    )
                    object.position = object.editorPlacement(
                        at: proposed, in: mapSize,
                        horizontalStep: object.kind.isSolid ? object.kind.editorGridSpacing : nil
                    )
                }
                .onEnded { _ in
                    dragStart = nil
                }
        )
    }

    private func coordinateText(_ value: CGFloat) -> String {
        Double(value).formatted(.number.grouping(.never).precision(.fractionLength(0...1)))
    }
}

private struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(.mint, in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(.black)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

private struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(.white.opacity(configuration.isPressed ? 0.25 : 0.12), in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(.white)
    }
}

#Preview {
    ContentView()
}
