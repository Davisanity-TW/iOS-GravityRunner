import Foundation
import CoreGraphics

@main struct PlayabilityChecks {
    private static let fixtureStartX = LevelDocument.centeredStartX(viewportWidth: 850)
    private static let fixtureOffset = fixtureStartX - RunSimulation.radius

    private static func precondition(_ condition: Bool, _ message: String = "條件未成立", line: Int = #line) {
        guard condition else {
            print("PlayabilityChecks 第 \(line) 行：\(message)")
            exit(1)
        }
    }

    static func main() throws {
        try checkCheckpointContinuation()
        let fork = map(divider: true)
        _ = try run(fork, flips: [])
        _ = try run(fork, flips: [0])
        let report = PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850)
        precondition(report.verdict == .playable, report.reason)
        try checkFork(report, level: fork)
        let replayBudget = report.witnesses.reduce(0) { $0 + $1.finishTick }
        let replay = PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850,
                                                 limits: .init(maxTransitions: replayBudget),
                                                 startingWitnesses: report.witnesses)
        precondition(replay.verdict == .playable && replay.transitions == replayBudget,
                     "已知兩路只需在當前物理參數重播")
        let duplicate = PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850,
                                                    limits: .init(maxTransitions: replayBudget),
                                                    startingWitnesses: Array(repeating: report.witnesses[0], count: 2))
        precondition(duplicate.verdict != .playable, "同一份已知路線不能算兩條")

        let sampleURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let sampleLevel = try JSONDecoder().decode(LevelDocument.self, from: Data(contentsOf: sampleURL))
        let sampleWitnesses = PlayabilityAnalyzer.bundledSampleWitnesses
        let sampleReplayBudget = sampleWitnesses.reduce(0) { $0 + $1.finishTick }
        let sampleReplay = PlayabilityAnalyzer.analyze(
            level: sampleLevel, viewportWidth: 874,
            limits: .init(maxTransitions: sampleReplayBudget, maxFrontier: 48),
            startingWitnesses: sampleWitnesses
        )
        precondition(sampleReplay.verdict == .playable && sampleReplay.transitions == sampleReplayBudget,
                     "Practice 隨附的 Success-1 必須在 874 點重播通過兩條不同地形路線")
        let sampleRules = PlayabilityAnalyzer.analyze(level: sampleLevel, viewportWidth: 874,
                                                     requiresStartRunway: true, startingWitnesses: sampleWitnesses)
        precondition(sampleRules.verdict == .playable, sampleRules.reason)
        let ratio = 874 / sampleLevel.canvasHeight
        var missingFinish = sampleLevel
        missingFinish.objects.removeAll { $0.kind == .finish }
        precondition(PlayabilityAnalyzer.firstPlayableMap(in: [missingFinish, sampleLevel], viewportRatio: ratio,
                                                          bundledMapID: sampleLevel.id)?.id == sampleLevel.id,
                     "正式遊戲跳過不可玩的地圖，採用後續已驗證地圖")
        let savedFork = map(divider: true, startX: LevelDocument.centeredStartX(viewportWidth: ratio * fork.canvasHeight))
        precondition(PlayabilityAnalyzer.firstPlayableMap(in: [savedFork, sampleLevel], viewportRatio: ratio,
                                                           bundledMapID: sampleLevel.id)?.id == savedFork.id,
                     "已存地圖先抽中且通過分析時，不應被內建地圖取代")
        precondition(PlayabilityAnalyzer.firstPlayableMap(in: [missingFinish], viewportRatio: ratio,
                                                          bundledMapID: nil) == nil,
                     "沒有符合條件的地圖時不能開局")
        precondition(PlayabilityAnalyzer.firstPlayableMap(in: [sampleLevel], viewportRatio: 0,
                                                          bundledMapID: sampleLevel.id) == nil,
                     "視窗尚未量測時不能確認候選地圖")
        let sections = RunSimulation.verifiedPracticeSections(level: sampleLevel, viewportWidth: 874,
                                                      witnesses: sampleWitnesses.map { ($0.flipTicks, $0.finishTick) },
                                                      isCancelled: { false })
        precondition(sections?.isEmpty == false, "Success-1 需有可重播的練習段落")
        if let section = sections?.first {
            var practice = try RunSimulation(level: sampleLevel, isPractice: true, section: section)
            practice.setViewportWidth(874)
            let origin = practice.forwardState
            precondition(origin.grounded && practice.effectiveWorldSpeed == 0)
            practice.flip()
            for _ in 0..<120 { practice.step(RunSimulation.tick) }
            practice.restart()
            precondition(practice.forwardState == origin && practice.status == .running,
                         "練習必須回到同一檢查點的狀態")
            let formal = try RunSimulation(level: sampleLevel)
            precondition(formal.position.x < practice.position.x && formal.effectiveWorldSpeed > 0)
        }
        var noCheckpoints = sampleLevel
        noCheckpoints.objects.removeAll { $0.kind == .checkpoint }
        let wholeRun = RunSimulation.verifiedPracticeSections(
            level: noCheckpoints, viewportWidth: 874,
            witnesses: sampleWitnesses.map { ($0.flipTicks, $0.finishTick) },
            isCancelled: { false }
        )
        precondition(wholeRun?.isEmpty == true, "無檢查點但通關的地圖仍可從起點練習")
        let interruptedRun = RunSimulation.verifiedPracticeSections(
            level: noCheckpoints, viewportWidth: 874,
            witnesses: [(flipTicks: [], finishTick: 1)], isCancelled: { false }
        )
        precondition(interruptedRun == nil, "無通關見證時不可開放練習")
        try checkDividerWithoutNewSupport()
        try checkFixedOrigin()

        var renamed = fork
        renamed.name = "另一個名字"
        let renamedReport = PlayabilityAnalyzer.analyze(level: renamed, viewportWidth: 850)
        precondition(renamedReport.verdict == .playable, renamedReport.reason)

        let bottleneck = map(divider: true, bottleneck: true)
        let bottleneckReport = PlayabilityAnalyzer.analyze(level: bottleneck, viewportWidth: 850)
        precondition(bottleneckReport.verdict == .playable, bottleneckReport.reason)
        try checkFork(bottleneckReport, level: bottleneck)
        for witness in bottleneckReport.witnesses {
            let trace = try run(bottleneck, flips: witness.flipTicks)
            precondition(trace.first { $0.x >= fixtureOffset + 300 }!.y > 160, "兩路應共用下方的瓶頸")
        }

        var earlyFinish = fork
        for index in earlyFinish.objects.indices where earlyFinish.objects[index].kind == .finish {
            earlyFinish.objects[index].position.x = fixtureOffset + 165
        }
        precondition(PlayabilityAnalyzer.analyze(level: earlyFinish, viewportWidth: 850).verdict == .playable,
                     "終點位於切片中點之前也應保留分岔證據")

        let single = map(divider: false)
        let straight = try run(single, flips: [])
        let upsideDown = try run(single, flips: [0])
        precondition(straight.last!.y > 150 && upsideDown.last!.y < 120,
                     "同一空曠通道的不同翻轉及終點都可通關")
        let singleReport = PlayabilityAnalyzer.analyze(level: single, viewportWidth: 850)
        precondition(singleReport.verdict == .playable, "只走地板與走地板加天花板算不同路線")
        let singleTraces = try singleReport.witnesses.map { try run(single, flips: $0.flipTicks) }
        precondition(singleTraces.count == 2 && singleTraces.filter { trace in
            trace.contains { $0.y == 104 }
        }.count == 1, "支撐分路的其中一條見證必須實際抵達天花板")
        var oneSurface = single
        oneSurface.objects.removeAll { $0.kind == .platform && $0.position.y == 45 }
        precondition(PlayabilityAnalyzer.analyze(level: oneSurface, viewportWidth: 850).verdict != .playable,
                     "同一地板不同翻轉時機或終點不多算路線")

        try checkSharedSupports()

        var cramped = single
        cramped.objects[1].position.y = 105
        let crampedFloor = try run(cramped, flips: [])
        let crampedCeiling = try run(cramped, flips: [0])
        precondition(crampedFloor.last?.y == 166 && crampedCeiling.last?.y == 164)
        precondition(PlayabilityAnalyzer.analyze(level: cramped, viewportWidth: 850).verdict != .playable,
                     "狹窄走廊只改重力造成的小位移不另算路線")

        // 近零視窗的左界會在首 tick 超過玩家右側，兩種起始輸入都無解。
        let tinyWidth = CGFloat.leastNonzeroMagnitude
        let fixedStart = try fork.validatedStartConfiguration(x: fixtureStartX, isCancelled: { false })
        for flip in [false, true] {
            var sim = try RunSimulation(level: fork, start: fixedStart, initialViewportWidth: tinyWidth)
            if flip { sim.flip() }
            sim.step(1.0 / 120)
            precondition(sim.status == .dead)
        }
        precondition(PlayabilityAnalyzer.analyze(level: fork, viewportWidth: tinyWidth,
                                                 startX: fixtureStartX).verdict == .unplayable)
        precondition(PlayabilityAnalyzer.analyze(level: oneSurface, viewportWidth: tinyWidth,
                                                 startX: fixtureStartX).verdict == .unplayable)

        precondition(PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850,
                                               limits: .init(maxTransitions: 1)).verdict == .inconclusive)
        precondition(PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850,
                                               limits: .init(maxTicks: 1)).verdict == .inconclusive)
        let smallFrontier = PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850,
                                                       limits: .init(maxFrontier: 1))
        precondition(smallFrontier.verdict == .playable, "前緣上限不應阻止已正式重播的捷徑分路證據")
        try checkFork(smallFrontier, level: fork)
        precondition(PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850,
                                               limits: .init(timeLimit: 0)).verdict == .inconclusive)
        var initializationChecks = 0
        let initializationCanceled = PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850) {
            initializationChecks += 1
            return initializationChecks >= 2
        }
        precondition(initializationCanceled.verdict == .inconclusive && initializationChecks == 2,
                     "初始化必要條件檢查也必須收到取消")

        var checks = 0
        let canceled = PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 850) {
            checks += 1
            return checks >= 20
        }
        precondition(canceled.verdict == .inconclusive && checks == 20)
        for width: CGFloat in [.nan, .infinity, 0, -1] {
            precondition(PlayabilityAnalyzer.analyze(level: fork, viewportWidth: width).verdict == .inconclusive)
        }
        let narrow = PlayabilityAnalyzer.analyze(level: fork, viewportWidth: 100, startX: fixtureStartX)
        precondition(narrow.verdict == .playable, narrow.reason)
        try checkFork(narrow, level: fork, viewportWidth: 100)
        print("PlayabilityChecks 通過")
    }

    private static func checkCheckpointContinuation() throws {
        let floor = (0..<5).map {
            EditorObject(kind: $0 == 0 ? .platform : .speed, position: CGPoint(x: 60 + $0 * 120, y: 260))
        }
        let ceiling = (2..<8).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 40))
        }
        let marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 300, y: 150), spansMapHeight: true,
                                  respawnAnchor: CheckpointAnchor(supportID: floor[2].id, x: 300, gravity: 1))
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 850, y: 74))
        let level = LevelDocument(name: "緩衝後的完整狀態", objects: floor + ceiling + [marker, finish],
                                  mapSize: .xs, canvasHeight: 300)
        let initial = try RunSimulation(level: level, initialViewportWidth: 360)
        guard let buffered = initial.checkpointRunway(for: marker, isCancelled: { false }) else {
            precondition(false, "檢查點重生後須能前進 200 點")
            return
        }
        precondition(buffered.forwardState.onSpeedSurface && buffered.visibleLeft > 120)
        var run = buffered
        run.flip()
        var ticks = 0
        while run.status == .running && ticks < 400 {
            run.step(RunSimulation.tick)
            ticks += 1
        }
        precondition(run.status == .won)
        let hint = PlayabilityAnalyzer.Witness(flipTicks: [0], finishTick: ticks)
        let report = PlayabilityAnalyzer.analyze(continuingFrom: buffered, limits: .init(maxTransitions: ticks),
                                                 startingWitnesses: [hint], isCancelled: { false })
        precondition(report.verdict == .playable && report.witnesses == [hint],
                     "分析器須從含相機與加速狀態的同一份模擬重播")
        var replay = buffered
        precondition(replay.replayToFinish(hint, isCancelled: { false }))
        precondition(PlayabilityAnalyzer.flipCues(for: hint, from: buffered, stopped: { true }) == nil)
    }

    private static func checkFixedOrigin() throws {
        let offset = map(divider: false)
        let report = PlayabilityAnalyzer.analyze(level: offset, viewportWidth: 850, startX: RunSimulation.radius)
        precondition(report.verdict == .unplayable && report.reason.contains("起跑線"),
                     "分析器應拒絕左端空白的地圖")

        guard case .start? = report.diagnosticTarget else {
            precondition(false, "起點問題必須附定位")
            return
        }

        var invalid = map(divider: false)
        invalid.objects[0].position.x = -5
        let invalidReport = PlayabilityAnalyzer.analyze(level: invalid, viewportWidth: 850)
        if case .object(let id)? = invalidReport.diagnosticTarget {
            precondition(id == invalid.objects[0].id)
        } else {
            precondition(false, "越界診斷必須保留物件 ID")
        }

        var short = map(divider: false)
        // 平台須短到角色離面後在 200 點前墜出畫面。
        short.objects[0].size = 20
        short.objects[0].position.x = fixtureOffset + 30
        let shortReport = PlayabilityAnalyzer.analyze(level: short, viewportWidth: 850,
                                                      requiresStartRunway: true)
        precondition(shortReport.verdict == .unplayable && shortReport.reason.contains("200"),
                     "起跑緩衝不足必須拒絕")
        guard case .start? = shortReport.diagnosticTarget else {
            precondition(false, "起跑緩衝問題必須能定位")
            return
        }

        let floor = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 60), size: 40)
        let thin = EditorObject(kind: .checkpoint, position: CGPoint(x: 10, y: 35.0000005),
                                size: CGFloat(1e-6).nextUp)
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 100, y: 26), size: 40)
        let threshold = LevelDocument(name: "起點浮點淨空", objects: [floor, thin, finish],
                                      mapSize: .xs, canvasHeight: 80)
        let thresholdStart = try threshold.startPosition()
        precondition(thresholdStart == CGPoint(x: 14, y: 26),
                         "淨空門檻必須用實際上下邊界差")

        var empty = offset
        empty.objects.removeAll()
        let entryPoints: [() throws -> Void] = [
            { try empty.validateStorage(isCancelled: { true }) },
            { try empty.validateForPlay(isCancelled: { true }) },
            { _ = try empty.startConfiguration(isCancelled: { true }) },
            { _ = try empty.startPosition(isCancelled: { true }) },
            { _ = try RunSimulation(level: empty, isCancelled: { true }) }
        ]
        for entryPoint in entryPoints {
            do {
                try entryPoint()
                precondition(false, "空草稿也必須立即取消")
            } catch is CancellationError {}
        }
    }

    private static func checkDividerWithoutNewSupport() throws {
        let level = LevelDocument(name: "純通道分岔", objects: [
            EditorObject(kind: .platform, position: CGPoint(x: fixtureOffset + 180, y: 434), size: 120),
            EditorObject(kind: .hazard, position: CGPoint(x: fixtureOffset + 155, y: 323), size: 20),
            EditorObject(kind: .finish, position: CGPoint(x: fixtureOffset + 195, y: 360), size: 20),
            EditorObject(kind: .finish, position: CGPoint(x: fixtureOffset + 195, y: 126), size: 42)
        ], mapSize: .xs, canvasHeight: 500)
        let bottom = try run(level, flips: [])
        let top = try run(level, flips: [48])
        precondition(bottom.first { $0.x >= fixtureOffset + 155 }!.y > 347 &&
                     top.first { $0.x >= fixtureOffset + 155 }!.y < 299)
        let report = PlayabilityAnalyzer.analyze(level: level, viewportWidth: 850)
        precondition(report.verdict == .playable && report.witnesses.count == 2, report.reason)
        let crossings = try report.witnesses.map {
            try run(level, flips: $0.flipTicks).first { $0.x >= fixtureOffset + 155 }!.y
        }
        precondition(crossings.min()! <= 299 && crossings.max()! >= 347,
                     "沒有新支撐面時，兩條見證仍必須走隔板的不同通道")

        var early = level
        early.objects[2].position.x = fixtureOffset + 169
        early.objects[3].position = CGPoint(x: fixtureOffset + 166, y: 230)
        let earlyReport = PlayabilityAnalyzer.analyze(level: early, viewportWidth: 850)
        precondition(earlyReport.verdict == .playable && earlyReport.witnesses.count == 2, earlyReport.reason)
        for witness in earlyReport.witnesses {
            let trace = try run(early, flips: witness.flipTicks)
            precondition((131..<155).contains(trace.last!.x - fixtureOffset),
                         "純通道見證應在隔板切片內、中點之前通關")
        }
    }

    private static func checkSharedSupports() throws {
        let floor = EditorObject(kind: .platform, position: CGPoint(x: fixtureOffset + 180, y: 240), size: 120)
        let ceiling = EditorObject(kind: .platform, position: CGPoint(x: fixtureOffset + 60, y: 70), size: 40)
        let ceilingSeam = EditorObject(kind: .hazard, position: CGPoint(x: fixtureOffset + 140, y: 70), size: 40)
        let ceilingEnd = EditorObject(kind: .speed, position: CGPoint(x: fixtureOffset + 280, y: 50), size: 80)
        // 終點只伸出天花板 0.001 點，合成關卡的固定步進須先碰到支撐面。
        let finish = EditorObject(kind: .finish, position: CGPoint(x: fixtureOffset + 280, y: 84.001), size: 12)
        let level = LevelDocument(name: "同一組支撐面", objects: [floor, ceiling, ceilingSeam, ceilingEnd, finish],
                                  mapSize: .xs, canvasHeight: 320)
        let early = try run(level, flips: [0])
        let late = try run(level, flips: [65])
        let repeated = try run(level, flips: [0, 40, 110])
        precondition(early[40].y == 104 && late[40].y == 166 && repeated[90].y == 166,
                     "合成輸入應涵蓋早翻、晚翻及翻回地板")
        precondition([early, late, repeated].allSatisfy { $0.last?.y == 104 },
                     "三種輸入皆需在同一連通天花板通關")
        let report = PlayabilityAnalyzer.analyze(level: level, viewportWidth: 850)
        precondition(report.verdict != .playable,
                     "共平面接縫及重複翻轉不可多算路線：\(report.witnesses.map(\.flipTicks))")
    }

    private static func map(divider: Bool, bottleneck: Bool = false,
                            startX: CGFloat = PlayabilityChecks.fixtureStartX) -> LevelDocument {
        var objects = [
            EditorObject(kind: .platform, position: CGPoint(x: 180, y: 240), size: 120),
            EditorObject(kind: .platform, position: CGPoint(x: 162, y: 45), size: 90),
            EditorObject(kind: .finish, position: CGPoint(x: bottleneck ? 337 : 260, y: 166), size: 20)
        ]
        if divider {
            objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 160, y: 135), size: 24))
        }
        if bottleneck {
            objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 370, y: 75), size: 150))
        } else {
            objects.append(EditorObject(kind: .finish, position: CGPoint(x: 260, y: 104), size: 20))
        }
        // 保留起跑到隔板與終點的距離，將地形對齊正式的視窗中央起跑線。
        for index in objects.indices {
            objects[index].position.x += startX - RunSimulation.radius
        }
        return LevelDocument(name: "合成關卡", objects: objects, mapSize: .xs, canvasHeight: 300)
    }

    private static func checkFork(_ report: PlayabilityAnalyzer.Report, level: LevelDocument,
                                  viewportWidth: CGFloat = 850) throws {
        precondition(report.witnesses.count == 2)
        let traces = try report.witnesses.map { witness in
            let trace = try run(level, flips: witness.flipTicks, viewportWidth: viewportWidth)
            precondition(trace.count == witness.finishTick + 1)
            return trace
        }
        precondition(zip(traces[0], traces[1]).contains { abs($0.y - $1.y) > 30 },
                     "兩條回放應經過明顯分離的地形位置")
    }

    private static func run(_ level: LevelDocument, flips: [Int], viewportWidth: CGFloat = 850) throws -> [CGPoint] {
        let start = try level.validatedStartConfiguration(x: fixtureStartX, isCancelled: { false })
        var sim = try RunSimulation(level: level, start: start, initialViewportWidth: viewportWidth)
        let inputs = Set(flips)
        var used = [Int]()
        var trace = [sim.position]
        for tick in 0..<1000 where sim.status == .running {
            if inputs.contains(tick) {
                precondition(sim.grounded, "見證只能在附著時翻轉")
                sim.flip()
                used.append(tick)
            }
            sim.step(1.0 / 120)
            trace.append(sim.position)
        }
        precondition(sim.status == .won && used == flips,
                     "\(level.name) 應以指定輸入 \(flips) 抵達終點，實際 \(sim.status)、位置 \(sim.position)")
        return trace
    }
}
