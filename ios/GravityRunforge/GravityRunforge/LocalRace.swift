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
        guard canStart(participants) else { return [] }
        let full = (1 << participants.count) - 1
        var placements: [Int: [Int: StartConfiguration]] = [0: [:]]
        let candidates = (human + computer).sorted { $0.position.y < $1.position.y }
        for start in candidates {
            // 每組已分配人員只保留最低的結尾，讓後續起跑位有最大淨空。
            for mask in stride(from: full - 1, through: 0, by: -1) {
                guard let assigned = placements[mask] else { continue }
                if let lastY = assigned.values.map(\.position.y).max(),
                   start.position.y - lastY < 2 * RunSimulation.radius { continue }
                for index in participants.indices {
                    let bit = 1 << index
                    let eligible = participants[index].isComputer ? computer : human
                    guard mask & bit == 0, placements[mask | bit] == nil, eligible.contains(start) else { continue }
                    var next = assigned
                    next[index] = start
                    placements[mask | bit] = next
                }
            }
            if let complete = placements[full] {
                return participants.indices.compactMap { complete[$0] }
            }
        }
        return []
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
        for index in players.indices where participants[index].isComputer
            && players[index].grounded && players[index].status == .running
            && (elapsedTicks + index * 3) % parameters.computerDecisionInterval == 0 {
            if shouldComputerFlip(at: index) { players[index].flip() }
        }
        elapsedTicks += 1
        let activePlayers = players.filter { $0.status == .running }
        let fastest = activePlayers.map { $0.travelSpeed(over: RunSimulation.tick) }.max() ?? CGFloat(parameters.playerSpeed)
        let scrollSpeed = RunSimulation.worldScrollSpeed(fastestPlayerSpeed: fastest,
                                                       rightEdgeReached: activePlayers.contains(where: \.isAtRightEdge),
                                                       minimumSpeed: CGFloat(parameters.multiplayerWorldSpeed))
        worldProgress += scrollSpeed * RunSimulation.tick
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

    private func shouldComputerFlip(at index: Int) -> Bool {
        let otherRunners = players.indices.filter { $0 != index && players[$0].status == .running }
        let otherSpeed = otherRunners.map { players[$0].speed }.max() ?? CGFloat(parameters.playerSpeed)
        let otherAtEdge = otherRunners.contains { players[$0].isAtRightEdge }
        // 只預測近期地形，真正移動仍會與所有參賽者碰撞。
        func forecast(flips: Bool) -> (survival: Int, x: CGFloat) {
            var trial = players[index]
            var progress = worldProgress
            if flips { trial.flip() }
            let horizon = parameters.computerLookaheadTicks
            for tick in 1...horizon {
                let fastest = max(otherSpeed, trial.travelSpeed(over: RunSimulation.tick))
                let scrollSpeed = RunSimulation.worldScrollSpeed(fastestPlayerSpeed: fastest,
                                                                rightEdgeReached: otherAtEdge || trial.isAtRightEdge,
                                                                minimumSpeed: CGFloat(parameters.multiplayerWorldSpeed))
                progress += scrollSpeed * RunSimulation.tick
                trial.advanceRaceTick(worldProgress: progress, opponents: [])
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
