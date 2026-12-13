import SpriteKit
import SwiftUI

final class GameScene: SKScene {
    private var run: RunSimulation?
    private let player = SKNode()
    private let runnerSprite = SKSpriteNode()
    private lazy var runningFrames: [SKTexture] = {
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
    private lazy var fallingFrame = SKTexture(imageNamed: "RunnerFall")
    private let followCamera = SKCameraNode()
    private let message = SKLabelNode(fontNamed: "Menlo-Bold")
    private var lastUpdate: TimeInterval?
    private var runningFramePhase: TimeInterval = 0

    private let isPractice: Bool
    private let practiceSection: RunSimulation.PracticeSection?

    init(level: LevelDocument? = nil, isPractice: Bool = false,
         practiceSection: RunSimulation.PracticeSection? = nil) {
        self.isPractice = isPractice
        self.practiceSection = practiceSection
        super.init(size: CGSize(width: 850, height: level?.canvasHeight ?? 480))
        scaleMode = .resizeFill
        backgroundColor = SKColor(red: 0.02, green: 0.05, blue: 0.09, alpha: 1)
        do {
            let document = try level ?? LevelDocument.sampleLevel()
            run = try RunSimulation(level: document, isPractice: isPractice, section: practiceSection)
            size.height = document.canvasHeight
        } catch { message.text = error.localizedDescription }
    }

    required init?(coder: NSCoder) {
        isPractice = false
        practiceSection = nil
        super.init(coder: coder)
    }

    override func didMove(to view: SKView) {
        guard followCamera.parent == nil else { return }
        addChild(followCamera)
        camera = followCamera
        message.fontSize = 17
        message.fontColor = .white
        message.zPosition = 20
        followCamera.addChild(message)
        guard let run else { return }
        physicsWorld.gravity = .zero
        for object in run.level.objects where object.kind != .spawn {
            let bounds = object.bounds(inMapHeight: run.level.canvasHeight)
            let center = CGPoint(x: bounds.midX, y: run.level.canvasHeight - bounds.midY)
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
                if let image = connectedEditorTiles[object.kind.assetName] {
                    sprite = SKSpriteNode(texture: SKTexture(image: image))
                } else { sprite = SKSpriteNode(imageNamed: object.kind.assetName) }
                sprite.size = bounds.size
                sprite.position = center
                addChild(sprite)
            }
        }
        runnerSprite.anchorPoint = CGPoint(x: 0.5, y: 0)
        runnerSprite.position.y = -RunSimulation.radius
        player.addChild(runnerSprite)
        player.zPosition = 10
        addChild(player)
        resizeViewport(view.bounds.size)
        render()
    }

    func resizeViewport(_ viewport: CGSize) {
        guard let run, viewport.width > 0, viewport.height > 0 else { return }
        // 地圖高度決定遊戲尺度，裝置比例只改可視寬度，不改世界座標。
        size = CGSize(width: viewport.width * run.level.canvasHeight / viewport.height,
                      height: run.level.canvasHeight)
        scaleMode = .aspectFit
        self.run?.setViewportWidth(size.width)
        message.position = CGPoint(x: 0, y: -size.height / 2 + 24)
        render()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { activate() }

    func activate() {
        let wasRunning = run?.status == .running
        // 輸入與畫面共用單調時鐘，先補跑到點擊時刻再判斷能否翻轉。
        advance(to: CACurrentMediaTime())
        guard let run else { return }
        if wasRunning {
            // 補跑時若剛好結束，保留終局畫面，下一次點擊才重試。
            if run.status == .running { self.run?.flip() }
        } else if run.status == .won { restartFromBeginning() }
        else {
            self.run?.restart()
            lastUpdate = nil
            runningFramePhase = 0
        }
        render()
    }

    func restartFromBeginning() {
        guard let level = run?.level else { return }
        run = try? RunSimulation(level: level, isPractice: isPractice, section: practiceSection)
        run?.setViewportWidth(size.width)
        lastUpdate = nil
        runningFramePhase = 0
        render()
    }

    override func update(_ currentTime: TimeInterval) {
        advance(to: CACurrentMediaTime())
        render()
    }

    private func advance(to time: TimeInterval) {
        guard time.isFinite else { return }
        if let lastUpdate {
            guard time >= lastUpdate else { return }
            let elapsed = min(time - lastUpdate, 0.1)
            run?.step(elapsed)
            if let run, run.status == .running, run.grounded || run.isBlocked {
                // 側撞時位置會停住，跑步影格仍依時間推進。
                let framesPerSecond = Double(run.speed) / 15
                runningFramePhase = (runningFramePhase + elapsed * framesPerSecond)
                    .truncatingRemainder(dividingBy: Double(runningFrames.count))
            }
        }
        lastUpdate = time
    }

    private func render() {
        guard let run else { return }
        player.position = CGPoint(x: run.position.x, y: run.level.canvasHeight - run.position.y)
        player.yScale = run.gravity > 0 ? 1 : -1
        let texture = run.grounded || (run.status == .running && run.isBlocked)
            ? runningFrames[Int(runningFramePhase)]
            : fallingFrame
        if runnerSprite.texture !== texture {
            runnerSprite.texture = texture
            let size = texture.size()
            let height: CGFloat = 34
            runnerSprite.size = CGSize(width: height * size.width / max(1, size.height), height: height)
        }
        runnerSprite.color = .systemRed
        runnerSprite.colorBlendFactor = run.status == .dead ? 0.55 : 0
        followCamera.position = CGPoint(
            x: run.cameraCenterX,
            y: run.level.canvasHeight / 2)
        switch run.status {
        case .running: message.text = run.isBlocked ? "被擋住了 · 翻轉脫困" : "點擊翻轉重力"
        case .dead: message.text = "失敗了 · 點擊從檢查點重試"
        case .won: message.text = "通關！· 點擊再玩一次"
        }
    }

}
