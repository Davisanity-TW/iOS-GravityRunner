import Foundation
import CoreGraphics

struct GameParameters: Codable, Hashable, Sendable {
    static let storageKey = "runner.gameParameters.v2"
    private static let legacyStorageKey = "runner.gameParameters.v1"
    static let speedRange = 120...300
    static let boostRange = 0...120
    static let strengthRange = 1...5
    static let accelerationStartRange = 0...100_000
    static let accelerationIntervalRange = 1...100_000
    static let accelerationIncrementRange = 0...120
    static let baseSpeedLimitRange = 120...600

    var playerSpeed = 180
    var computerSpeed = 180
    var singleWorldSpeed = 185
    var multiplayerWorldSpeed = 170
    var computerStrength = 3
    var boostIncrement = 60
    var accelerationStart = 6000
    var accelerationInterval = 4000
    var accelerationIncrement = 20
    var baseSpeedLimit = 340

    struct DistanceSpeed: Codable, Equatable, Sendable {
        let start: Int
        let interval: Int
        let increment: Int
        let limit: Int

        func baseSpeed(initial: CGFloat, at progress: CGFloat) -> CGFloat {
            let cap = CGFloat(limit)
            guard progress.isFinite, progress >= CGFloat(start + interval),
                  increment > 0, initial < cap else { return min(cap, initial) }
            // 門檻都是整數；先取整避免略低於門檻時被浮點減法或除法進位。
            let steps = max(0, floor((floor(progress) - CGFloat(start)) / CGFloat(interval)))
            let gain = CGFloat(increment)
            let stepsToCap = ceil((cap - initial) / gain)
            return min(cap, initial + min(steps, stepsToCap) * gain)
        }
    }

    var distanceSpeed: DistanceSpeed {
        DistanceSpeed(start: Self.clamp(accelerationStart, to: Self.accelerationStartRange),
                      interval: Self.clamp(accelerationInterval, to: Self.accelerationIntervalRange),
                      increment: Self.clamp(accelerationIncrement, to: Self.accelerationIncrementRange),
                      limit: Self.clamp(baseSpeedLimit, to: Self.baseSpeedLimitRange))
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        let currentData = defaults.data(forKey: storageKey)
        guard let data = currentData ?? defaults.data(forKey: legacyStorageKey),
               var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        // v1 的 180 無法區分舊預設與手調值；僅升版時遷移，v2 可再手調 180。
        if currentData == nil && value.multiplayerWorldSpeed == 180 {
            value.multiplayerWorldSpeed = 170
        }
        value.playerSpeed = Self.clamp(value.playerSpeed, to: speedRange)
        value.computerSpeed = Self.clamp(value.computerSpeed, to: speedRange)
        value.singleWorldSpeed = Self.clamp(value.singleWorldSpeed, to: speedRange)
        value.multiplayerWorldSpeed = Self.clamp(value.multiplayerWorldSpeed, to: speedRange)
        value.computerStrength = Self.clamp(value.computerStrength, to: strengthRange)
        value.boostIncrement = Self.clamp(value.boostIncrement, to: boostRange)
        let distanceSpeed = value.distanceSpeed
        value.accelerationStart = distanceSpeed.start
        value.accelerationInterval = distanceSpeed.interval
        value.accelerationIncrement = distanceSpeed.increment
        value.baseSpeedLimit = distanceSpeed.limit
        if currentData == nil { value.save(to: defaults) }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
    }

    static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    static func stepped(_ value: Int, increasing: Bool, in range: ClosedRange<Int>) -> Int {
        // 強度只有五級，逐級調整。其餘參數即使已對齊，也要移到下一格。
        let value = clamp(value, to: range)
        let step = range == strengthRange ? 1 : 5
        let target = increasing ? (value / step + 1) * step : ((value - 1) / step) * step
        return clamp(target, to: range)
    }

    var multiplayerValidation: Self {
        var rules = self
        rules.singleWorldSpeed = multiplayerWorldSpeed
        return rules
    }

    var computerDecisionInterval: Int { 24 - Self.clamp(computerStrength, to: Self.strengthRange) * 4 }
    var computerLookaheadTicks: Int { 36 + Self.clamp(computerStrength, to: Self.strengthRange) * 32 }
}

extension GameParameters {
    // 保留既有欄位與 v1/v2 遷移規則，四個新欄位可各自缺省。
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        playerSpeed = try values.decode(Int.self, forKey: .playerSpeed)
        computerSpeed = try values.decode(Int.self, forKey: .computerSpeed)
        singleWorldSpeed = try values.decode(Int.self, forKey: .singleWorldSpeed)
        multiplayerWorldSpeed = try values.decode(Int.self, forKey: .multiplayerWorldSpeed)
        computerStrength = try values.decode(Int.self, forKey: .computerStrength)
        boostIncrement = try values.decode(Int.self, forKey: .boostIncrement)
        accelerationStart = try values.decodeIfPresent(Int.self, forKey: .accelerationStart) ?? accelerationStart
        accelerationInterval = try values.decodeIfPresent(Int.self, forKey: .accelerationInterval) ?? accelerationInterval
        accelerationIncrement = try values.decodeIfPresent(Int.self, forKey: .accelerationIncrement) ?? accelerationIncrement
        baseSpeedLimit = try values.decodeIfPresent(Int.self, forKey: .baseSpeedLimit) ?? baseSpeedLimit
    }
}

struct RunWitness: Codable, Equatable, Sendable {
    // 0 表示第一步之前翻轉；finishTick 是抵達終點時已執行的步數。
    let flipTicks: [Int]
    let finishTick: Int
}

struct RunSimulation: Sendable {
    enum Status: Sendable { case running, dead, won }
    static let radius: CGFloat = 14
    static let baseSpeed = CGFloat(GameParameters().playerSpeed)
    static let worldSpeed = CGFloat(GameParameters().singleWorldSpeed)
    static let worldFollowSpeedOffset: CGFloat = 40
    static let rightEdgeFraction: CGFloat = 2.0 / 3.0
    static let boostIncrement = CGFloat(GameParameters().boostIncrement)
    // 300 是舊總速上限，現用來保留原有的方塊加速空間。
    static let maximumSpeed: CGFloat = 300
    static let gravityAcceleration: CGFloat = 1000
    static let speedHalfLife: CGFloat = 0.5
    static let tick: TimeInterval = 1.0 / 120
    static let startRunwayDistance: CGFloat = 200
    struct PracticeSection: Identifiable, Sendable {
        let id: UUID
        let markerX: CGFloat
        fileprivate let state: ForwardState
    }

    let level: LevelDocument
    private let isPractice: Bool
    private let distanceSpeed: GameParameters.DistanceSpeed
    private let initialMovementSpeed: CGFloat
    private let initialWorldSpeed: CGFloat
    private let boostPerContact: CGFloat
    private struct Solid: Sendable {
        let bounds: CGRect
        let boostsSpeed: Bool
    }
    private let solidBuckets: [[Solid]]
    private var markers: [EditorObject]
    private let checkpointTerrain: UInt64?
    private static let solidBucketWidth: CGFloat = 160
    private var practiceStart: ForwardState?
    private(set) var position: CGPoint
    private(set) var worldProgress: CGFloat
    private(set) var status: Status = .running
    private(set) var verticalExitVelocity: CGVector?
    private(set) var finishFraction: CGFloat?
    private(set) var gravity: CGFloat
    private(set) var grounded = true
    private(set) var isBlocked = false
    private(set) var viewportWidth: CGFloat = 850
    private var verticalSpeed: CGFloat = 0
    fileprivate struct RespawnState: Sendable {
        let position: CGPoint
        let gravity: CGFloat
        var verticalSpeed: CGFloat = 0
        var grounded = true
    }
    struct CheckpointValidation: Sendable {
        fileprivate let levelID: UUID
        fileprivate let terrain: UInt64
        fileprivate let context: CheckpointProof.Context
        fileprivate let respawns: [UUID: RespawnState]
    }
    private var checkpoint: RespawnState
    private var checkpointValidation: CheckpointValidation?
    private var capturedCheckpoints = [UUID: CGFloat]()
    private var pendingCheckpoints = [UUID: CGFloat]()
    private var visited = Set<UUID>()
    // 計數跨越同一畫面的多個物理步，只有實際顯示的場景播放差異。
    struct SoundEvents: Sendable {
        var boosts = 0
        var gates = 0
        var finishes = 0
    }
    private(set) var soundEvents = SoundEvents()
    private var onSpeedSurface = false
    private var bonusSpeed: CGFloat = 0
    private var accumulatedTime: TimeInterval = 0
    private var hasAdvanced = false

    // 分析只前進、不重生、不調整視窗；checkpoint 等紀錄不影響後續物理。
    struct ForwardState: Equatable, Sendable {
        let position: CGPoint
        let worldProgress: CGFloat
        let gravity: CGFloat
        let verticalSpeed: CGFloat
        let bonusSpeed: CGFloat
        let grounded: Bool
        let isBlocked: Bool
        let onSpeedSurface: Bool
    }

    var forwardState: ForwardState {
        ForwardState(position: position, worldProgress: worldProgress, gravity: gravity,
                     verticalSpeed: verticalSpeed, bonusSpeed: bonusSpeed, grounded: grounded,
                     isBlocked: isBlocked, onSpeedSurface: onSpeedSurface)
    }

    private func movementBaseSpeed(at progress: CGFloat) -> CGFloat {
        isPractice ? initialMovementSpeed : distanceSpeed.baseSpeed(initial: initialMovementSpeed, at: progress)
    }

    private func minimumWorldSpeed(at progress: CGFloat) -> CGFloat {
        distanceSpeed.baseSpeed(initial: initialWorldSpeed, at: progress)
    }

    var speed: CGFloat { movementBaseSpeed(at: worldProgress) + bonusSpeed }
    var minimumMovementSpeed: CGFloat { movementBaseSpeed(at: 0) }
    var minimumProgressSpeed: CGFloat { isPractice ? minimumMovementSpeed : minimumWorldSpeed(at: 0) }
    private var boostCapacity: CGFloat { Self.boostCapacity(initial: initialMovementSpeed) }

    static func boostCapacity(initial: CGFloat) -> CGFloat { maximumSpeed - initial }

    func maximumMovementSpeed(through progress: CGFloat) -> CGFloat {
        movementBaseSpeed(at: progress) + boostCapacity
    }

    var isAtRightEdge: Bool { isAtRightEdge(at: worldProgress) }

    func isAtRightEdge(at progress: CGFloat) -> Bool {
        !isBlocked && position.x + Self.radius >= progress + viewportWidth * Self.rightEdgeFraction - 0.001
    }

    static func worldScrollSpeed(fastestPlayerSpeed: CGFloat, rightEdgeReached: Bool,
                                 minimumSpeed: CGFloat = worldSpeed) -> CGFloat {
        max(minimumSpeed, fastestPlayerSpeed - (rightEdgeReached ? 0 : worldFollowSpeedOffset))
    }

    var effectiveWorldSpeed: CGFloat {
        isPractice ? 0 : Self.worldScrollSpeed(fastestPlayerSpeed: speed, rightEdgeReached: isAtRightEdge,
                                              minimumSpeed: minimumWorldSpeed(at: worldProgress))
    }

    func travelSpeed(over dt: CGFloat, at progress: CGFloat) -> CGFloat {
        let base = movementBaseSpeed(at: progress)
        guard !onSpeedSurface else { return base + bonusSpeed }
        let rate = log(2) / Self.speedHalfLife
        return base + bonusSpeed * -expm1(-rate * dt) / (rate * dt)
    }
    var cameraCenterX: CGFloat {
        // 不在關卡右緣停住攝影機，避免末段被卡的玩家永遠不會離開畫面。
        worldProgress + viewportWidth / 2
    }
    var visibleLeft: CGFloat { worldProgress }

    init(level: LevelDocument, isPractice: Bool = false, section: PracticeSection? = nil,
         start singleStart: StartConfiguration? = nil, raceStart: StartConfiguration? = nil,
         initialViewportWidth: CGFloat? = nil, parameters: GameParameters = .init(),
         isComputer: Bool = false, isCancelled: () -> Bool = { false }) throws {
        let startX = initialViewportWidth.map(LevelDocument.centeredStartX) ?? Self.radius
        let start = try raceStart ?? singleStart ?? level.validatedStartConfiguration(x: startX, isCancelled: isCancelled)
        self.level = level
        self.isPractice = isPractice
        let curve = parameters.distanceSpeed
        let movement = CGFloat(GameParameters.clamp(isComputer ? parameters.computerSpeed : parameters.playerSpeed,
                                                    to: GameParameters.speedRange))
        distanceSpeed = curve
        initialMovementSpeed = movement
        initialWorldSpeed = CGFloat(GameParameters.clamp(parameters.singleWorldSpeed, to: GameParameters.speedRange))
        boostPerContact = CGFloat(GameParameters.clamp(parameters.boostIncrement, to: GameParameters.boostRange))
        let fastestBase = isPractice ? movement : curve.baseSpeed(initial: movement, at: level.dimensions.width)
        let maximumTravelSpeed = fastestBase + Self.boostCapacity(initial: movement)
        solidBuckets = try Self.indexSolids(level, maximumTravelSpeed: maximumTravelSpeed, isCancelled: isCancelled)
        let activeMarkers = level.objects.filter { raceStart == nil ? $0.kind.isMarker : $0.kind == .finish }
        markers = activeMarkers
        checkpointTerrain = !isPractice && activeMarkers.contains { $0.respawnAnchor?.proof != nil }
            ? level.objects.checkpointTerrainStamp(height: level.canvasHeight) : nil
        position = start.position
        gravity = start.gravity
        worldProgress = 0
        checkpoint = RespawnState(position: position, gravity: gravity)
        setViewportWidth(initialViewportWidth ?? viewportWidth)
        if raceStart == nil {
            let onSpeed = try initialSpeedSupport {
                if isCancelled() { throw CancellationError() }
            }
            updateSpeedSupport(onSpeed)
        }
        // 多人由同一基礎速度起跑，第一個物理步接觸加速地形時才加速。
        if isPractice {
            practiceStart = section?.state ?? forwardState
            restart()
        }
    }

    static func safeRunwayStarts(in level: LevelDocument, candidates: [StartConfiguration],
                                 viewportWidth: CGFloat, parameters: GameParameters = .init(),
                                 isCancelled: () -> Bool) throws -> [StartConfiguration] {
        guard let first = candidates.first else { return [] }
        let initial = try RunSimulation(level: level, start: first, initialViewportWidth: viewportWidth,
                                        parameters: parameters, isCancelled: isCancelled).withoutCheckpointCapture()
        // 讓每個候選共用同一份碰撞索引，再以實際遊戲物理測量起跑緩衝。
        return try candidates.filter { start in
            var run = initial
            run.reset(to: RespawnState(position: start.position, gravity: start.gravity))
            while run.position.x - start.position.x < Self.startRunwayDistance && run.status == .running {
                if isCancelled() { throw CancellationError() }
                run.step(Self.tick)
            }
            return run.status != .dead && run.position.x - start.position.x >= Self.startRunwayDistance
        }
    }

    private static func indexSolids(_ level: LevelDocument, maximumTravelSpeed: CGFloat,
                                    isCancelled: () -> Bool) throws -> [[Solid]] {
        let mapWidth = level.dimensions.width
        var buckets = Array(repeating: [Solid](), count: Int(mapWidth / solidBucketWidth) + 1)
        // 依步首左緣查表，包含整個角色寬度、一步最大位移及邊界誤差。
        let reach = radius * 2 + maximumTravelSpeed * tick + 1
        for object in level.objects where object.kind.isSolid {
            if isCancelled() { throw CancellationError() }
            let bounds = object.bounds
            // 編輯中的地圖可暫時含有界外物件，物理索引只涵蓋地圖內的部分。
            let left = max(0, bounds.minX - reach)
            let right = min(mapWidth, bounds.maxX + 1)
            guard left <= right else { continue }
            let first = Int(left / solidBucketWidth)
            let last = Int(right / solidBucketWidth)
            for bucket in first...last {
                buckets[bucket].append(Solid(bounds: bounds, boostsSpeed: object.kind == .speed))
            }
        }
        return buckets
    }

    static func verifiedPracticeSections(level: LevelDocument, viewportWidth: CGFloat,
                                 witnesses: [(flipTicks: [Int], finishTick: Int)], parameters: GameParameters = .init(),
                                 isCancelled: () -> Bool) -> [PracticeSection]? {
        let markers = level.objects.filter { $0.kind == .checkpoint }
        guard var initial = try? RunSimulation(level: level, isPractice: true, initialViewportWidth: viewportWidth,
                                               parameters: parameters, isCancelled: isCancelled) else { return nil }
        initial.setViewportWidth(viewportWidth)
        var sections = [UUID: PracticeSection]()
        var didFinish = false
        for witness in witnesses {
            var run = initial
            var pending = markers.filter { sections[$0.id] == nil }
            var candidates = [PracticeSection]()
            var flips = witness.flipTicks.makeIterator()
            var nextFlip = flips.next()
            for tick in 0..<witness.finishTick {
                if isCancelled() { return nil }
                if nextFlip == tick {
                    run.flip()
                    nextFlip = flips.next()
                }
                run.step(Self.tick)
                guard run.status == .running else { break }
                guard run.grounded, !run.isBlocked else { continue }
                pending.removeAll { marker in
                    // 落點可在標記的上方或下方，且須在已重播通關的支撐面上。
                    guard marker.bounds.minX <= run.position.x,
                          run.position.x <= marker.bounds.maxX else { return false }
                    candidates.append(PracticeSection(id: marker.id, markerX: marker.position.x,
                                                      state: run.forwardState))
                    return true
                }
            }
            if run.status == .won {
                didFinish = true
                for section in candidates { sections[section.id] = section }
            }
        }
        guard didFinish else { return nil }
        return markers.compactMap { sections[$0.id] }.sorted {
            $0.markerX == $1.markerX ? $0.id.uuidString < $1.id.uuidString : $0.markerX < $1.markerX
        }
    }

    mutating func setViewportWidth(_ width: CGFloat) {
        guard width.isFinite, width > 0 else { return }
        if viewportWidth != width { checkpointValidation = nil }
        viewportWidth = width
        // 開跑前使用實際視窗定位；開跑後resize只守住右界，不重設追趕進度。
        if isPractice {
            followPracticePlayer()
            return
        }
        if !hasAdvanced { worldProgress = max(0, position.x - width / 2) }
        // 縮窄視窗只重框攝影機，不傳送玩家穿過地圖實體。
        worldProgress = max(worldProgress, position.x + Self.radius - width * Self.rightEdgeFraction)
    }

    mutating func flip() {
        guard status == .running, grounded else { return }
        gravity *= -1
        verticalSpeed = gravity * 180
        grounded = false
        onSpeedSurface = false
    }

    // false 表示已取得或已碰到的生成存點仍在驗證，呼叫端可等結果再重試。
    @discardableResult
    mutating func restart() -> Bool {
        if let practiceStart {
            finishFraction = nil
            position = practiceStart.position
            gravity = practiceStart.gravity
            verticalSpeed = practiceStart.verticalSpeed
            grounded = practiceStart.grounded
            bonusSpeed = practiceStart.bonusSpeed
            onSpeedSurface = practiceStart.onSpeedSurface
            status = .running
            verticalExitVelocity = nil
            isBlocked = false
            accumulatedTime = 0
            followPracticePlayer()
            return true
        }
        if let validation = checkpointValidation {
            // 不合用的存點仍留在歷史；恢復畫框後可以再次採用。
            let latest = capturedCheckpoints.lazy.filter { validation.respawns[$0.key] != nil }
                .max { $0.value < $1.value }
            reset(to: latest.flatMap { validation.respawns[$0.key] } ?? checkpoint)
        } else {
            guard capturedCheckpoints.isEmpty, pendingCheckpoints.isEmpty else { return false }
            reset(to: checkpoint)
        }
        return true
    }

    private mutating func reset(to respawn: RespawnState) {
        finishFraction = nil
        position = respawn.position
        // 回到重生點的地圖進度，下一步依該處重算基速，不沿用死亡前段位。
        hasAdvanced = false
        setViewportWidth(viewportWidth)
        gravity = respawn.gravity
        verticalSpeed = respawn.verticalSpeed
        grounded = respawn.grounded
        status = .running
        verticalExitVelocity = nil
        isBlocked = false
        bonusSpeed = 0
        onSpeedSurface = false
        accumulatedTime = 0
        if grounded { updateSpeedSupport(initialSpeedSupport {}) }
    }

    func withoutCheckpointCapture() -> Self {
        var run = self
        run.markers.removeAll { $0.kind == .checkpoint }
        run.checkpointValidation = nil
        run.capturedCheckpoints.removeAll()
        run.pendingCheckpoints.removeAll()
        return run
    }

    // 修改會影響存點重播的物理時，須遞增此版本。
    private static let checkpointPhysicsVersion = 2

    private var checkpointContext: CheckpointProof.Context {
        .init(viewportWidth: viewportWidth, playerSpeed: initialMovementSpeed, worldSpeed: initialWorldSpeed,
              boostIncrement: boostPerContact, physicsVersion: Self.checkpointPhysicsVersion,
              worldFollowSpeedOffset: Self.worldFollowSpeedOffset, distanceSpeed: distanceSpeed)
    }

    func checkpointProof(terrain: UInt64, witness: RunWitness) -> CheckpointProof {
        .init(terrain: terrain, mapSize: level.mapSize, context: checkpointContext, witness: witness)
    }

    private func checkpointProof(for marker: EditorObject) -> CheckpointProof? {
        // 地形編輯後即使前 200 點安全，也不能採用此存點。
        guard let proof = marker.respawnAnchor?.proof, proof.terrain == checkpointTerrain,
              proof.mapSize == level.mapSize else { return nil }
        return proof
    }

    var needsCheckpointValidation: Bool {
        checkpointValidation == nil && markers.contains { checkpointProof(for: $0) != nil }
    }

    // 用不可變快照在背景驗證；捕獲與重生只讀取結果。
    func validateCheckpoints(isCancelled: () -> Bool) -> CheckpointValidation? {
        guard let terrain = checkpointTerrain else { return nil }
        let context = checkpointContext
        let slowest = CGFloat(GameParameters.speedRange.lowerBound)
        let tickLimit = Int(ceil(level.dimensions.width / (slowest * Self.tick))) + 2
        var respawns = [UUID: RespawnState]()
        for marker in markers {
            if isCancelled() { return nil }
            guard let proof = checkpointProof(for: marker),
                  var buffered = checkpointRunway(for: marker, isCancelled: isCancelled) else { continue }
            // 物理條件改變時，從完成 200 點緩衝的同一份狀態重播通關後綴。
            guard proof.context == context ||
                    (proof.witness.finishTick <= tickLimit &&
                     buffered.replayToFinish(proof.witness, isCancelled: isCancelled)) else { continue }
            respawns[marker.id] = buffered.checkpoint
        }
        guard !isCancelled() else { return nil }
        return CheckpointValidation(levelID: level.id, terrain: terrain, context: context, respawns: respawns)
    }

    mutating func applyCheckpointValidation(_ validation: CheckpointValidation) {
        guard validation.levelID == level.id, validation.terrain == checkpointTerrain,
              validation.context == checkpointContext else { return }
        checkpointValidation = validation
        // 光束可能已在驗證期間通過；成功後補登，失敗仍可在其他畫框重新捕獲。
        for (id, x) in pendingCheckpoints where validation.respawns[id] != nil {
            visited.insert(id)
            capturedCheckpoints[id] = x
        }
        pendingCheckpoints.removeAll()
    }

    mutating func replayToFinish(_ witness: RunWitness, isCancelled: () -> Bool,
                                 onFlip: (CGPoint, CGFloat) -> Void = { _, _ in }) -> Bool {
        guard witness.finishTick > 0 else { return false }
        var inputs = witness.flipTicks[...]
        for tick in 0..<witness.finishTick {
            guard status == .running, !isCancelled() else { return false }
            if inputs.first == tick {
                guard grounded else { return false }
                onFlip(position, gravity)
                flip()
                inputs.removeFirst()
            }
            step(Self.tick)
        }
        return !isCancelled() && inputs.isEmpty && status == .won
    }

    func checkpointRunway(for marker: EditorObject, isCancelled: () -> Bool) -> Self? {
        guard !isPractice, !isCancelled(), marker.kind == .checkpoint,
              let anchor = marker.respawnAnchor, anchor.x == marker.position.x,
              anchor.gravity == 1 || anchor.gravity == -1,
              let support = level.objects.first(where: { $0.id == anchor.supportID }),
              support.kind == .platform || support.kind == .speed else { return nil }
        let bounds = support.bounds
        guard anchor.x > bounds.minX, anchor.x < bounds.maxX else { return nil }

        // 依目前地圖高度找實際支撐面，模擬正式重生與無輸入緩衝。
        let face = anchor.gravity > 0 ? bounds.minY : bounds.maxY
        let position = CGPoint(x: anchor.x, y: face - anchor.gravity * Self.radius)
        let radius = Self.radius
        let player = CGRect(x: position.x - radius, y: position.y - radius, width: radius * 2, height: radius * 2)
        let mapBounds = CGRect(origin: .zero, size: level.dimensions)
        guard mapBounds.contains(player), mapBounds.contains(bounds) else { return nil }
        let bucket = min(solidBuckets.count - 1, Int(player.minX / Self.solidBucketWidth))
        guard !solidBuckets[bucket].contains(where: {
            let overlap = $0.bounds.intersection(player)
            return !overlap.isNull && overlap.width > 0.000001 && overlap.height > 0.000001
        }) else { return nil }

        var run = withoutCheckpointCapture()
        let respawn = RespawnState(position: position, gravity: anchor.gravity)
        run.checkpoint = respawn
        // 驗證與正式重生共用相同的物理初始狀態。
        run.reset(to: respawn)
        while run.position.x - position.x < Self.startRunwayDistance {
            if isCancelled() { return nil }
            run.step(Self.tick)
            guard run.status == .running, !run.isBlocked else { return nil }
        }
        return run
    }

    private mutating func followPracticePlayer() {
        worldProgress = max(0, position.x - viewportWidth / 2)
    }

    var playerBounds: CGRect {
        CGRect(x: position.x - Self.radius, y: position.y - Self.radius,
               width: Self.radius * 2, height: Self.radius * 2)
    }

    static func overlapsSupport(from left: CGFloat, to right: CGFloat, bounds: CGRect) -> Bool {
        min(right, bounds.maxX) > max(left, bounds.minX)
    }

    private func initialSpeedSupport(checkCancellation: () throws -> Void) rethrows -> Bool {
        let player = playerBounds
        return try level.objects.contains {
            try checkCancellation()
            guard $0.kind == .speed else { return false }
            let bounds = $0.bounds
            guard Self.overlapsSupport(from: player.minX, to: player.maxX, bounds: bounds) else { return false }
            return gravity > 0 ? abs(player.maxY - bounds.minY) < 0.001
                : abs(player.minY - bounds.maxY) < 0.001
        }
    }

    private mutating func updateSpeedSupport(_ supported: Bool, touchedDuringStep: Bool = false,
                                             rankBonus: CGFloat = 0) {
        if (supported || touchedDuringStep) && !onSpeedSurface {
            soundEvents.boosts += 1
            bonusSpeed = min(boostCapacity, bonusSpeed + boostPerContact + rankBonus)
        }
        onSpeedSurface = supported
    }

    mutating func step(_ delta: TimeInterval) {
        guard status == .running, delta.isFinite, delta > 0 else { return }
        // 固定物理步長讓接觸次數不受渲染幀率影響；回前景最多補跑0.1秒。
        accumulatedTime += min(delta, 0.1)
        while accumulatedTime + 1e-12 >= Self.tick {
            accumulatedTime = max(0, accumulatedTime - Self.tick)
            advance(CGFloat(Self.tick))
            if status != .running { break }
        }
    }

    // 支援全高和舊式局部終點。比較同一步內兩軸都進入終點的時間。
    static func entryFraction(from start: CGRect, to end: CGRect, into marker: CGRect) -> CGFloat {
        func entry(_ oldMin: CGFloat, _ oldMax: CGFloat, _ markerMin: CGFloat,
                   _ markerMax: CGFloat, _ distance: CGFloat) -> CGFloat {
            if distance > 0 { return max(0, (markerMin - oldMax) / distance) }
            if distance < 0 { return max(0, (markerMax - oldMin) / distance) }
            return 0
        }

        return min(1, max(
            entry(start.minX, start.maxX, marker.minX, marker.maxX, end.minX - start.minX),
            entry(start.minY, start.maxY, marker.minY, marker.maxY, end.minY - start.minY)
        ))
    }

    mutating func advanceRaceTick(from startProgress: CGFloat, to endProgress: CGFloat,
                                  opponents: [CGRect], rankBonus: CGFloat = 0) {
        guard status == .running else { return }
        worldProgress = endProgress
        advance(CGFloat(Self.tick), from: startProgress, opponents: opponents, rankBonus: rankBonus)
    }

    private func supportRightEdge(from old: CGRect, distance: CGFloat, solids: [Solid],
                                  onPlane: (CGRect) -> Bool) -> CGFloat? {
        let supports = solids.lazy.map(\.bounds).filter(onPlane)
        guard let edge = supports.filter({ Self.overlapsSupport(from: old.minX, to: old.maxX, bounds: $0) })
            .map(\.maxX).max() else { return nil }
        if edge > old.minX + distance { return edge }
        // 一步的水平位移小於玩家寬度；在離面前接上的共平面支撐會延續到步末。
        return supports.filter { $0.minX <= edge + old.width && $0.minX <= old.maxX + distance }
            .map(\.maxX).max() ?? edge
    }

    private mutating func advance(_ dt: CGFloat, from startProgress: CGFloat? = nil,
                                  opponents: [CGRect]? = nil, rankBonus: CGFloat = 0) {
        hasAdvanced = true
        let old = playerBounds
        let progress = startProgress ?? worldProgress
        let stepSpeed = travelSpeed(over: dt, at: progress)
        let desiredDistance = stepSpeed * dt
        if !onSpeedSurface { bonusSpeed *= exp(-log(2) / Self.speedHalfLife * dt) }
        // 世界與玩家共用同一步的平均速度，避免貼住右界時因衰減而抖動。
        let distance: CGFloat
        if isPractice {
            distance = desiredDistance
        } else {
            if opponents == nil {
                worldProgress += Self.worldScrollSpeed(fastestPlayerSpeed: stepSpeed,
                                                        rightEdgeReached: isAtRightEdge(at: progress),
                                                        minimumSpeed: minimumWorldSpeed(at: progress)) * dt
            }
            let rightLimit = visibleLeft + viewportWidth * Self.rightEdgeFraction - Self.radius
            distance = min(desiredDistance, max(0, rightLimit - position.x))
        }
        position.x += distance
        isBlocked = false
        verticalSpeed += gravity * Self.gravityAcceleration * dt
        let verticalDistance = verticalSpeed * dt
        let bucket = min(solidBuckets.count - 1, Int(max(0, old.minX) / Self.solidBucketWidth))
        var solids = solidBuckets[bucket]
        if let opponents {
            solids.append(contentsOf: opponents.map { Solid(bounds: $0, boostsSpeed: false) })
        }
        let downward = gravity > 0
        let supportPlane = downward ? old.maxY : old.minY
        func samePlane(_ first: CGFloat, _ second: CGFloat) -> Bool {
            abs(first - second) <= max(first.ulp, second.ulp) * 2
        }
        let onSupportPlane: (CGRect) -> Bool = { bounds in
            let face = downward ? bounds.minY : bounds.maxY
            return samePlane(face, supportPlane)
        }
        let supportEdge = grounded
            ? supportRightEdge(from: old, distance: distance, solids: solids, onPlane: onSupportPlane) : nil
        let supportedTime = supportEdge.map { distance > 0 ? min(1, ($0 - old.minX) / distance) : 1 } ?? 0
        let movingDown = verticalDistance >= 0
        let verticalEdge = movingDown ? old.maxY : old.minY
        let remainingY = verticalDistance * (1 - supportedTime)
        let proposed = CGRect(x: old.minX, y: position.y + remainingY - Self.radius,
                              width: old.width, height: old.height)

        func face(of bounds: CGRect) -> CGFloat {
            movingDown ? bounds.minY : bounds.maxY
        }
        func verticalContactTime(at surface: CGFloat) -> CGFloat {
            verticalDistance == 0 ? 1 : supportedTime + max(0, (surface - verticalEdge) / verticalDistance)
        }
        func landing(stoppingAt wall: CGFloat?) -> (surface: CGFloat, speedSupport: Bool)? {
            let travelLimit = wall.map { ($0 - Self.radius) - old.midX } ?? distance
            let horizontalContacts = solids.filter {
                let bounds = $0.bounds
                if supportEdge != nil && onSupportPlane(bounds) { return false }
                let travel = distance * min(1, verticalContactTime(at: face(of: bounds)))
                let left = old.minX + min(travel, travelLimit)
                let right = min(old.maxX + travel, wall ?? .infinity)
                return Self.overlapsSupport(from: left, to: right, bounds: bounds)
            }
            guard let surface = horizontalContacts.lazy.map({ face(of: $0.bounds) }).filter({
                movingDown ? old.maxY <= $0 + 0.01 && proposed.maxY >= $0
                    : old.minY >= $0 - 0.01 && proposed.minY <= $0
            }).min(by: { movingDown ? $0 < $1 : $0 > $1 }) else { return nil }
            let speedSupport = horizontalContacts.contains {
                $0.boostsSpeed && samePlane(face(of: $0.bounds), surface)
            }
            return (surface, speedSupport)
        }

        // 先阻擋水平穿透；攝影機進度與速度不因玩家被卡住而歸零。
        let proposedRight = playerBounds.maxX
        let wallCandidates = solids.lazy.map(\.bounds).filter {
            old.maxX <= $0.minX + 0.001 && proposedRight >= $0.minX
        }
        func arrivalTime(at wall: CGRect) -> CGFloat {
            distance > 0 ? max(0, (wall.minX - old.maxX) / distance) : 0
        }
        // 首道牆之前仍是原水平軌跡；只須找一次這條軌跡上最早的落點。
        let checksOpenLanding = supportedTime < 1 && wallCandidates.contains { arrivalTime(at: $0) > supportedTime }
        let openLanding = checksOpenLanding ? landing(stoppingAt: nil) : nil
        let wall = wallCandidates.filter { bounds in
            // 以抵達側面時的高度判碰撞，避免角落擦入被誤判成上下附著。
            let time = arrivalTime(at: bounds)
            if supportEdge != nil && time <= supportedTime {
                return !onSupportPlane(bounds) && old.maxY > bounds.minY && old.minY < bounds.maxY
            }
            if let surface = openLanding?.surface, verticalContactTime(at: surface) < time {
                // 落地後沿支撐面移動；相切的共平面接縫不是側牆。
                let minY = movingDown ? surface - old.height : surface
                let maxY = movingDown ? surface : surface + old.height
                return maxY > bounds.minY && minY < bounds.maxY
            }
            let movedY = verticalDistance * max(0, time - supportedTime)
            return old.maxY + movedY >= bounds.minY - 0.001
                && old.minY + movedY <= bounds.maxY + 0.001
        }.map(\.minX).min()
        if let wall {
            position.x = wall - Self.radius
            isBlocked = true
        }

        var endSupportPlane: CGFloat?
        var touchedSpeed = false
        if let supportEdge, playerBounds.minX < supportEdge {
            verticalSpeed = 0
            endSupportPlane = supportPlane
        } else {
            position.y += remainingY
            verticalSpeed *= 1 - supportedTime
            let contact = checksOpenLanding && wall == nil ? openLanding : landing(stoppingAt: wall)
            if let contact {
                position.y = contact.surface + (movingDown ? -Self.radius : Self.radius)
                verticalSpeed = 0
                if movingDown == downward {
                    endSupportPlane = contact.surface
                    touchedSpeed = contact.speedSupport
                }
            }
        }
        // 途中踩中加速面仍增速；步末必須與同一高度的支撐真重疊，才能維持附著。
        grounded = false
        var speedSupport = false
        if let endSupportPlane {
            let player = playerBounds
            for solid in solids {
                let bounds = solid.bounds
                guard samePlane(face(of: bounds), endSupportPlane),
                      Self.overlapsSupport(from: player.minX, to: wall ?? player.maxX, bounds: bounds) else { continue }
                grounded = true
                if solid.boostsSpeed {
                    speedSupport = true
                    break
                }
            }
        }
        // 動態障礙的轉角若遇到數值誤差，保留上一步無重疊的位置。
        if let opponents, opponents.contains(where: { opponent in
            let overlap = opponent.intersection(playerBounds)
            return !overlap.isNull && overlap.width > 0.000001 && overlap.height > 0.000001
        }) {
            position = CGPoint(x: old.midX, y: old.midY)
            verticalSpeed = 0
            isBlocked = true
            grounded = false
            speedSupport = false
            touchedSpeed = false
        }
        updateSpeedSupport(speedSupport, touchedDuringStep: touchedSpeed, rankBonus: rankBonus)
        if isPractice { followPracticePlayer() }
        guard isPractice || playerBounds.maxX > visibleLeft,
              playerBounds.minX >= 0, playerBounds.maxX <= level.dimensions.width else {
            status = .dead; return
        }
        guard playerBounds.minY >= 0, playerBounds.maxY <= level.dimensions.height else {
            // 只把死亡步的速度交給畫面；物理與標記判定仍在原本的邊界停止。
            verticalExitVelocity = CGVector(dx: (position.x - old.midX) / dt, dy: verticalSpeed)
            status = .dead; return
        }
        let contacts = markers.filter { $0.bounds(inMapHeight: level.canvasHeight).intersects(playerBounds) }
        // 各自比對進入前的碰撞框，連續穿過相鄰存點也能分別觸發。
        for gate in contacts where gate.kind == .checkpoint {
            if !gate.bounds(inMapHeight: level.canvasHeight).intersects(old) {
                soundEvents.gates += 1
            }
        }
        for object in contacts where !isPractice && object.kind == .checkpoint && !visited.contains(object.id) {
            if object.respawnAnchor != nil {
                if let checkpointValidation {
                    if checkpointValidation.respawns[object.id] != nil {
                        visited.insert(object.id)
                        capturedCheckpoints[object.id] = object.position.x
                    }
                } else if checkpointProof(for: object) != nil {
                    pendingCheckpoints[object.id] = object.position.x
                }
                continue
            }
            visited.insert(object.id)
            checkpoint = RespawnState(position: position, gravity: gravity,
                                      verticalSpeed: verticalSpeed, grounded: grounded)
            // 手工存點保留原本的重生行為；比它更早的生成存點不再是回退候選。
            capturedCheckpoints.removeAll()
            pendingCheckpoints.removeAll()
        }
        let finishContacts = contacts.filter { $0.kind == .finish }
        if !finishContacts.isEmpty {
            soundEvents.finishes += 1
            status = .won
            if opponents != nil {
                finishFraction = finishContacts.map {
                    Self.entryFraction(from: old, to: playerBounds, into: $0.bounds(inMapHeight: level.canvasHeight))
                }.min()
            }
        }
    }
}
