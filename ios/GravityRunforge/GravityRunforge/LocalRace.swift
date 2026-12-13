import Foundation
import CoreGraphics

struct LocalRace {
    enum Phase: Equatable {
        case waiting
        case countdown(Int)
        case running
        case finished(winners: [Int])
    }

    let level: LevelDocument
    private(set) var players: [RunSimulation]
    private(set) var ready: Set<Int> = []
    private(set) var phase = Phase.waiting
    private(set) var worldProgress: CGFloat = 0
    private var countdownLeft: TimeInterval = 3
    private var accumulatedTime: TimeInterval = 0

    static func starts(in originalLevel: LevelDocument, playerCount: Int) -> [StartConfiguration]? {
        guard (2...4).contains(playerCount) else { return nil }
        let radius = RunSimulation.radius
        let diameter = radius * 2
        guard !originalLevel.objects.contains(where: {
            $0.kind == .finish && $0.bounds.minX <= diameter
        }) else { return nil }

        var level = originalLevel
        level.objects.removeAll { $0.kind == .checkpoint }
        guard let start = try? level.startConfiguration(isCancelled: { Task.isCancelled }) else { return nil }

        // 沿用同一個已知起跑通道，避免上方或下方角色被中間平台隔在另一條路。
        let trailingEdge = start.position.y - start.gravity * radius
        var limit: CGFloat = start.gravity > 0 ? 0 : level.canvasHeight
        for object in level.objects where object.kind.isSolid {
            guard !Task.isCancelled else { return nil }
            let bounds = object.bounds
            guard RunSimulation.overlapsSupport(from: 0, to: diameter, bounds: bounds) else { continue }
            if start.gravity > 0, bounds.maxY <= trailingEdge + 0.000001 {
                limit = max(limit, bounds.maxY)
            } else if start.gravity < 0, bounds.minY >= trailingEdge - 0.000001 {
                limit = min(limit, bounds.minY)
            }
        }
        let clearance = (trailingEdge - limit) * start.gravity
        guard clearance >= CGFloat(playerCount - 1) * diameter else { return nil }
        return (0..<playerCount).map { index in
            let y = start.position.y - CGFloat(index) * diameter * start.gravity
            return StartConfiguration(position: CGPoint(x: start.position.x, y: y), gravity: start.gravity)
        }
    }

    init(level: LevelDocument, playerCount: Int) throws {
        var level = level
        level.objects.removeAll { $0.kind == .checkpoint }
        try level.validateForPlay()
        guard let starts = Self.starts(in: level, playerCount: playerCount) else {
            throw LevelError.invalid("這張地圖沒有足夠的起跑位置。")
        }
        self.level = level
        players = try starts.map { try RunSimulation(level: level, raceStart: $0) }
    }

    mutating func setViewportWidth(_ width: CGFloat) {
        for index in players.indices { players[index].setViewportWidth(width) }
    }

    mutating func press(player index: Int) {
        guard players.indices.contains(index) else { return }
        switch phase {
        case .waiting:
            ready.insert(index)
            if ready.count == players.count { phase = .countdown(3) }
        case .running:
            players[index].flip()
        case .countdown, .finished:
            break
        }
    }

    mutating func advance(_ elapsed: TimeInterval) {
        guard elapsed.isFinite, elapsed > 0 else { return }
        switch phase {
        case .waiting, .finished:
            return
        case .countdown:
            countdownLeft = max(0, countdownLeft - elapsed)
            phase = countdownLeft > 0 ? .countdown(Int(ceil(countdownLeft))) : .running
            return
        case .running:
            accumulatedTime += min(elapsed, 0.1)
        }

        while accumulatedTime + 1e-12 >= RunSimulation.tick {
            accumulatedTime = max(0, accumulatedTime - RunSimulation.tick)
            advanceTick()
            if phase != .running { break }
        }
    }

    private mutating func advanceTick() {
        worldProgress += RunSimulation.worldSpeed * RunSimulation.tick
        // 前方角色先移動，後方角色依其更新後的位置碰撞，可貼緊但不能推穿。
        let order = players.indices.filter { players[$0].status == .running }.sorted {
            let first = players[$0]
            let second = players[$1]
            if first.position.x != second.position.x { return first.position.x > second.position.x }
            // 同 X 堆疊時，朝同一方向移動的前方角色先走，避免被舊位置擋住。
            if first.gravity != second.gravity { return first.gravity < second.gravity }
            if first.position.y == second.position.y { return $0 < $1 }
            return first.gravity < 0 ? first.position.y < second.position.y : first.position.y > second.position.y
        }
        for index in order {
            let opponents = order.compactMap { other in
                other == index || players[other].status == .dead ? nil : players[other].playerBounds
            }
            players[index].advanceRaceTick(worldProgress: worldProgress, opponents: opponents)
        }
        if let earliestFinish = players.compactMap(\.finishFraction).min() {
            let winners = players.indices.filter { index in
                guard let fraction = players[index].finishFraction else { return false }
                return abs(fraction - earliestFinish) < 0.000000001
            }
            phase = .finished(winners: winners)
        } else if players.allSatisfy({ $0.status == .dead }) {
            // 步首仍存活的玩家共同撐到最後；同一步淘汰視為並列。
            phase = .finished(winners: order.sorted())
        }
    }
}
