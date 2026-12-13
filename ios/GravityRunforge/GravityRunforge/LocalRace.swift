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
        var level = originalLevel
        level.objects.removeAll { $0.kind == .checkpoint }
        // 每位玩家都從關卡左端的獨立支撐面起跑，不能跨過早到的終點。
        let spacing = RunSimulation.radius * 2 + 2
        let lastRight = spacing * CGFloat(playerCount - 1) + RunSimulation.radius * 2
        guard !level.objects.contains(where: { $0.kind == .finish && $0.bounds.minX <= lastRight }) else {
            return nil
        }
        var starts: [StartConfiguration] = []
        for index in 0..<playerCount {
            guard let start = try? level.startConfiguration(
                x: RunSimulation.radius + CGFloat(index) * spacing,
                isCancelled: { Task.isCancelled }
            ) else { return nil }
            starts.append(start)
        }
        return starts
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
            let left = players[$0].position.x
            let right = players[$1].position.x
            return left == right ? $0 < $1 : left > right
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
            phase = .finished(winners: [])
        }
    }
}
