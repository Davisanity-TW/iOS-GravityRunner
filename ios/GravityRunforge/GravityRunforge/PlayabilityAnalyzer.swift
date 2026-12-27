import Foundation
import CoreGraphics

struct PlayabilityAnalyzer {
    enum Verdict: Sendable { case playable, unplayable, inconclusive }

    typealias Witness = RunWitness

    typealias FlipCue = CheckpointProof.EntryRoute.Cue

    static func flipCues(for witness: Witness, from initial: RunSimulation,
                         onGround: ((CGPoint, CGFloat) -> Void)? = nil,
                         stopped: () -> Bool) -> [FlipCue]? {
        var run = initial.withoutCheckpointCapture()
        var cues: [FlipCue] = []
        guard witness.finishTick > 0 else { return nil }
        var inputs = witness.flipTicks[...]
        for tick in 0..<witness.finishTick {
            guard run.status == .running, !stopped() else { return nil }
            if run.grounded && !run.isBlocked { onGround?(run.position, run.gravity) }
            if inputs.first == tick {
                guard run.grounded else { return nil }
                cues.append(FlipCue(x: run.position.x, gravity: run.gravity))
                run.flip()
                inputs.removeFirst()
            }
            run.step(RunSimulation.tick)
        }
        return !stopped() && inputs.isEmpty && run.status == .won ? cues : nil
    }

    static func replaySuffix(_ cues: [FlipCue], from initial: RunSimulation, tickLimit: Int,
                             lead: CGFloat, stopped: () -> Bool) -> Witness? {
        // 重生後的相機及加速和原路線不同，沿 X 重新對時；最後紀錄此趟實際輸入的 tick。
        var pending = cues.drop(while: { $0.x < initial.position.x })
        var run = initial.withoutCheckpointCapture()
        var flips: [Int] = []
        for tick in 0..<tickLimit {
            guard run.status == .running, !stopped() else { return nil }
            if let cue = pending.first {
                guard run.gravity == cue.gravity, run.position.x <= cue.x + 20 else { return nil }
                let tolerance = run.speed * CGFloat(RunSimulation.tick) / 2
                if run.grounded && run.position.x >= cue.x - (run.isBlocked ? tolerance : tolerance + lead) {
                    run.flip()
                    flips.append(tick)
                    pending.removeFirst()
                }
            }
            run.step(RunSimulation.tick)
            if run.status == .won, !stopped() {
                return Witness(flipTicks: flips, finishTick: tick + 1)
            }
        }
        return nil
    }

    // 置中版 Success-1 在 874 點視窗的輸入，仍依實際視窗和物理重播。
    static let bundledSampleWitnesses: [Witness] = [
        .init(flipTicks: [32, 160, 344, 496, 808, 1352, 1552, 1672, 1984, 2576, 2840, 2960, 3000, 3160, 3584, 3616, 3648, 3816, 4064],
              finishTick: 4255),
        .init(flipTicks: [32, 160, 344, 496, 808, 1352, 1552, 1672, 1984, 2576, 2840, 2960, 3000, 3160, 3584, 3616, 3648, 3904, 3984],
              finishTick: 4255)
    ]

    struct Report: Sendable {
        let verdict: Verdict
        let reason: String
        let diagnosticTarget: LevelDocument.DiagnosticTarget?
        let witnesses: [Witness]
        let transitions: Int
        // 剪枝前單層的精確狀態峰值；只用捷徑完成時為 0。
        let peakFrontier: Int

        fileprivate init(_ verdict: Verdict, _ reason: String, witnesses: [Witness] = [],
                         diagnosticTarget: LevelDocument.DiagnosticTarget? = nil,
                         transitions: Int = 0, peakFrontier: Int = 0) {
            self.verdict = verdict
            self.reason = reason
            self.diagnosticTarget = diagnosticTarget
            self.witnesses = witnesses
            self.transitions = transitions
            self.peakFrontier = peakFrontier
        }
    }

    struct Limits: Sendable {
        var maxTicks: Int? = nil
        var maxTransitions = 2_000_000
        var maxFrontier = 256
        var timeLimit: TimeInterval = 30

        static func forMap(_ level: LevelDocument, compact: Bool = false) -> Self {
            let lengthRatio = max(1, finishSearchDistance(level) / 12_000)
            return Self(maxTransitions: Int(2_000_000 * lengthRatio),
                        maxFrontier: compact ? 48 : 256,
                        timeLimit: min(compact ? 42 : 75, (compact ? 12 : 30) * lengthRatio))
        }
    }

    private static func finishSearchDistance(_ level: LevelDocument) -> CGFloat {
        let rightmostFinish = level.objects.lazy.filter { $0.kind == .finish }
            .map { $0.bounds.maxX }.filter(\.isFinite).max() ?? level.dimensions.width
        return min(level.dimensions.width, max(0, rightmostFinish + 2 * RunSimulation.radius))
    }

    static func analyzeForPlay(_ map: LevelDocument, viewportWidth: CGFloat, bundledMapID: UUID?,
                               parameters: GameParameters = .init(), deadline: TimeInterval? = nil,
                               startingWitnesses: [Witness] = []) -> Report {
        // 先用較小前緣搜尋，未確認時才用剩餘預算擴大搜尋。
        var compactLimits = Limits.forMap(map, compact: true)
        let started = ProcessInfo.processInfo.systemUptime
        let end = min(deadline ?? .infinity, started + max(24, compactLimits.timeLimit))
        let generated = generatedEntryWitnesses(in: map, viewportWidth: viewportWidth, parameters: parameters,
                                                stopped: { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end })
        let hints = startingWitnesses + (map.id == bundledMapID ? bundledSampleWitnesses : []) + generated
        compactLimits.timeLimit = min(compactLimits.timeLimit, end - ProcessInfo.processInfo.systemUptime)
        guard compactLimits.timeLimit > 0 else { return Report(.inconclusive, "分析逾時，無法確認通關路線。") }
        let compact = analyze(level: map, viewportWidth: viewportWidth, limits: compactLimits,
                              requiresStartRunway: true, startingWitnesses: hints, parameters: parameters)
        guard compact.verdict == .inconclusive, !Task.isCancelled else { return compact }
        var expandedLimits = compactLimits
        expandedLimits.maxFrontier = 256
        let remaining = end - ProcessInfo.processInfo.systemUptime
        expandedLimits.timeLimit = min(expandedLimits.timeLimit, remaining)
        guard expandedLimits.timeLimit > 0 else { return compact }
        return analyze(level: map, viewportWidth: viewportWidth, limits: expandedLimits, requiresStartRunway: true,
                       startingWitnesses: startingWitnesses + generated, parameters: parameters)
    }

    static func generatedEntryWitnesses(in map: LevelDocument, viewportWidth: CGFloat, parameters: GameParameters,
                                        stopped: () -> Bool) -> [Witness] {
        guard let routes = map.objects.lazy.compactMap({ $0.respawnAnchor?.proof?.entryRoutes }).first,
              !routes.isEmpty, !stopped(), viewportWidth.isFinite, viewportWidth > 0,
              let initial = try? RunSimulation(level: map, initialViewportWidth: viewportWidth,
                                               parameters: parameters, isCancelled: stopped) else { return [] }
        let tickLimit = Int(ceil(map.dimensions.width / (initial.minimumProgressSpeed * RunSimulation.tick))) + 2
        var hints: [Witness] = []
        for route in routes.prefix(2) where !stopped() {
            var replay = initial.withoutCheckpointCapture()
            if route.witness.finishTick <= tickLimit && replay.replayToFinish(route.witness, isCancelled: stopped) {
                hints.append(route.witness)
                continue
            }
            for lead: CGFloat in [0, 1, -1] where !stopped() {
                if let witness = replaySuffix(route.cues, from: initial, tickLimit: tickLimit, lead: lead, stopped: stopped) {
                    hints.append(witness)
                    break
                }
            }
        }
        return hints
    }

    static func verifiedStarts(in map: LevelDocument, runway: [StartConfiguration], viewportWidth: CGFloat,
                               report: Report, parameters: GameParameters = .init(),
                               deadline: TimeInterval? = nil) -> [StartConfiguration] {
        func stopped() -> Bool {
            Task.isCancelled || (deadline.map { ProcessInfo.processInfo.systemUptime >= $0 } ?? false)
        }
        guard report.verdict == .playable, !stopped(), let primary = runway.first,
              primary == (try? map.startConfiguration(x: LevelDocument.centeredStartX(viewportWidth: viewportWidth),
                                                     isCancelled: stopped)) else { return [] }
        // 地圖仍須從預設起點證明有兩條分路。額外起點各自證明至少能通關一次。
        var verified = [primary]
        var limits = Limits.forMap(map, compact: true)
        let end = min(deadline ?? .infinity, ProcessInfo.processInfo.systemUptime + limits.timeLimit)
        for (index, alternative) in runway.dropFirst().enumerated() {
            let remaining = end - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, !Task.isCancelled else { break }
            limits.timeLimit = remaining / Double(runway.count - index - 1)
            let alternateReport = analyze(level: map, viewportWidth: viewportWidth, limits: limits,
                                          startingWitnesses: report.witnesses, continuingFrom: alternative,
                                          parameters: parameters)
            if alternateReport.verdict == .playable { verified.append(alternative) }
        }
        return stopped() ? [] : verified
    }

    static func firstPlayableMap(in candidates: [LevelDocument], viewportRatio: CGFloat,
                                 bundledMapID: UUID?,
                                 accepts: (LevelDocument) -> Bool = { _ in true }) -> LevelDocument? {
        guard viewportRatio.isFinite, viewportRatio > 0 else { return nil }
        for map in candidates {
            guard !Task.isCancelled else { return nil }
            if accepts(map), analyzeForPlay(map, viewportWidth: viewportRatio * map.canvasHeight,
                              bundledMapID: bundledMapID).verdict == .playable {
                return map
            }
        }
        return nil
    }

    // 同步、可取消的核心；由呼叫端在背景 Task 執行。
    static func analyze(level: LevelDocument, viewportWidth: CGFloat, limits: Limits = .init(),
                        requiresStartRunway: Bool = false, startingWitnesses: [Witness] = [],
                        continuingFrom start: StartConfiguration? = nil, startX: CGFloat? = nil, isPractice: Bool = false,
                        parameters: GameParameters = .init(), isCancelled: () -> Bool = { Task<Never, Never>.isCancelled }) -> Report {
        analyze(level: level, viewportWidth: viewportWidth, limits: limits,
                requiresStartRunway: requiresStartRunway, startingWitnesses: startingWitnesses,
                continuingFrom: start, startX: startX, isPractice: isPractice, parameters: parameters,
                isCancelled: isCancelled, simulation: nil)
    }

    static func analyze(continuingFrom simulation: RunSimulation, limits: Limits,
                        startingWitnesses: [Witness] = [], isCancelled: () -> Bool) -> Report {
        analyze(level: simulation.level, viewportWidth: simulation.viewportWidth, limits: limits,
                requiresStartRunway: false, startingWitnesses: startingWitnesses, continuingFrom: nil,
                startX: nil, isPractice: false, parameters: .init(), isCancelled: isCancelled,
                simulation: simulation)
    }

    private static func analyze(level: LevelDocument, viewportWidth: CGFloat, limits: Limits,
                                requiresStartRunway: Bool, startingWitnesses: [Witness],
                                continuingFrom start: StartConfiguration?, startX: CGFloat?, isPractice: Bool,
                                parameters: GameParameters, isCancelled: () -> Bool, simulation: RunSimulation?) -> Report {
        guard viewportWidth.isFinite, viewportWidth > 0 else {
            return Report(.inconclusive, "視窗寬度必須為有限正數。")
        }
        let started = ProcessInfo.processInfo.systemUptime
        var transitions = 0
        var peakFrontier = 0
        var stoppedReport: Report?
        var winners = [(witness: Witness, route: Route)]()
        func report(_ verdict: Verdict, _ reason: String, witnesses: [Witness] = []) -> Report {
            Report(verdict, reason, witnesses: verdict == .inconclusive && witnesses.isEmpty ? Array(winners.prefix(1).map(\.witness)) : witnesses, transitions: transitions, peakFrontier: peakFrontier)
        }
        func interruption() -> Report? {
            if let stoppedReport { return stoppedReport }
            if isCancelled() {
                stoppedReport = report(.inconclusive, "分析已取消。")
            } else if ProcessInfo.processInfo.systemUptime - started >= limits.timeLimit {
                stoppedReport = report(.inconclusive, "分析已達時間上限，尚未證明是否有兩條路線。")
            }
            return stoppedReport
        }
        func takeStep() -> Bool {
            guard interruption() == nil else { return false }
            guard transitions < limits.maxTransitions else {
                stoppedReport = report(.inconclusive, "已達模擬步數預算，尚未證明是否有兩條路線。")
                return false
            }
            transitions += 1
            return true
        }

        if let stopped = interruption() { return stopped }
        guard limits.timeLimit.isFinite, limits.maxTransitions > 0, limits.maxFrontier > 0,
              (limits.maxTicks ?? 1) > 0 else {
            return Report(.inconclusive, "分析沒有可用的搜尋預算。")
        }

        var initial: RunSimulation
        if let simulation {
            initial = simulation
        } else {
            do {
                let explicitStart = try start ?? startX.map { x in
                    try level.validatedStartConfiguration(x: x, isCancelled: { interruption() != nil })
                }
                initial = try RunSimulation(level: level, isPractice: isPractice, start: explicitStart,
                                            initialViewportWidth: viewportWidth, parameters: parameters,
                                            isCancelled: { interruption() != nil })
            } catch {
                if let stopped = interruption() { return stopped }
                return Report(.unplayable, error.localizedDescription,
                              diagnosticTarget: (error as? LevelError)?.diagnosticTarget)
            }
            initial.setViewportWidth(viewportWidth)
        }
        initial = initial.withoutCheckpointCapture()

        if requiresStartRunway {
            var runway = initial
            while runway.position.x - initial.position.x < RunSimulation.startRunwayDistance && runway.status == .running {
                guard takeStep() else { return stoppedReport! }
                runway.step(RunSimulation.tick)
            }
            if runway.status == .dead || runway.position.x - initial.position.x < RunSimulation.startRunwayDistance {
                return Report(.unplayable, "起跑後不翻轉須能安全前進 200 點，目前未達起跑緩衝要求。",
                              diagnosticTarget: .start, transitions: transitions)
            }
        }

        guard let fatalGap = provesFatalEmptyGap(level: level, initial: initial,
                                                shouldStop: { interruption() != nil }) else {
            return stoppedReport ?? Report(.inconclusive, "未能完成空帶必要條件檢查。")
        }
        if let stopped = interruption() { return stopped }
        if fatalGap {
            return report(.unplayable, "存在超過保守滯空位移上界的全高空帶，沒有路線能抵達終點。")
        }

        let singleFloor = hasSingleFloor(level, shouldStop: { interruption() != nil })
        guard let slices = singleFloor ? [] : splitSlices(of: level, shouldStop: { interruption() != nil }) else {
            return stoppedReport ?? Report(.inconclusive, "未能完成地形切片分析。")
        }
        guard let supports = SupportMap(level: level, shouldStop: { interruption() != nil }) else {
            return stoppedReport ?? Report(.inconclusive, "未能完成支撐面分析。")
        }

        // 觸發終點時玩家右緣至多在最後終點右方一個身寬，且畫面左界每步至少推進世界基速。
        let minimumProgressSpeed = initial.minimumProgressSpeed
        let remainingDistance = max(0, finishSearchDistance(level) - (simulation?.visibleLeft ?? 0))
        let completeTicks = Int(ceil(remainingDistance / (minimumProgressSpeed * CGFloat(RunSimulation.tick)))) + 2
        let tickLimit = min(limits.maxTicks ?? completeTicks, completeTicks)
        let initialContact = supports.contact(initial, fromX: initial.position.x)
        var initialRoute = Route()
        initialRoute.record(initialContact)
        var sawWin = false

        func accept(_ witness: Witness, route: Route? = nil,
                    replayHasBudget: () -> Bool = { true }, localTimeExpired: () -> Bool = { false }) -> Report? {
            func shouldStop() -> Bool { interruption() != nil || localTimeExpired() }
            if let route, winners.contains(where: { $0.route == route }) { return nil }
            guard let replayed = replay(witness, initial: initial, slices: slices, supports: supports,
                                        takeStep: { replayHasBudget() && takeStep() }), !shouldStop() else { return nil }
            sawWin = true
            if start != nil || simulation != nil {
                return report(.playable, "已重播確認能從此起點抵達終點。", witnesses: [witness])
            }
            if singleFloor {
                return report(.unplayable, "只有一條實際地形路線：連續貼底地板，且已重播確認可通關。",
                              witnesses: [witness])
            }
            // 分路距離不具傳遞性，必須與所有不同地形見證比較。
            for earlier in winners {
                if distinct(earlier.route, replayed, supports: supports, shouldStop: shouldStop) {
                    guard !shouldStop() else { return nil }
                    return report(.playable, "已重播驗證兩條通關路線經過不同的地形支撐或通道。",
                                  witnesses: [earlier.witness, witness])
                }
            }
            guard !shouldStop() else { return nil }
            if !winners.contains(where: { $0.route == replayed }) {
                guard winners.count < 64 else {
                    return report(.inconclusive, "已達通關地形見證上限，尚未確認兩條分路。")
                }
                winners.append((witness, replayed))
            }
            return nil
        }

        // 隨附的路線只是搜尋提示，仍須依當前視窗在正式物理重播並確認分路。
        for witness in startingWitnesses where witness.finishTick > 0 && witness.finishTick <= tickLimit {
            if let result = accept(witness) { return result }
            if let stopped = interruption() { return stopped }
        }

        // 策略詞彙只決定合法翻轉時機；失敗後仍以完整的物理分支為起點。
        let quickSteps = min(tickLimit, limits.maxTransitions / (QuickStrategy.allCases.count * 2))
        for strategy in QuickStrategy.allCases where quickSteps > 0 {
            var simulation = initial
            var route = initialRoute
            var flips = [Int]()
            var contact = initialContact
            for tick in 0..<quickSteps {
                guard takeStep() else { return stoppedReport! }
                if simulation.grounded && strategy.shouldFlip(simulation, contact: contact, supports: supports,
                                                               hasFlipped: !flips.isEmpty, startX: initial.position.x) {
                    simulation.flip()
                    flips.append(tick)
                }
                let start = simulation.position
                simulation.step(RunSimulation.tick)
                guard simulation.status != .dead else { break }
                contact = supports.contact(simulation, fromX: start.x)
                route.record(contact)
                recordChannels(from: start, to: simulation.position, slices: slices) { route.record($0) }
                if simulation.status == .won {
                    if let result = accept(Witness(flipTicks: flips, finishTick: tick + 1), route: route) { return result }
                    if let stopped = interruption() { return stopped }
                    break
                }
            }
        }

        // 零路證明只需目前與下一層。若沒證完，把時間留給可重播的路線搜尋。
        if !sawWin && limits.maxTransitions >= 10_000 && limits.maxFrontier >= 256 {
            let proofDeadline = started + limits.timeLimit * 0.4
            let proofStepLimit = transitions + (limits.maxTransitions - transitions) / 2
            var proofPeak = 0
            let impossible = provesNoFinish(initial, ticks: tickLimit, completeTicks: completeTicks,
                                             peak: &proofPeak) {
                ProcessInfo.processInfo.systemUptime < proofDeadline &&
                    transitions < proofStepLimit && takeStep()
            }
            if let stopped = interruption() { return stopped }
            if impossible {
                peakFrontier = proofPeak
                return report(.unplayable, "已完整枚舉可達狀態，沒有路線能抵達終點。")
            }
        }

        // 長地圖先找可重播的見證，只保留目前搜尋層和翻轉歷史。
        if level.mapSize != .xs && limits.maxFrontier >= 40 &&
            limits.maxTransitions - transitions >= tickLimit * 80 {
            let searchDeadline = started + limits.timeLimit * 0.85
            let searchStepLimit = transitions + (limits.maxTransitions - transitions) / 2
            func searchTimeExpired() -> Bool { ProcessInfo.processInfo.systemUptime >= searchDeadline }
            func searchHasBudget() -> Bool { transitions < searchStepLimit && !searchTimeExpired() }
            if let result = findLongMapWitnesses(initial, tickLimit: tickLimit,
                                                 canStep: { searchHasBudget() && takeStep() },
                                                 accept: { accept($0, replayHasBudget: searchHasBudget,
                                                                  localTimeExpired: searchTimeExpired) }) {
                return result
            }
            if let stopped = interruption() { return stopped }
        }

        var graph = SearchGraph(transitionLimit: limits.maxTransitions)
        var frontier = [SearchState(simulation: initial, node: 0)]
        peakFrontier = 1
        var pruned = false
        var inspectedWins = 0
        var nextInspection = 0

        func inspectWins(force: Bool = false) -> Report? {
            guard !winners.isEmpty, inspectedWins != graph.winCount,
                  force || graph.edges.count >= nextInspection else { return nil }
            inspectedWins = graph.winCount
            nextInspection = graph.edges.count + max(64, graph.edges.count / 2)
            func shouldStop() -> Bool { interruption() != nil }
            var reference = 0
            var inspected = Set<RouteTarget>()
            while reference < winners.count && !shouldStop() {
                let targets = graph.targets(relativeTo: winners[reference].route, initialContact: initialContact,
                                            supports: supports, shouldStop: shouldStop)
                reference += 1
                for target in targets where inspected.insert(target).inserted {
                    if shouldStop() { break }
                    if let witness = graph.witness(for: target, initialContact: initialContact, supports: supports,
                                                   shouldStop: shouldStop),
                       let result = accept(witness) { return result }
                }
            }
            return nil
        }

        for tick in 0..<tickLimit {
            var next = [SearchState]()
            var slots = [PhysicsKey: Int]()
            for parent in frontier {
                for action in 0..<(parent.simulation.grounded ? 2 : 1) {
                    guard takeStep() else { return stoppedReport! }
                    var child = parent.simulation
                    if action == 1 { child.flip() }
                    child.step(RunSimulation.tick)
                    guard child.status != .dead else { continue }
                    let start = parent.simulation.position
                    let contact = supports.contact(child, fromX: start.x)
                    var channels = [ChannelContact]()
                    recordChannels(from: start, to: child.position, slices: slices) { channels.append($0) }
                    guard graph.canAppend(channels: channels.count) else {
                        if let result = inspectWins(force: true) { return result }
                        if let stopped = interruption() { return stopped }
                        return report(.inconclusive, "已達搜尋圖記憶體上限，尚未證明是否有兩條路線。")
                    }
                    let key = PhysicsKey(child.forwardState)
                    let won = child.status == .won
                    let existing = slots[key]
                    let destination = won ? SearchGraph.win : existing.map { next[$0].node } ?? graph.nodes.count
                    let edge = graph.append(source: parent.node, destination: destination, flipped: action == 1,
                                            support: contact, channels: channels)
                    if won {
                        sawWin = true
                        if winners.isEmpty, let result = accept(graph.representative(endingWith: edge)) { return result }
                        if let stopped = interruption() { return stopped }
                    } else if let existing {
                        graph.prefer(edge: edge, for: next[existing].node)
                    } else {
                        graph.addNode(tick: tick + 1, predecessor: edge)
                        slots[key] = next.count
                        next.append(SearchState(simulation: child, node: destination,
                                                support: contact, channel: channels.last))
                    }
                }
            }
            peakFrontier = max(peakFrontier, next.count)
            if let result = inspectWins() { return result }
            if let stopped = interruption() { return stopped }
            if next.count > limits.maxFrontier {
                pruned = true
                next = diverseFrontier(next, nodes: graph.nodes, limit: limits.maxFrontier)
            }
            frontier = next
            if frontier.isEmpty { break }
        }

        if let result = inspectWins(force: true) { return result }
        if let stopped = interruption() { return stopped }
        // 分類只提供分路的充分證據；即使探索完整，也不能用它證明唯一性。
        if !sawWin && !pruned && (frontier.isEmpty || tickLimit == completeTicks) {
            return report(.unplayable, "已完整枚舉可達狀態，沒有路線能抵達終點。")
        }
        if pruned {
            return report(.inconclusive, "搜尋已剪枝，尚未證明有兩條不同地形路線可通關。")
        }
        return report(.inconclusive, "尚未證明有兩條不同地形路線可通關，也無法排除其他路線。")
    }
    private struct WitnessCandidate {
        var run: RunSimulation
        var flips: [Int] = []

        var rank: CGFloat { run.position.x + (run.position.x - run.worldProgress) * 0.2 }
    }

    // 量化只用來保留不同飛行狀態，不會改動模擬值或用於判定死路。
    private struct WitnessBucket: Hashable {
        let x, y, verticalSpeed, cameraMargin, bonus, gravity: Int
        let grounded, blocked: Bool

        init(_ state: RunSimulation.ForwardState) {
            x = Int(state.position.x / 12)
            y = Int(state.position.y / 12)
            verticalSpeed = Int(state.verticalSpeed / 60)
            cameraMargin = Int((state.position.x - state.worldProgress) / 48)
            bonus = Int(state.bonusSpeed / 30)
            gravity = Int(state.gravity)
            grounded = state.grounded
            blocked = state.isBlocked
        }
    }

    private static func findLongMapWitnesses(_ initial: RunSimulation, tickLimit: Int,
                                            canStep: () -> Bool,
                                            accept: (Witness) -> Report?) -> Report? {
        let frontierLimit = 40
        let flipInterval = 8
        let finishLimit = 25
        var frontier = [WitnessCandidate(run: initial)]
        var finishCount = 0
        for tick in 0..<tickLimit {
            var next = [WitnessCandidate]()
            for parent in frontier {
                // 固定時間間隔取樣；側撞時仍允許每步翻轉。
                let canFlip = parent.run.grounded && (parent.run.isBlocked || tick.isMultiple(of: flipInterval))
                for action in 0..<(canFlip ? 2 : 1) {
                    guard canStep() else { return nil }
                    var child = parent
                    if action == 1 {
                        child.run.flip()
                        child.flips.append(tick)
                    }
                    child.run.step(RunSimulation.tick)
                    switch child.run.status {
                    case .dead: break
                    case .running: next.append(child)
                    case .won:
                        finishCount += 1
                        if let result = accept(Witness(flipTicks: child.flips, finishTick: tick + 1)) { return result }
                        if finishCount == finishLimit { return nil }
                    }
                }
            }
            if next.isEmpty { break }
            var buckets = Set<WitnessBucket>()
            frontier = []
            for candidate in next.sorted(by: {
                $0.rank == $1.rank ? $0.flips.count < $1.flips.count : $0.rank > $1.rank
            }) where buckets.insert(WitnessBucket(candidate.run.forwardState)).inserted {
                frontier.append(candidate)
                if frontier.count == frontierLimit { break }
            }
        }
        return nil
    }

    private static func provesNoFinish(_ initial: RunSimulation, ticks: Int, completeTicks: Int,
                                       peak: inout Int, takeStep: () -> Bool) -> Bool {
        var layer = [initial]
        for _ in 0..<ticks {
            var next = [RunSimulation]()
            var keys = Set<PhysicsKey>()
            for state in layer {
                for action in 0..<(state.grounded ? 2 : 1) {
                    guard takeStep() else { return false }
                    var child = state
                    if action == 1 { child.flip() }
                    child.step(RunSimulation.tick)
                    if child.status == .won { return false }
                    if child.status == .running && keys.insert(PhysicsKey(child.forwardState)).inserted {
                        next.append(child)
                        // shortcut: 只在能完整保存此層時證明無路；日後量測實機再調整。
                        if next.count > 4096 { return false }
                    }
                }
            }
            peak = max(peak, next.count)
            if next.isEmpty { return true }
            layer = next
        }
        return ticks == completeTicks
    }

    // 呼叫前須通過正式驗證與初始化；false 僅表示本定理無法證明必死。
    // 不按高度或寬度篩選 solid，精確掃描其 X 投影聯集的補集。
    static func provesFatalEmptyGap(level: LevelDocument, initial: RunSimulation,
                                    shouldStop: () -> Bool) -> Bool? {
        if shouldStop() { return nil }
        let radius = RunSimulation.radius
        let height = level.dimensions.height
        let gravity = RunSimulation.gravityAcceleration
        let dt = CGFloat(RunSimulation.tick)
        let startRight = initial.position.x + radius
        guard radius.isFinite, radius > 0, height.isFinite, height > 2 * radius,
               gravity.isFinite, gravity > 0, dt.isFinite, dt > 0,
               startRight.isFinite else { return false }
        let airTicks = ceil(sqrt(2 * (height - 2 * radius) / gravity) / dt)
        guard airTicks.isFinite else { return false }

        func isFatalGap(from left: CGFloat, to right: CGFloat) -> Bool {
            guard right > left else { return false }
            // 未過缺口前，攝影機超過角色右緣即淘汰；用缺口末端估算途中可能達到的基速。
            let speed = initial.maximumMovementSpeed(through: right + 2 * radius)
            let safeWidth = 2 * radius + (airTicks + 3) * speed * dt
            return safeWidth.isFinite && right - left > safeWidth
        }

        var finishLeft: CGFloat?
        var solids = [(left: CGFloat, right: CGFloat)]()
        for object in level.objects {
            if shouldStop() { return nil }
            guard object.kind.isSolid || object.kind == .finish else { continue }
            let bounds = object.bounds
            guard bounds.minX.isFinite, bounds.maxX.isFinite else { return false }
            if object.kind == .finish {
                finishLeft = min(finishLeft ?? bounds.minX, bounds.minX)
            } else {
                solids.append((bounds.minX, bounds.maxX))
            }
        }
        guard let finishLeft, finishLeft > startRight else { return false }
        do {
            try solids.sort {
                if shouldStop() { throw CancellationError() }
                return $0.left == $1.left ? $0.right < $1.right : $0.left < $1.left
            }
        } catch {
            return nil
        }

        // right 是已覆蓋聯集的右緣；相接或重疊區間以 max 精確合併。
        // 搜尋只限完整初始 body 右側、所有 finish 左側，亦包含尾端空隙。
        var right = startRight
        for solid in solids {
            if shouldStop() { return nil }
            let gapEnd = min(solid.left, finishLeft)
            if isFatalGap(from: right, to: gapEnd) { return true }
            if solid.left >= finishLeft { break }
            right = max(right, solid.right)
            if right >= finishLeft { break }
        }
        if shouldStop() { return nil }
        return isFatalGap(from: right, to: finishLeft)
    }
}

private extension PlayabilityAnalyzer {
    struct Slice {
        let left: CGFloat
        let right: CGFloat
        let channels: [ClosedRange<CGFloat>]
    }

    struct ChannelContact: Hashable {
        let slice: Int
        let channel: Int
    }

    struct Route: Equatable {
        var channels = [Int: Set<Int>]()
        var groups = Set<Int>()
        var complete = true

        mutating func record(_ support: SupportContact) {
            switch support {
            case .none: break
            case .ambiguous: complete = false
            case .surface(let id): groups.insert(id)
            }
        }

        mutating func record(_ channel: ChannelContact) {
            channels[channel.slice, default: []].insert(channel.channel)
        }
    }

    struct SearchState {
        let simulation: RunSimulation
        let node: Int
        var support: SupportContact = .none
        var channel: ChannelContact? = nil
    }

    struct PhysicsKey: Hashable {
        let x: CGFloat
        let y: CGFloat
        let worldProgress: CGFloat
        let gravity: CGFloat
        let verticalSpeed: CGFloat
        let bonusSpeed: CGFloat
        let grounded: Bool
        let blocked: Bool
        let boosted: Bool

        init(_ state: RunSimulation.ForwardState) {
            x = state.position.x
            y = state.position.y
            worldProgress = state.worldProgress
            gravity = state.gravity
            verticalSpeed = state.verticalSpeed
            bonusSpeed = state.bonusSpeed
            grounded = state.grounded
            blocked = state.isBlocked
            boosted = state.onSpeedSurface
        }
    }

    enum QuickStrategy: CaseIterable {
        case noFlip, firstSupport, blocked, supportEdge, outerEdge, switchAfterRunway

        func shouldFlip(_ simulation: RunSimulation, contact: SupportContact, supports: SupportMap,
                        hasFlipped: Bool, startX: CGFloat) -> Bool {
            switch self {
            case .noFlip: return false
            case .firstSupport: return !hasFlipped
            case .blocked: return simulation.isBlocked
            case .supportEdge, .outerEdge, .switchAfterRunway:
                // 離開多人起跑平台後先換線，再沿各支撐面的末端翻轉。
                if self == .switchAfterRunway && !hasFlipped {
                    return simulation.position.x >= startX + RunSimulation.startRunwayDistance
                }
                // 讓中央跳板自然離面，驗證可否沿另一側跑道繼續前進。
                if self == .outerEdge {
                    let fraction = simulation.position.y / simulation.level.canvasHeight
                    if (0.25...0.75).contains(fraction) { return false }
                }
                guard case .surface(let id) = contact else { return false }
                return supports.rightEdge(id) - simulation.position.x <= simulation.speed * RunSimulation.tick
            }
        }
    }

    struct BeamGroup: Hashable {
        let gravity: CGFloat
        let support: SupportContact
        let channel: ChannelContact?
        let motion: FloatingPointSign?
    }

    static func diverseFrontier(_ states: [SearchState], nodes: [SearchGraph.Node], limit: Int) -> [SearchState] {
        let ranked = states.sorted {
            let lhs = $0.simulation.position.x
            let rhs = $1.simulation.position.x
            if lhs != rhs { return lhs > rhs }
            let lhsFlips = nodes[$0.node].flips
            let rhsFlips = nodes[$1.node].flips
            return lhsFlips == rhsFlips ? $0.node < $1.node : lhsFlips < rhsFlips
        }
        var groups = Set<BeamGroup>()
        var selected = [SearchState]()
        var other = [SearchState]()
        for state in ranked {
            let physics = state.simulation.forwardState
            let motion = physics.verticalSpeed == 0 ? nil : physics.verticalSpeed.sign
            let group = BeamGroup(gravity: physics.gravity, support: state.support, channel: state.channel,
                                  motion: motion)
            if groups.insert(group).inserted {
                selected.append(state)
                if selected.count == limit { return selected }
            } else {
                other.append(state)
            }
        }
        selected.append(contentsOf: other.prefix(limit - selected.count))
        return selected
    }

    static func hasSingleFloor(_ level: LevelDocument, shouldStop: () -> Bool) -> Bool {
        let solids = level.objects.filter { $0.kind.isSolid }.map(\.bounds).sorted { $0.minX < $1.minX }
        guard let first = solids.first else { return false }
        var right = first.minX
        for solid in solids {
            if shouldStop() { return false }
            guard solid.maxY == level.dimensions.height, solid.minY == first.minY, solid.minX <= right else {
                return false
            }
            right = max(right, solid.maxX)
        }
        return true
    }

    enum RouteTarget: Hashable {
        case channel(ChannelContact, excluding: ChannelContact?)
        case newSupport(Int)
        case avoidSupport(Int)
    }

    // 物理僅留目前及下一層；整數節點與稀疏事件保留每條未剪掉的前驅邊。
    struct SearchGraph {
        static let win = -1
        static let noEdge = -1
        private static let edgeLimit = 400_000
        private static let channelEventLimit = 600_000
        private static let targetLimit = 16  // 每種分路目標的嘗試上限，只影響找見證。

        struct Node {
            let tick: Int
            var predecessor: Int
            var flips: Int
        }

        struct Edge {
            let source: Int
            let destination: Int
            let flipped: Bool
            let support: SupportContact
            let channels: [ChannelContact]
        }

        private(set) var nodes = [Node(tick: 0, predecessor: noEdge, flips: 0)]
        private(set) var edges = [Edge]()
        private(set) var winCount = 0
        private var channelCount = 0
        let maxEdges: Int

        init(transitionLimit: Int) {
            maxEdges = min(transitionLimit, Self.edgeLimit)
        }

        func canAppend(channels: Int) -> Bool {
            edges.count < maxEdges && channels <= Self.channelEventLimit - channelCount
        }

        mutating func append(source: Int, destination: Int, flipped: Bool, support: SupportContact,
                             channels: [ChannelContact]) -> Int {
            if destination == Self.win { winCount += 1 }
            channelCount += channels.count
            edges.append(Edge(source: source, destination: destination, flipped: flipped,
                              support: support, channels: channels))
            return edges.count - 1
        }

        mutating func addNode(tick: Int, predecessor: Int) {
            nodes.append(Node(tick: tick, predecessor: predecessor, flips: flips(through: edges[predecessor])))
        }

        mutating func prefer(edge: Int, for node: Int) {
            let flips = flips(through: edges[edge])
            if flips < nodes[node].flips {
                nodes[node].predecessor = edge
                nodes[node].flips = flips
            }
        }

        private func flips(through edge: Edge) -> Int {
            nodes[edge.source].flips + (edge.flipped ? 1 : 0)
        }

        func representative(endingWith end: Int) -> Witness {
            var flips = [Int]()
            var current = end
            while current != Self.noEdge {
                let edge = edges[current]
                let parent = nodes[edge.source]
                if edge.flipped { flips.append(parent.tick) }
                current = parent.predecessor
            }
            return Witness(flipTicks: flips.reversed(), finishTick: nodes[edges[end].source].tick + 1)
        }

        func targets(relativeTo first: Route, initialContact: SupportContact, supports: SupportMap,
                     shouldStop: () -> Bool) -> [RouteTarget] {
            // 反向掃描：僅從有勝利後綴的邊挑分路目標。兩條合流前的邊都仍可參與。
            var reachesWin = Array(repeating: false, count: nodes.count)
            var newChannels = [RouteTarget]()
            var differentSupports = [RouteTarget]()
            var seen = Set<RouteTarget>()
            for edge in edges.reversed() {
                if shouldStop() { return [] }
                guard edge.destination == Self.win || reachesWin[edge.destination] else { continue }
                reachesWin[edge.source] = true
                for channel in edge.channels where newChannels.count < Self.targetLimit {
                    guard let known = first.channels[channel.slice] else { continue }
                    if !known.contains(channel.channel), seen.insert(.channel(channel, excluding: nil)).inserted {
                        newChannels.append(.channel(channel, excluding: nil))
                    } else if known.contains(channel.channel), known.count > 1 {
                        for other in known.sorted() where other != channel.channel && newChannels.count < Self.targetLimit {
                            let excluded = ChannelContact(slice: channel.slice, channel: other)
                            let target = RouteTarget.channel(channel, excluding: excluded)
                            if seen.insert(target).inserted { newChannels.append(target) }
                        }
                    }
                }
                if first.complete, differentSupports.count < Self.targetLimit, case .surface(let id) = edge.support,
                   !first.groups.contains(id), seen.insert(.newSupport(id)).inserted {
                    differentSupports.append(.newSupport(id))
                }
            }
            var avoided = [RouteTarget]()
            if first.complete, case .surface(let start) = initialContact {
                for id in first.groups.sorted() where id != start {
                    avoided.append(.avoidSupport(id))
                    if avoided.count == Self.targetLimit { break }
                }
            }
            return newChannels + differentSupports + avoided
        }

        func witness(for target: RouteTarget, initialContact: SupportContact, supports: SupportMap,
                     shouldStop: () -> Bool) -> Witness? {
            let excludedChannel: ChannelContact?
            let excludedSupports: Set<Int>
            let requireMatch: Bool
            let requireComplete: Bool
            switch target {
            case .channel(_, let excluded):
                excludedChannel = excluded
                excludedSupports = []
                requireMatch = true
                requireComplete = false
            case .newSupport:
                excludedChannel = nil
                excludedSupports = []
                requireMatch = true
                requireComplete = true
            case .avoidSupport(let id):
                excludedChannel = nil
                excludedSupports = [id]
                requireMatch = false
                requireComplete = true
            }
            func allows(_ contact: SupportContact) -> Bool {
                switch contact {
                case .none: return true
                case .ambiguous: return !requireComplete
                case .surface(let id): return !excludedSupports.contains(id)
                }
            }
            func matches(_ edge: Edge) -> Bool {
                switch target {
                case .channel(let channel, _): return edge.channels.contains(channel)
                case .newSupport(let id): return edge.support == .surface(id)
                case .avoidSupport: return false
                }
            }
            guard allows(initialContact) else { return nil }
            // allowed 不要求新事件；matched 保證後綴有指定事件。兩者均遵守排除條件。
            var allowed = Array(repeating: Self.noEdge, count: nodes.count)
            var matched = allowed
            for index in edges.indices.reversed() {
                if shouldStop() { return nil }
                let edge = edges[index]
                guard allows(edge.support),
                      excludedChannel.map({ !edge.channels.contains($0) }) ?? true else { continue }
                let wins = edge.destination == Self.win
                guard wins || allowed[edge.destination] != Self.noEdge else { continue }
                allowed[edge.source] = index
                if requireMatch && (matches(edge) || (!wins && matched[edge.destination] != Self.noEdge)) {
                    matched[edge.source] = index
                }
            }
            var node = 0
            var needsEvent = requireMatch
            var flips = [Int]()
            while !shouldStop() {
                let index = needsEvent ? matched[node] : allowed[node]
                guard index != Self.noEdge else { return nil }
                let edge = edges[index]
                let tick = nodes[node].tick
                if edge.flipped { flips.append(tick) }
                if edge.destination == Self.win { return Witness(flipTicks: flips, finishTick: tick + 1) }
                if needsEvent && matches(edge) { needsEvent = false }
                node = edge.destination
            }
            return nil
        }
    }

    static func splitSlices(of level: LevelDocument, shouldStop: () -> Bool) -> [Slice]? {
        let radius = RunSimulation.radius
        let right = level.dimensions.width - radius
        let bottom = level.dimensions.height - radius
        // 玩家碰撞盒沿兩軸各膨脹 radius；上下邊界則內縮 radius。
        let solids = level.objects.filter { $0.kind.isSolid }
            .map { $0.bounds.insetBy(dx: -radius, dy: -radius) }
            .sorted { $0.minY < $1.minY }
        let edges = Set([radius, right] + solids.flatMap { [$0.minX, $0.maxX] }
            .filter { radius < $0 && $0 < right }).sorted()
        var slices = [Slice]()
        for (left, right) in zip(edges, edges.dropFirst()) {
            if shouldStop() { return nil }
            let x = left + (right - left) / 2
            guard left < x, x < right else { return nil }
            var channels = [ClosedRange<CGFloat>]()
            var freeStart = radius
            for solid in solids where solid.minX < x && x < solid.maxX {
                guard solid.maxY > freeStart else { continue }
                if solid.minY > bottom { break }
                if solid.minY >= freeStart { channels.append(freeStart...solid.minY) }
                freeStart = solid.maxY
                if freeStart > bottom { break }
            }
            if freeStart <= bottom { channels.append(freeStart...bottom) }
            if channels.count >= 2 {
                slices.append(Slice(left: left, right: right, channels: channels))
            }
        }
        return slices
    }

    static func recordChannels(from start: CGPoint, to end: CGPoint, slices: [Slice],
                               record: (ChannelContact) -> Void) {
        guard start.x <= end.x else { return }
        var low = 0
        var high = slices.count
        while low < high {
            let mid = (low + high) / 2
            if slices[mid].right <= start.x { low = mid + 1 } else { high = mid }
        }
        while low < slices.count && slices[low].left < end.x {
            let slice = slices[low]
            // 在整個切片區間記錄，終點位於中點之前也不會漏掉分岔。
            let y: CGFloat?
            if slice.left < end.x && end.x < slice.right { y = end.y }
            else if slice.left < start.x && start.x < slice.right { y = start.y }
            else { y = nil }
            if let channel = slice.channels.firstIndex(where: {
                if let y { return $0.contains(y) }
                return $0.contains(start.y) && $0.contains(end.y)
            }) {
                record(ChannelContact(slice: low, channel: channel))
            }
            low += 1
        }
    }

    static func replay(_ witness: Witness, initial: RunSimulation, slices: [Slice], supports: SupportMap,
                       takeStep: () -> Bool) -> Route? {
        var simulation = initial
        var inputs = witness.flipTicks[...]
        var route = Route()
        route.record(supports.contact(initial, fromX: initial.position.x))
        for tick in 0..<witness.finishTick {
            guard simulation.status == .running, takeStep() else { return nil }
            if inputs.first == tick {
                guard simulation.grounded else { return nil }
                simulation.flip()
                inputs.removeFirst()
            }
            let start = simulation.position
            simulation.step(RunSimulation.tick)
            route.record(supports.contact(simulation, fromX: start.x))
            recordChannels(from: start, to: simulation.position, slices: slices) { route.record($0) }
        }
        guard inputs.isEmpty, simulation.status == .won else { return nil }
        return route
    }

    static func distinct(_ first: Route, _ second: Route, supports: SupportMap, shouldStop: () -> Bool) -> Bool {
        if first.channels.contains(where: { slice, channels in
            second.channels[slice].map { $0 != channels } ?? false
        }) { return true }
        return first.complete && second.complete && supports.separates(first.groups, second.groups, shouldStop: shouldStop)
    }
}

extension PlayabilityAnalyzer {
    enum SupportContact: Hashable {
        case none, ambiguous, surface(Int)
    }

    struct SupportMap {
        private struct Height: Hashable {
            let centerY: CGFloat
            let downward: Bool
        }

        private struct Surface {
            let height: Height
            let playerX: ClosedRange<CGFloat>
        }

        private var surfaces = [Surface]()
        private var surfacesByHeight = [Height: [Int]]()

        init?(level: LevelDocument, shouldStop: () -> Bool) {
            let solids = level.objects.filter { $0.kind.isSolid }.map(\.bounds)
            let radius = RunSimulation.radius
            for downward in [true, false] {
                var faces: [(y: CGFloat, left: CGFloat, right: CGFloat)] = solids.map {
                    (downward ? $0.minY : $0.maxY, $0.minX, $0.maxX)
                }
                faces.sort { $0.y == $1.y ? $0.left < $1.left : $0.y < $1.y }
                var merged = [(y: CGFloat, left: CGFloat, right: CGFloat)]()
                for face in faces {
                    if shouldStop() { return nil }
                    // 同高短縫小於角色直徑時，跨縫全程至少仍有一側支撐。
                    // 歸為同一跑面，避免同一條地形路線因短縫被誤判成模糊接觸。
                    if let last = merged.last, last.y == face.y && face.left - last.right < 2 * radius {
                        merged[merged.count - 1].right = max(last.right, face.right)
                    } else {
                        merged.append(face)
                    }
                }
                for face in merged {
                    let height = Height(centerY: face.y + (downward ? -radius : radius), downward: downward)
                    let playerX = (face.left - radius)...(face.right + radius)
                    surfacesByHeight[height, default: []].append(surfaces.count)
                    surfaces.append(Surface(height: height, playerX: playerX))
                }
            }
        }

        func rightEdge(_ id: Int) -> CGFloat {
            surfaces[id].playerX.upperBound
        }

        func contact(_ simulation: RunSimulation, fromX: CGFloat) -> SupportContact {
            guard simulation.grounded else { return .none }
            let end = simulation.position
            let height = Height(centerY: end.y, downward: simulation.gravity > 0)
            // 碰撞可能發生在 tick 中途；掃過兩個不相連的同高面時，不猜是哪一面。
            let sweptX = min(fromX, end.x)...max(fromX, end.x)
            var contact: Int?
            for id in surfacesByHeight[height] ?? [] where surfaces[id].playerX.overlaps(sweptX) {
                guard contact == nil else { return .ambiguous }
                contact = id
            }
            return contact.map(SupportContact.surface) ?? .ambiguous
        }

        func areClose(_ id: Int, _ other: Int) -> Bool {
            // 夾縫兩面雖不同，玩家中心仍可能幾乎重合。
            let diameter = RunSimulation.radius * 2
            let lhs = surfaces[id]
            let rhs = surfaces[other]
            let dx = max(0, lhs.playerX.lowerBound - rhs.playerX.upperBound,
                         rhs.playerX.lowerBound - lhs.playerX.upperBound)
            let dy = lhs.height.centerY - rhs.height.centerY
            return dx * dx + dy * dy < diameter * diameter
        }

        func nearbySurfaces(to id: Int, shouldStop: () -> Bool) -> Set<Int>? {
            var result = Set<Int>()
            for other in surfaces.indices {
                if shouldStop() { return nil }
                if areClose(id, other) { result.insert(other) }
            }
            return result
        }

        func isSeparated(_ id: Int, from other: Set<Int>, shouldStop: () -> Bool) -> Bool {
            guard !other.isEmpty else { return false }
            for reference in other {
                if shouldStop() || areClose(id, reference) { return false }
            }
            return true
        }

        func separates(_ lhs: Set<Int>, _ rhs: Set<Int>, shouldStop: () -> Bool) -> Bool {
            lhs.contains { !rhs.contains($0) && isSeparated($0, from: rhs, shouldStop: shouldStop) } ||
                rhs.contains { !lhs.contains($0) && isSeparated($0, from: lhs, shouldStop: shouldStop) }
        }
    }
}
