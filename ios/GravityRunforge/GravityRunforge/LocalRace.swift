import Foundation
import CoreGraphics

enum LocalRaceSlot: CaseIterable {
    case human, computer, empty

    var next: Self {
        switch self {
        case .human: .computer
        case .computer: .empty
        case .empty: .human
        }
    }
}

struct LocalRaceParticipant {
    let slot: Int
    var isComputer = false

    static func configured(from slots: [LocalRaceSlot]) -> [Self] {
        slots.enumerated().compactMap { index, state in
            guard state != .empty else { return nil }
            return Self(slot: index, isComputer: state == .computer)
        }
    }

    static func canStart(_ participants: [Self]) -> Bool {
        (2...4).contains(participants.count) && participants.contains { !$0.isComputer }
    }

    static func assignStarts(to participants: [Self], human: [StartConfiguration],
                              computer: [StartConfiguration]) -> [StartConfiguration] {
        var generator = SystemRandomNumberGenerator()
        return assignStarts(to: participants, human: human, computer: computer, using: &generator)
    }

    static func assignStarts<R: RandomNumberGenerator>(
        to participants: [Self], human: [StartConfiguration],
        computer: [StartConfiguration], using generator: inout R
    ) -> [StartConfiguration] {
        guard canStart(participants) else { return [] }
        let full = (1 << participants.count) - 1
        var candidates: [StartConfiguration] = []
        for start in (human + computer).sorted(by: { $0.position.y < $1.position.y }) {
            if !candidates.contains(start) { candidates.append(start) }
        }
        let count = candidates.count
        guard count > 0 else { return [] }
        let eligible = candidates.map { start in
            participants.map { ($0.isComputer ? computer : human).contains(start) }
        }
        // 所有候選共用起跑 X；選定一個位置後跳過垂直淨空不足的候選。
        var next = Array(repeating: count, count: count)
        var upper = 0
        for index in candidates.indices {
            upper = max(upper, index + 1)
            while upper < count,
                  candidates[upper].position.y - candidates[index].position.y < 2 * RunSimulation.radius {
                upper += 1
            }
            next[index] = upper
        }
        // canFinish[i][mask] 保留所有可行分支，不只保留最早找到的配置。
        // 最多四人，表格大小為 (候選數 + 1) × 16，不需隨機重試。
        var canFinish = Array(repeating: Array(repeating: false, count: full + 1), count: count + 1)
        canFinish[count][full] = true
        for index in stride(from: count - 1, through: 0, by: -1) {
            for mask in 0...full {
                canFinish[index][mask] = canFinish[index + 1][mask]
                for player in participants.indices where mask & (1 << player) == 0 && eligible[index][player] {
                    if canFinish[next[index]][mask | (1 << player)] {
                        canFinish[index][mask] = true
                    }
                }
            }
        }
        guard canFinish[0][0] else { return [] }
        var assigned = Array<StartConfiguration?>(repeating: nil, count: participants.count)
        var index = 0
        var mask = 0
        while mask != full {
            // -1 表示略過候選；每個能完成配置的分支都有機會抽中，並非配置等機率。
            var branches: [Int] = canFinish[index + 1][mask] ? [-1] : []
            for player in participants.indices where mask & (1 << player) == 0 && eligible[index][player] {
                if canFinish[next[index]][mask | (1 << player)] { branches.append(player) }
            }
            let bound = UInt64(branches.count)
            let limit = UInt64.max - UInt64.max % bound
            var draw = generator.next()
            while draw >= limit { draw = generator.next() }
            let player = branches[Int(draw % bound)]
            if player < 0 {
                index += 1
            } else {
                assigned[player] = candidates[index]
                mask |= 1 << player
                index = next[index]
            }
        }
        return assigned.compactMap { $0 }
    }
}

struct LocalRace {
    static let minimumWorldSpeed = CGFloat(GameParameters().multiplayerWorldSpeed)

    enum Phase: Equatable {
        case waiting
        case countdown(Int)
        case running
        case finished(winners: [Int])
    }

    let level: LevelDocument
    let participants: [LocalRaceParticipant]
    private let parameters: GameParameters
    private let distanceSpeed: GameParameters.DistanceSpeed
    private let initialWorldSpeed: CGFloat
    private(set) var players: [RunSimulation]
    private(set) var ready: Set<Int> = []
    private(set) var phase = Phase.waiting
    private(set) var worldProgress: CGFloat = 0
    private var countdownLeft: TimeInterval = 3
    private var accumulatedTime: TimeInterval = 0
    private var elapsedTicks = 0

    init(level: LevelDocument, starts: [StartConfiguration], participants: [LocalRaceParticipant]? = nil,
         parameters: GameParameters = .init()) throws {
        if let start = starts.first { try level.validateForPlay(startX: start.position.x) }
        let participants = participants ?? starts.indices.map { LocalRaceParticipant(slot: $0) }
        guard participants.count == starts.count, LocalRaceParticipant.canStart(participants),
              participants.allSatisfy({ (0..<4).contains($0.slot) }),
              Set(participants.map(\.slot)).count == participants.count else {
            throw LevelError.invalid("這張地圖沒有足夠的起跑位置。")
        }
        var raceLevel = level
        raceLevel.objects.removeAll { $0.kind == .checkpoint }
        self.level = raceLevel
        self.participants = participants
        self.parameters = parameters
        distanceSpeed = parameters.distanceSpeed
        initialWorldSpeed = CGFloat(GameParameters.clamp(parameters.multiplayerWorldSpeed, to: GameParameters.speedRange))
        players = try zip(starts, participants).map { start, participant in
            try RunSimulation(level: raceLevel, raceStart: start,
                              parameters: parameters, isComputer: participant.isComputer)
        }
        ready = Set(participants.indices.filter { participants[$0].isComputer })
    }

    mutating func setViewportWidth(_ width: CGFloat) {
        for index in players.indices { players[index].setViewportWidth(width) }
    }

    mutating func press(player index: Int) {
        guard players.indices.contains(index), !participants[index].isComputer else { return }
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
        // 所有角色與 AI 預測共用步首排名；本步的超車或淘汰從下一步才影響名次。
        let rankBonuses = rankBonusesAtTickStart()
        for index in players.indices where participants[index].isComputer
            && players[index].grounded && players[index].status == .running
            && (elapsedTicks + index * 3) % parameters.computerDecisionInterval == 0 {
            if shouldComputerFlip(at: index, rankBonus: rankBonuses[index]) { players[index].flip() }
        }
        elapsedTicks += 1
        // 地圖與所有角色先取同一份步首進度，再用步末地圖位置判右界及淘汰。
        let startProgress = worldProgress
        let activePlayers = players.filter { $0.status == .running }
        let fastest = activePlayers.map { $0.travelSpeed(over: RunSimulation.tick, at: startProgress) }.max() ?? 0
        let rightEdge = activePlayers.contains { $0.isAtRightEdge(at: startProgress) }
        worldProgress = nextWorldProgress(from: startProgress, fastest: fastest, rightEdge: rightEdge)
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
            players[index].advanceRaceTick(from: startProgress, to: worldProgress, opponents: opponents,
                                           rankBonus: rankBonuses[index])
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

    private func rankBonusesAtTickStart() -> [CGFloat] {
        let positions = players.map { $0.status == .running ? $0.position.x : nil }
        let activeX = positions.compactMap { $0 }
        return positions.map { x in
            guard let x else { return 0 }
            let rank = 1 + activeX.filter { $0 > x }.count
            return rank == 1 ? 0 : CGFloat(rank * 10)
        }
    }

    private func nextWorldProgress(from progress: CGFloat, fastest: CGFloat, rightEdge: Bool) -> CGFloat {
        let floorSpeed = distanceSpeed.baseSpeed(initial: initialWorldSpeed, at: progress)
        return progress + RunSimulation.worldScrollSpeed(fastestPlayerSpeed: fastest, rightEdgeReached: rightEdge,
                                                         minimumSpeed: floorSpeed) * RunSimulation.tick
    }

    private func shouldComputerFlip(at index: Int, rankBonus: CGFloat) -> Bool {
        let otherRunners = players.indices.filter { $0 != index && players[$0].status == .running }
        let otherAtEdge = otherRunners.contains { players[$0].isAtRightEdge(at: worldProgress) }
        // 只預測近期地形，真正移動仍會與所有參賽者碰撞。
        func forecast(flips: Bool) -> (survival: Int, x: CGFloat) {
            var trial = players[index]
            var progress = worldProgress
            if flips { trial.flip() }
            let horizon = parameters.computerLookaheadTicks
            for tick in 1...horizon {
                let startProgress = progress
                let otherSpeed = otherRunners.map {
                    players[$0].travelSpeed(over: RunSimulation.tick, at: startProgress)
                }.max() ?? 0
                let fastest = max(otherSpeed, trial.travelSpeed(over: RunSimulation.tick, at: startProgress))
                let rightEdge = otherAtEdge || trial.isAtRightEdge(at: startProgress)
                progress = nextWorldProgress(from: startProgress, fastest: fastest, rightEdge: rightEdge)
                trial.advanceRaceTick(from: startProgress, to: progress, opponents: [], rankBonus: rankBonus)
                if trial.status == .won { return (horizon + 2, trial.position.x) }
                if trial.status == .dead { return (tick, trial.position.x) }
            }
            return (horizon + 1, trial.position.x)
        }

        let keep = forecast(flips: false)
        let flip = forecast(flips: true)
        return flip.survival > keep.survival ||
            (flip.survival == keep.survival && flip.x > keep.x + RunSimulation.radius)
    }
}
