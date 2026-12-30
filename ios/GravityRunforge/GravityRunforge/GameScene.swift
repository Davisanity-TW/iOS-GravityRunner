import SpriteKit
import SwiftUI

enum RunnerPalette: String, CaseIterable, Identifiable {
    case blue, red, yellow, green, computer

    var id: Self { self }

    static let playerChoices: [Self] = [.blue, .red, .yellow, .green]

    var label: String {
        switch self {
        case .blue: "藍色"
        case .red: "紅色"
        case .yellow: "黃色"
        case .green: "綠色"
        case .computer: "電腦 · 黑色"
        }
    }

    @MainActor func makeShader() -> SKShader? {
        let tint: SIMD3<Float>
        switch self {
        case .blue: return nil
        case .red: tint = SIMD3(1, 0.13, 0.23)
        case .yellow: tint = SIMD3(1, 0.86, 0.08)
        case .green: tint = SIMD3(0.18, 1, 0.33)
        case .computer: tint = SIMD3(0.21, 0.21, 0.21)
        }

        // 沿用素材藍色區域的深色陰影和青藍高光，保留橙色配件及透明度。
        return SKShader(source: """
        void main() {
            vec4 pixel = SKDefaultShading();
            vec3 rgb = pixel.rgb / max(pixel.a, 0.001);
            float chroma = max(rgb.g, rgb.b) - rgb.r;
            float blueDominance = (rgb.b - rgb.g) / max(chroma, 0.001);
            float blueSaturation = chroma / max(rgb.b, 0.001);
            float mask = smoothstep(-0.09, 0.025, blueDominance)
                       * smoothstep(0.20, 0.48, blueSaturation)
                       * smoothstep(0.004, 0.035, chroma);
            float brightness = max(rgb.g, rgb.b);
            vec3 recolored = u_palette * brightness;
            gl_FragColor = vec4(mix(rgb, recolored, mask) * pixel.a, pixel.a);
        }
        """, uniforms: [SKUniform(name: "u_palette", vectorFloat3: tint)])
    }
}

@MainActor
enum RunnerArt {
    static let runningFrames: [SKTexture] = {
        let atlas = SKTexture(imageNamed: "RunnerRunSheet")
        // 只取原圖的角色格，底端各自貼齊該格最下方的靴底。
        let crops: [(left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat)] = [
            (0, 17, 259, 323), (307, 22, 495, 323), (495, 19, 747, 329), (744, 19, 1000, 314),
            (23, 342, 240, 655), (243, 345, 511, 639), (512, 350, 750, 646), (743, 343, 1000, 644)
        ]
        return crops.map { crop in
            SKTexture(rect: CGRect(x: crop.left / 1000, y: 1 - crop.bottom / 667,
                                   width: (crop.right - crop.left) / 1000,
                                   height: (crop.bottom - crop.top) / 667), in: atlas)
        }
    }()
    static let fallingFrame = SKTexture(imageNamed: "RunnerFall")
}

final class GameScene: SKScene {
    private var run: RunSimulation?
    private let player = RunnerNode()
    private var runnerPalette = RunnerPalette.blue
    private var runningFrames: [SKTexture] { RunnerArt.runningFrames }
    private let followCamera = SKCameraNode()
    private var backdropLayer: RunBackdropLayer?
    private let message = SKLabelNode(fontNamed: "Menlo-Bold")
    private var lastUpdate: TimeInterval?
    private var runningFramePhase: TimeInterval = 0
    private(set) var exitAnimation: RunnerExitAnimation?
    private var active = false
    private var checkpointValidationTask: Task<Void, Never>?
    private var waitingForCheckpointRestart = false

    private let isPractice: Bool
    private let practiceSection: RunSimulation.PracticeSection?
    private var usePracticeSection = true
    private let start: StartConfiguration?
    private let parameters: GameParameters
    private var document: LevelDocument?

    init(level: LevelDocument? = nil, isPractice: Bool = false,
         practiceSection: RunSimulation.PracticeSection? = nil, start: StartConfiguration? = nil,
         parameters: GameParameters = .init()) {
        self.isPractice = isPractice
        self.practiceSection = practiceSection
        self.start = start
        self.parameters = parameters
        super.init(size: CGSize(width: 850, height: level?.canvasHeight ?? 480))
        scaleMode = .resizeFill
        backgroundColor = SKColor(red: 0.02, green: 0.05, blue: 0.09, alpha: 1)
        do {
            let document = try level ?? LevelDocument.sampleLevel()
            self.document = document
            backdropLayer = RunBackdropLayer(choice: document.backdrop)
            size.height = document.canvasHeight
        } catch { message.text = error.localizedDescription }
    }

    required init?(coder: NSCoder) {
        isPractice = false
        practiceSection = nil
        start = nil
        parameters = .init()
        super.init(coder: coder)
    }

    deinit { checkpointValidationTask?.cancel() }

    override func didMove(to view: SKView) {
        guard followCamera.parent == nil else { return }
        addChild(followCamera)
        camera = followCamera
        if let backdropLayer { followCamera.addChild(backdropLayer) }
        message.fontSize = 17
        message.fontColor = .white
        message.zPosition = 20
        followCamera.addChild(message)
        resizeViewport(view.bounds.size)
        guard let run else { return }
        physicsWorld.gravity = .zero
        addLevelGeometry(run.level)
        addChild(player)
        render()
    }

    func setRunnerPalette(_ palette: RunnerPalette) {
        guard runnerPalette != palette else { return }
        runnerPalette = palette
        player.setPalette(palette)
    }

    func resizeViewport(_ viewport: CGSize) {
        guard let document, viewport.width > 0, viewport.height > 0 else { return }
        // 地圖高度決定遊戲尺度，裝置比例只改可視寬度，不改世界座標。
        size = CGSize(width: viewport.width * document.canvasHeight / viewport.height,
                      height: document.canvasHeight)
        scaleMode = .aspectFit
        let previousWidth = run?.viewportWidth
        if run == nil {
            do {
                run = try RunSimulation(level: document, isPractice: isPractice, section: practiceSection,
                                        start: start, initialViewportWidth: size.width, parameters: parameters)
            } catch { message.text = error.localizedDescription }
        } else {
            run?.setViewportWidth(size.width)
        }
        if previousWidth != run?.viewportWidth { prepareCheckpoints() }
        message.position = CGPoint(x: 0, y: -size.height / 2 + 24)
        render()
    }

    private func prepareCheckpoints() {
        checkpointValidationTask?.cancel()
        checkpointValidationTask = nil
        guard let snapshot = run, snapshot.needsCheckpointValidation else { return }
        checkpointValidationTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                snapshot.validateCheckpoints(isCancelled: { Task.isCancelled })
            }
            let validation = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, let validation else { return }
            self.run?.applyCheckpointValidation(validation)
            if self.waitingForCheckpointRestart { self.restartFromCheckpoint() }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { activate() }

    func setActive(_ value: Bool) {
        active = value
        lastUpdate = nil
    }

    func activate() { activate(at: CACurrentMediaTime()) }

    func activate(at time: TimeInterval) {
        guard active, !waitingForCheckpointRestart else { return }
        let wasRunning = run?.status == .running
        let wasExiting = exitAnimation?.isComplete == false
        // 輸入與畫面共用單調時鐘，先補跑到點擊時刻再判斷能否翻轉。
        advance(to: time)
        defer { render() }
        guard let run, !wasExiting else { return }
        if wasRunning {
            // 補跑時若剛好結束，保留終局畫面，下一次點擊才重試。
            if run.status == .running { self.run?.flip() }
        } else if run.status == .won { restartFromBeginning() }
        else { restartFromCheckpoint() }
    }

    func restartFromCheckpoint() {
        waitingForCheckpointRestart = run?.restart() == false
        if !waitingForCheckpointRestart { exitAnimation = nil }
        lastUpdate = nil
        runningFramePhase = 0
        render()
    }

    func restartFromBeginning(keepingPracticeSection: Bool = true) {
        guard let level = run?.level else { return }
        if !keepingPracticeSection { usePracticeSection = false }
        let section = usePracticeSection ? practiceSection : nil
        run = try? RunSimulation(level: level, isPractice: isPractice, section: section, start: start,
                                 initialViewportWidth: size.width, parameters: parameters)
        waitingForCheckpointRestart = false
        exitAnimation = nil
        prepareCheckpoints()
        lastUpdate = nil
        runningFramePhase = 0
        render()
    }

    func restartFromPracticeCheckpoint() {
        usePracticeSection = true
        restartFromBeginning()
    }

    override func update(_ currentTime: TimeInterval) {
        guard active else { return }
        advance(to: CACurrentMediaTime())
        render()
    }

    func advance(to time: TimeInterval) {
        guard active, time.isFinite, !waitingForCheckpointRestart else { return }
        guard let lastUpdate else {
            self.lastUpdate = time
            return
        }
        guard time >= lastUpdate else { return }
        self.lastUpdate = time
        let elapsed = min(time - lastUpdate, 0.1)
        if exitAnimation != nil {
            exitAnimation?.advance(elapsed, viewportHeight: size.height)
            return
        }
        let previous = run?.soundEvents
        run?.step(elapsed)
        guard let previous, let run else { return }
        GameAudio.shared.playChanges(from: previous, to: run.soundEvents)
        exitAnimation = RunnerExitAnimation(run)
        if run.status == .running, run.grounded || run.isBlocked {
            // 側撞時位置會停住，跑步影格仍依時間推進。
            let framesPerSecond = Double(run.speed) / 15
            runningFramePhase = (runningFramePhase + elapsed * framesPerSecond)
                .truncatingRemainder(dividingBy: Double(runningFrames.count))
        }
    }

    private func render() {
        guard let run else { return }
        player.render(run, animationPhase: runningFramePhase, exitAnimation: exitAnimation)
        followCamera.position = CGPoint(
            x: run.cameraCenterX,
            y: run.level.canvasHeight / 2)
        backdropLayer?.update(viewport: size, progress: followCamera.position.x - size.width / 2)
        if waitingForCheckpointRestart {
            message.text = "確認生成檢查點…"
            return
        }
        switch run.status {
        case .running: message.text = run.isBlocked ? "被擋住了 · 翻轉脫困" : "點擊翻轉重力"
        case .dead: message.text = exitAnimation?.isComplete == false ? nil : "失敗了 · 點擊從檢查點重試"
        case .won: message.text = "通關！· 點擊再玩一次"
        }
    }

}

@MainActor
final class RunBackdropLayer: SKNode {
    internal let tiles: [SKSpriteNode]
    private let aspectRatio: CGFloat
    private let overlap: CGFloat = 1
    private var lastViewport: CGSize = .zero
    private var tileStride: CGFloat = 0

    init(choice: RunBackdrop) {
        let texture = SKTexture(imageNamed: choice.resolved().assetName)
        let textureSize = texture.size()
        aspectRatio = max(1, textureSize.width) / max(1, textureSize.height)
        tiles = [SKSpriteNode(texture: texture), SKSpriteNode(texture: texture)]
        super.init()
        zPosition = -100
        tiles[1].xScale = -1
        for tile in tiles {
            tile.color = .black
            tile.colorBlendFactor = 0.5
            addChild(tile)
        }
    }

    required init?(coder: NSCoder) { nil }

    func update(viewport: CGSize, progress: CGFloat) {
        guard viewport.width.isFinite, viewport.height.isFinite, progress.isFinite,
              viewport.width > 0, viewport.height > 0 else { return }
        if viewport != lastViewport {
            lastViewport = viewport
            tileStride = max(viewport.width, viewport.height * aspectRatio)
            let tileWidth = tileStride + overlap
            let tileSize = CGSize(width: tileWidth, height: tileWidth / aspectRatio)
            for tile in tiles { tile.size = tileSize }
        }

        // 正反兩張合為一個週期；取餘數也能處理倒退與跨越多個週期。
        let period = 2 * tileStride
        let remainder = (progress * 0.22).truncatingRemainder(dividingBy: period)
        let phase = remainder < 0 ? remainder + period : remainder
        let leftIndex = phase < tileStride ? 0 : 1
        let offset = phase - CGFloat(leftIndex) * tileStride
        let left = tiles[leftIndex]
        let right = tiles[1 - leftIndex]
        left.position.x = (tileStride + overlap - viewport.width) / 2 - offset
        right.position.x = left.position.x + tileStride

        // 右圖覆蓋左圖重疊的邊緣，換圖時可見的接縫不會跳動。
        left.zPosition = -1
        right.zPosition = 0
    }
}

private let runnerSpriteHeight: CGFloat = 34

struct RunnerExitAnimation {
    private(set) var position: CGPoint
    private(set) var velocity: CGVector
    private(set) var isComplete = false
    private let gravity: CGFloat

    init?(_ run: RunSimulation) {
        guard let velocity = run.verticalExitVelocity else { return nil }
        position = run.position
        self.velocity = velocity
        gravity = run.gravity
    }

    mutating func advance(_ elapsed: TimeInterval, viewportHeight: CGFloat) {
        guard !isComplete, elapsed.isFinite, elapsed > 0 else { return }
        let dt = CGFloat(elapsed)
        let acceleration = gravity * RunSimulation.gravityAcceleration
        position.x += velocity.dx * dt
        position.y += (velocity.dy + acceleration * dt / 2) * dt
        velocity.dy += acceleration * dt

        // 貼圖從靴底往反重力方向伸出，最後離場的是頭頂的邊。
        let trailingY = position.y - gravity * (runnerSpriteHeight - RunSimulation.radius)
        isComplete = gravity > 0 ? trailingY >= viewportHeight : trailingY <= 0
    }
}

@MainActor
final class RunnerNode: SKNode {
    private let runnerSprite = SKSpriteNode()

    override init() {
        super.init()
        runnerSprite.anchorPoint = CGPoint(x: 0.5, y: 0)
        runnerSprite.position.y = -RunSimulation.radius
        addChild(runnerSprite)
        zPosition = 10
    }

    required init?(coder: NSCoder) { nil }

    func setPalette(_ palette: RunnerPalette) {
        runnerSprite.shader = palette.makeShader()
    }

    func render(_ run: RunSimulation, animationPhase: TimeInterval,
                exitAnimation: RunnerExitAnimation? = nil, hidesOtherDeaths: Bool = false) {
        let mapPosition = exitAnimation?.position ?? run.position
        position = CGPoint(x: mapPosition.x, y: run.level.canvasHeight - mapPosition.y)
        yScale = run.gravity > 0 ? 1 : -1
        isHidden = exitAnimation?.isComplete ?? (hidesOtherDeaths && run.status == .dead)
        let usesRunningFrame = exitAnimation == nil && (run.grounded || (run.status == .running && run.isBlocked))
        let texture = usesRunningFrame ? RunnerArt.runningFrames[Int(animationPhase)] : RunnerArt.fallingFrame
        if runnerSprite.texture !== texture {
            runnerSprite.texture = texture
            let size = texture.size()
            let height = runnerSpriteHeight
            runnerSprite.size = CGSize(width: height * size.width / max(1, size.height), height: height)
        }
        runnerSprite.color = .systemRed
        runnerSprite.colorBlendFactor = run.status == .dead && exitAnimation == nil ? 0.55 : 0
    }
}

extension SKScene {
    // 單人與多人共用固定素材的紋理；場景仍各自管理地圖節點。
    private static let levelGeometryTextures = connectedEditorTiles.mapValues { SKTexture(image: $0) }

    func addLevelGeometry(_ level: LevelDocument) {
        let displayBounds = TrackConnectivity.displayBounds(in: level.objects)
        for object in level.objects where object.kind != .spawn {
            let bounds = displayBounds[object.id] ?? object.bounds(inMapHeight: level.canvasHeight)
            let center = CGPoint(x: bounds.midX, y: level.canvasHeight - bounds.midY)
            if object.isFullHeightMarker {
                let beam = SKNode()
                beam.position = center
                // 光束疊在角色前方，保留穿越時的角色輪廓。
                beam.zPosition = 11
                let localBounds = CGRect(x: -bounds.width / 2, y: -bounds.height / 2,
                                         width: bounds.width, height: bounds.height)
                for stripe in object.kind.beamStripes(in: localBounds) {
                    let tint = UIColor(stripe.color)
                    let sprite = SKSpriteNode(color: tint.withAlphaComponent(1), size: stripe.rect.size)
                    sprite.alpha = tint.cgColor.alpha
                    sprite.position = CGPoint(x: stripe.rect.midX, y: stripe.rect.midY)
                    beam.addChild(sprite)
                }
                addChild(beam)
            } else {
                let sprite: SKSpriteNode
                if let texture = SKScene.levelGeometryTextures[object.kind.assetName] {
                    sprite = SKSpriteNode(texture: texture)
                } else { sprite = SKSpriteNode(imageNamed: object.kind.assetName) }
                sprite.size = bounds.size
                sprite.position = center
                addChild(sprite)
            }
        }
    }
}
