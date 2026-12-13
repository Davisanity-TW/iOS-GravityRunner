import Foundation
import CoreGraphics

@main struct SearchChecks {
    private static let viewport: CGFloat = 850

    static func main() throws {
        try checkOneFloor()
        try checkMerge()
        try checkAvoidedSupport()
        try checkSameSupports()
        try checkLongLevels()
        try checkLongLevelWithLateFlip()
        try checkExtraLargeLevel()
        try checkNontransitiveWinners()
        try checkBudgets()
        try checkFatalEmptyGaps()
        checkZeroRoutesWithoutHistory()
        print("SearchChecks 通過")
    }

    private static func checkOneFloor() throws {
        var level = corridor()
        level.objects.removeAll { $0.kind == .platform && $0.position.y == 45 }
        // 同高貼底的兩塊地板精確共用接縫；另有只能在上升時撞到的終點。
        level.objects[0] = tile(.platform, 150, 250, 100)
        let secondFloor = level.objects.count
        level.objects.append(tile(.platform, 450, 250, 100))
        level.objects.append(tile(.finish, 260, 124, 12))
        let straight = try replay(level, flips: [])
        let late = try replay(level, flips: [150])
        expect(straight.last!.position.y == 186 && late.last!.position.y < 150,
               "單支撐測試應有兩種合法輸入並抵達不同終點")
        let result = analyze(level)
        expect(result.verdict == .unplayable && result.reason.contains("只有一條實際地形路線"), result.reason)
        expect(result.witnesses.count == 1, "唯一性需附正式通關見證")
        _ = try checkedReplay(level, result.witnesses[0])

        let zero = analyze(level, viewportWidth: .leastNonzeroMagnitude)
        expect(zero.verdict == .unplayable && zero.witnesses.isEmpty &&
               zero.reason.contains("沒有路線能抵達終點"), zero.reason)

        level.objects[secondFloor].position.x += 0.00025
        _ = try replay(level, flips: [])
        let gap = analyze(level)
        expect(gap.verdict == .inconclusive, "非零接縫不能證明地板連續：\(gap.reason)")
    }

    private static func checkMerge() throws {
        var level = corridor()
        level.objects[1] = tile(.platform, 60, 70, 40)
        level.objects.removeLast()
        let floor = try replay(level, flips: [])
        let detour = try replay(level, flips: [0, 50])
        expect(detour.contains(where: isOnCeiling) && !floor.contains(where: isOnCeiling), "輸入應有不同的實際支撐")
        expect(floor[130] == detour[130], "兩條已知通關輸入應在終點前合流成完全相同的物理狀態")

        let result = analyze(level)
        let traces = try pair(level, result)
        expect(result.peakFrontier > 0, "此關須透過搜尋圖找到第二條通關輸入")
        expect(traces.filter { $0.contains(where: isOnCeiling) }.count == 1, "恰有一路實際到過天花板")
        expect(zip(traces[0].dropLast(), traces[1].dropLast()).dropFirst(130).contains { $0 == $1 },
               "分析所得兩條路線應在勝利前共用精確物理狀態")
    }

    private static func checkSameSupports() throws {
        var level = corridor()
        level.objects.removeAll { $0.kind == .finish }
        // 終點只伸出天花板一小段；不同翻轉時機和反覆翻轉皆需碰到它。
        level.objects.append(tile(.finish, 260, 87.001, 6))
        for flips in [[0], [60], [0, 50, 110]] {
            let trace = try replay(level, flips: flips)
            expect(trace.first!.grounded && trace.last!.grounded && isOnCeiling(trace.last!),
                   "每組通關輸入都應使用同一組支撐")
        }
        let result = analyze(level)
        expect(result.verdict == .inconclusive, result.reason)
    }

    private static func checkAvoidedSupport() throws {
        let level = LevelDocument(name: "避開較低地板", objects: [
            tile(.hazard, 90, 210, 180),
            tile(.platform, 270, 270, 60),
            tile(.finish, 330, 243.999, 8),
            tile(.finish, 174, 60, 12)
        ], mapSize: .xs, canvasHeight: 300)
        let straight = try replay(level, flips: [])
        let earlyFinish = try replay(level, flips: [82])
        func touchedLower(_ trace: [RunSimulation.ForwardState]) -> Bool {
            trace.contains { $0.grounded && $0.position.y == 226 }
        }
        expect(touchedLower(straight) && !touchedLower(earlyFinish), "已知第二路應避開較低的支撐")
        let report = analyze(level)
        let traces = try pair(level, report)
        expect(report.witnesses.first?.flipTicks == [] && traces.filter(touchedLower).count == 1,
               "第一條見證使用較低支撐，第二條見證須證明可以避開該支撐")
    }

    private static func checkLongLevels() throws {
        for size: MapSizeOption in [.small, .large] {
            let width = size.canvasSize(height: 300).width
            // 等寬上下地板用短且精確相接的方塊，避免關卡高度隨寬度增加。
            let count = Int(width / 200)
            let floors = (0..<count).map { tile(.hazard, CGFloat($0) * 200 + 100, 700, 200) }
            let ceilings = (0..<count).map { tile(.hazard, CGFloat($0) * 200 + 100, 100, 200) }
            let finish = tile(.finish, width - 60, 400, 420)
            var level = LevelDocument(name: "長地板", objects: floors + [finish], mapSize: size, canvasHeight: 800)
            let start = ProcessInfo.processInfo.systemUptime
            let unique = analyze(level)
            expect(unique.verdict == .unplayable && unique.witnesses.count == 1, unique.reason)
            _ = try checkedReplay(level, unique.witnesses[0])
            expect(unique.transitions == unique.witnesses[0].finishTick * 2, "地板捷徑和正式重播共用步數預算")
            print("\(Int(width)) 地板：\(unique.witnesses[0].finishTick) ticks，\(unique.transitions) 步，"
                  + "峰值 \(unique.peakFrontier)，\(ProcessInfo.processInfo.systemUptime - start) 秒")

            level.objects.append(contentsOf: ceilings)
            let bothStart = ProcessInfo.processInfo.systemUptime
            let report = analyze(level)
            let traces = try pair(level, report)
            expect(traces.filter { $0.contains { $0.grounded && $0.position.y == 214 } }.count == 1,
                   "長走廊的兩條輸入要有實際支撐差異")
            expect(report.witnesses.allSatisfy { $0.finishTick > 1000 }, "合成長關卡應超過舊重播上限")
            print("\(Int(width)) 走廊：\(report.witnesses.map(\.finishTick)) ticks，\(report.transitions) 步，"
                  + "峰值 \(report.peakFrontier)，\(ProcessInfo.processInfo.systemUptime - bothStart) 秒")
        }
    }

    private static func checkLongLevelWithLateFlip() throws {
        let floor = (0..<60).map { tile(.hazard, 100 + CGFloat($0) * 200, 700, 200) }
        let ceiling = (0..<60).map { tile(.hazard, 100 + CGFloat($0) * 200, 100, 200) }
        // 從起點翻轉會卡在天花板的障礙前；要從另一側過關必須延後翻轉。
        let obstacle = tile(.hazard, 250, 225, 100)
        let finish = tile(.finish, 11880, 400, 800)
        let level = LevelDocument(name: "延後翻轉的長地圖", objects: floor + ceiling + [obstacle, finish],
                                  mapSize: .large, canvasHeight: 800)
        let report = PlayabilityAnalyzer.analyze(level: level, viewportWidth: viewport,
                                                limits: .init(maxFrontier: 48, timeLimit: 12),
                                                requiresStartRunway: true)
        _ = try pair(level, report)
        expect(report.witnesses.contains { !$0.flipTicks.isEmpty }, "直走之外應能找出不同地形路線")
    }

    private static func checkExtraLargeLevel() throws {
        let size: MapSizeOption = .extraLarge
        let width = size.canvasSize(height: 800).width
        let count = Int(width / 200)
        let floor = (0..<count).map { tile(.hazard, 100 + CGFloat($0) * 200, 700, 200) }
        let ceiling = (0..<count).map { tile(.hazard, 100 + CGFloat($0) * 200, 100, 200) }
        let finish = tile(.finish, width - 120, 400, 800)
        let obstacle = tile(.hazard, 250, 225, 100)
        let earlyFinish = tile(.finish, 40, 410, 20)
        var level = LevelDocument(name: "XL 延後翻轉", objects: floor + ceiling + [obstacle, earlyFinish, finish],
                                  mapSize: size, canvasHeight: 800)
        let compact = PlayabilityAnalyzer.Limits.forMap(level, compact: true)
        let elapsed = ProcessInfo.processInfo.systemUptime
        let report = PlayabilityAnalyzer.analyze(level: level, viewportWidth: viewport, limits: compact,
                                                 requiresStartRunway: true)
        let traces = try pair(level, report)
        expect(report.witnesses.allSatisfy { $0.finishTick > 29_000 },
               "XL 必須完整重播至接近地圖尾端")
        expect(traces.filter { $0.contains { $0.grounded && $0.position.y == 214 } }.count == 1,
               "XL 的見證須走過不同支撐面")
        print("XL 46000：\(report.witnesses.map(\.finishTick)) ticks，\(report.transitions) 步，"
              + "\(ProcessInfo.processInfo.systemUptime - elapsed) 秒")

        level.objects = floor + [finish]
        let unique = analyze(level, limits: .forMap(level))
        expect(unique.verdict == .unplayable && unique.witnesses.count == 1, unique.reason)
        _ = try checkedReplay(level, unique.witnesses[0])

        level.objects = (floor + ceiling).filter { !(21800...23000).contains($0.position.x) } + [finish]
        let impossible = analyze(level, limits: .forMap(level))
        expect(impossible.verdict == .unplayable && impossible.witnesses.isEmpty &&
               impossible.reason.contains("空帶"), impossible.reason)
    }

    private static func checkNontransitiveWinners() throws {
        var objects = (0..<4).map { tile(.platform, 105 + CGFloat($0) * 210, 265, 70) }
        objects += (0..<4).map { tile(.platform, 120 + CGFloat($0) * 240, 40, 80) }
        objects += [tile(.hazard, 205, 50, 100), tile(.hazard, 370, 50, 100)]
        objects += [tile(.finish, 100, 72.000001, 16), tile(.finish, 225, 92.000001, 16),
                    tile(.finish, 390, 92.000001, 16)]
        let level = LevelDocument(name: "第一路不能遮蔽後兩路", objects: objects, mapSize: .xs, canvasHeight: 300)
        for flip in [0, 100, 210] { _ = try replay(level, flips: [flip]) }
        let result = analyze(level, limits: .init(maxTicks: 260, maxFrontier: 20_000, timeLimit: 12))
        _ = try pair(level, result)
    }

    private static func checkBudgets() throws {
        let level = corridor()
        let low = analyze(level, limits: .init(maxTransitions: 1))
        expect(low.verdict == .inconclusive && low.reason.contains("步數預算"), low.reason)
        let short = analyze(level, limits: .init(maxTicks: 2))
        expect(short.verdict == .inconclusive, short.reason)
        let timed = analyze(level, limits: .init(timeLimit: 0))
        expect(timed.verdict == .inconclusive && timed.reason.contains("時間上限"), timed.reason)
        var polls = 0
        let cancelled = PlayabilityAnalyzer.analyze(level: level, viewportWidth: viewport) {
            polls += 1
            return polls >= 100
        }
        expect(cancelled.verdict == .inconclusive && cancelled.reason.contains("取消") && polls == 100,
               cancelled.reason)

        var missedByBeam = level
        missedByBeam.objects[2].position.y = 133
        _ = try replay(missedByBeam, flips: [130])
        let pruned = analyze(missedByBeam, limits: .init(maxFrontier: 1))
        expect(pruned.peakFrontier > 1 && pruned.verdict == .inconclusive && pruned.reason.contains("剪枝"),
               pruned.reason)
    }

    private static func checkZeroRoutesWithoutHistory() {
        let level = LevelDocument(name: "終點埋於地板", objects: [
            tile(.platform, 300, 300, 200),
            tile(.platform, 900, 300, 200),
            tile(.finish, 800, 360, 12)
        ], mapSize: .xs, canvasHeight: 400)
        let report = analyze(level)
        expect(report.verdict == .unplayable && report.witnesses.isEmpty &&
               report.reason.contains("完整枚舉") && report.peakFrontier > 0, report.reason)
    }

    private static func checkFatalEmptyGaps() throws {
        func gapLevel(_ width: CGFloat, mirrored: Bool = false, boosted: Bool = false) -> LevelDocument {
            let kind: EditorObjectKind = boosted ? .speed : .platform
            let y: CGFloat = mirrored ? 50 : 600
            let right = 600 + width
            var objects = [
                tile(kind, 150, y, 100),
                tile(kind, 450, y, 100),
                tile(.platform, right + 150, y, 100),
                tile(.finish, right + 100, mirrored ? 114 : 536, 20)
            ]
            if boosted {
                // 三次階梯接觸可補回離面衰減，確實觸及最大速度上限。
                objects[1] = tile(.speed, 360, mirrored ? 70 : 580, 40)
                objects.append(tile(.speed, 510, mirrored ? 50 : 600, 60))
            }
            return LevelDocument(name: "純合成空帶", objects: objects, mapSize: .xs, canvasHeight: 650)
        }
        func proof(_ level: LevelDocument) throws -> Bool? {
            let initial = try RunSimulation(level: level)
            return PlayabilityAnalyzer.provesFatalEmptyGap(level: level, initial: initial, shouldStop: { false })
        }
        func expectDirectRejection(_ level: LevelDocument) {
            let result = analyze(level, limits: .init(maxTransitions: 1))
            expect(result.verdict == .unplayable && result.reason.contains("全高空帶") &&
                   result.transitions == 0 && result.peakFrontier == 0 && result.witnesses.isEmpty,
                   "空帶應不消耗搜尋預算即拒絕：\(result.reason)")
        }

        // 1. 地板間 400 點空帶；投影順序、重疊及相接不影響精確聯集。
        let floor = gapLevel(400)
        expect(try proof(floor) == true, "400 點空帶應可證明必死")
        expectDirectRejection(floor)
        var overlapping = floor
        overlapping.objects.append(tile(.platform, 300, 300, 100))
        overlapping.objects.reverse()
        expect(try proof(overlapping) == true, "重疊投影須精確合併，不得填補真正空帶")
        var tail = floor
        tail.objects.removeAll { $0.kind.isSolid && $0.bounds.minX >= 1000 }
        expect(try proof(tail) == true, "最後實體到終點的尾端空帶亦須檢查")

        // 2. 上下鏡像、最大加速及非 solid checkpoint 都不破壞定理。
        for mirrored in [false, true] {
            var boosted = gapLevel(400, mirrored: mirrored, boosted: true)
            boosted.objects.append(tile(.checkpoint, 800, 325, 20))
            var simulation = try RunSimulation(level: boosted)
            expect(simulation.gravity == (mirrored ? -1 : 1), "合成起點須具有指定重力方向")
            for _ in 0..<300 where simulation.position.x < 550 {
                simulation.step(RunSimulation.tick)
            }
            expect(simulation.status == .running && simulation.speed == RunSimulation.maximumSpeed,
                   "合成加速面須實際達到最大速度：mirror=\(mirrored)、speed=\(simulation.speed)、"
                   + "position=\(simulation.position)、status=\(simulation.status)")
            expect(try proof(boosted) == true, "鏡像及最大加速空帶仍應必死")
            expectDirectRejection(boosted)
        }

        // 3. H=650 的安全寬度為 370.5；嚴格大於，不加容差或量化。
        for (width, expected): (CGFloat, Bool) in [(370.499, false), (370.5, false), (370.501, true)] {
            expect(try proof(gapLevel(width)) == expected, "空帶閾值錯誤：\(width)")
        }

        // 4. 任意高度的極窄 solid 都可能提供中繼，不可忽略。
        for kind: EditorObjectKind in [.platform, .speed, .hazard] {
            for y: CGFloat in [1, 325, 649] {
                var narrow = floor
                narrow.objects.append(tile(kind, 800, y, 0.0001))
                expect(try proof(narrow) == false, "不得忽略窄 solid：\(kind)、高度 \(y)")
            }
        }

        // 5. 任何早期 finish 都會限制必須跨越的範圍，不能因後方空帶拒絕。
        var early = floor
        early.objects.append(tile(.finish, 100, 536, 20))
        expect(try proof(early) == false, "早期 finish 不可被後方空帶誤拒絕")
        _ = try replay(early, flips: [])
        expect(!analyze(early).reason.contains("全高空帶"), "早期 finish 必須繼續原有分析")

        let initial = try RunSimulation(level: floor)
        expect(PlayabilityAnalyzer.provesFatalEmptyGap(level: floor, initial: initial,
                                                      shouldStop: { true }) == nil,
               "空帶檢查取消必須回 unknown")
        var polls = 0
        let interrupted = PlayabilityAnalyzer.provesFatalEmptyGap(level: floor, initial: initial) {
            polls += 1
            return polls >= floor.objects.count + 2
        }
        expect(interrupted == nil, "收集投影後取消亦須回 unknown")
        let timed = analyze(floor, limits: .init(timeLimit: 0))
        expect(timed.verdict == .inconclusive && timed.reason.contains("時間上限"), timed.reason)
    }

    private static func corridor() -> LevelDocument {
        LevelDocument(name: "合流走廊", objects: [
            tile(.platform, 150, 250, 100),
            tile(.platform, 135, 45, 90),
            tile(.finish, 260, 203.999, 8),
            tile(.platform, 405, 45, 90)
        ], mapSize: .xs, canvasHeight: 300)
    }

    private static func tile(_ kind: EditorObjectKind, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) -> EditorObject {
        EditorObject(kind: kind, position: CGPoint(x: x, y: y), size: size)
    }

    private static func analyze(_ level: LevelDocument, viewportWidth: CGFloat = viewport,
                                limits: PlayabilityAnalyzer.Limits = .init()) -> PlayabilityAnalyzer.Report {
        PlayabilityAnalyzer.analyze(level: level, viewportWidth: viewportWidth, limits: limits)
    }

    private static func pair(_ level: LevelDocument, _ report: PlayabilityAnalyzer.Report)
        throws -> [[RunSimulation.ForwardState]] {
        expect(report.verdict == .playable && report.witnesses.count == 2, report.reason)
        return try report.witnesses.map { try checkedReplay(level, $0) }
    }

    private static func checkedReplay(_ level: LevelDocument, _ witness: PlayabilityAnalyzer.Witness)
        throws -> [RunSimulation.ForwardState] {
        let trace = try replay(level, flips: witness.flipTicks)
        expect(trace.count == witness.finishTick + 1, "重播和見證的勝利 tick 相符")
        return trace
    }

    private static func replay(_ level: LevelDocument, flips: [Int]) throws -> [RunSimulation.ForwardState] {
        var simulation = try RunSimulation(level: level)
        simulation.setViewportWidth(viewport)
        let maxTicks = Int(ceil(Double(level.dimensions.width) / RunSimulation.worldSpeed * 120)) + 2
        var inputs = flips[...]
        var trace = [simulation.forwardState]
        for tick in 0..<maxTicks where simulation.status == .running {
            if inputs.first == tick {
                expect(simulation.grounded, "翻轉必須發生於附著時")
                simulation.flip()
                inputs.removeFirst()
            }
            simulation.step(1.0 / 120)
            trace.append(simulation.forwardState)
        }
        expect(simulation.status == .won && inputs.isEmpty,
               "輸入 \(flips) 應通關，實際 \(simulation.status)、位置 \(simulation.position)")
        return trace
    }

    private static func isOnCeiling(_ state: RunSimulation.ForwardState) -> Bool {
        state.grounded && state.gravity < 0 && state.position.y == 104
    }

    private static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        guard condition else {
            print("SearchChecks 第 \(line) 行：\(message)")
            exit(1)
        }
    }
}
