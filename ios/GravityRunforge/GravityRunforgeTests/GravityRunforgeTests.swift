import AVFoundation
import SpriteKit
import XCTest
@testable import GravityRunforge

final class DistanceSpeedTests: XCTestCase {
    private let width: CGFloat = 400
    private let starts = [
        StartConfiguration(position: CGPoint(x: 200, y: 346), gravity: 1),
        StartConfiguration(position: CGPoint(x: 200, y: 54), gravity: -1)
    ]

    private func track(columns: Int = 16, finishX: CGFloat = 1750, size: MapSizeOption = .xs,
                       boostAtStart: Bool = false) -> LevelDocument {
        let rails = (0..<columns).flatMap { column in
            [20, 380].map { y in
                let kind: EditorObjectKind = boostAtStart && column == 1 && y == 380 ? .speed : .platform
                return EditorObject(kind: kind, position: CGPoint(x: column * 120 + 60, y: y))
            }
        }
        let finish = EditorObject(kind: .finish, position: CGPoint(x: finishX, y: 200), spansMapHeight: true)
        return LevelDocument(name: "距離加速", objects: rails + [finish], mapSize: size, canvasHeight: 400)
    }

    func testDefaultThresholdsAndIndependentBaseSpeedCaps() {
        let rules = GameParameters()
        let curve = rules.distanceSpeed
        XCTAssertEqual([curve.start, curve.interval, curve.increment, curve.limit], [6000, 4000, 20, 340])
        let beforeFirstIncrease: [CGFloat] = [0, 6000, CGFloat(10_000).nextDown]
        for progress in beforeFirstIncrease {
            XCTAssertEqual(curve.baseSpeed(initial: 180, at: progress), 180)
        }
        XCTAssertEqual(curve.baseSpeed(initial: 180, at: 10_000), 200)
        XCTAssertEqual(curve.baseSpeed(initial: 180, at: CGFloat(14_000).nextDown), 200)
        XCTAssertEqual(curve.baseSpeed(initial: 180, at: 14_000), 220)
        XCTAssertEqual(curve.baseSpeed(initial: 180, at: 34_000), 320)
        XCTAssertEqual(curve.baseSpeed(initial: 180, at: 38_000), 340)
        XCTAssertEqual(curve.baseSpeed(initial: 185, at: 38_000), 340)
        XCTAssertEqual(curve.baseSpeed(initial: 170, at: 38_000), 330)
        XCTAssertEqual(curve.baseSpeed(initial: 170, at: .greatestFiniteMagnitude), 340)
        XCTAssertEqual(curve.baseSpeed(initial: 180, at: .nan), 180)
    }

    func testLegacyV2KeepsOldValuesAndFillsMissingDistanceSettings() throws {
        let suite = "distance-speed-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var values = ["playerSpeed": 205, "computerSpeed": 155, "singleWorldSpeed": 195,
                      "multiplayerWorldSpeed": 180, "computerStrength": 4, "boostIncrement": 25]
        let oldRules = GameParameters(playerSpeed: 205, computerSpeed: 155, singleWorldSpeed: 195,
                                      multiplayerWorldSpeed: 180, computerStrength: 4, boostIncrement: 25)
        defaults.set(try JSONSerialization.data(withJSONObject: values), forKey: GameParameters.storageKey)
        XCTAssertEqual(GameParameters.load(from: defaults), oldRules)

        values["accelerationStart"] = 8000
        values["accelerationInterval"] = 0
        values["accelerationIncrement"] = Int.max
        defaults.set(try JSONSerialization.data(withJSONObject: values), forKey: GameParameters.storageKey)
        var expected = oldRules
        expected.accelerationStart = 8000
        expected.accelerationInterval = GameParameters.accelerationIntervalRange.lowerBound
        expected.accelerationIncrement = GameParameters.accelerationIncrementRange.upperBound
        XCTAssertEqual(GameParameters.load(from: defaults), expected)
        XCTAssertEqual(expected.distanceSpeed.baseSpeed(initial: 205, at: 8000), 205)
        XCTAssertEqual(expected.distanceSpeed.baseSpeed(initial: 205, at: 8001), 325)
        expected.baseSpeedLimit = 365
        expected.save(to: defaults)
        XCTAssertEqual(GameParameters.load(from: defaults), expected)
        XCTAssertEqual(expected.multiplayerValidation.distanceSpeed, expected.distanceSpeed)
    }

    func testSoloAndRaceUseStartOfTickProgressForWorldHumanAndComputer() throws {
        let map = track()
        let rules = GameParameters(computerSpeed: 120, singleWorldSpeed: 180, multiplayerWorldSpeed: 192,
                                   accelerationStart: 1, accelerationInterval: 2, accelerationIncrement: 120)
        var solo = try RunSimulation(level: map, start: starts[0], initialViewportWidth: width, parameters: rules)
        let participants = LocalRaceParticipant.configured(from: [.human, .computer])
        var race = try LocalRace(level: map, starts: starts, participants: participants, parameters: rules)
        race.setViewportWidth(width)
        race.press(player: 0)
        race.advance(3)
        let dt = RunSimulation.tick
        for step in 0..<4 {
            let accelerated = step >= 2
            let soloBefore = solo.position.x
            let soloProgress = solo.worldProgress
            let raceBefore = race.players.map(\.position.x)
            let raceProgress = race.worldProgress
            solo.step(dt)
            race.advance(dt)
            let humanSpeed: CGFloat = step == 3 ? 340 : (accelerated ? 300 : 180)
            let computerSpeed: CGFloat = step == 3 ? 340 : (accelerated ? 240 : 120)
            let worldSpeed: CGFloat = step == 3 ? 340 : (accelerated ? 312 : 192)
            XCTAssertEqual(solo.position.x - soloBefore, humanSpeed * dt, accuracy: 1e-8)
            XCTAssertEqual(solo.worldProgress - soloProgress, humanSpeed * dt, accuracy: 1e-8)
            XCTAssertEqual(race.players[0].position.x - raceBefore[0], humanSpeed * dt, accuracy: 1e-8)
            XCTAssertEqual(race.players[1].position.x - raceBefore[1], computerSpeed * dt, accuracy: 1e-8)
            XCTAssertEqual(race.worldProgress - raceProgress, worldSpeed * dt, accuracy: 1e-8)
            XCTAssertEqual(race.players.map(\.worldProgress), [race.worldProgress, race.worldProgress])
        }
    }

    func testBoostCanExceedBaseCapAndStillDecaysAndResets() throws {
        let map = track(boostAtStart: true)
        let rules = GameParameters(boostIncrement: 120, accelerationStart: 0, accelerationInterval: 1,
                                   accelerationIncrement: 120)
        var run = try RunSimulation(level: map, start: starts[0], initialViewportWidth: width, parameters: rules)
        var practice = try RunSimulation(level: map, isPractice: true, start: starts[0],
                                         initialViewportWidth: width, parameters: rules)
        XCTAssertEqual(run.speed, 300)
        for _ in 0..<3 {
            run.step(RunSimulation.tick)
            practice.step(RunSimulation.tick)
        }
        XCTAssertEqual(run.speed, 460)
        XCTAssertEqual(practice.speed, 300)
        for _ in 0..<40 where run.forwardState.onSpeedSurface { run.step(RunSimulation.tick) }
        XCTAssertFalse(run.forwardState.onSpeedSurface)
        XCTAssertEqual(run.speed, 460)
        run.step(RunSimulation.tick)
        let expected = CGFloat(340 + 120 * pow(0.5, RunSimulation.tick / RunSimulation.speedHalfLife))
        XCTAssertEqual(run.speed, expected, accuracy: 1e-8)
        XCTAssertTrue(run.restart())
        XCTAssertEqual(run.worldProgress, 0)
        XCTAssertEqual(run.speed, 300)
    }

    func testCappedAndBoostedRunnerStillCollidesAcrossBucketBoundary() throws {
        var map = track(boostAtStart: true)
        let wallLeft: CGFloat = 191.7
        map.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: wallLeft + 10, y: 330), size: 20))
        let start = StartConfiguration(position: CGPoint(x: 173.99, y: 346), gravity: 1)
        let rules = GameParameters(boostIncrement: 120, accelerationStart: 0, accelerationInterval: 1,
                                   accelerationIncrement: 120)
        var run = try RunSimulation(level: map, start: start, initialViewportWidth: 300, parameters: rules)
        XCTAssertEqual(run.speed, 460)
        run.step(RunSimulation.tick)
        XCTAssertTrue(run.isBlocked)
        XCTAssertEqual(run.playerBounds.maxX, wallLeft, accuracy: 1e-8)
    }

    @MainActor
    func testEveryDistanceSettingChangesMetadataCacheKey() {
        let map = track()
        func key(_ rules: GameParameters) -> MapMetadataCache.Key {
            .init(id: map.id, revision: map.updatedAt, ratio: 1, bundled: false, parameters: rules)
        }
        let rules = GameParameters()
        let fields: [WritableKeyPath<GameParameters, Int>] =
            [\.accelerationStart, \.accelerationInterval, \.accelerationIncrement, \.baseSpeedLimit]
        let variants = fields.map { field in
            var changed = rules
            changed[keyPath: field] += 1
            return key(changed)
        }
        XCTAssertEqual(Set([key(rules)] + variants).count, 5)
    }

    func testFatalGapProofAccountsForHigherPossibleSpeed() throws {
        var map = track()
        map.objects.removeAll { $0.kind.isSolid && (540...780).contains($0.position.x) }
        let normal = try RunSimulation(level: map, start: starts[0], initialViewportWidth: width)
        let rules = GameParameters(accelerationStart: 0, accelerationInterval: 1, accelerationIncrement: 120)
        let accelerated = try RunSimulation(level: map, start: starts[0], initialViewportWidth: width, parameters: rules)
        XCTAssertEqual(PlayabilityAnalyzer.provesFatalEmptyGap(level: map, initial: normal, shouldStop: { false }), true)
        XCTAssertEqual(PlayabilityAnalyzer.provesFatalEmptyGap(level: map, initial: accelerated, shouldStop: { false }), false)
    }

    func testGeneratorExitRequiresLongerRailAtHigherSpeed() {
        let island = EditorObject(kind: .platform, position: CGPoint(x: 900, y: 100))
        let exit = EditorObject(kind: .platform, position: CGPoint(x: 990, y: 20), size: 20)
        let map = LevelDocument(name: "浮台出口", objects: [island, exit], mapSize: .xs, canvasHeight: 400)
        let landing = MapRecipe.OuterLanding(span: island.bounds, upper: true)
        let rules = GameParameters(accelerationStart: 0, accelerationInterval: 1, accelerationIncrement: 120)
        XCTAssertTrue(MapRecipe.validatesOuterLandings([landing], in: map))
        XCTAssertFalse(MapRecipe.validatesOuterLandings([landing], in: map, parameters: rules))
    }

    func testLegacyCheckpointReplaysWithNewCurveAndRespawnsAtItsTier() throws {
        var map = track(columns: 43, finishX: 4950, size: .small)
        let support = try XCTUnwrap(map.objects.first { $0.position == CGPoint(x: 4500, y: 380) })
        let marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 4500, y: 200), spansMapHeight: true,
                                  respawnAnchor: CheckpointAnchor(supportID: support.id, x: 4500, gravity: 1))
        let stale = try RunSimulation(level: map, start: starts[0], initialViewportWidth: width)
        var oldRunway = try XCTUnwrap(stale.checkpointRunway(for: marker, isCancelled: { false }))
        let oldWitness = try straightWitness(&oldRunway)
        map.objects.append(marker)
        let terrain = map.objects.checkpointTerrainStamp(height: map.canvasHeight)
        var proof = stale.checkpointProof(terrain: terrain, witness: oldWitness)
        proof.context?.physicsVersion = 1
        proof.context?.distanceSpeed = nil
        map.objects[map.objects.count - 1].respawnAnchor?.proof = proof
        map = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(map))
        XCTAssertNil(map.objects.last?.respawnAnchor?.proof?.context?.distanceSpeed)
        let legacyRun = try RunSimulation(level: map, start: starts[0], initialViewportWidth: width)
        let legacyValidation = try XCTUnwrap(legacyRun.validateCheckpoints(isCancelled: { false }))

        let rules = GameParameters(singleWorldSpeed: 180, accelerationStart: 0, accelerationInterval: 1,
                                   accelerationIncrement: 120)
        var entry = try RunSimulation(level: map, initialViewportWidth: width, parameters: rules)
            .withoutCheckpointCapture()
        let entryWitness = try straightWitness(&entry)
        let prepared = try MapRecipe.preparingCheckpoints(in: map, viewportWidth: width, parameters: rules,
                                                        witnesses: [entryWitness])
        let updated = try XCTUnwrap(prepared.objects.first { $0.id == marker.id }?.respawnAnchor?.proof)
        XCTAssertEqual(updated.context?.distanceSpeed, rules.distanceSpeed)
        XCTAssertLessThan(updated.witness.finishTick, oldWitness.finishTick)

        var run = try RunSimulation(level: prepared, start: starts[0], initialViewportWidth: width, parameters: rules)
        run.applyCheckpointValidation(legacyValidation)
        XCTAssertTrue(run.needsCheckpointValidation)
        let validation = try XCTUnwrap(run.validateCheckpoints(isCancelled: { false }))
        run.applyCheckpointValidation(validation)
        _ = try straightWitness(&run)
        XCTAssertTrue(run.restart())
        XCTAssertEqual(run.position, CGPoint(x: 4500, y: 346))
        XCTAssertEqual(run.worldProgress, 4300)
        XCTAssertEqual(run.speed, 340)
    }

    private func straightWitness(_ run: inout RunSimulation) throws -> RunWitness {
        for tick in 1...4000 {
            run.step(RunSimulation.tick)
            if run.status == .won { return RunWitness(flipTicks: [], finishTick: tick) }
            if run.status == .dead { break }
        }
        throw LevelError.invalid("直線測試路徑未能抵達終點")
    }
}

final class GravityRunforgeTests: XCTestCase {
    @MainActor
    func testFallExitKeepsSpriteVisibleUntilLastEdgeClearsBothBorders() throws {
        let level = LevelDocument(name: "Exit", objects: [], canvasHeight: 320)
        for gravity in [CGFloat(1), -1] {
            for practice in [false, true] {
                let start = StartConfiguration(position: CGPoint(x: 200, y: 160), gravity: gravity)
                var run = try RunSimulation(level: level, isPractice: practice, start: start)
                for _ in 0..<180 where run.status == .running { run.step(RunSimulation.tick) }
                XCTAssertEqual(run.status, .dead)
                let impact = run.position
                var exit = try XCTUnwrap(RunnerExitAnimation(run))
                exit.advance(0, viewportHeight: level.canvasHeight)
                XCTAssertEqual(exit.position, impact)
                let runner = RunnerNode()
                var visibleFrames = 0
                for _ in 0..<120 {
                    runner.render(run, animationPhase: 0, exitAnimation: exit, hidesOtherDeaths: true)
                    let bounds = runner.calculateAccumulatedFrame()
                    let outside = gravity > 0 ? bounds.maxY <= 0 : bounds.minY >= level.canvasHeight
                    XCTAssertEqual(runner.isHidden, outside)
                    if exit.isComplete { break }
                    visibleFrames += 1
                    let previous = exit.position
                    exit.advance(1.0 / 120, viewportHeight: level.canvasHeight)
                    XCTAssertGreaterThan((exit.position.y - previous.y) * gravity, 0)
                }
                XCTAssertGreaterThan(visibleFrames, 1)
                XCTAssertTrue(exit.isComplete)
                run.flip()
                run.step(RunSimulation.tick)
                XCTAssertEqual(run.position, impact)
                XCTAssertEqual(run.gravity, gravity)
                _ = run.restart()
                XCTAssertEqual(run.status, .running)
                XCTAssertNil(RunnerExitAnimation(run))
                runner.render(run, animationPhase: 0)
                XCTAssertFalse(runner.isHidden)
            }
        }
    }

    func testMapDifficultySurvivesDraftAndNamedSaveAndDefaultsForLegacyMaps() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let draft = LevelDocument(name: "草稿", objects: [], mapSize: .xs, canvasHeight: 402,
                                  generatedDifficulty: .hard)
        try store.saveDraft(draft)
        var named = try XCTUnwrap(store.loadDraft())
        XCTAssertEqual(named.mapDetailsLabel, "難度 困難 · XS（2000）")
        named.name = "另存地圖"
        named.mapSize = .small
        let manual = LevelDocument(name: "手繪", objects: [], mapSize: .xs, canvasHeight: 402)
        try store.save([named, manual])
        let reopened = try store.load()
        XCTAssertEqual(reopened.first { $0.id == draft.id }?.mapDetailsLabel, "難度 困難 · S（10000）")
        XCTAssertEqual(reopened.first { $0.id == manual.id }?.mapDetailsLabel, "難度 未設定 · XS（2000）")

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        json.removeValue(forKey: "generatedDifficulty")
        let legacy = try JSONDecoder().decode(LevelDocument.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.generatedDifficulty)
        XCTAssertEqual(legacy.dimensions, draft.dimensions)
        XCTAssertEqual(legacy.mapDetailsLabel, "難度 未設定 · XS（2000）")
    }

    func testRunBackdropPersistsPerMapAndDefaultsForOlderMaps() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let maps = RunBackdrop.allCases.map { choice in
            LevelDocument(name: choice.title, objects: [], canvasHeight: 402, backdrop: choice)
        }
        try store.save(maps)
        let restored = try store.load()
        XCTAssertEqual(restored.count, maps.count)
        for map in maps {
            XCTAssertEqual(restored.first { $0.id == map.id }?.backdrop, map.backdrop)
            try store.saveDraft(map)
            XCTAssertEqual(try store.loadDraft()?.backdrop, map.backdrop)
            let selected = map.backdrop.resolved()
            XCTAssertNotEqual(selected, .random)
            if map.backdrop != .random { XCTAssertEqual(selected, map.backdrop) }
        }
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(maps[1])) as? [String: Any])
        json.removeValue(forKey: "backdrop")
        let legacy = try JSONDecoder().decode(LevelDocument.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(legacy.backdrop, .random)
        XCTAssertEqual(legacy.id, maps[1].id)
    }

    @MainActor
    func testRunBackdropCoversViewportDuringScrollAndRestart() throws {
        for choice in RunBackdrop.allCases {
            XCTAssertNotNil(UIImage(named: choice.assetName))
            let layer = RunBackdropLayer(choice: choice)
            let original = layer.tiles.map(ObjectIdentifier.init)
            XCTAssertEqual(original.count, 2)
            for viewport in [CGSize(width: 874, height: 402), CGSize(width: 1200, height: 300)] {
                var initialX: CGFloat?
                for progress: CGFloat in [0, 100, 4500, 46000, 0] {
                    layer.update(viewport: viewport, progress: progress)
                    XCTAssertEqual(layer.tiles.map(ObjectIdentifier.init), original)
                    let frames = layer.tiles.map(\.frame).sorted { $0.minX < $1.minX }
                    XCTAssertLessThanOrEqual(frames[0].minX, -viewport.width / 2 + 0.01)
                    XCTAssertGreaterThanOrEqual(frames[1].maxX, viewport.width / 2 - 0.01)
                    XCTAssertGreaterThanOrEqual(frames[0].maxX + 0.01, frames[1].minX)
                    for tile in layer.tiles {
                        XCTAssertGreaterThanOrEqual(tile.frame.height, viewport.height - 0.01)
                        XCTAssertLessThan(1 - tile.colorBlendFactor, 0.60)
                        XCTAssertNotNil(tile.texture)
                    }
                    if let initialX {
                        if progress == 100 { XCTAssertEqual(frames[0].minX, initialX - 22, accuracy: 0.01) }
                        if progress == 0 { XCTAssertEqual(frames[0].minX, initialX, accuracy: 0.01) }
                    } else { initialX = frames[0].minX }
                }
            }
        }
    }


    private struct MapRNG: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    private func referenceTrackComponents(_ objects: [EditorObject]) -> [[Int]] {
        var remaining = objects.indices.filter { [.platform, .speed].contains(objects[$0].kind) }
        var components: [[Int]] = []
        while let seed = remaining.popLast() {
            var queue = [seed], cursor = 0
            while cursor < queue.count {
                let a = objects[queue[cursor]].bounds
                remaining.removeAll { index in
                    let b = objects[index].bounds
                    let dx = max(a.minX, b.minX) - min(a.maxX, b.maxX)
                    let dy = max(a.minY, b.minY) - min(a.maxY, b.maxY)
                    guard max(dx, dy) <= 0.000001, min(dx, dy) < -0.000001 else { return false }
                    queue.append(index)
                    return true
                }
                cursor += 1
            }
            components.append(queue.sorted())
        }
        return components.sorted { $0[0] < $1[0] }
    }

    func testStarRail778ASeparatesMixedGroupsAtEditorZoom() throws {
        // 還原星軌 778A 綠圈的 4 個加速接 8 個平台，切在第六格。
        let row = (0..<12).map { i -> EditorObject in
            let x = 4470 + CGFloat(i) * 60 + (i < 6 ? 0 : 1.875)
            return EditorObject(kind: i < 4 ? .speed : .platform, position: CGPoint(x: x, y: 370), size: 20)
        }
        XCTAssertEqual(TrackConnectivity.components(in: row).map(\.count), [6, 6])
        let frames = TrackConnectivity.displayBounds(in: row)
        XCTAssertEqual(Set(frames.keys), [row[5].id, row[6].id])
        let left = try XCTUnwrap(frames[row[5].id])
        let right = try XCTUnwrap(frames[row[6].id])
        XCTAssertGreaterThanOrEqual((right.minX - left.maxX) * 0.48, 6)
        XCTAssertEqual(left.minX, row[5].bounds.minX)
        XCTAssertEqual(right.maxX, row[6].bounds.maxX)
        XCTAssertEqual(left.height, row[5].bounds.height)
        XCTAssertEqual(row[6].bounds.minX - row[5].bounds.maxX, 1.875)
        XCTAssertEqual(TrackConnectivity.displayBounds(in: Array(row.reversed())), frames)
    }

    func testTrackDisplayPreservesCornersHazardsAndConnectedBridge() {
        func tile(_ x: CGFloat, _ y: CGFloat, _ kind: EditorObjectKind = .platform) -> EditorObject {
            EditorObject(kind: kind, position: CGPoint(x: x, y: y), size: 20)
        }
        let pair = [tile(30, 10), tile(91.875, 10, .speed)]
        XCTAssertTrue(TrackConnectivity.displayBounds(in: pair + [tile(60, 30)]).isEmpty)
        let offset = [pair[0], tile(91.875, 10.5), tile(91.875, -9.5)]
        let frames = TrackConnectivity.displayBounds(in: offset)
        XCTAssertEqual(frames[pair[0].id]?.width, 53.9375)
        XCTAssertEqual(frames[offset[1].id]?.minX, 67.9375)
        let staggered = [tile(30, 30), tile(90, 20), tile(91.875, 41), tile(28.125, 9)]
        let staggeredFrames = TrackConnectivity.displayBounds(in: staggered)
        XCTAssertNil(staggeredFrames[staggered[0].id])
        XCTAssertNil(staggeredFrames[staggered[1].id])
        let stack = [tile(30, 30), tile(85, 50), tile(91.875, 20)]
        XCTAssertNil(TrackConnectivity.displayBounds(in: stack)[stack[0].id])
        XCTAssertTrue(TrackConnectivity.displayBounds(in: [tile(30, 10), tile(91, 30)]).isEmpty)
        XCTAssertTrue(TrackConnectivity.displayBounds(in: [tile(30, 10), tile(71, 10, .hazard)]).isEmpty)
        XCTAssertTrue(TrackConnectivity.displayBounds(in: [tile(30, 10), tile(150, 10)]).isEmpty)
    }

    func testTrackComponentsJoinEdgesAcrossMaterialsButExcludeCorners() {
        let a = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 20))
        let b = EditorObject(kind: .speed, position: CGPoint(x: 180, y: 60))
        let c = EditorObject(kind: .platform, position: CGPoint(x: 180, y: 100))
        let d = EditorObject(kind: .speed, position: CGPoint(x: 300, y: 140))
        let hazard = EditorObject(kind: .hazard, position: CGPoint(x: 380, y: 140))
        let isolated = EditorObject(kind: .platform, position: CGPoint(x: 460, y: 140))
        let edge = EditorObject(kind: .speed, position: CGPoint(x: 180, y: 59))
        XCTAssertEqual(TrackConnectivity.components(in: [a, edge]), [[0, 1]])
        XCTAssertEqual(TrackConnectivity.components(in: [c, d]), [[0], [1]])
        let objects = [a, b, c, d, hazard, isolated]
        XCTAssertEqual(referenceTrackComponents(objects), [[0], [1, 2], [3], [5]])
        XCTAssertEqual(TrackConnectivity.components(in: objects), referenceTrackComponents(objects))
        for (difficulty, maximum) in [(MapRecipe.Difficulty.easy, 10), (.normal, 8), (.hard, 6)] {
            XCTAssertFalse(difficulty.acceptsTrackComponents(in: objects))
            for count in 1...(maximum + 1) {
                let row = (0..<count).map {
                    EditorObject(kind: $0.isMultiple(of: 2) ? .platform : .speed,
                                 position: CGPoint(x: $0 * 60 + 30, y: 10), size: 20)
                }
                XCTAssertEqual(referenceTrackComponents(row).map(\.count), [count])
                XCTAssertEqual(difficulty.acceptsTrackComponents(in: row), (2...maximum).contains(count))
            }
        }
    }

    func testLegacyMapWithFullSizeSolidsRoundTripsAlongsideNewTiles() throws {
        let fixture = """
        {"formatVersion":1,"id":"00000000-0000-0000-0000-000000000001","name":"舊地圖",
        "mapSize":"S","canvasHeight":402,"updatedAt":0,"objects":[
        {"id":"00000000-0000-0000-0000-000000000002","kind":"平台","position":[420,382],"size":40},
        {"id":"00000000-0000-0000-0000-000000000003","kind":"加速方塊","position":[540,382],"size":40},
        {"id":"00000000-0000-0000-0000-000000000004","kind":"危險物","position":[640,382],"size":40},
        {"id":"00000000-0000-0000-0000-000000000005","kind":"Checkpoint","position":[420,350],"size":40,
        "respawnAnchor":{"supportID":"00000000-0000-0000-0000-000000000002","x":420,"gravity":1}}]}
        """
        var map = try JSONDecoder().decode(LevelDocument.self, from: Data(fixture.utf8))
        let oldObjects = map.objects
        XCTAssertEqual(oldObjects.prefix(3).map(\.bounds), [
            CGRect(x: 360, y: 362, width: 120, height: 40), CGRect(x: 480, y: 362, width: 120, height: 40),
            CGRect(x: 620, y: 362, width: 40, height: 40)
        ])
        XCTAssertEqual(oldObjects.last?.respawnAnchor?.supportID, oldObjects.first?.id)
        map.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 710, y: 392), size: 20))
        let reopened = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(map))
        XCTAssertEqual(reopened.id, map.id)
        XCTAssertEqual(reopened.formatVersion, 1)
        XCTAssertEqual(Array(reopened.objects.prefix(oldObjects.count)), oldObjects)
        XCTAssertEqual(reopened.objects.last?.bounds, CGRect(x: 680, y: 382, width: 60, height: 20))
    }

    func testGeneratedTrackGapsCannotBeRunAcross() throws {
        let viewport = CGSize(width: 874, height: 402)
        for difficulty in [MapDifficulty.easy, .normal, .hard] {
            var rng = MapRNG(state: 49)
            let recipe = MapRecipe(name: "缺口", players: 2, size: .xs, difficulty: difficulty)
            let map = try recipe.generate(viewport: viewport, parameters: .init(), using: &rng)
            let solids = map.objects.filter(\.kind.isSolid)
            var gaps = [CGFloat]()
            for row in Dictionary(grouping: solids, by: { $0.position.y }).values {
                let tiles = row.sorted { $0.position.x < $1.position.x }
                for (a, b) in zip(tiles, tiles.dropFirst()) where a.kind != .hazard && b.kind != .hazard {
                    let gap = b.bounds.minX - a.bounds.maxX
                    if gap > 0.000001 { gaps.append(gap) }
                }
            }
            let gap = try XCTUnwrap(gaps.min())
            XCTAssertGreaterThan(gap, 2 * RunSimulation.radius, "\(difficulty) 最小斷口")
            // 隔離最窄缺口，避免其他樓層或終點使測試誤判。
            let left = EditorObject(kind: .speed, position: CGPoint(x: 90, y: 150), size: 20)
            let right = EditorObject(kind: .platform, position: CGPoint(x: 150 + gap, y: 150), size: 20)
            let probe = LevelDocument(name: "斷口", objects: [left, right], canvasHeight: 300)
            for gravity in [CGFloat(1), -1] {
                var rules = GameParameters()
                rules.playerSpeed = 300
                let y = left.position.y - gravity * (10 + RunSimulation.radius)
                let start = StartConfiguration(position: CGPoint(x: 90, y: y), gravity: gravity)
                var run = try RunSimulation(level: probe, isPractice: true, start: start, parameters: rules)
                for _ in 0..<45 where run.grounded && run.position.x < right.position.x {
                    run.step(RunSimulation.tick)
                }
                XCTAssertFalse(run.grounded, "\(difficulty) 缺口 \(gap) 仍能平跑")
            }
        }
    }

    func testSeed49GeneratesPhysicalHalfSizeSolids() throws {
        let view = CGSize(width: 874, height: 402)
        for (difficulty, limit) in [(MapRecipe.Difficulty.easy, 10), (.normal, 8), (.hard, 6)] {
            var rng = MapRNG(state: 49)
            let recipe = MapRecipe(name: "半尺寸", players: 2, size: .xs, difficulty: difficulty)
            let map = try recipe.generate(viewport: view, parameters: .init(), using: &rng)
            XCTAssertEqual(map.generatedDifficulty, difficulty)
            let solids = map.objects.filter(\.kind.isSolid)
            XCTAssertEqual(Set(solids.map(\.kind)), [.platform, .speed, .hazard])
            XCTAssertTrue(solids.allSatisfy {
                $0.bounds.size == CGSize(width: $0.kind == .hazard ? 20 : 60, height: 20)
            })
            XCTAssertTrue(referenceTrackComponents(solids).allSatisfy { (2...limit).contains($0.count) })
            XCTAssertEqual(try map.startConfigurations(x: view.width / 2).count, 2)
            assertNoSolidOverlap(in: map, context: "\(difficulty), seed 49")
        }
    }

    private func backingTile(top: CGFloat, x: CGFloat = 90) -> EditorObject {
        EditorObject(kind: .platform, position: CGPoint(x: x, y: top + 10), size: 20)
    }

    func testOuterRailsDistinguishBackingSeamsFromPlayableOpenings() throws {
        let height: CGFloat = 300
        let radius = RunSimulation.radius
        for upper in [true, false] {
            for gap in [20, 2 * radius] {
                let innerDepth = 20 + gap
                let outer = backingTile(top: upper ? 0 : height - 20)
                let inner = backingTile(top: upper ? innerDepth : height - innerDepth - 20)
                let map = LevelDocument(name: "背板縫", objects: [outer, inner], canvasHeight: height)
                let playable = gap == 2 * radius
                XCTAssertEqual(outerRails(in: map)[upper ? 0 : 1], [playable ? outer.bounds : inner.bounds])
                let seamY = upper ? 20 + radius : height - 20 - radius
                let starts = try map.startConfigurations(x: inner.position.x)
                XCTAssertEqual(starts.filter { $0.position.y == seamY }.count, playable ? 2 : 0)
            }
        }
    }

    func testGeneratedRunwayHasNoBackingAcrossEntireOpening() throws {
        let view = CGSize(width: 874, height: 402)
        let x = LevelDocument.centeredStartX(viewportWidth: view.width)
        for (players, size, seed) in [(1, MapSizeOption.xs, UInt64(49)), (2, .xs, 7),
                                      (2, .xs, 19), (2, .xs, 49), (3, .xs, 49), (4, .large, 49)] {
            let recipe = MapRecipe(name: "起跑帶", players: players, size: size, difficulty: .normal)
            var rng = MapRNG(state: seed)
            let generated = try recipe.generate(viewport: view, parameters: .init(), using: &rng)
            let map = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(generated))
            let starts = try map.startConfigurations(x: x)
            let context = "\(players)人 \(size) seed \(seed)"
            XCTAssertEqual(starts.count, players, context)
            XCTAssertEqual(try map.runwayStarts(viewportWidth: view.width, isCancelled: { false }), starts, context)
            XCTAssertTrue(referenceTrackComponents(map.objects).allSatisfy { (2...8).contains($0.count) }, context)
            // 以實際出生面檢查整段，而非僅抽查起跑線所在的一欄。中央雙面台仍可站立。
            let opening = map.objects.filter {
                $0.kind.isSolid && $0.bounds.minX < x + RunSimulation.startRunwayDistance
            }
            let bottom = try XCTUnwrap(starts.map(\.position.y).max()) + RunSimulation.radius
            XCTAssertFalse(opening.contains { $0.bounds.maxY > bottom + 20.001 }, context)
            if players.isMultiple(of: 2) {
                let top = try XCTUnwrap(starts.map(\.position.y).min()) - RunSimulation.radius
                XCTAssertFalse(opening.contains { $0.bounds.minY < top - 20.001 }, context)
            }
        }
    }

    func testCompactSingleRowRunwayRetainsHardLandingSpace() throws {
        let view = CGSize(width: 874, height: 402)
        for players in 1...3 {
            let recipe = MapRecipe(name: "起點退階", players: players, size: .xs, difficulty: .hard)
            for seed: UInt64 in [0, 2, 10] {
                var rng = MapRNG(state: seed)
                let map = try recipe.generate(viewport: view, parameters: .init(), using: &rng)
                let sections = LowToleranceScan(map: map, startX: 437).sections
                XCTAssertTrue(LowTolerancePolicy(size: .xs, difficulty: .hard).permits(sections, startX: 437))
                XCTAssertEqual(try map.startConfigurations(x: 437).count, players)
            }
        }
    }

    func testMovedRunwayTileRegainsBothSpawnFaces() throws {
        var tile = backingTile(top: 140)
        tile.spawnFace = .bottom
        let generated = LevelDocument(name: "起跑外軌", objects: [tile], canvasHeight: 300)
        XCTAssertEqual(try generated.startConfigurations(x: 90).map(\.gravity), [-1])
        tile.position.x += 1
        let nudged = LevelDocument(name: "微調", objects: [tile], canvasHeight: 300)
        XCTAssertEqual(try nudged.startConfigurations(x: 90).map(\.gravity), [-1])
        tile.position.y += 15
        tile.position.x += 58
        tile = try XCTUnwrap([tile].fittingMapHeight(from: 300, to: 402).first)
        XCTAssertEqual(tile.spawnFace, .bottom)
        tile.position.x += 1
        let edited = LevelDocument(name: "移動", objects: [tile], canvasHeight: 402)
        XCTAssertEqual(Set(try edited.startConfigurations(x: 150).map(\.gravity)), [-1, 1])
    }

    func testHandDrawnFloatingRunwayStillAllowsBothFaces() throws {
        let map = LevelDocument(name: "手繪", objects: [backingTile(top: 140)], canvasHeight: 300)
        XCTAssertEqual(Set(try map.startConfigurations(x: 90).map(\.gravity)), [-1, 1])
    }

    func testPlayableShortTrackSeamsRemainTheSameRouteSurface() throws {
        for gap in [CGFloat(1.875), 2 * RunSimulation.radius] {
            let first = EditorObject(kind: .platform, position: CGPoint(x: 90, y: 250), size: 20)
            let second = EditorObject(kind: .platform, position: CGPoint(x: 150 + gap, y: 250), size: 20)
            let map = LevelDocument(name: "跑面短縫", objects: [first, second], mapSize: .xs, canvasHeight: 300)
            let support = try XCTUnwrap(PlayabilityAnalyzer.SupportMap(level: map, shouldStop: { false }))
            let y = first.bounds.minY - RunSimulation.radius
            let a = StartConfiguration(position: CGPoint(x: first.position.x, y: y), gravity: 1)
            let b = StartConfiguration(position: CGPoint(x: second.position.x, y: y), gravity: 1)
            var left = try RunSimulation(level: map, isPractice: true, start: a)
            let right = try RunSimulation(level: map, isPractice: true, start: b)
            let leftContact = support.contact(left, fromX: left.position.x)
            let rightContact = support.contact(right, fromX: right.position.x)
            guard case .surface = leftContact, case .surface = rightContact else {
                return XCTFail("兩側皆須確認實際支撐面")
            }
            XCTAssertEqual(referenceTrackComponents(map.objects), [[0], [1]])
            if gap < 2 * RunSimulation.radius {
                XCTAssertEqual(leftContact, rightContact)
                for _ in 0..<100 where left.position.x < b.position.x {
                    let x = left.position.x
                    left.step(RunSimulation.tick)
                    XCTAssertTrue(left.grounded)
                    XCTAssertFalse(left.isBlocked)
                    XCTAssertEqual(support.contact(left, fromX: x), leftContact)
                }
                XCTAssertGreaterThanOrEqual(left.position.x, b.position.x)
            } else {
                XCTAssertNotEqual(leftContact, rightContact)
            }
        }
    }

    func testShortTrackSeamDoesNotMergeDifferentHeightsOrSides() throws {
        let first = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 260))
        let placements: [(CGFloat, CGFloat)] = [(259.375, 1), (260, -1)]
        for (y, gravity) in placements {
            let second = EditorObject(kind: .platform, position: CGPoint(x: 181.875, y: y))
            let map = LevelDocument(name: "異高異側短縫", objects: [first, second], mapSize: .xs, canvasHeight: 300)
            let supports = try XCTUnwrap(PlayabilityAnalyzer.SupportMap(level: map, shouldStop: { false }))
            func contact(on tile: EditorObject, gravity: CGFloat) throws -> PlayabilityAnalyzer.SupportContact {
                let face = gravity > 0 ? tile.bounds.minY : tile.bounds.maxY
                let start = StartConfiguration(position: CGPoint(x: tile.position.x,
                                                                  y: face - gravity * RunSimulation.radius),
                                               gravity: gravity)
                let run = try RunSimulation(level: map, isPractice: true, start: start)
                return supports.contact(run, fromX: run.position.x)
            }
            let left = try contact(on: first, gravity: 1)
            let right = try contact(on: second, gravity: gravity)
            guard case .surface = left, case .surface = right else {
                return XCTFail("兩個落點都應有支撐")
            }
            XCTAssertNotEqual(left, right)
        }
    }

    func testOppositeIslandCanBlockBeforeTheCurrentSupportEnds() throws {
        let rail = EditorObject(kind: .platform, position: CGPoint(x: 1249.5, y: 100))
        let island = EditorObject(kind: .platform, position: CGPoint(x: 1380, y: 150))
        let column = EditorObject(kind: .hazard, position: CGPoint(x: 1340, y: 110))
        for obstacle in [island, column] {
            for railY: CGFloat in [rail.position.y, 40] {
                var support = rail
                support.position.y = railY
                let start = StartConfiguration(position: CGPoint(x: 1250, y: support.bounds.maxY + RunSimulation.radius),
                                               gravity: -1)
                let map = LevelDocument(name: "對側障礙接近區", objects: [support, obstacle],
                                        mapSize: .xs, canvasHeight: 300)
                var run = try RunSimulation(level: map, isPractice: true, start: start)
                for _ in 0..<60 where !run.isBlocked && run.position.x < 1320 { run.step(RunSimulation.tick) }
                if railY == rail.position.y {
                    XCTAssertTrue(run.grounded)
                    XCTAssertTrue(run.isBlocked)
                    XCTAssertEqual(run.position.x, obstacle.bounds.minX - RunSimulation.radius, accuracy: 0.001)
                } else {
                    XCTAssertFalse(run.isBlocked)
                    XCTAssertGreaterThanOrEqual(run.position.x, 1320)
                }
            }
        }
    }

    // 只用於缺口造型：由四個實際位置證明同材質支撐鋪滿外框。
    private func floatingPlatforms(in map: LevelDocument) -> [EditorObject] {
        let tracks = map.objects.filter { [.platform, .speed].contains($0.kind) && $0.size == 20 }
        let columns = Dictionary(grouping: tracks, by: { $0.position.x })
        return tracks.compactMap { topLeft in
            let x = topLeft.position.x, y = topLeft.position.y
            let corners = [CGPoint(x: x, y: y + 20), CGPoint(x: x + 60, y: y), CGPoint(x: x + 60, y: y + 20)]
            guard corners.allSatisfy({ point in
                columns[point.x, default: []].contains { $0.position.y == point.y && $0.kind == topLeft.kind }
            }) else { return nil }
            return EditorObject(kind: topLeft.kind, position: CGPoint(x: x + 30, y: y + 10), size: 40)
        }
    }

    private func interiorRows(in map: LevelDocument, groups: [[Int]], runwayEnd: CGFloat)
        -> [(tracks: [EditorObject], stop: EditorObject?)] {
        let solids = map.objects.filter(\.kind.isSolid)
        let hazardsByRight = Dictionary(grouping: solids.filter { $0.kind == .hazard }, by: { $0.bounds.maxX })
        guard let finish = map.objects.first(where: { $0.kind == .finish }) else { return [] }
        var columns: [Int: [CGRect]] = [:]
        for tile in solids where tile.kind != .hazard {
            let b = tile.bounds
            for column in Int(b.minX / 120)...Int(b.maxX / 120) {
                columns[column, default: []].append(b)
            }
        }
        return groups.compactMap { group in
            let row = group.map { map.objects[$0] }.sorted { $0.position.x < $1.position.x }
            guard row.count >= 2, let first = row.first, let last = row.last,
                  first.bounds.minX >= runwayEnd, last.bounds.maxX <= finish.position.x - 120,
                  zip(row, row.dropFirst()).allSatisfy({ a, b in
                      a.bounds.maxX == b.bounds.minX && a.position.y == b.position.y
                  }) else { return nil }
            // 由實體位置判斷：整排的每一塊都在上下跑面之間，不能是外軌或雙層缺口浮台。
            guard row.allSatisfy({ tile in
                let b = tile.bounds
                let neighbors = columns[Int(b.midX / 120), default: []].filter {
                    $0.minX <= b.midX && b.midX < $0.maxX && $0 != b
                }
                return neighbors.contains { $0.maxY <= b.minY - 40 } &&
                    neighbors.contains { $0.minY >= b.maxY + 40 } &&
                    neighbors.allSatisfy { $0.maxY <= b.minY - 40 || $0.minY >= b.maxY + 40 }
            }) else { return nil }
            let stop = hazardsByRight[last.bounds.maxX, default: []].first {
                $0.bounds.minX >= last.bounds.minX &&
                    ($0.bounds.maxY == last.bounds.minY || $0.bounds.minY == last.bounds.maxY)
            }
            return (row, stop)
        }
    }

    private func boostSlots(in map: LevelDocument, viewport: CGSize, players: Int, context: String = "") -> [CGFloat] {
        let offset = players.isMultiple(of: 2) ? 0 :
            (viewport.width / 2 + RunSimulation.radius + 2).truncatingRemainder(dividingBy: 120)
        let rails = outerRails(in: map, runwayEnd: viewport.width / 2 + 200)
        let upperFaces = Dictionary(grouping: rails[0], by: \.midX)
        let lowerFaces = Dictionary(grouping: rails[1], by: \.midX)
        let openingCenters: [[CGFloat: CGFloat]] = rails.enumerated().map { side, rail in
            guard let first = rail.first else { return [:] }
            let shift = side == 0 ? offset : 0
            let firstCenter = ((first.minX - shift) / 120).rounded() * 120 + shift + 30
            var centers = [first.midX: firstCenter]
            // 背填較厚時，起跑段累積的實體縫會超過半欄；從實際相鄰欄依序計數。
            for (index, pair) in zip(rail, rail.dropFirst()).enumerated() {
                guard shortJoin(pair.0.maxX, pair.1.minX) else { break }
                centers[pair.1.midX] = firstCenter + CGFloat(index + 1) * 60
            }
            return centers
        }
        var halves: [CGFloat: Set<CGFloat>] = [:]
        let middle = interiorRows(in: map, groups: TrackConnectivity.components(in: map.objects),
                                  runwayEnd: viewport.width / 2 + 200)
        let middleIDs = Set(middle.flatMap { $0.tracks.map(\.id) })
        for tile in map.objects where tile.kind == .speed && !middleIDs.contains(tile.id) {
            // 浮台有上下兩層；實際同欄只計一次。垂直方向辨認原格線，避免取到對側錯位格。
            let onUpper = upperFaces[tile.position.x, default: []].contains(tile.bounds)
            let onLower = lowerFaces[tile.position.x, default: []].contains(tile.bounds)
            let upper = onUpper || (!onLower &&
                rails[1].contains { $0.minX <= tile.position.x && tile.position.x < $0.maxX })
            let shift = upper ? offset : 0
            let opening = onUpper || onLower ? openingCenters[upper ? 0 : 1][tile.position.x] : nil
            let x = opening ?? (((tile.position.x - 30 - shift) / 60).rounded() * 60 + 30 + shift)
            let macro = floor((x - shift) / 120) * 120 + 60 + shift
            halves[macro, default: []].insert(x)
        }
        let malformed = halves.filter { $0.value.count != 2 }.keys.sorted().map {
            "\($0): \(halves[$0, default: []].sorted())"
        }
        XCTAssertTrue(malformed.isEmpty, "\(context) 每個加速欄都須包含兩個實體跑面：\(malformed)")
        return halves.keys.sorted()
    }

    func testBoostLengthDistribution() {
        var rng = MapRNG(state: 49)
        var counts: [Int: Int] = [:]
        for _ in 0..<15_000 {
            counts[MapRecipe.boostLength(using: &rng), default: 0] += 1
        }
        XCTAssertEqual(Set(counts.keys), Set(1...4))
        XCTAssertEqual(counts[1, default: 0], 3000, accuracy: 250)
        for length in 2...4 {
            XCTAssertEqual(counts[length, default: 0], 4000, accuracy: 250)
        }
    }

    func testFourBlockBoostsCrossIslandsAndStaySeparated() throws {
        var rng = StartBranchRNG(Array(repeating: UInt64.max, count: 64))
        let recipe = MapRecipe(name: "連續加速", players: 4, size: .xs, difficulty: .hard)
        let rules = GameParameters(playerSpeed: 210, singleWorldSpeed: 205, multiplayerWorldSpeed: 195)
        let map = try recipe.generate(viewport: CGSize(width: 874, height: 402), parameters: rules, using: &rng)
        let view = CGSize(width: 874, height: 402)
        XCTAssertEqual(boostSlots(in: map, viewport: view, players: 4),
                       [780, 900, 1020, 1140, 1380, 1500, 1620, 1740])
        let firstRun = map.objects.filter { $0.kind == .speed && $0.position.x < 1200 }
        XCTAssertGreaterThan(Set(firstRun.map { $0.position.y }).count, 1)
    }

    func testCompactDifficultyTemplatesAndBoostGroups() throws {
        let viewport = CGSize(width: 874, height: 402)
        var previousHazards = 0
        for (difficulty, expectedGaps) in [(MapRecipe.Difficulty.easy, 2), (.normal, 3), (.hard, 4)] {
            var rng = MapRNG(state: 49)
            let recipe = MapRecipe(name: "模板", players: 2, size: .xs, difficulty: difficulty)
            let map = try recipe.generate(viewport: viewport, parameters: .init(), using: &rng)
            let tiles = floatingPlatforms(in: map)
            let rails = outerRails(in: map)
            var gaps: [(column: Int, upper: Bool)] = []
            for column in 0..<16 {
                let x = CGFloat(column * 120 + 60)
                for side in rails.indices where !rails[side].contains(where: { $0.minX < x + 10 && x - 10 < $0.maxX }) {
                    gaps.append((column, side == 0))
                }
            }
            XCTAssertEqual(gaps.count, expectedGaps)
            for (a, b) in zip(gaps, gaps.dropFirst()) { XCTAssertNotEqual(a.upper, b.upper) }

            let speeds = boostSlots(in: map, viewport: viewport, players: 2)
            XCTAssertFalse(speeds.isEmpty)
            var run = 1
            for (a, b) in zip(speeds, speeds.dropFirst()) {
                let distance = b - a
                XCTAssertTrue(distance == 120 || distance >= 240)
                run = distance == 120 ? run + 1 : 1
                XCTAssertLessThanOrEqual(run, 4)
            }

            let hazards = map.objects.filter { $0.kind == .hazard }
            XCTAssertGreaterThan(hazards.count, previousHazards)
            previousHazards = hazards.count
            guard difficulty != .easy else { continue }
            let islands = gaps.compactMap { gap in
                tiles.first { tile in
                    let depth = gap.upper ? tile.position.y : viewport.height - tile.position.y
                    return tile.position.x == CGFloat(gap.column * 120 + 60) && (depth == 100 || depth == 140)
                }
            }
            XCTAssertEqual(islands.count, expectedGaps)
            XCTAssertGreaterThan(Set(islands.map { $0.position.y }).count, 1)
            XCTAssertTrue(islands.allSatisfy { $0.bounds.width == 120 && $0.bounds.minX >= 637 })
            let hasDeepIsland = islands.contains { tile in
                tile.bounds.minY == 80 || viewport.height - tile.bounds.maxY == 80
            }
            XCTAssertTrue(hasDeepIsland)
            XCTAssertTrue(hazards.allSatisfy { $0.bounds.size == CGSize(width: 20, height: 20) })
            let columns = Dictionary(grouping: hazards, by: { $0.position.x })
            let height = difficulty == .hard ? 3 : 2
            XCTAssertTrue(columns.contains { x, stack in
                let ys = stack.map { $0.position.y }.sorted()
                return ys.count == 2 * height && zip(ys, ys.dropFirst()).allSatisfy { $1 - $0 == 20 }
                    && hazards.contains { abs($0.position.x - x) == 20 && ys.contains($0.position.y) }
            })
        }
    }

    func testGeneratedTerrainMovesRunwaysAndKeepsClearChannels() throws {
        // 保留五個固定種子；由成圖辨識每個區段，不再假設整張圖只有同一種地形。
        var seedsByChoice: [Int: UInt64] = [:]
        for seed in UInt64(0)..<64 {
            var rng = MapRNG(state: seed)
            let choice = try XCTUnwrap((0..<5).randomElement(using: &rng))
            if seedsByChoice[choice] == nil { seedsByChoice[choice] = seed }
        }

        var observed = Set<MapRecipe.Terrain>()
        for choice in 0..<5 {
            let seed = try XCTUnwrap(seedsByChoice[choice])
            let players = choice.isMultiple(of: 2) ? 1 : 2
            let viewport = CGSize(width: 874, height: choice == 1 ? 300 : 402)
            let recipe = MapRecipe(name: "連續地形", players: players, size: .small, difficulty: .easy)
            var rng = MapRNG(state: seed)
            let map = try recipe.generate(viewport: viewport, parameters: .init(), using: &rng)
            let context = "seed=\(seed), \(players)人, \(viewport.height)pt"
            assertNoSolidOverlap(in: map, context: context)
            XCTAssertEqual(try map.startConfigurations(x: viewport.width / 2).count, players, context)

            let finish = try XCTUnwrap(map.objects.first { $0.kind == .finish })
            let playable = (viewport.width / 2 + 200)..<(finish.position.x - 120)
            observed.formUnion(visualTerrain(in: map, rails: outerRails(in: map), playable: playable).sections.keys)
        }
        XCTAssertEqual(observed, [.narrowing, .shift, .channel(upper: true), .channel(upper: false),
                                  .stairs(upper: true), .stairs(upper: false)])
    }

    func testMediumReferenceSeedsHaveVisibleTerrain() throws {
        let viewport = CGSize(width: 874, height: 402)
        var observed = Set<MapRecipe.Terrain>()
        for difficulty in [MapRecipe.Difficulty.normal, .hard] {
            for seed in [49, 56, 64] {
                let recipe = MapRecipe(name: "參考圖尺度", players: 4, size: .medium, difficulty: difficulty)
                var rng = MapRNG(state: UInt64(seed))
                let map = try recipe.generate(viewport: viewport, parameters: .init(), using: &rng)
                let finish = try XCTUnwrap(map.objects.first { $0.kind == .finish })
                let playable = (viewport.width / 2 + 200)..<(finish.position.x - 120)
                let report = visualTerrain(in: map, rails: outerRails(in: map), playable: playable)
                let context = "\(difficulty) seed \(seed): 覆蓋 \(report.coverage)，深度 \(report.deepest)，" +
                    "退階深度 \(report.deepestRetreat)，未覆蓋最長 \(report.longestFlat)，\(report.sections.mapValues(\.count))"
                XCTAssertGreaterThanOrEqual(report.coverage, difficulty == .hard ? 0.8 : 0.7, context)
                XCTAssertGreaterThanOrEqual(report.deepest, 100, context)
                XCTAssertLessThanOrEqual(report.deepest, 200, context)
                if difficulty == .hard { XCTAssertGreaterThanOrEqual(report.deepestRetreat, 100, context) }
                XCTAssertGreaterThan(report.rising, 0, context)
                XCTAssertGreaterThan(report.falling, 0, context)
                observed.formUnion(report.sections.keys)
            }
        }
        XCTAssertEqual(observed, [.narrowing, .shift, .channel(upper: true), .channel(upper: false),
                                  .stairs(upper: true), .stairs(upper: false)])
    }

    func testDeadBranchPolicyUsesUniqueGeometryAndActualStartCenter() {
        typealias Chute = DeadBranchAnalyzer.BoundaryChute
        let startX = LevelDocument.centeredStartX(viewportWidth: 874)
        XCTAssertEqual(DeadBranchPolicy.minimumDistance, 8000)
        let left = startX + 8000 - 40
        let upper = Chute(left: left, upper: true)
        let lower = Chute(left: left, upper: false)
        for (difficulty, limits) in [(MapRecipe.Difficulty.easy, [0, 0, 0, 0, 0]),
                                     (.normal, [0, 0, 1, 3, 3]), (.hard, [0, 1, 2, 4, 4])] {
            for (size, limit) in zip([MapSizeOption.xs, .small, .medium, .large, .extraLarge], limits) {
                let policy = DeadBranchPolicy(size: size, difficulty: difficulty)
                let branches = (0...limit).map { Chute(left: left + CGFloat($0 * 120), upper: true) }
                XCTAssertEqual(policy.maximumCount, limit)
                // 配額是上限，零條至上限都允許。
                for count in 0...limit {
                    XCTAssertTrue(policy.permits(Set(branches.prefix(count)), startX: startX))
                }
                XCTAssertFalse(policy.permits(Set(branches), startX: startX))
            }
        }
        let normal = DeadBranchPolicy(size: .large, difficulty: .normal)
        XCTAssertEqual(Set([upper, upper, lower]).count, 2)
        XCTAssertTrue(normal.permits([upper, lower], startX: startX))
        XCTAssertTrue(normal.permits([upper], startX: startX))
        XCTAssertFalse(normal.permits([upper], startX: startX + 0.01))
        XCTAssertTrue(normal.permits([upper], startX: startX - 0.01))
    }

    func testBoundaryChuteUsesReachablePhysicsAndPlainDropDoesNotCount() throws {
        let height: CGFloat = 402
        let width: CGFloat = 874
        let left: CGFloat = 840
        let startX = LevelDocument.centeredStartX(viewportWidth: width)
        var witnessed = Set<DeadBranchAnalyzer.BoundaryChute>()
        for upper in [true, false] {
            let chute = DeadBranchAnalyzer.BoundaryChute(left: left, upper: upper)
            func y(_ depth: CGFloat, upper: Bool) -> CGFloat { upper ? depth : height - depth }
            var objects: [EditorObject] = []
            for side in [true, false] {
                for x in stride(from: CGFloat(60), to: 1920, by: 120) where side != upper || x != left + 60 {
                    objects.append(EditorObject(kind: .platform, position: CGPoint(x: x, y: y(20, upper: side))))
                }
            }
            objects.append(EditorObject(kind: .finish, position: CGPoint(x: 1750, y: height / 2), spansMapHeight: true))
            let plain = LevelDocument(name: "普通缺口", objects: objects, mapSize: .xs, canvasHeight: height)
            var trap = plain
            for (x, depth) in [(left + 20, CGFloat(20)), (left + 100, 20), (left + 100, 60)] {
                trap.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: x, y: y(depth, upper: upper))))
            }
            let starts = try plain.startConfigurations(x: startX)
            let start = try XCTUnwrap(starts.first { $0.gravity == (upper ? -1 : 1) })
            func initial(in map: LevelDocument) throws -> RunSimulation {
                try RunSimulation(level: map, start: start, initialViewportWidth: width)
            }
            var safe = try initial(in: plain)
            var flipTick = 0
            while safe.position.x < left - 150 && safe.status == .running {
                safe.step(RunSimulation.tick)
                flipTick += 1
            }
            XCTAssertTrue(safe.grounded)
            safe.flip()
            var finishTick = flipTick
            while safe.status == .running && finishTick < 1800 {
                safe.step(RunSimulation.tick)
                finishTick += 1
            }
            XCTAssertEqual(safe.status, .won)
            let witness = RunWitness(flipTicks: [flipTick], finishTick: finishTick)
            // 20 點實體的雙柱必須鋪滿同一個 40 點入口；缺一塊即不能核准。
            var tiled = trap
            tiled.objects = trap.objects.flatMap { object -> [EditorObject] in
                guard object.kind == .hazard else { return [object] }
                return [-10.0, 10.0].flatMap { dx in
                    [-10.0, 10.0].map { dy in
                        EditorObject(kind: .hazard, position: CGPoint(x: object.position.x + dx,
                                                                       y: object.position.y + dy), size: 20)
                    }
                }
            }
            XCTAssertTrue(DeadBranchAnalyzer.coversBoundaryHazards(in: tiled, with: [chute], stopped: { false }))
            XCTAssertEqual(DeadBranchAnalyzer.witnessedChutes([chute], from: try initial(in: tiled),
                                                               witness: witness, stopped: { false }), [chute])
            let missing = try XCTUnwrap(tiled.objects.firstIndex { $0.kind == .hazard })
            tiled.objects.remove(at: missing)
            XCTAssertFalse(chute.matches(in: tiled))
            var missed = try initial(in: plain)
            for _ in 0..<720 where missed.status == .running { missed.step(RunSimulation.tick) }
            XCTAssertEqual(missed.status, .dead)
            XCTAssertFalse(chute.matches(in: plain))
            XCTAssertTrue(DeadBranchAnalyzer.witnessedChutes([chute], from: try initial(in: plain),
                                                             witness: witness, stopped: { false }).isEmpty)

            XCTAssertTrue(chute.matches(in: trap))
            XCTAssertFalse(DeadBranchAnalyzer.coversBoundaryHazards(in: trap, with: [], stopped: { false }))
            XCTAssertTrue(DeadBranchAnalyzer.coversBoundaryHazards(in: trap, with: [chute], stopped: { false }))
            let fromStart = try initial(in: trap)
            var replay = fromStart
            XCTAssertTrue(replay.replayToFinish(witness, isCancelled: { false }))
            let first = DeadBranchAnalyzer.witnessedChutes([chute], from: fromStart,
                                                          witness: witness, stopped: { false })
            XCTAssertEqual(first, [chute])
            witnessed.formUnion(first)
            witnessed.formUnion(DeadBranchAnalyzer.witnessedChutes([chute], from: fromStart,
                                                                   witness: witness, stopped: { false }))
            XCTAssertTrue(DeadBranchAnalyzer.witnessedChutes([chute], from: fromStart,
                                                             witness: witness, stopped: { true }).isEmpty)

            var fall = fromStart
            for _ in 0..<720 where fall.status == .running && !chute.containsEntry(fall) {
                fall.step(RunSimulation.tick)
            }
            XCTAssertTrue(chute.containsEntry(fall))
            XCTAssertFalse(fall.grounded)
            let gravity = fall.gravity
            for _ in 0..<40 where fall.status == .running {
                fall.flip()
                XCTAssertEqual(fall.gravity, gravity)
                fall.step(RunSimulation.tick)
            }
            XCTAssertEqual(fall.status, .dead)
            XCTAssertTrue(fall.playerBounds.minY < 0 || fall.playerBounds.maxY > height)

            // 跨口封板保留雙柱和槽內幾何，但擋住從地圖內進槽的唯一開口。
            var sealed = trap
            sealed.objects.append(EditorObject(kind: .hazard,
                                               position: CGPoint(x: left + 60, y: y(60, upper: upper))))
            XCTAssertTrue(chute.matches(in: sealed))
            XCTAssertTrue(DeadBranchAnalyzer.witnessedChutes([chute], from: try initial(in: sealed),
                                                             witness: witness, stopped: { false }).isEmpty)
        }
        XCTAssertEqual(witnessed.count, 2)
    }

    func testShallowIslandOutsideLandingCanBeFatalAndClearExitRejoinsRail() throws {
        let height: CGFloat = 402
        let width: CGFloat = 874
        let startX = LevelDocument.centeredStartX(viewportWidth: width)
        let radius = RunSimulation.radius
        for upper in [true, false] {
            func y(_ depth: CGFloat, upper: Bool) -> CGFloat { upper ? depth : height - depth }
            func fixture(exitDepth: CGFloat) -> LevelDocument {
                var objects: [EditorObject] = []
                for x in stride(from: CGFloat(60), to: 1920, by: 120) {
                    let depth: CGFloat = x == 900 ? 100 : (x < 900 ? 28 : exitDepth + 20)
                    objects.append(EditorObject(kind: .platform, position: CGPoint(x: x, y: y(depth, upper: upper))))
                    objects.append(EditorObject(kind: .platform, position: CGPoint(x: x, y: y(28, upper: !upper))))
                    if x < 600 {
                        objects.append(EditorObject(kind: .platform, position: CGPoint(x: x, y: height / 2)))
                    }
                }
                for (x, depth) in [(860, 140), (900, 140), (940, 140), (860, 180)] {
                    objects.append(EditorObject(kind: .hazard, position: CGPoint(
                        x: CGFloat(x), y: y(CGFloat(depth), upper: upper))))
                }
                objects.append(EditorObject(kind: .finish, position: CGPoint(x: 1750, y: height / 2),
                                            spansMapHeight: true))
                return LevelDocument(name: "QA 淺浮台", objects: objects, mapSize: .small, canvasHeight: height)
            }
            let span = CGRect(x: 840, y: upper ? 80 : height - 120, width: 120, height: 40)
            let landing = MapRecipe.OuterLanding(span: span, upper: upper)
            var obstructed = fixture(exitDepth: 10)
            obstructed.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 940, y: y(60, upper: upper))))
            XCTAssertFalse(MapRecipe.validatesOuterLandings([landing], in: obstructed))
            var checks = 0
            XCTAssertFalse(MapRecipe.validatesOuterLandings([landing], in: fixture(exitDepth: 10), stopped: {
                checks += 1
                return checks == 3
            }))
            XCTAssertEqual(checks, 3)
            for blocked in [true, false] {
                let map = fixture(exitDepth: blocked ? 40 : 10)
                XCTAssertEqual(MapRecipe.validatesOuterLandings([landing], in: map), !blocked)
                let starts = try map.startConfigurations(x: startX)
                XCTAssertEqual(starts.count, 4)
                let start = try XCTUnwrap(starts.first {
                    $0.gravity == (upper ? -1 : 1) && (upper ? $0.position.y : height - $0.position.y) == 62
                })
                var run = try RunSimulation(level: map, start: start, initialViewportWidth: width)
                for _ in 0..<350 where run.status == .running && run.position.x < 852 { run.step(RunSimulation.tick) }
                XCTAssertEqual(run.position.x, 852.5, accuracy: 0.000001)
                XCTAssertTrue(run.grounded)
                run.flip()
                for _ in 0..<20 where run.status == .running && !run.grounded { run.step(RunSimulation.tick) }
                XCTAssertTrue(run.grounded)
                XCTAssertEqual(run.gravity, upper ? 1 : -1)
                XCTAssertEqual(run.position.y, y(80 - radius, upper: upper), accuracy: 0.000001)
                XCTAssertGreaterThan(run.playerBounds.minX, 840, "落地時前軌已在身後")

                if blocked {
                    // 每個可翻轉 tick 都分岔，包括一直等在牆前。翻後若再附著，
                    // 就會有未枚舉的第二次合法輸入，不能把這條軌跡算作無解。
                    var flipCount = 0
                    var hitWall = false
                    for _ in 0..<900 where run.status == .running {
                        XCTAssertTrue(run.grounded)
                        if run.isBlocked {
                            hitWall = true
                            XCTAssertEqual(run.position.x, 946, accuracy: 0.000001)
                        }
                        var escape = run
                        escape.flip()
                        flipCount += 1
                        for _ in 0..<120 where escape.status == .running {
                            XCTAssertFalse(escape.grounded)
                            escape.step(RunSimulation.tick)
                        }
                        XCTAssertEqual(escape.status, .dead)
                        // 在牆前等待太久再翻也可能先被世界追上。
                        XCTAssertTrue(escape.playerBounds.minY < 0 || escape.playerBounds.maxY > height ||
                                      escape.playerBounds.maxX <= escape.visibleLeft)
                        run.step(RunSimulation.tick)
                    }
                    XCTAssertGreaterThan(flipCount, 1)
                    XCTAssertTrue(hitWall)
                    XCTAssertEqual(run.status, .dead)
                    XCTAssertLessThanOrEqual(run.playerBounds.maxX, run.visibleLeft)
                } else {
                    // 與失敗分支相同的起跑及落點；滑進回軌重疊區後才翻轉。
                    for _ in 0..<120 where run.status == .running && run.position.x < 966 {
                        run.step(RunSimulation.tick)
                        XCTAssertFalse(run.isBlocked)
                    }
                    XCTAssertTrue(run.grounded)
                    run.flip()
                    for _ in 0..<30 where run.status == .running && !run.grounded { run.step(RunSimulation.tick) }
                    XCTAssertTrue(run.grounded)
                    XCTAssertEqual(run.gravity, start.gravity)
                    XCTAssertEqual(run.position.y, y(50 + radius, upper: upper), accuracy: 0.000001)
                    for _ in 0..<720 where run.status == .running { run.step(RunSimulation.tick) }
                    XCTAssertEqual(run.status, .won)
                }
            }
        }
    }

    func testGeneratedHazardMasksAndLocalPhysics() throws {
        let viewport = CGSize(width: 874, height: 402)
        let radius = RunSimulation.radius
        let glyphs: [[String]: [Bool]] = [
            ["#.#", "###", "#.#"]: [true, false],
            ["###", "#.#", "###", "#.."]: [],
            ["###", "#.#", "###", "#.#"]: [false],
            ["###", "#.#", "###"]: [],
            ["####", "#..#", "####"]: []
        ]
        var observed = Set<[String]>()
        var holes = Set<Bool>()
        var stops = Set<EditorObjectKind>()
        var stairs = Set<Bool>()
        var columns = Set<Bool>()
        var hasPurePlatform = false
        let samples: [(MapSizeOption, MapRecipe.Difficulty, UInt64)] = [
            (.small, .easy, 49), (.small, .normal, 49), (.small, .hard, 49), (.small, .easy, 56),
            // 補上雙側單柱的實體場景，末幀翻轉檢查會改變原有種子的候選順序。
            (.large, .hard, 51),
            (.extraLarge, .normal, 49), (.extraLarge, .hard, 49), (.extraLarge, .easy, 49)
        ]
        for (size, difficulty, seed) in samples {
            let recipe = MapRecipe(name: "危險物造型", players: 4, size: size, difficulty: difficulty)
            var rng = MapRNG(state: seed)
            let map = try recipe.generate(viewport: viewport, parameters: .init(), using: &rng)
            let context = "\(size) / \(difficulty) / seed=\(seed)"
            assertNoSolidOverlap(in: map, context: context)
            try assertTerrainGeometry(in: map, recipe: recipe, viewport: viewport, context: context)
            let hazards = map.objects.filter { $0.kind == .hazard }
            let tracks = map.objects.filter { $0.kind == .platform || $0.kind == .speed }
            let rails = outerRails(in: map)

            func start(on support: CGRect, x: CGFloat, upper: Bool, in level: LevelDocument? = nil) throws -> RunSimulation {
                let y = upper ? support.maxY + radius : support.minY - radius
                return try RunSimulation(level: level ?? map,
                                         start: .init(position: CGPoint(x: x, y: y), gravity: upper ? -1 : 1),
                                         initialViewportWidth: viewport.width)
            }
            func step(_ run: inout RunSimulation, until stop: (RunSimulation) -> Bool) {
                for _ in 0..<480 where run.status == .running && !stop(run) { run.step(RunSimulation.tick) }
            }
            func rail(at x: CGFloat, upper: Bool) -> CGRect? {
                rails[upper ? 0 : 1].first { $0.minX <= x && x < $0.maxX }
            }
            func attached(_ run: RunSimulation, to support: CGRect, upper: Bool) -> Bool {
                let expectedY = upper ? support.maxY + radius : support.minY - radius
                return run.status == .running && run.grounded && run.gravity == (upper ? -1 : 1) &&
                    abs(run.position.y - expectedY) < 0.000001 &&
                    run.playerBounds.minX < support.maxX && run.playerBounds.maxX > support.minX
            }
            func exits(_ run: RunSimulation, beyond x: CGFloat, upper: Bool) -> Bool {
                run.playerBounds.minX >= x && rails[upper ? 0 : 1].contains {
                    attached(run, to: $0, upper: upper)
                }
            }
            func assertBypass(_ bounds: CGRect, upper: Bool) throws {
                let x = bounds.minX - 50
                let support = try XCTUnwrap(rail(at: x, upper: upper), "\(context): \(bounds) / upper=\(upper)")
                var pass = try start(on: support, x: x, upper: upper)
                step(&pass) { exits($0, beyond: bounds.maxX, upper: upper) }
                XCTAssertTrue(exits(pass, beyond: bounds.maxX, upper: upper), "\(context): \(bounds) / upper=\(upper)")
                let faces = rails[upper ? 0 : 1].filter { $0.maxX > x && $0.minX < pass.position.x }
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(faces.last).maxX, pass.position.x)
                for (a, b) in zip(faces, faces.dropFirst()) {
                    XCTAssertTrue(shortJoin(a.maxX, b.minX), "對側外軌須可全段直接通過")
                }
            }
            func assertFlipAcross(_ span: CGRect, fromUpper upper: Bool) throws {
                for lead in stride(from: CGFloat(50), through: 210, by: 10) {
                    let x = span.minX - lead
                    guard let support = rail(at: x, upper: upper) else { continue }
                    let face = upper ? support.maxY : support.minY
                    let body = CGRect(x: x - radius, y: upper ? face : face - 2 * radius,
                                      width: 2 * radius, height: 2 * radius)
                    guard !map.objects.contains(where: { $0.kind.isSolid && !body.intersection($0.bounds).isEmpty })
                    else { continue }
                    var run = try start(on: support, x: x, upper: upper)
                    XCTAssertTrue(attached(run, to: support, upper: upper))
                    run.flip()
                    step(&run) { $0.isBlocked || exits($0, beyond: span.maxX, upper: !upper) }
                    if !run.isBlocked && exits(run, beyond: span.maxX, upper: !upper) { return }
                }
                XCTFail("\(context): 無法從缺口前翻越 \(span)，upper=\(upper)")
            }
            func assertBay(_ bounds: CGRect, top: Bool, launch: EditorObjectKind?) throws {
                let mouth = top ? bounds.minY : bounds.maxY
                let shelf = CGRect(x: bounds.minX + 40, y: top ? mouth + 40 : mouth - 80, width: 40, height: 40)
                let slot = (bounds.minX + 40 + radius - 0.000001)...(bounds.minX + 80 - radius + 0.000001)
                for x in stride(from: bounds.minX + 80 - radius, through: bounds.minX - 210, by: -1) {
                    guard let support = rail(at: x, upper: top) else { continue }
                    let face = top ? support.maxY : support.minY
                    guard (top ? mouth - face : face - mouth) > 2 * radius else { continue }
                    let y = top ? face + radius : face - radius
                    let body = CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
                    guard !map.objects.contains(where: { $0.kind.isSolid && !body.intersection($0.bounds).isEmpty })
                    else { continue }
                    var level = map
                    if let launch {
                        level.objects = map.objects.map { tile in
                            guard [.platform, .speed].contains(tile.kind),
                                  support.insetBy(dx: -0.000001, dy: -0.000001).contains(tile.bounds) else { return tile }
                            return EditorObject(kind: launch, position: tile.position, size: tile.size)
                        }
                    }
                    var run = try start(on: support, x: x, upper: top, in: level)
                    if let launch, (run.forwardState.bonusSpeed > 0) != (launch == .speed) { continue }
                    let outside = top ? run.playerBounds.maxY < mouth : run.playerBounds.minY > mouth
                    XCTAssertTrue(outside)
                    run.flip()
                    step(&run) {
                        $0.position.x > slot.upperBound || $0.grounded
                    }
                    guard slot.contains(run.position.x), attached(run, to: shelf, upper: !top) else { continue }
                    if launch == .speed { XCTAssertGreaterThan(run.forwardState.bonusSpeed, 0) }
                    if launch == .platform { XCTAssertEqual(run.forwardState.bonusSpeed, 0) }
                    var wait = run
                    step(&wait) { $0.isBlocked }
                    XCTAssertTrue(wait.isBlocked && attached(wait, to: shelf, upper: !top))
                    for landing in [run, wait] {
                        var escape = landing
                        escape.flip()
                        step(&escape) { exits($0, beyond: bounds.maxX, upper: top) }
                        XCTAssertTrue(exits(escape, beyond: bounds.maxX, upper: top), "須從實際進槽的狀態翻回外軌")
                    }
                    step(&wait) { _ in false }
                    XCTAssertEqual(wait.status, .dead)
                    XCTAssertLessThanOrEqual(wait.playerBounds.maxX, wait.visibleLeft)
                    XCTAssertGreaterThanOrEqual(wait.playerBounds.minY, 0)
                    XCTAssertLessThanOrEqual(wait.playerBounds.maxY, map.canvasHeight)
                    return
                }
                XCTFail("未能從外部進入凹槽：\(bounds) / top=\(top) / \(String(describing: launch))")
            }

            // 缺軌決定浮台的側別；不能以柱貼到哪一面倒推出側別。
            let islands = floatingPlatforms(in: map).compactMap { track -> (track: EditorObject, upper: Bool)? in
                let x = track.bounds.midX
                guard track.bounds.width == 120 else { return nil }
                let hasUpper = rail(at: x, upper: true) != nil
                let hasLower = rail(at: x, upper: false) != nil
                let middle = map.canvasHeight / 2
                let onGapSide = hasLower ? track.position.y <= middle : track.position.y >= middle
                guard hasUpper != hasLower, onGapSide else { return nil }
                return (track, !hasUpper)
            }
            for component in hazardComponents(hazards) {
                let bounds = component.reduce(CGRect.null) { $0.union($1.bounds) }
                let rows = referenceMask(component, in: bounds)
                if let bays = glyphs[rows] {
                    observed.insert(rows)
                    for upper in [true, false] {
                        try assertBypass(bounds, upper: upper)
                    }
                    if rows[1].hasPrefix("#.") {
                        XCTAssertTrue(MapRecipe.isSealedHazardPocket(
                            at: CGPoint(x: bounds.midX, y: bounds.minY + 60), within: bounds,
                            solids: map.objects.filter { $0.kind.isSolid }.map(\.bounds)), "\(rows)")
                    }
                    for top in bays {
                        let kinds: [EditorObjectKind?] = [nil, .platform, .speed]
                        for kind in kinds {
                            try assertBay(bounds, top: top, launch: kind)
                        }
                    }
                    if rows == ["###", "#.#", "###", "#.."] {
                        let point = CGPoint(x: bounds.midX, y: bounds.minY + 120 + radius)
                        var run = try RunSimulation(level: map, start: .init(position: point, gravity: -1),
                                                     initialViewportWidth: viewport.width)
                        step(&run) { $0.position.x >= bounds.maxX + radius }
                        XCTAssertEqual(run.status, .running)
                        XCTAssertGreaterThanOrEqual(run.position.x, bounds.maxX + radius)
                    }
                }
                if rows == ["###"], !hasPurePlatform,
                   !tracks.contains(where: { !$0.bounds.intersection(bounds.insetBy(dx: 1, dy: -1)).isEmpty }) {
                    let upper = rail(at: bounds.midX, upper: true) == nil
                    for lead in stride(from: CGFloat(48), through: 210, by: 6) {
                        let x = bounds.midX - lead
                        guard let support = rail(at: x, upper: !upper) else { continue }
                        var run = try start(on: support, x: x, upper: !upper)
                        run.flip()
                        step(&run) {
                            attached($0, to: bounds, upper: upper) &&
                                (bounds.minX..<bounds.maxX).contains($0.position.x)
                        }
                        guard attached(run, to: bounds, upper: upper),
                              (bounds.minX..<bounds.maxX).contains(run.position.x) else { continue }
                        let gravity = run.gravity
                        run.flip()
                        XCTAssertEqual(run.gravity, -gravity)
                        step(&run) { exits($0, beyond: bounds.maxX, upper: !upper) }
                        XCTAssertTrue(exits(run, beyond: bounds.maxX, upper: !upper))
                        try assertBypass(bounds, upper: !upper)
                        hasPurePlatform = true
                        break
                    }
                }
                for (track, upper) in islands {
                    let innerClearance = upper ? bounds.minY - track.bounds.maxY : track.bounds.minY - bounds.maxY
                    let outerClearance = upper ? track.bounds.minY - bounds.maxY : bounds.minY - track.bounds.maxY
                    let edgeDepth = upper ? track.bounds.minY : map.canvasHeight - track.bounds.maxY
                    let depthRows = upper ? rows : Array(rows.reversed())
                    let isStairs = depthRows == ["###", ".##", "..#"]
                    let isColumn = depthRows == ["#", "#"]
                    if bounds.midX == track.bounds.midX, isStairs || isColumn,
                       innerClearance == 20 ||
                        (outerClearance >= 0 && outerClearance == min(20, edgeDepth - bounds.height)) {
                        try assertBypass(track.bounds, upper: !upper)
                        try assertFlipAcross(track.bounds, fromUpper: upper)
                        if isStairs { stairs.insert(upper) }
                        if isColumn { columns.insert(upper) }
                    }
                    // 洞的右柱也可能貼到浮台，但貼的是外側。尾擋必須貼玩家走的內面。
                    guard (rows == ["#", "#"] || rows == ["#"]),
                           bounds.maxX == track.bounds.maxX,
                           innerClearance == 0 else { continue }
                    let approach = try start(on: track.bounds, x: track.bounds.minX + 16, upper: upper)
                    var idle = approach
                    step(&idle) { $0.isBlocked }
                    XCTAssertTrue(idle.isBlocked && attached(idle, to: track.bounds, upper: upper))
                    XCTAssertEqual(idle.playerBounds.maxX, bounds.minX, accuracy: 0.000001)
                    XCTAssertEqual(approach.forwardState.bonusSpeed > 0, track.kind == .speed)
                    var escape = approach
                    escape.flip()
                    step(&escape) { $0.isBlocked || exits($0, beyond: track.bounds.maxX, upper: !upper) }
                    XCTAssertFalse(escape.isBlocked, "\(context): 尾擋 \(bounds)")
                    XCTAssertTrue(exits(escape, beyond: track.bounds.maxX, upper: !upper),
                                  "\(context): 尾擋 \(bounds)")
                    idle.flip()
                    step(&idle) { exits($0, beyond: track.bounds.maxX, upper: !upper) }
                    XCTAssertTrue(exits(idle, beyond: track.bounds.maxX, upper: !upper),
                                  "\(context): 撞上尾擋後仍能翻離 \(bounds)")
                    try assertBypass(track.bounds, upper: !upper)
                    stops.insert(track.kind)
                }
            }
            for branch in boundaryChutes(in: map) {
                let left = branch.left
                let upper = branch.upper
                let edge = upper ? 0 : viewport.height
                XCTAssertTrue(branch.matches(in: map), context)
                XCTAssertTrue(size == .extraLarge && difficulty != .easy, context)
                XCTAssertNil(rail(at: left + 60, upper: upper))
                let approach = try XCTUnwrap(rail(at: left - 50, upper: upper))
                var drop = try start(on: approach, x: left - 50, upper: upper)
                step(&drop) { $0.position.x > left + 120 }
                XCTAssertEqual(drop.status, .dead)
                XCTAssertLessThan(abs(drop.position.y - edge), radius)
                XCTAssertGreaterThanOrEqual(drop.position.x, left + 40 + radius)
                XCTAssertLessThanOrEqual(drop.position.x, left + 80 - radius + 0.000001)
                XCTAssertGreaterThan(drop.playerBounds.maxX, drop.visibleLeft)
                try assertBypass(CGRect(x: left, y: 0, width: 120, height: viewport.height), upper: !upper)
                holes.insert(upper)
            }
        }
        XCTAssertEqual(observed, Set(glyphs.keys))
        XCTAssertEqual(holes, [true, false])
        XCTAssertEqual(stops, [.platform, .speed])
        XCTAssertEqual(stairs, [true, false])
        XCTAssertEqual(columns, [true, false])
        XCTAssertTrue(hasPurePlatform)
    }

    private func boundaryChutes(in map: LevelDocument) -> Set<DeadBranchAnalyzer.BoundaryChute> {
        let hazards = map.objects.filter { $0.kind == .hazard }
        var branches = Set<DeadBranchAnalyzer.BoundaryChute>()
        for upper in [true, false] {
            let edge = upper ? 0 : map.canvasHeight
            for pillar in hazards where abs(pillar.position.y - edge) == 10 {
                let left = pillar.bounds.minX
                // 直接辨識成圖的遮罩；只對三個實心格會把貼邊階梯也當洞。
                let bounds = CGRect(x: left, y: upper ? 0 : edge - 80, width: 120, height: 80)
                let mask = referenceMask(hazards, in: bounds)
                let rows = upper ? mask : Array(mask.reversed())
                if rows == ["#.#", "..#"] { branches.insert(.init(left: left, upper: upper)) }
            }
        }
        return branches
    }

    private func referenceMask(_ tiles: [EditorObject], in bounds: CGRect) -> [String] {
        let centersByX = Dictionary(grouping: tiles, by: { $0.position.x })
        return (0..<Int(bounds.height / 40)).map { row in
            (0..<Int(bounds.width / 40)).map { column in
                let left = bounds.minX + CGFloat(column * 40)
                let top = bounds.minY + CGFloat(row * 40)
                let filled = [left + 10, left + 30].reduce(0) { count, x in
                    count + (centersByX[x] ?? []).filter { $0.position.y == top + 10 || $0.position.y == top + 30 }.count
                }
                return filled == 4 ? "#" : (filled == 0 ? "." : "?")
            }.joined()
        }
    }

    func testHazardPocketConnectivityUsesCharacterWidthAndNeighboringSolids() {
        let enclosure = CGRect(x: 100, y: 100, width: 120, height: 120)
        let point = CGPoint(x: 160, y: 160)
        let walls = [
            CGRect(x: 100, y: 100, width: 120, height: 40),
            CGRect(x: 100, y: 140, width: 40, height: 40),
            CGRect(x: 100, y: 180, width: 120, height: 40)
        ]
        let rightWall = CGRect(x: 180, y: 140, width: 40, height: 40)
        XCTAssertFalse(MapRecipe.isSealedHazardPocket(at: point, within: enclosure, solids: walls))
        XCTAssertTrue(MapRecipe.isSealedHazardPocket(at: point, within: enclosure, solids: walls + [rightWall]))
        for opening in [CGFloat(27), 28, 29] {
            let neighbor = CGRect(x: 180, y: 140 + opening, width: 40, height: 40 - opening)
            XCTAssertEqual(MapRecipe.isSealedHazardPocket(at: point, within: enclosure, solids: walls + [neighbor]),
                           opening < 2 * RunSimulation.radius, "開口 \(opening)pt")
        }
    }

    private func hazardComponents(_ hazards: [EditorObject]) -> [[EditorObject]] {
        var remaining = Array(hazards.indices)
        var components: [[EditorObject]] = []
        while let seed = remaining.popLast() {
            var component = [hazards[seed]]
            var next = 0
            while next < component.count {
                let bounds = component[next].bounds
                remaining.removeAll { index in
                    let neighbor = hazards[index].bounds
                    let xOverlap = min(bounds.maxX, neighbor.maxX) - max(bounds.minX, neighbor.minX)
                    let yOverlap = min(bounds.maxY, neighbor.maxY) - max(bounds.minY, neighbor.minY)
                    let touches = (abs(xOverlap) < 0.000001 && yOverlap > 0.000001) ||
                        (abs(yOverlap) < 0.000001 && xOverlap > 0.000001)
                    if touches { component.append(hazards[index]) }
                    return touches
                }
                next += 1
            }
            components.append(component)
        }
        return components
    }

    func testTerrainCoverageClipsShiftedRailsAndIgnoresEmptyOrHazardOnlySpace() {
        let height: CGFloat = 400
        let objects = [
            terrainTile(180, 88), terrainTile(300, 48, kind: .speed), terrainTile(420, 8),
            terrainTile(540, 8), // 第三階的延伸平軌
            terrainTile(230, 88, upper: false), terrainTile(350, 48, upper: false),
            terrainTile(470, 8, upper: false),
            EditorObject(kind: .hazard, position: CGPoint(x: 600, y: 60))
        ]
        // 上軌 120..<480 與交錯的下軌 170..<530 取聯集，平軌與危險物不列入。
        XCTAssertEqual(MapRecipe.terrainCoverage(in: objects, height: height, playable: 210..<610), 0.8,
                       accuracy: 0.000001)
        XCTAssertEqual(MapRecipe.terrainCoverage(in: objects, height: height, playable: 275..<405), 1)
    }

    func testTerrainRejectsTinyStepAndRecognizesOnlyCompleteStairs() {
        let shallow = [true, false].flatMap { upper in
            [10, 10, 9, 9].enumerated().map { index, depth in
                terrainTile(CGFloat(index * 120 + 60), CGFloat(depth), upper: upper)
            }
        }
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: shallow, playable: 0..<600), 2)
        XCTAssertEqual(MapRecipe.terrainCoverage(in: shallow, height: 400, playable: 0..<600), 0)
        let tinyStair = [terrainTile(60, 10), terrainTile(180, 9), terrainTile(300, 8)]
        XCTAssertTrue(terrainSpans(.stairs(upper: true), in: tinyStair).isEmpty)

        let stairs = [88, 88, 48, 8, 8, 8].enumerated().map { index, depth in
            terrainTile(CGFloat(index * 120 + 60), CGFloat(depth))
        }
        XCTAssertEqual(terrainSpans(.stairs(upper: true), in: stairs), [120..<480])
        XCTAssertEqual(MapRecipe.terrainCoverage(in: Array(stairs[1...3]), height: 400, playable: 120..<480), 1)
        XCTAssertEqual(MapRecipe.terrainCoverage(in: Array(stairs.prefix(3)), height: 400, playable: 0..<720), 0)
        let longShelf = [100, 60, 60, 60, 20].enumerated().map {
            terrainTile(CGFloat($0.offset * 120 + 60), CGFloat($0.element))
        }
        XCTAssertTrue(terrainSpans(.stairs(upper: true), in: longShelf).isEmpty)
        let oldProfile = [62, 37, 12].enumerated().map {
            terrainTile(CGFloat($0.offset * 120 + 60), CGFloat($0.element))
        }
        XCTAssertEqual(MapRecipe.terrainCoverage(in: oldProfile, height: 300, playable: 0..<360), 0)
        let blocker = EditorObject(kind: .hazard, position: CGPoint(x: 330, y: 108))
        XCTAssertTrue(terrainSpans(.stairs(upper: true), in: stairs + [blocker]).isEmpty)
    }

    func testTerrainRequiresContinuousDualRailsForNarrowingAndShift() {
        let upper = [terrainTile(60, 12), terrainTile(180, 52), terrainTile(300, 52)]
        let broad = terrainTile(60, 60, upper: false)
        let narrow = [terrainTile(60, 12, upper: false), terrainTile(180, 52, upper: false),
                      terrainTile(300, 52, upper: false)]
        let shift = [broad, terrainTile(180, 20, upper: false), terrainTile(300, 20, upper: false)]
        XCTAssertEqual(terrainSpans(.narrowing, in: upper + narrow), [120..<360])
        XCTAssertTrue(terrainSpans(.narrowing, in: Array(upper.prefix(2)) + narrow).isEmpty)
        XCTAssertTrue(terrainSpans(.narrowing, in: upper + shift).isEmpty)
        XCTAssertEqual(terrainSpans(.shift, in: upper + shift), [120..<240])
        let obstruction = EditorObject(kind: .hazard, position: CGPoint(x: 180, y: 200))
        XCTAssertTrue(terrainSpans(.shift, in: upper + shift + [obstruction]).isEmpty)

        let offset = [terrainTile(110, 60, upper: false), terrainTile(230, 20, upper: false),
                      terrainTile(350, 20, upper: false)]
        XCTAssertEqual(terrainSpans(.shift, in: upper + offset), [170..<240])
        let interrupted = [upper[0], terrainTile(180, 120), upper[2]] + shift
        XCTAssertTrue(terrainSpans(.shift, in: interrupted).isEmpty)
        XCTAssertEqual(MapRecipe.terrainCoverage(in: interrupted, height: 400, playable: 0..<360), 0)
    }

    func testTerrainChannelNeedsClearEntryExitAndContinuousSupport() throws {
        for upper in [true, false] {
            let outer = [60, 180, 300, 420].map { terrainTile(CGFloat($0), 12, upper: upper) }
            let inner = [terrainTile(180, 92, upper: upper), terrainTile(300, 92, upper: upper)]
            let channel = MapRecipe.Terrain.channel(upper: upper)
            XCTAssertEqual(terrainSpans(channel, in: outer + inner), [120..<360])
            let map = LevelDocument(name: "內通道", objects: outer + inner, mapSize: .xs, canvasHeight: 400)
            let y = upper ? outer[0].bounds.maxY + RunSimulation.radius : outer[0].bounds.minY - RunSimulation.radius
            let start = StartConfiguration(position: CGPoint(x: 60, y: y), gravity: upper ? -1 : 1)
            var run = try RunSimulation(level: map, isPractice: true, start: start)
            for _ in 0..<300 where run.status == .running && run.position.x < 400 {
                run.step(RunSimulation.tick)
            }
            XCTAssertGreaterThanOrEqual(run.position.x, 400)
            XCTAssertEqual(run.position.y, y, accuracy: 0.000001)
            XCTAssertTrue(run.grounded)
            XCTAssertTrue(terrainSpans(channel, in: outer + [inner[0]]).isEmpty)
            XCTAssertTrue(terrainSpans(channel, in: Array(outer.dropLast()) + inner).isEmpty)
            for x in [CGFloat(100), 240, 380] {
                let blocker = EditorObject(kind: .hazard, position: CGPoint(x: x, y: upper ? 72 : 328))
                XCTAssertTrue(terrainSpans(channel, in: outer + inner + [blocker]).isEmpty)
            }

            // 這塊在 28pt 的出口檢查之外，但翻離內平台後，落到外軌前會撞上它。
            let farBlocker = EditorObject(kind: .hazard, position: CGPoint(x: 420, y: upper ? 72 : 328))
            XCTAssertGreaterThan(farBlocker.bounds.minX, inner[1].bounds.maxX + 2 * RunSimulation.radius)
            var blocked = map
            blocked.objects.append(farBlocker)
            let innerFace = upper ? inner[1].bounds.minY : inner[1].bounds.maxY
            XCTAssertTrue(rejoinsOuterRail(in: map, lip: 360, innerFace: innerFace, exit: outer[3].bounds, upper: upper))
            XCTAssertFalse(rejoinsOuterRail(in: blocked, lip: 360, innerFace: innerFace,
                                             exit: outer[3].bounds, upper: upper))
            XCTAssertEqual(visualTerrain(in: map, rails: outerRails(in: map), playable: 0..<480).sections[channel],
                           [120..<360])
            XCTAssertNil(visualTerrain(in: blocked, rails: outerRails(in: blocked), playable: 0..<480).sections[channel])
            XCTAssertTrue(terrainSpans(channel, in: blocked.objects).isEmpty)
        }
    }

    private func terrainTile(_ x: CGFloat, _ depth: CGFloat, upper: Bool = true,
                             kind: EditorObjectKind = .platform) -> EditorObject {
        EditorObject(kind: kind, position: CGPoint(x: x, y: upper ? depth + 20 : 380 - depth))
    }

    private func terrainSpans(_ terrain: MapRecipe.Terrain, in objects: [EditorObject]) -> [Range<CGFloat>] {
        MapRecipe.terrainSections(in: objects, height: 400, playable: 0..<720)
            .filter { $0.terrain == terrain }.map(\.span)
    }

    func testMixedPlatformSpeedRunsUseActualFacesAndProtectedEdges() {
        func tile(_ index: Int, y: CGFloat = 140, size: CGFloat = 40) -> EditorObject {
            EditorObject(kind: index.isMultiple(of: 2) ? .platform : .speed,
                         position: CGPoint(x: CGFloat(index * 120 + 60), y: y), size: size)
        }
        let four = (0..<4).map { tile($0) }
        let five = four + [tile(4)]
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: four, playable: 1..<600), 4)
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: five, playable: 1..<599), 5)
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: five, playable: 120..<600), 4)
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: five, playable: 119.5..<600), 5)
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: four + [tile(4, y: 141)], playable: 1..<600), 4)
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: four + [tile(5)], playable: 1..<720), 4)
        // 中央浮台厚度不同、中心高度不同，仍可共用倒掛面。
        let underside = EditorObject(kind: .speed, position: CGPoint(x: 570, y: 130), size: 60)
        XCTAssertEqual(MapRecipe.longestConnectedRun(in: four + [underside], playable: 1..<600), 5)
    }

    private func shortJoin(_ a: CGFloat, _ b: CGFloat) -> Bool {
        let gap = b - a
        return gap >= -0.000001 && gap <= 1.875001
    }

    private func outerRails(in map: LevelDocument, runwayEnd: CGFloat = 0) -> [[CGRect]] {
        let hazards = map.objects.filter { $0.kind == .hazard }.map(\.bounds)
        // 有柱體貼在雙面支撐上的浮台，即使跨過中線，也不是任一側的外軌。
        let islands = floatingPlatforms(in: map).map(\.bounds).filter { support in
            hazards.contains {
                $0.minX < support.maxX && support.minX < $0.maxX &&
                    ($0.minY == support.maxY || $0.maxY == support.minY)
            }
        }
        let middle = interiorRows(in: map, groups: TrackConnectivity.components(in: map.objects),
                                  runwayEnd: runwayEnd)
        let middleIDs = Set(middle.flatMap { $0.tracks.map(\.id) })
        let startRails = map.objects.filter { $0.spawnFace != nil }.map(\.bounds)
        let tracks = map.objects.filter { track in
            [.platform, .speed].contains(track.kind) && !middleIDs.contains(track.id) &&
                !islands.contains(where: { $0.contains(track.bounds) })
        }.map(\.bounds)
        return [true, false].map { upper in
            func distance(_ rect: CGRect) -> CGFloat { upper ? rect.minY : map.canvasHeight - rect.maxY }
            func face(_ rect: CGRect) -> CGFloat { distance(rect) + rect.height }
            let columns = Dictionary(grouping: tracks.filter {
                distance($0) >= -0.000001 && face($0) <= 220.000001 && face($0) < map.canvasHeight / 2 + 20
            }, by: \.midX)
            let runningFaces = columns.compactMapValues { column -> CGRect? in
                let sorted = column.sorted { distance($0) < distance($1) }
                guard var surface = sorted.first else { return nil }
                // 新起跑軌以出生面辨認，舊圖仍按邊界厚度排除中央雙面台。
                if surface.minX < runwayEnd && distance(surface) >= 40 && !startRails.contains(surface) { return nil }
                for tile in sorted.dropFirst() {
                    let gap = distance(tile) - face(surface)
                    // 同寬背填之間放不下角色時，朝內的實體面才是跑面。
                    let hiddenSeam = gap > 0 && gap < 2 * RunSimulation.radius &&
                        tile.minX == surface.minX && tile.maxX == surface.maxX
                    guard abs(gap) <= 0.000001 || hiddenSeam else { break }
                    surface = tile
                }
                return surface
            }
            let ordered = runningFaces.values.sorted { $0.midX < $1.midX }
            // 內外軌的分組縫可能錯開；即使欄中心不對齊，仍取實際擋在外側的支撐。
            let exposed = ordered.enumerated().compactMap { index, tile -> CGRect? in
                func outside(_ other: CGRect) -> Bool { face(other) < face(tile) - 0.000001 }
                let before = ordered[..<index].reversed().prefix { $0.maxX > tile.midX }
                let after = ordered.dropFirst(index + 1).prefix { $0.minX < tile.midX }
                return before.contains(where: outside) || after.contains(where: outside) ? nil : tile
            }
            return exposed.enumerated().compactMap { index, tile in
                for exit in exposed.dropFirst(index + 1) {
                    if exit.minX - tile.minX > 120.000001 { break }
                    if abs(face(exit) - face(tile)) <= 0.000001 { continue }
                    if exit.minX <= tile.maxX + 61.875001, face(tile) - face(exit) > 60.000001 {
                        return nil
                    }
                    break
                }
                return tile
            }
        }
    }

    private func rejoinsOuterRail(in map: LevelDocument, lip: CGFloat, innerFace: CGFloat,
                                  exit: CGRect, upper: Bool) -> Bool {
        let radius = RunSimulation.radius
        let speed = RunSimulation.maximumSpeed
        // 在尾緣最後一個仍有支撐的位置翻轉；下一步整個角色會離開內平台。
        let x = lip + radius - speed * CGFloat(RunSimulation.tick) / 2
        let start = StartConfiguration(position: CGPoint(x: x, y: innerFace + (upper ? -radius : radius)),
                                       gravity: upper ? 1 : -1)
        var local = map
        local.objects = map.objects.filter {
            $0.kind.isSolid && $0.bounds.maxX > x - radius && $0.bounds.minX < exit.maxX + radius
        }
        let rules = GameParameters(playerSpeed: Int(speed))
        guard var run = try? RunSimulation(level: local, isPractice: true, start: start, parameters: rules),
              run.grounded else { return false }
        run.flip()
        while run.status == .running && run.position.x < exit.maxX {
            run.step(RunSimulation.tick)
            if run.isBlocked || run.status != .running { return false }
            if run.grounded {
                let face = upper ? exit.maxY : exit.minY
                let contact = upper ? run.playerBounds.minY : run.playerBounds.maxY
                return run.position.x < exit.maxX && abs(contact - face) < 0.000001 &&
                    run.playerBounds.minX >= lip
            }
        }
        return false
    }

    private func visualTerrain(in map: LevelDocument, rails: [[CGRect]], playable: Range<CGFloat>)
        -> (sections: [MapRecipe.Terrain: [Range<CGFloat>]], coverage: CGFloat, deepest: CGFloat,
             deepestRetreat: CGFloat, rising: Int, falling: Int, longestFlat: CGFloat) {
        let height = map.canvasHeight
        let minimum = min(40, 30 + max(0, height - 300) / 10)
        let tolerance: CGFloat = 0.000001
        let tracks = map.objects.filter { [.platform, .speed].contains($0.kind) }.map(\.bounds)
        let solids = map.objects.filter { $0.kind.isSolid }.map(\.bounds)
        var sections: [MapRecipe.Terrain: [Range<CGFloat>]] = [:]
        var deepest: CGFloat = 0, deepestRetreat: CGFloat = 0
        var rising = 0, falling = 0
        func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < tolerance }
        func step(_ change: CGFloat) -> Bool { abs(change) >= minimum - tolerance && abs(change) <= 60 + tolerance }
        func add(_ terrain: MapRecipe.Terrain, _ a: CGFloat, _ b: CGFloat) {
            let l = max(a, playable.lowerBound), r = min(b, playable.upperBound)
            guard l < r else { return }
            let required: [[CGRect]]
            switch terrain {
            case .stairs(let upper), .channel(let upper): required = [rails[upper ? 0 : 1]]
            case .shift, .narrowing: required = rails
            }
            let points = Set([l, r] + required.flatMap { rail in
                rail.flatMap { [$0.minX, $0.maxX] }.filter { l < $0 && $0 < r }
            }).sorted()
            var supported: [Range<CGFloat>] = []
            for (left, right) in zip(points, points.dropFirst()) {
                let x = (left + right) / 2
                guard required.allSatisfy({ $0.contains { $0.minX <= x && x <= $0.maxX } }) else { continue }
                // 無縫接壤仍是一段；真實短縫仍保留，不能用於覆蓋率。
                if let last = supported.last, last.upperBound == left {
                    supported[supported.count - 1] = last.lowerBound..<right
                } else {
                    supported.append(left..<right)
                }
            }
            sections[terrain, default: []].append(contentsOf: supported)
        }
        func open(_ x: CGFloat, _ end: CGFloat, _ top: CGFloat, _ bottom: CGFloat) -> Bool {
            guard end > x else { return false }
            let corridor = CGRect(x: x, y: top, width: end - x, height: bottom - top)
                .insetBy(dx: tolerance, dy: tolerance)
            return solids.allSatisfy { $0.intersection(corridor).isEmpty }
        }
        func runs(_ tiles: [CGRect], at face: KeyPath<CGRect, CGFloat>) -> [CGRect] {
            var result: [CGRect] = []
            for row in Dictionary(grouping: tiles, by: { $0[keyPath: face] }).values {
                var run = CGRect.null
                for tile in row.sorted(by: { $0.minX < $1.minX }) {
                    if !run.isNull, !shortJoin(run.maxX, tile.minX) {
                        result.append(run)
                        run = .null
                    }
                    run = run.union(tile)
                }
                result.append(run)
            }
            return result.sorted { $0.minX < $1.minX }
        }
        let shelves = [runs(rails[0], at: \.maxY), runs(rails[1], at: \.minY)]
        for (side, rail) in shelves.enumerated() {
            let upper = side == 0
            func face(_ tile: CGRect) -> CGFloat { upper ? tile.maxY : tile.minY }
            func unobstructed(_ tile: CGRect, through right: CGFloat) -> Bool {
                let y = face(tile), diameter = 2 * RunSimulation.radius
                return upper ? open(tile.minX, right, y, y + diameter) : open(tile.minX, right, y - diameter, y)
            }
            for i in rail.indices {
                let tile = rail[i]
                if tile.maxX > playable.lowerBound && tile.minX < playable.upperBound {
                    deepest = max(deepest, (upper ? tile.maxY : height - tile.minY) - 40)
                }
                guard i >= 1, i + 1 < rail.count else { continue }
                let before = rail[i - 1]
                let after = rail[i + 1]
                let entry = CGRect(x: max(before.minX, before.maxX - 120), y: before.minY,
                                   width: min(120, before.width), height: before.height)
                let exit = CGRect(x: after.minX, y: after.minY, width: min(120, after.width), height: after.height)
                let first = face(tile) - face(before), second = face(after) - face(tile)
                if shortJoin(before.maxX, tile.minX), shortJoin(tile.maxX, after.minX),
                   tile.width <= 241.875001,
                   step(first), step(second), first * second > 0,
                   unobstructed(entry, through: entry.maxX), unobstructed(tile, through: tile.maxX),
                   unobstructed(exit, through: exit.maxX) {
                    add(.stairs(upper: upper), entry.minX, exit.maxX)
                    if entry.minX < playable.upperBound && exit.maxX > playable.lowerBound {
                        if first < 0 { rising += 1 } else { falling += 1 }
                        if upper ? first < 0 : first > 0 {
                             deepestRetreat = max(deepestRetreat, (upper ? before.maxY : height - before.minY) - 40)
                        }
                    }
                }
            }

            // 由內平台本身找同高延伸，再逐一查核四周的支撐與出口淨空。
            for inner in runs(tracks, at: upper ? \.minY : \.maxY) where inner.width >= 238.124999 {
                for outer in rail where outer.minX <= inner.minX - 28 && outer.maxX >= inner.maxX + 28 {
                    let opposingFace = upper ? inner.minY : inner.maxY
                    let depth = upper ? inner.minY : height - inner.maxY
                    guard depth + 20 < height / 2,
                          (upper ? opposingFace - face(outer) : face(outer) - opposingFace) >= 40 - tolerance else { continue }
                    let exit = inner.maxX
                    let approach = 2 * RunSimulation.radius
                    if open(inner.minX - approach, exit + approach, min(face(outer), opposingFace),
                             max(face(outer), opposingFace)),
                       rejoinsOuterRail(in: map, lip: exit, innerFace: opposingFace, exit: outer, upper: upper) {
                        add(.channel(upper: upper), inner.minX, exit)
                    }
                }
            }
        }
        let top = shelves[0], bottom = shelves[1]
        for pair in zip(top, top.dropFirst()) {
            let (a, b) = pair
            let up = b.maxY - a.maxY
            guard shortJoin(a.maxX, b.minX), step(up) else { continue }
            for pair in zip(bottom, bottom.dropFirst()) {
                let (c, d) = pair
                let down = d.minY - c.minY
                let earliest = min(b.minX, d.minX), latest = max(b.minX, d.minX)
                let left = max(a.minX, c.minX, a.maxX - 120, c.maxX - 120)
                let right = min(b.maxX, d.maxX, b.minX + 120, d.minX + 120)
                guard earliest - left >= 2 * RunSimulation.radius, right - latest >= 2 * RunSimulation.radius,
                      shortJoin(c.maxX, d.minX), step(down), min(c.minY, d.minY) - max(a.maxY, b.maxY) >= 40 - tolerance,
                      open(left, min(earliest, a.maxX, c.maxX), a.maxY, c.minY),
                      open(latest, right, b.maxY, d.minY) else { continue }
                if earliest < latest {
                    let ceiling = b.minX == earliest ? b.maxY : a.maxY
                    let floor = d.minX == earliest ? d.minY : c.minY
                    guard open(earliest, latest, ceiling, floor) else { continue }
                }
                if close(up, down) { add(.shift, latest, right) }
                guard up > 0, down < 0, b.width >= 238.124999, d.width >= 238.124999 else { continue }
                let end = min(b.maxX, d.maxX, b.minX + 240, d.minX + 240)
                if open(right, end, b.maxY, d.minY) {
                    add(.narrowing, latest, end)
                }
            }
        }
        let spans = sections.values.flatMap { $0 }
        let edges = Set([playable.lowerBound, playable.upperBound] + spans.flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
        var covered: CGFloat = 0, flat: CGFloat = 0, longestFlat: CGFloat = 0
        for (a, b) in zip(edges, edges.dropFirst()) {
            if spans.contains(where: { $0.contains((a + b) / 2) }) {
                covered += b - a
                flat = 0
            } else {
                flat += b - a
                longestFlat = max(longestFlat, flat)
            }
        }
        return (sections, covered / (playable.upperBound - playable.lowerBound), deepest,
                deepestRetreat, rising, falling, longestFlat)
    }

    private func assertTerrainGeometry(in map: LevelDocument, recipe: MapRecipe, viewport: CGSize,
                                       context: String) throws {
        XCTAssertTrue(map.objects.filter(\.kind.isSolid).allSatisfy {
            $0.bounds.size == CGSize(width: $0.kind == .hazard ? 20 : 60, height: 20)
        }, context)
        let groups = referenceTrackComponents(map.objects)
        XCTAssertEqual(TrackConnectivity.components(in: map.objects), groups, context)
        let cap = [MapRecipe.Difficulty.easy: 10, .normal: 8, .hard: 6][recipe.difficulty]!
        XCTAssertFalse(groups.isEmpty, context)
        XCTAssertTrue(groups.allSatisfy { (2...cap).contains($0.count) }, context)
        let finish = try XCTUnwrap(map.objects.first { $0.kind == .finish }, context)
        XCTAssertEqual(map.objects.filter { $0.kind == .finish }.count, 1, context)
        XCTAssertTrue(finish.isFullHeightMarker, context)
        let lower = viewport.width / 2 + 200
        let upper = finish.position.x - 120
        let rails = outerRails(in: map, runwayEnd: lower)
        try assertGeneratedOuterLandings(in: map, rails: rails, viewport: viewport,
                                         playable: lower..<upper, context: context)
        // #44 改為完整斷口，不再要求每張新圖都存在可平跑跨越的短縫。
        for (side, rail) in rails.enumerated() {
            let upperSide = side == 0
            for (a, b) in zip(rail, rail.dropFirst()) where b.minX > a.maxX + 0.000001 {
                XCTAssertGreaterThan(b.minX - a.maxX, 2 * RunSimulation.radius, context)
            }
            let start = max(viewport.width / 2, try XCTUnwrap(rail.first).minX)
            let runway = rail.filter { $0.maxX > start && $0.minX < lower }
            XCTAssertEqual(Set(runway.map { upperSide ? $0.maxY : $0.minY }).count, 1, context)
            XCTAssertLessThanOrEqual(try XCTUnwrap(runway.first).minX, start + 0.000001, context)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(runway.last).maxX, lower - 0.000001, context)
            XCTAssertTrue(zip(runway, runway.dropFirst()).allSatisfy {
                shortJoin($0.maxX, $1.minX)
            }, context)
            let landing = rail.filter { $0.minX < finish.position.x && upper < $0.maxX }
            XCTAssertEqual(Set(landing.map { upperSide ? $0.maxY : $0.minY }).count, 1, context)
            XCTAssertLessThanOrEqual(try XCTUnwrap(landing.first).minX, upper + 0.000001, context)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(landing.last).maxX, finish.position.x, context)
            XCTAssertTrue(zip(landing, landing.dropFirst()).allSatisfy {
                abs($0.maxX - $1.minX) < 0.000001
            }, context)
        }
        XCTAssertFalse(map.objects.contains { $0.kind == .hazard && $0.bounds.maxX > upper }, context)
        XCTAssertEqual(try map.startConfigurations(x: viewport.width / 2).count, recipe.players, context)
        guard recipe.difficulty != .easy else { return }
        let report = visualTerrain(in: map, rails: rails, playable: lower..<upper)
        let counts = report.sections.mapValues(\.count)
        let diagnostic = "\(context): 覆蓋 \(report.coverage)，深度 \(report.deepest)pt，" +
            "上升 \(report.rising)／下降 \(report.falling)，最長未覆蓋 \(report.longestFlat)pt，\(counts)"
        XCTAssertGreaterThanOrEqual(report.coverage, recipe.difficulty == .hard ? 0.8 : 0.7, diagnostic)
    }

    private func assertGeneratedOuterLandings(in map: LevelDocument, rails: [[CGRect]], viewport: CGSize,
                                               playable: Range<CGFloat>, context: String) throws {
        let height = map.canvasHeight
        let radius = RunSimulation.radius
        let tracks = map.objects.filter { [.platform, .speed].contains($0.kind) }.map(\.bounds)
        let bearings = tracks + map.objects.filter { $0.kind == .hazard }.map(\.bounds)
        var landings: [MapRecipe.OuterLanding] = []
        for (side, rail) in rails.enumerated() {
            let upper = side == 0
            func depth(_ b: CGRect) -> CGFloat { upper ? b.minY : height - b.maxY }
            // 由成圖的外軌缺欄找浮台，包括危險物遮罩重鋪的支撐面。
            for (entry, exit) in zip(rail, rail.dropFirst()) where exit.minX - entry.maxX > 1.875001 {
                let left = entry.maxX, right = exit.minX
                // #44 單格空欄是換線點；原有浮台缺口仍要驗證完整 120 點支撐。
                if abs(right - left - 60) < 0.000001 { continue }
                let rows = Dictionary(grouping: bearings.filter {
                    $0.maxX > right - 120 - 1.875001 && $0.minX < right &&
                        depth($0) < height / 2 && depth($0) - depth(exit) > 28
                }, by: depth)
                let spans = rows.values.flatMap { row -> [CGRect] in
                    var runs: [CGRect] = []
                    for tile in row.sorted(by: { $0.minX < $1.minX }) {
                        if let last = runs.last, tile.minX <= last.maxX + 0.000001 {
                            runs[runs.count - 1] = last.union(tile)
                        } else {
                            runs.append(tile)
                        }
                    }
                    return runs
                }.filter { abs($0.width - 120) < 0.000001 && abs($0.maxX - right) <= 1.875001 }
                guard let span = spans.min(by: { depth($0) < depth($1) }) else {
                    XCTFail("\(context): 缺口 \(left)..<\(right) 找不到連續支撐，上側=\(upper)")
                    continue
                }
                landings.append(MapRecipe.OuterLanding(span: span, upper: upper))
            }
        }
        // 通道有完整的四格外面，困難只有尾端兩格加背板。從實體群組還原整個外面，
        // 避免將被外軌缺口切開的投影或單獨背板誤認為另一個出口。
        for group in referenceTrackComponents(map.objects) where group.count == 6 || group.count == 8 {
            let pieces = group.map { map.objects[$0].bounds }
            let span = pieces.reduce(CGRect.null) { $0.union($1) }
            guard playable.contains(span.midX), span.width == 240, span.height == 40 else { continue }
            let upper = span.midY < height / 2
            let face = pieces.filter { upper ? $0.minY == span.minY : $0.maxY == span.maxY }
            XCTAssertEqual(face.count, 4, context)
            landings.append(MapRecipe.OuterLanding(span: span, upper: upper))
        }
        for landing in landings {
            let span = landing.span
            // 這裡檢查每個支撐面的出口；實際進入的起跑前綴另由 QA fixture 重播。
            let start = StartConfiguration(position: CGPoint(x: span.midX,
                y: landing.upper ? span.minY - radius : span.maxY + radius), gravity: landing.upper ? 1 : -1)
            var local = map
            local.objects = map.objects.filter {
                $0.kind.isSolid && $0.bounds.maxX > span.minX - 2 * radius && $0.bounds.minX < span.maxX + 180
            }
            guard landing.hasExit(in: local.objects, height: height) else {
                XCTFail("\(context): 浮台 \(span) 沒有幾何出口")
                continue
            }
            var run = try RunSimulation(level: local, start: start, initialViewportWidth: viewport.width)
            var leftSupport = false
            for _ in 0..<240 where run.status == .running {
                var next = run
                next.step(RunSimulation.tick)
                if next.isBlocked { break }
                if next.playerBounds.minX >= span.maxX {
                    XCTAssertTrue(run.grounded, context)
                    run.flip()
                    leftSupport = true
                    break
                }
                run = next
            }
            guard leftSupport else {
                XCTFail("\(context): 浮台 \(span) 未能滑離尾端")
                continue
            }
            for _ in 0..<120 where run.status == .running && !run.grounded {
                run.step(RunSimulation.tick)
                XCTAssertFalse(run.isBlocked, "\(context): 回軌 \(span)")
            }
            XCTAssertEqual(run.status, .running, context)
            XCTAssertTrue(run.grounded, "\(context): 回軌 \(span)")
            XCTAssertEqual(run.gravity, -start.gravity, context)
            let side = landing.upper ? 0 : 1
            XCTAssertTrue(rails[side].contains { b in
                let face = landing.upper ? b.maxY : b.minY
                let edge = landing.upper ? run.playerBounds.minY : run.playerBounds.maxY
                return abs(face - edge) < 0.000001 &&
                    RunSimulation.overlapsSupport(from: run.playerBounds.minX, to: run.playerBounds.maxX, bounds: b)
            }, "\(context): 必須回到同側外軌 \(span)")
        }
    }

    private func assertNoSolidOverlap(in map: LevelDocument, context: String) {
        let solids = map.objects.filter { $0.kind.isSolid }.map(\.bounds).sorted { $0.minX < $1.minX }
        for (index, a) in solids.enumerated() {
            for b in solids.dropFirst(index + 1) {
                if b.minX >= a.maxX { break }
                XCTAssertTrue(a.intersection(b).isEmpty, "\(context): \(a) / \(b)")
            }
        }
    }

    func testWideMiddleRollUsesStrictClearanceAndFourOfFiveBuckets() {
        let rolls = (0..<100).map { UInt64.max / 200 * UInt64(2 * $0 + 1) }
        for clearance in [CGFloat(299), 300] {
            XCTAssertFalse(rolls.contains { MapRecipe.shouldFillMiddle(clearance: clearance, roll: $0) })
        }
        XCTAssertEqual(rolls.filter { MapRecipe.shouldFillMiddle(clearance: 300.01, roll: $0) }.count, 80)
        XCTAssertFalse(MapRecipe.shouldFillMiddle(clearance: 500, roll: .max))
    }

    func testGeneratedInteriorRowsVaryAndKeepPhysicsAndCheckpoints() throws {
        let standard = CGSize(width: 874, height: 402)
        let low = CGSize(width: 667, height: 300)
        let tall = CGSize(width: 874, height: 520)
        let samples: [(MapSizeOption, MapRecipe.Difficulty, CGSize, Int, UInt64)] = [
            (.xs, .easy, standard, 2, 7), (.xs, .normal, standard, 2, 19), (.xs, .hard, low, 2, 49),
            // 斷口重新分組會改變可放末端危險物的位置，多取幾組短圖覆蓋混合平台。
            (.xs, .easy, standard, 2, 1), (.xs, .normal, standard, 2, 2),
            (.xs, .easy, standard, 2, 3), (.xs, .normal, standard, 2, 4),
            (.xs, .easy, standard, 2, 5), (.xs, .normal, standard, 2, 6),
            (.xs, .easy, standard, 2, 8), (.xs, .normal, standard, 2, 9),
            (.small, .easy, standard, 2, 7), (.small, .normal, standard, 2, 19),
            (.small, .easy, standard, 2, 49), (.small, .normal, standard, 3, 56),
            (.small, .hard, standard, 4, 49), (.small, .normal, low, 1, 56),
            (.medium, .normal, standard, 2, 64), (.medium, .easy, tall, 2, 49),
            (.large, .normal, standard, 4, 49), (.large, .hard, standard, 2, 56),
            (.extraLarge, .hard, standard, 4, 49), (.extraLarge, .normal, tall, 2, 56)
        ]
        var kinds = Set<Set<EditorObjectKind>>()
        var lengths = Set<Int>()
        var signatures = Set<[EditorObjectKind]>()
        var compactRows = 0, lowRows = 0, longRows = 0
        var sawExtraRows = false
        var switchedRows = false
        for (size, difficulty, viewport, players, seed) in samples {
            let context = "\(size) \(difficulty) \(viewport) \(players)人 seed=\(seed)"
            let recipe = MapRecipe(name: "中間連續地形", players: players, size: size, difficulty: difficulty)
            let rules = GameParameters()
            var rng = MapRNG(state: seed)
            let generated = try recipe.generateVerified(viewport: viewport, parameters: rules, using: &rng)
            let map = generated.map
            let x = LevelDocument.centeredStartX(viewportWidth: viewport.width)
            let lowTolerance = LowToleranceScan(map: map, startX: x, parameters: rules).sections
            XCTAssertTrue(LowTolerancePolicy(size: size, difficulty: difficulty).permits(lowTolerance, startX: x),
                          "\(context): 成圖的低容錯落點 \(lowTolerance) 超出距離或配額")
            let cap = [MapRecipe.Difficulty.easy: 10, .normal: 8, .hard: 6][difficulty]!
            let groups = referenceTrackComponents(map.objects)
            let rows = interiorRows(in: map, groups: groups, runwayEnd: x + 200)
            XCTAssertTrue(groups.allSatisfy { (2...cap).contains($0.count) }, context)
            assertNoSolidOverlap(in: map, context: context)
            try assertTerrainGeometry(in: map, recipe: recipe, viewport: viewport, context: context)
            let branches = boundaryChutes(in: map)
            let branchCap = switch (size, difficulty) {
            case (.xs, _), (_, .easy), (.small, .normal): 0
            case (.small, .hard), (.medium, .normal): 1
            case (.medium, .hard): 2
            case (.large, .normal), (.extraLarge, .normal): 3
            case (.large, .hard), (.extraLarge, .hard): 4
            }
            XCTAssertLessThanOrEqual(branches.count, branchCap, context)
            XCTAssertTrue(branches.allSatisfy { $0.left + 40 - x >= 8000 }, context)
            try assertGeneratedCheckpointReplay(in: map, entry: generated.entry, viewport: viewport,
                                                rules: rules, context: context)
            if !rows.isEmpty {
                let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: viewport.width,
                                                                bundledMapID: nil, parameters: rules)
                XCTAssertEqual(report.verdict, .playable, context)
                XCTAssertEqual(report.witnesses.count, 2, context)
                let initial = try RunSimulation(level: map, initialViewportWidth: viewport.width, parameters: rules)
                for witness in report.witnesses {
                    var replay = initial.withoutCheckpointCapture()
                    XCTAssertTrue(replay.replayToFinish(witness, isCancelled: { false }), context)
                }
            }
            if size == .xs { compactRows += rows.count }
            if viewport == low { lowRows += rows.count }
            if size == .extraLarge { longRows += rows.count }
            // #45 額外地形只能是兩格短排，且每排都必須位在淨空超過 300 的上下跑面之間。
            let railsForFill = outerRails(in: map, runwayEnd: x + 200)
            let extraCandidates = rows.filter { row in
                guard row.tracks.count == 2 else { return false }
                let bounds = row.tracks.reduce(CGRect.null) { $0.union($1.bounds) }
                let above = railsForFill[0].filter { $0.maxX > bounds.minX && $0.minX < bounds.maxX }.map(\.maxY).max()
                let below = railsForFill[1].filter { $0.maxX > bounds.minX && $0.minX < bounds.maxX }.map(\.minY).min()
                guard let above, let below else { return false }
                return below - above > 300 && bounds.minY > above && bounds.maxY < below
            }.count
            if size == .large || size == .extraLarge {
                let sections = Int(ceil(map.dimensions.width / 1440))
                XCTAssertLessThanOrEqual(rows.count - extraCandidates, sections * 2, context)
                if rows.count > sections * 2 { sawExtraRows = true }
                XCTAssertTrue(rows.allSatisfy { (2...4).contains($0.tracks.count) }, context)
            } else {
                let baseLimit = size == .xs ? 1 : size == .medium ? 3 : 2
                let extra = size == .xs || viewport == low ? 0 : 2
                XCTAssertLessThanOrEqual(rows.count - extraCandidates, baseLimit + extra, context)
                if rows.count > baseLimit + extra { sawExtraRows = true }
            }
            // 從成圖辨識上下外軌間的兩排，在重疊區實際翻轉並落到另一排。
            let spans = rows.map { row in
                row.tracks.reduce(CGRect.null) { $0.union($1.bounds) }
            }
            if size == .large || size == .extraLarge {
                // 用成圖的實際平台檢查密度，避免新增的中排全部集中在頭尾。
                let positions = spans.map { $0.midX / map.dimensions.width }
                let occupied = Set(positions.map { Int($0 * 5) })
                let detail = "\(context) 中排位置 \(positions.map { Int($0 * 100) })%"
                print("MAP41 \(context) 中排 \(positions.count) 排，覆蓋 \(occupied.count)/5 區")
                XCTAssertGreaterThanOrEqual(positions.count, size == .large ? 8 : 10, detail)
                XCTAssertTrue(positions.contains { (0.4...0.6).contains($0) }, detail)
                XCTAssertGreaterThanOrEqual(occupied.count, 4, detail)
            }
            var verifiedPair = false
            for top in spans {
                let partners = spans.filter { other in
                    other != top && min(top.maxX, other.maxX) > max(top.minX, other.minX)
                }
                XCTAssertLessThanOrEqual(partners.count, 1, context)
                guard let bottom = partners.first, bottom.midY >= top.midY else { continue }
                let left = max(top.minX, bottom.minX)
                let right = min(top.maxX, bottom.maxX)
                XCTAssertGreaterThanOrEqual(bottom.minY - top.maxY, 40, context)
                XCTAssertGreaterThanOrEqual(right - left, 120, context)
                XCTAssertNotEqual(top.minX, bottom.minX, context)
                for fromTop in [true, false] {
                    let y = fromTop ? top.maxY + RunSimulation.radius : bottom.minY - RunSimulation.radius
                    let point = CGPoint(x: left + RunSimulation.radius + 2, y: y)
                    let start = StartConfiguration(position: point, gravity: fromTop ? -1 : 1)
                    var run = try RunSimulation(level: map, start: start, initialViewportWidth: viewport.width,
                                                parameters: rules)
                    let source = fromTop ? top : bottom
                    XCTAssertTrue(run.grounded && !run.isBlocked && run.status == .running, context)
                    XCTAssertEqual(run.gravity, fromTop ? -1 : 1, context)
                    XCTAssertEqual(fromTop ? run.playerBounds.minY : run.playerBounds.maxY,
                                   fromTop ? source.maxY : source.minY, accuracy: 0.000001, context)
                    XCTAssertTrue(source.minX < run.position.x && run.position.x < source.maxX, context)
                    run.flip()
                    XCTAssertEqual(run.gravity, fromTop ? 1 : -1, context)
                    for _ in 0..<240 {
                        run.step(RunSimulation.tick)
                        if run.grounded || run.isBlocked || run.status != .running || run.position.x >= right { break }
                    }
                    XCTAssertTrue(run.grounded && !run.isBlocked && run.status == .running, context)
                    XCTAssertLessThan(run.position.x, right, context)
                    XCTAssertEqual(fromTop ? run.playerBounds.maxY : run.playerBounds.minY,
                                   fromTop ? bottom.minY : top.maxY, accuracy: 0.000001, context)
                }
                switchedRows = true
                verifiedPair = true
            }
            if size == .large || size == .extraLarge {
                XCTAssertTrue(verifiedPair, "\(context) 須實際驗證錯位第四排雙向翻轉")
            }
            for (row, stop) in rows {
                let last = try XCTUnwrap(row.last, context)
                let material = row.map(\.kind)
                kinds.insert(Set(material))
                lengths.insert(row.count)
                signatures.insert(material + (stop == nil ? [] : [.hazard]))
                if size == .xs || viewport == low { XCTAssertLessThanOrEqual(row.count, 3, context) }
                let radius = RunSimulation.radius
                for gravity in [CGFloat(-1), 1] {
                    let face = gravity > 0 ? last.bounds.minY : last.bounds.maxY
                    let start = StartConfiguration(position: CGPoint(x: last.bounds.minX + radius + 2,
                                                                     y: face - gravity * radius),
                                                   gravity: gravity)
                    var run = try RunSimulation(level: map, start: start,
                                                initialViewportWidth: viewport.width, parameters: rules)
                    let blockedFace = stop.map { gravity > 0 ? $0.bounds.maxY == face : $0.bounds.minY == face } ?? false
                    for _ in 0..<240 where run.status == .running && !run.isBlocked &&
                        run.playerBounds.minX < last.bounds.maxX {
                        run.step(RunSimulation.tick)
                    }
                    if blockedFace {
                        XCTAssertTrue(run.isBlocked && run.grounded, context)
                        XCTAssertEqual(run.playerBounds.maxX, try XCTUnwrap(stop).bounds.minX, accuracy: 0.000001)
                        run.flip()
                        for _ in 0..<240 where run.status == .running && run.playerBounds.minX < last.bounds.maxX {
                            run.step(RunSimulation.tick)
                        }
                    }
                    XCTAssertEqual(run.status, .running, context)
                    XCTAssertFalse(run.isBlocked, context)
                    XCTAssertGreaterThanOrEqual(run.playerBounds.minX, last.bounds.maxX, context)
                }
            }
        }
        XCTAssertTrue(sawExtraRows, "寬敞區應能超過原本的中排配額")
        XCTAssertTrue(switchedRows, "生成圖須能在兩條中排之間翻轉落地")
        XCTAssertGreaterThan(compactRows, 0, "短圖需確實保留中間排")
        XCTAssertGreaterThan(lowRows, 0, "矮圖需確實保留中間排")
        XCTAssertGreaterThan(longRows, 0, "長圖存點驗證後需確實保留中間排")
        XCTAssertEqual(kinds, [[.platform], [.speed], [.platform, .speed]])
        XCTAssertGreaterThanOrEqual(lengths.count, 3, "\(signatures)")
        XCTAssertTrue(signatures.contains { $0.last == .hazard && Set($0.dropLast()).count == 2 }, "\(signatures)")
        XCTAssertTrue(signatures.contains { $0.last == .hazard && Set($0.dropLast()) == [.platform] }, "\(signatures)")
    }

    func testLowToleranceShortLandingNeedsConnectedClearRunwayOnEitherSide() throws {
        let height: CGFloat = 400
        func track(_ left: CGFloat, _ top: CGFloat, kind: EditorObjectKind = .platform) -> EditorObject {
            EditorObject(kind: kind, position: CGPoint(x: left + 30, y: top + 10), size: 20)
        }
        let step = [track(4260, 80), track(4320, 40), track(4380, 40, kind: .speed)]
        func pit(at x: CGFloat) -> EditorObject {
            EditorObject(kind: .hazard, position: CGPoint(x: x + 10, y: 90), size: 20)
        }
        for mirrored in [false, true] {
            func map(_ tiles: [EditorObject]) -> LevelDocument {
                LevelDocument(name: "短退階", objects: tiles.map {
                    var tile = $0
                    if mirrored { tile.position.y = height - tile.position.y }
                    return tile
                }, mapSize: .small, canvasHeight: height)
            }
            func sections(_ tiles: [EditorObject]) -> [Range<CGFloat>] {
                LowToleranceScan(map: map(tiles), startX: 0).sections
            }
            let gravity: CGFloat = mirrored ? 1 : -1
            let start = StartConfiguration(position: CGPoint(x: 4290, y: mirrored ? height - 114 : 114),
                                           gravity: gravity)
            var rules = GameParameters()
            rules.playerSpeed = 300
            var run = try RunSimulation(level: map(step), isPractice: true, start: start, parameters: rules)
            let landedY = mirrored ? height - 74 : 74
            for _ in 0..<120 where !(run.grounded && abs(run.position.y - landedY) < 0.000001) {
                run.step(RunSimulation.tick)
            }
            XCTAssertEqual(run.status, .running)
            XCTAssertTrue(run.grounded)
            XCTAssertEqual(run.position.y, landedY, accuracy: 0.000001)
            XCTAssertLessThan(4440 - run.position.x, 60, "確實落地，但剩餘跑面不足一格")
            XCTAssertEqual(sections(step + [pit(at: 4440)]).first?.lowerBound, 4320)
            XCTAssertEqual(sections(step), [4320..<4440], "落地後沒有一格淨長，末端沒有坑牆也須計數")
            XCTAssertTrue(sections([track(4260, 366), track(4320, 326)]).isEmpty,
                          "退階入口貼近邊界，角色無法站上去")
            // 角色直徑 28，通道 32 仍能貼面穿過，27 則會被危險物堵住。
            let extended = step + [track(4441.875, 40, kind: .speed)]
            for (gap, passable) in [(CGFloat(32), true), (27, false)] {
                var wall = pit(at: 4440)
                wall.position.y = 70 + gap
                let tiles = extended + [wall]
                XCTAssertEqual(sections(tiles).isEmpty, passable)
                let entry = StartConfiguration(position: CGPoint(x: 4410, y: landedY), gravity: gravity)
                var passage = try RunSimulation(level: map(tiles), isPractice: true, start: entry, parameters: rules)
                for _ in 0..<60 where passage.status == .running && !passage.isBlocked && passage.position.x < 4470 {
                    passage.step(RunSimulation.tick)
                }
                XCTAssertEqual(passage.position.x >= 4470, passable)
            }
            XCTAssertTrue(sections(extended + [pit(at: 4502)]).isEmpty)
            XCTAssertEqual(sections(step + [track(4442, 40, kind: .speed)]), [4320..<4440])
        }
    }

    func testLowToleranceCountsLandingReachableOnlyAtLowerSpeed() throws {
        let height: CGFloat = 540
        for upper in [true, false] {
            func tile(_ kind: EditorObjectKind, x: CGFloat, y: CGFloat) -> EditorObject {
                EditorObject(kind: kind, position: CGPoint(x: x, y: upper ? y : height - y))
            }
            let lip = tile(.platform, x: 4260, y: 220)
            let shelf = tile(.platform, x: 4380, y: 20)
            let map = LevelDocument(name: "多速度退階", objects: [lip, shelf], mapSize: .small, canvasHeight: height)
            let start = StartConfiguration(position: CGPoint(x: 4260, y: upper ? 254 : height - 254),
                                           gravity: upper ? -1 : 1)
            for speed in [120, 300] {
                var run = try RunSimulation(level: map, isPractice: true, start: start,
                                            parameters: .init(playerSpeed: speed))
                var landing: CGFloat?
                for _ in 0..<220 where run.status == .running && landing == nil {
                    run.step(RunSimulation.tick)
                    if run.grounded, abs(run.position.y - (upper ? 54 : height - 54)) < 0.000001 {
                        landing = run.position.x
                    }
                }
                XCTAssertEqual(landing != nil, speed == 120)
                if let landing { XCTAssertLessThan(4440 - landing, 60) }
            }
            let rules = GameParameters(playerSpeed: 120)
            XCTAssertEqual(LowToleranceScan(map: map, startX: 0, parameters: rules).sections, [4320..<4440])
            var extended = map
            extended.objects.append(tile(.speed, x: 4500, y: 20))
            XCTAssertTrue(LowToleranceScan(map: extended, startX: 0, parameters: rules).sections.isEmpty)
        }
    }

    func testLowToleranceSimultaneousMirroredLandingsCountSeparatelyAndUpdateConsistently() throws {
        let height: CGFloat = 400
        let upper = [(CGFloat(4290), CGFloat(90)), (4350, 50), (4410, 50)].map { x, y in
            EditorObject(kind: .platform, position: CGPoint(x: x, y: y), size: 20)
        }
        let lower = upper.map {
            var tile = $0
            tile.id = UUID()
            tile.position.y = height - tile.position.y
            return tile
        }
        var map = LevelDocument(name: "上下同 x 短退階", objects: upper + lower,
                                mapSize: .small, canvasHeight: height)
        var rules = GameParameters()
        rules.playerSpeed = 300
        for mirrored in [false, true] {
            let start = StartConfiguration(position: CGPoint(x: 4290, y: mirrored ? height - 114 : 114),
                                           gravity: mirrored ? 1 : -1)
            var run = try RunSimulation(level: map, isPractice: true, start: start, parameters: rules)
            let landedY: CGFloat = mirrored ? height - 74 : 74
            for _ in 0..<120 where !(run.grounded && abs(run.position.y - landedY) < 0.000001) {
                run.step(RunSimulation.tick)
            }
            XCTAssertEqual(run.status, .running)
            XCTAssertTrue(run.grounded)
            XCTAssertEqual(run.position.y, landedY, accuracy: 0.000001)
            XCTAssertLessThan(4440 - run.position.x, 60)
        }
        var scan = LowToleranceScan(map: map, startX: 0)
        let landing: Range<CGFloat> = 4320..<4440
        XCTAssertEqual(scan.sections, [landing, landing], "上下實際落點各計一次，同段兩瓦片不重複計")
        let extensions = [CGFloat(50), 350].map {
            EditorObject(kind: .speed, position: CGPoint(x: 4471.875, y: $0), size: 20)
        }
        for extensionTile in extensions {
            map.objects.append(extensionTile)
            scan.update(adding: [extensionTile])
            XCTAssertEqual(scan.sections.count, extensionTile.id == extensions[0].id ? 1 : 0)
            XCTAssertEqual(scan.sections, LowToleranceScan(map: map, startX: 0).sections)
        }
        for extensionTile in extensions.reversed() {
            map.objects.removeAll { $0.id == extensionTile.id }
            scan.update(adding: [], removing: [extensionTile])
            XCTAssertEqual(scan.sections.count, extensionTile.id == extensions[1].id ? 1 : 2)
            XCTAssertEqual(scan.sections, LowToleranceScan(map: map, startX: 0).sections)
        }
        XCTAssertEqual(scan.sections, [landing, landing])
    }

    func testLowToleranceLShapeClosesOnlyOneOfTheLivePassages() {
        let height: CGFloat = 400
        let roof = EditorObject(kind: .platform, position: CGPoint(x: 4380, y: 20))
        let floor = EditorObject(kind: .speed, position: CGPoint(x: 4380, y: 120))
        let stem = EditorObject(kind: .hazard, position: CGPoint(x: 4380, y: 50), size: 20)
        let foot = EditorObject(kind: .hazard, position: CGPoint(x: 4380, y: 70), size: 20)
        let toe = EditorObject(kind: .hazard, position: CGPoint(x: 4400, y: 70), size: 20)
        for mirrored in [false, true] {
            func mirror(_ object: EditorObject) -> EditorObject {
                var copy = object
                if mirrored { copy.position.y = height - copy.position.y }
                return copy
            }
            let map = LevelDocument(name: "L 形通道", objects: [roof, floor, stem, foot, toe].map(mirror),
                                    mapSize: .small, canvasHeight: height)
            var scan = LowToleranceScan(map: map, startX: 0)
            XCTAssertEqual(scan.sections, [4370..<4410])
            scan.update(adding: [], removing: [foot, toe].map(mirror))
            XCTAssertTrue(scan.sections.isEmpty)
            scan.update(adding: [foot, toe].map(mirror))
            XCTAssertEqual(scan.sections, LowToleranceScan(map: map, startX: 0).sections)
            let outside = [roof, floor, stem, foot, toe].map {
                var shifted = $0
                shifted.position.y += 60
                return mirror(shifted)
            }
            var bypass = map
            bypass.objects = outside
            XCTAssertTrue(LowToleranceScan(map: bypass, startX: 0).sections.isEmpty,
                          "外側上下都還有活路")
        }
    }

    func testLowToleranceDoubleLayerUsesLatestReachableFlipContact() {
        let height: CGFloat = 400
        let lip = EditorObject(kind: .platform, position: CGPoint(x: 4320, y: 100), size: 40)
        let launch = EditorObject(kind: .platform, position: CGPoint(x: 4280, y: 300), size: 40)
        let target = [4350.0, 4410.0, 4471.875].map { x in
            EditorObject(kind: x == 4471.875 ? .speed : .platform, position: CGPoint(x: x, y: 50), size: 20)
        }
        for mirrored in [false, true] {
            func sections(_ tiles: [EditorObject]) -> [Range<CGFloat>] {
                let map = LevelDocument(name: "雙層翻轉", objects: tiles.map {
                    var tile = $0
                    if mirrored { tile.position.y = height - tile.position.y }
                    return tile
                }, mapSize: .small, canvasHeight: height)
                return LowToleranceScan(map: map, startX: 0).sections
            }
            XCTAssertEqual(sections([lip, launch] + Array(target.prefix(2))), [4320..<4440])
            XCTAssertTrue(sections([lip, launch] + target).isEmpty)
            XCTAssertTrue(sections([target[0]]).isEmpty, "沒有可起跳表面，不能當作低容錯的活路")
            XCTAssertEqual(sections([launch, target[1]]), [4380..<4440])
        }
    }

    func testLastSupportedFlipChecksRemainingRunwayAfterLanding() throws {
        let height: CGFloat = 400
        for mirrored in [false, true] {
            func tile(_ x: CGFloat, _ y: CGFloat, _ kind: EditorObjectKind) -> EditorObject {
                EditorObject(kind: kind, position: CGPoint(x: x, y: mirrored ? height - y : y), size: 20)
            }
            for (kind, speed, short) in [(EditorObjectKind.platform, 210, false), (.platform, 260, true), (.speed, 210, true)] {
                let runway = [tile(4350, 50, .platform), tile(4410, 50, .platform), tile(4471.875, 50, .speed)]
                let source = tile(4290, 290, kind)
                let level = LevelDocument(name: "末幀翻轉", objects: [source] + runway, mapSize: .small, canvasHeight: height)
                let rules = GameParameters(playerSpeed: speed, computerSpeed: speed)
                let start = StartConfiguration(position: CGPoint(x: 4290, y: mirrored ? height - 266 : 266),
                                               gravity: mirrored ? -1 : 1)
                var run = try RunSimulation(level: level, isPractice: true, start: start, parameters: rules)
                for _ in 0..<60 {
                    var next = run
                    next.step(RunSimulation.tick)
                    if !next.grounded { break }
                    run = next
                }
                XCTAssertTrue(run.grounded)
                XCTAssertLessThan(run.position.x - RunSimulation.radius, source.bounds.maxX)
                var later = run
                later.step(RunSimulation.tick)
                XCTAssertFalse(later.grounded)
                run.flip()
                for _ in 0..<120 where !run.grounded { run.step(RunSimulation.tick) }
                XCTAssertTrue(run.grounded)
                XCTAssertEqual(run.position.y, mirrored ? height - 74 : 74, accuracy: 0.000001)
                XCTAssertEqual(runway.last!.bounds.maxX - run.position.x < 60, short)
                var scan = LowToleranceScan(map: level, startX: 0, parameters: rules)
                XCTAssertEqual(scan.sections, short ? [4320..<4501.875] : [])
                let extra = tile(4531.875, 50, .platform)
                scan.update(adding: [extra])
                XCTAssertTrue(scan.sections.isEmpty)
                scan.update(adding: [], removing: [extra])
                XCTAssertEqual(scan.sections.isEmpty, !short)
                if !short {
                    let boost = tile(4230, 290, .speed)
                    scan.update(adding: [boost])
                    XCTAssertEqual(scan.sections, [4320..<4501.875], "前一格加速離開後仍有餘速")
                    scan.update(adding: [], removing: [boost])
                    XCTAssertTrue(scan.sections.isEmpty)
                }
            }
        }
    }

    func testLastFlipCarriesBoostAcrossScanColumns() {
        func tile(_ x: CGFloat, _ y: CGFloat, _ kind: EditorObjectKind = .platform) -> EditorObject {
            EditorObject(kind: kind, position: CGPoint(x: x, y: y), size: 20)
        }
        let approach = (0..<12).map { tile(4290 - CGFloat($0 * 60), 290) }
        let shelf = [tile(4355, 50), tile(4415, 50), tile(4475, 50, .speed)]
        let level = LevelDocument(name: "長加速引道", objects: approach + shelf, mapSize: .small, canvasHeight: 400)
        let rules = GameParameters(playerSpeed: 240, computerSpeed: 240)
        var scan = LowToleranceScan(map: level, startX: 0, parameters: rules)
        XCTAssertTrue(scan.sections.isEmpty)
        let boost = tile(3570, 290, .speed)
        scan.update(adding: [boost])
        XCTAssertEqual(scan.sections, [4325..<4505])
        scan.update(adding: [], removing: [boost])
        XCTAssertTrue(scan.sections.isEmpty)
    }

    func testLastFlipKeepsDistanceSpeedAboveInitialLimit() {
        let source = EditorObject(kind: .platform, position: CGPoint(x: 4290, y: 290), size: 20)
        let runway = [4350.0, 4410, 4471.875, 4531.875].map {
            EditorObject(kind: .platform, position: CGPoint(x: $0, y: 50), size: 20)
        }
        let level = LevelDocument(name: "飛行跨過加速門檻", objects: [source] + runway, mapSize: .small, canvasHeight: 400)
        var rules = GameParameters(playerSpeed: 300, computerSpeed: 300)
        rules.accelerationStart = 0
        rules.accelerationIncrement = 120
        rules.baseSpeedLimit = 600
        rules.accelerationInterval = 5000
        XCTAssertTrue(LowToleranceScan(map: level, startX: 400, parameters: rules).sections.isEmpty)
        rules.accelerationInterval = 3940
        XCTAssertEqual(LowToleranceScan(map: level, startX: 400, parameters: rules).sections, [4320..<4561.875])
    }

    func testLowToleranceDoesNotCountBoundaryDeathChute() {
        let left: CGFloat = 4320
        let height: CGFloat = 400
        let bypass = EditorObject(kind: .platform, position: CGPoint(x: left + 60, y: height - 20))
        let walls = [left + 20, left + 100].map {
            EditorObject(kind: .hazard, position: CGPoint(x: $0, y: 20))
        }
        let map = LevelDocument(name: "必死孔", objects: walls + [bypass], mapSize: .small, canvasHeight: height)
        XCTAssertTrue(DeadBranchAnalyzer.BoundaryChute(left: left, upper: true).matches(in: map))
        XCTAssertTrue(LowToleranceScan(map: map, startX: 0).sections.isEmpty)
    }

    func testLowToleranceDistanceAndAllSizeQuotas() {
        let start: CGFloat = 437
        let table = [[0, 0, 0, 0, 0], [0, 1, 2, 4, 4], [0, 2, 4, 6, 6]]
        for (difficulty, expected) in zip(MapRecipe.Difficulty.allCases, table) {
            for (size, count) in zip(MapSizeOption.allCases, expected) {
                let policy = LowTolerancePolicy(size: size, difficulty: difficulty)
                XCTAssertEqual(policy.maximumCount, count)
                XCTAssertFalse(policy.permits([(start + 7999)..<(start + 8060)], startX: start))
                let sections = (0...count).map { index -> Range<CGFloat> in
                    let left = start + 8000 + CGFloat(index * 120)
                    return left..<(left + 60)
                }
                XCTAssertTrue(policy.permits(Array(sections.prefix(count)), startX: start))
                XCTAssertFalse(policy.permits(sections, startX: start))
            }
        }
    }

    func testGeneratedMapSeedSweep() {
        let viewport = CGSize(width: 874, height: 402)
        var longBoostGroups: [Int] = []
        var compactProfiles: [String: [Set<[CGFloat]>]] = [:]
        @discardableResult
        func check(_ recipe: MapRecipe, seed: Int, view: CGSize, rules: GameParameters = .init()) -> Int? {
            var rng = MapRNG(state: UInt64(seed))
            let configuration = "\(view) \(recipe.size) \(recipe.players)人 \(recipe.difficulty) seed=\(seed), \(rules)"
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let generated = try recipe.generateVerified(viewport: view, parameters: rules, using: &rng)
                let context = "\(configuration) 歷時 \(ProcessInfo.processInfo.systemUptime - started) 秒"
                return try inspect(generated.map, entry: generated.entry, recipe: recipe, view: view,
                                   rules: rules, context: context)
            } catch {
                XCTFail("\(configuration) 歷時 \(ProcessInfo.processInfo.systemUptime - started) 秒：\(error.localizedDescription)")
                return nil
            }
        }
        func inspect(_ map: LevelDocument, entry: PlayabilityAnalyzer.Witness, recipe: MapRecipe,
                     view: CGSize, rules: GameParameters, context: String) throws -> Int {
            if recipe.size != .xs {
                try assertGeneratedCheckpointReplay(in: map, entry: entry, viewport: view,
                                                    rules: rules, context: context)
            }
            assertNoSolidOverlap(in: map, context: context)
            try assertTerrainGeometry(in: map, recipe: recipe, viewport: view, context: context)
            let branches = boundaryChutes(in: map)
            let startX = LevelDocument.centeredStartX(viewportWidth: view.width)
            let lowTolerance = LowTolerancePolicy(size: recipe.size, difficulty: recipe.difficulty)
            let sections = LowToleranceScan(map: map, startX: startX, parameters: rules).sections
            XCTAssertTrue(lowTolerance.permits(sections, startX: startX), "\(context)：低容錯區 \(sections)")
            let policy = DeadBranchPolicy(size: recipe.size, difficulty: recipe.difficulty)
            XCTAssertLessThanOrEqual(branches.count, policy.maximumCount, context)
            for branch in branches {
                XCTAssertGreaterThanOrEqual(branch.left + 40 - startX, 8000, context)
            }
            var middleStops = Set<UUID>()
            if recipe.size == .xs || view.height < 360 {
                middleStops = Set(interiorRows(in: map, groups: TrackConnectivity.components(in: map.objects),
                                               runwayEnd: startX + 200).compactMap { $0.stop?.id })
                let tracks = floatingPlatforms(in: map).map(\.bounds)
                for mask in hazardComponents(map.objects.filter { $0.kind == .hazard && !middleStops.contains($0.id) }) {
                    let bounds = mask.reduce(CGRect.null) { $0.union($1.bounds) }
                    XCTAssertEqual(bounds.width, 120, context)
                    XCTAssertLessThanOrEqual(bounds.height, 120, context)
                    XCTAssertTrue(tracks.contains {
                        $0.minX == bounds.minX && $0.maxX == bounds.maxX &&
                            ($0.maxY == bounds.minY || $0.minY == bounds.maxY)
                    }, "\(context)：短遮罩連在浮台上")
                }
            }
            if recipe.size == .xs && recipe.difficulty != .easy && view == viewport {
                let key = "\(recipe.players) \(recipe.difficulty)"
                var profiles = compactProfiles[key, default: [[], []]]
                for (index, rail) in outerRails(in: map, runwayEnd: view.width / 2 + 200).enumerated() {
                    profiles[index].insert(rail.map(\.midY))
                }
                compactProfiles[key] = profiles
            }
            let xs = boostSlots(in: map, viewport: view, players: recipe.players, context: context)
            XCTAssertFalse(xs.isEmpty, context)
            var run = 1
            for (a, b) in zip(xs, xs.dropFirst()) {
                if b - a == 120 {
                    run += 1
                    XCTAssertLessThanOrEqual(run, 4, context)
                } else {
                    // 換軌時向右對齊另一網格，奇數人可能多出不足一格的偏移。
                    XCTAssertGreaterThanOrEqual(b - a, CGFloat((recipe.difficulty.spacing - 1) * 120), context)
                    if recipe.size != .xs { longBoostGroups.append(run) }
                    run = 1
                }
            }
            if recipe.size != .xs { longBoostGroups.append(run) }
            return map.objects.filter { $0.kind == .hazard && !middleStops.contains($0.id) }.count
        }
        for seed in 49...68 {
            for players in 1...4 {
                for difficulty in MapRecipe.Difficulty.allCases {
                    let recipe = MapRecipe(name: "種子回歸", players: players, size: .xs, difficulty: difficulty)
                    check(recipe, seed: seed, view: viewport)
                }
            }
        }
        XCTAssertEqual(compactProfiles.count, 8)
        for (key, profiles) in compactProfiles {
            XCTAssertTrue(profiles.allSatisfy { $0.count > 1 }, "上下軌都應隨種子改變：\(key)")
        }
        for size in MapSizeOption.allCases where size != .xs {
            for difficulty in MapRecipe.Difficulty.allCases {
                let recipe = MapRecipe(name: "長圖回歸", players: 4, size: size, difficulty: difficulty)
                check(recipe, seed: 49, view: viewport)
            }
        }
        for (size, players, seed) in [(MapSizeOption.small, 1, 56), (.medium, 2, 61), (.large, 3, 64),
                                      (.extraLarge, 1, 56), (.extraLarge, 2, 61), (.extraLarge, 3, 68)] {
            for difficulty in [MapRecipe.Difficulty.normal, .hard] {
                let recipe = MapRecipe(name: "交錯長圖回歸", players: players, size: size, difficulty: difficulty)
                check(recipe, seed: seed, view: CGSize(width: 667, height: 300))
            }
        }
        let multiTile = longBoostGroups.filter { (2...4).contains($0) }.count
        XCTAssertGreaterThan(longBoostGroups.count, 500)
        XCTAssertEqual(Double(multiTile) / Double(longBoostGroups.count), 0.8, accuracy: 0.03,
                       "\(multiTile)/\(longBoostGroups.count)")
        let custom = GameParameters(playerSpeed: 210, singleWorldSpeed: 205, multiplayerWorldSpeed: 195)
        for (width, players, seed, rules) in [(1366, 2, 49, GameParameters()), (667, 3, 68, custom),
                                              (874, 4, 49, GameParameters())] {
            var previous = 0
            for difficulty in MapRecipe.Difficulty.allCases {
                let recipe = MapRecipe(name: "低高度回歸", players: players, size: .xs, difficulty: difficulty)
                guard let hazards = check(recipe, seed: seed, view: CGSize(width: width, height: 300),
                                          rules: rules) else { continue }
                XCTAssertGreaterThan(hazards, previous, "\(width) \(difficulty)")
                previous = hazards
            }
        }
    }

    func testGeneratedCompactHardMapsCanBeAnalyzedWithoutHints() throws {
        let viewport = CGSize(width: 874, height: 402)
        for (seed, players) in [(50, 2), (52, 2), (52, 4), (55, 2), (55, 4), (60, 2), (66, 2), (67, 2), (67, 4)] {
            var rng = MapRNG(state: UInt64(seed))
            let recipe = MapRecipe(name: "短圖獨立雙路線驗證", players: players, size: .xs, difficulty: .hard)
            let map = try recipe.generate(viewport: viewport, parameters: .init(), using: &rng)
            let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: viewport.width, bundledMapID: nil)
            XCTAssertEqual(report.verdict, .playable, "seed=\(seed), players=\(players)")
            XCTAssertEqual(report.witnesses.count, 2, "seed=\(seed), players=\(players)")
        }
    }

    func testGeneratedOpeningRunwayAndLowHardChannelSeams() throws {
        let standard = CGSize(width: 874, height: 402)
        let low = CGSize(width: 667, height: 300)
        let wide = CGSize(width: 1366, height: 300)
        for (size, players, view, seed, difficulty) in [
            (MapSizeOption.xs, 1, standard, 49, MapRecipe.Difficulty.easy),
            (.xs, 3, standard, 49, .easy),
            (.xs, 1, standard, 49, .normal),
            (.xs, 1, standard, 49, .hard),
            (.small, 1, low, 56, .normal),
            (.xs, 2, wide, 49, .hard),
            (.medium, 2, low, 61, .hard),
            (.extraLarge, 2, low, 61, .hard)
        ] {
            let context = "\(size) \(players)人 \(view) \(difficulty) seed=\(seed)"
            let recipe = MapRecipe(name: "起跑與內軌接縫回歸", players: players, size: size, difficulty: difficulty)
            var rng = MapRNG(state: UInt64(seed))
            do {
                let generated = try recipe.generateVerified(viewport: view, parameters: .init(), using: &rng)
                let start = LevelDocument.centeredStartX(viewportWidth: view.width)
                let lowTolerance = LowToleranceScan(map: generated.map, startX: start).sections
                XCTAssertTrue(LowTolerancePolicy(size: size, difficulty: difficulty).permits(lowTolerance, startX: start),
                              "\(context): 起跑退階或浮台落點 \(lowTolerance) 超出距離或配額")
                assertNoSolidOverlap(in: generated.map, context: context)
                try assertTerrainGeometry(in: generated.map, recipe: recipe, viewport: view, context: context)
                if view == wide {
                    XCTAssertEqual(boostSlots(in: generated.map, viewport: view, players: players, context: context),
                                   [1020, 1260, 1380, 1500])
                }
                if size != .xs {
                    try assertGeneratedCheckpointReplay(in: generated.map, entry: generated.entry, viewport: view,
                                                        rules: .init(), context: context)
                }
            } catch {
                XCTFail("\(context)：\(error.localizedDescription)")
            }
        }
    }

    func testLowHeightThreePlayerEasyLongMaps() throws {
        let viewport = CGSize(width: 667, height: 300)
        for (size, seed) in [(MapSizeOption.small, 56), (.medium, 61), (.large, 64), (.extraLarge, 68)] {
            let recipe = MapRecipe(name: "矮三人簡單長圖", players: 3, size: size, difficulty: .easy)
            var rng = MapRNG(state: UInt64(seed))
            let generated = try recipe.generateVerified(viewport: viewport, parameters: .init(), using: &rng)
            let context = "\(size) seed=\(seed)"
            assertNoSolidOverlap(in: generated.map, context: context)
            try assertTerrainGeometry(in: generated.map, recipe: recipe, viewport: viewport, context: context)
            try assertGeneratedCheckpointReplay(in: generated.map, entry: generated.entry, viewport: viewport,
                                                rules: .init(), context: context)
        }
    }

    func testGeneratedMapsSupportRequestedPlayersAndTwoRoutes() throws {
        let viewport = CGSize(width: 874, height: 402)
        for count in 1...4 {
            for difficulty in MapRecipe.Difficulty.allCases {
                let recipe = MapRecipe(name: "測試", players: count, size: .xs, difficulty: difficulty)
                let map = try recipe.generate(viewport: viewport, parameters: .init())
                let starts = try map.startConfigurations(x: 437)
                XCTAssertEqual(starts.count, count)
                XCTAssertTrue(map.objects.contains { $0.kind == .hazard })
                let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: viewport.width, bundledMapID: nil)
                XCTAssertEqual(report.verdict, .playable)
                XCTAssertEqual(report.witnesses.count, 2)
                // 用正式物理逐步重播兩條經過不同支撐面或通道的路線。
                for witness in report.witnesses {
                    var run = try RunSimulation(level: map, initialViewportWidth: viewport.width)
                    let flips = Set(witness.flipTicks)
                    XCTAssertFalse(flips.isEmpty)
                    for tick in 0..<witness.finishTick {
                        if flips.contains(tick) { run.flip() }
                        run.step(RunSimulation.tick)
                    }
                    XCTAssertEqual(run.status, .won)
                }
                // 每個起點都應先通過緩衝區，再因沒有換線而掉出場外。
                for start in starts {
                    var idle = try RunSimulation(level: map, start: start, initialViewportWidth: viewport.width)
                    for _ in 0..<1600 where idle.status == .running { idle.step(RunSimulation.tick) }
                    XCTAssertEqual(idle.status, .dead)
                    XCTAssertGreaterThanOrEqual(idle.position.x - start.position.x, 200)
                    XCTAssertTrue(idle.position.y < RunSimulation.radius ||
                                  idle.position.y > viewport.height - RunSimulation.radius)
                }
                XCTAssertEqual(map.mapSize, .xs)
                XCTAssertEqual(map.objects.filter { $0.kind == .finish }.count, 1)
            }
        }
    }

    @MainActor
    func testGenerationRechecksStorageLimitAndKeepsEdits() throws {
        XCTAssertEqual(LocalMapStore.maxMapCount, 20)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let maps = (0..<(LocalMapStore.maxMapCount - 1)).map { _ in makeLevel() }
        try store.save(maps)
        let added = makeLevel()
        let saved = try MapGeneration.append(added, to: store)
        XCTAssertEqual(saved.count, LocalMapStore.maxMapCount)
        XCTAssertThrowsError(try MapGeneration.append(makeLevel(), to: store))
        XCTAssertEqual(Set(try store.load().map(\.id)), Set(maps.map(\.id) + [added.id]))
    }

    func testTwentyMapCapacityPreservesLegacyRejectsTwentyFirstAndReopensEdits() throws {
        XCTAssertEqual(LocalMapStore.maxMapCount, 20)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "map-capacity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let key = "gravity-runforge.saved-maps.v1"
        let maps = (0..<21).map { _ in makeLevel() }
        let legacyData = try JSONEncoder().encode(Array(maps.prefix(10)))
        defaults.set(legacyData, forKey: key)
        let store = LocalMapStore(directory: directory, defaults: defaults)
        let migrated = try store.load()
        XCTAssertEqual(migrated.count, 10)
        XCTAssertEqual(Set(migrated.map(\.id)), Set(maps.prefix(10).map(\.id)))
        XCTAssertEqual(defaults.data(forKey: key), legacyData)
        let primary = directory.appendingPathComponent("maps.json")
        let migratedData = try Data(contentsOf: primary)
        let reopenedLegacy = try LocalMapStore(directory: directory, defaults: defaults).load()
        XCTAssertEqual(reopenedLegacy.count, 10)
        XCTAssertEqual(try Data(contentsOf: primary), migratedData)

        var fullLibrary = Array(maps.prefix(20))
        try store.save(fullLibrary)
        XCTAssertEqual(try store.load().count, 20)
        let files = ["maps.json", "maps.backup-1.json"]
        let before = try files.map { try Data(contentsOf: directory.appendingPathComponent($0)) }
        XCTAssertThrowsError(try store.save(maps))
        XCTAssertEqual(try files.map { try Data(contentsOf: directory.appendingPathComponent($0)) }, before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("maps.backup-2.json").path))
        XCTAssertEqual(Set(try store.load().map(\.id)), Set(fullLibrary.map(\.id)))

        fullLibrary[0].name = "滿額仍可更新"
        fullLibrary[0].objects[0].position.x += 40
        fullLibrary[0].updatedAt = Date(timeIntervalSince1970: 100)
        try store.save(fullLibrary)
        let reopened = try LocalMapStore(directory: directory, defaults: defaults).load()
        XCTAssertEqual(reopened.count, 20)
        XCTAssertEqual(Set(reopened.map(\.id)), Set(fullLibrary.map(\.id)))
        // 比對每張內容，確保未編輯的十九張也原樣保留。
        for expected in fullLibrary {
            let actual = try XCTUnwrap(reopened.first { $0.id == expected.id })
            XCTAssertEqual(actual.name, expected.name)
            XCTAssertEqual(actual.objects, expected.objects)
            XCTAssertEqual(actual.updatedAt, expected.updatedAt)
        }
        XCTAssertEqual(defaults.data(forKey: key), legacyData)
    }

    func testLongGeneratedMapSeed49NormalFourPlayers() throws {
        let recipe = MapRecipe(name: "長距離", players: 4, size: .extraLarge, difficulty: .normal)
        let viewport = CGSize(width: 874, height: 402)
        let rules = GameParameters()
        var rng = MapRNG(state: 49)
        // generate 只有在原分析器已重播兩條主路及其餘起點的路線後才會回傳。
        let map = try recipe.generate(viewport: viewport, parameters: rules, using: &rng)
        XCTAssertEqual(map.dimensions.width, 46000)
        for mode in [rules, rules.multiplayerValidation] {
            XCTAssertEqual(try map.runwayStarts(viewportWidth: viewport.width, parameters: mode, isCancelled: { false }).count, 4)
        }
        try assertTerrainGeometry(in: map, recipe: recipe, viewport: viewport, context: "XL / 普通 / 4 人 / seed 49")
    }

    @MainActor
    func testGeneratedXLMapGameSceneEntryAndReentry() async throws {
        continueAfterFailure = false
        let viewport = CGSize(width: 874, height: 402)
        let recipe = MapRecipe(name: "XL scene entry", players: 4, size: .extraLarge, difficulty: .normal)
        var rng = MapRNG(state: 49)
        let generated = try recipe.generate(viewport: viewport, parameters: .init(), using: &rng)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        try store.save([generated])
        let map = try XCTUnwrap(store.load().first)
        let objects = map.objects.filter { $0.kind != .spawn && !$0.isFullHeightMarker }
        let expectedTextureCounts = [EditorObjectKind.platform, .speed, .hazard].reduce(into: [String: Int]()) {
            $0[$1.assetName] = 1
        }
        XCTAssertEqual(map.dimensions.width, 46000)
        XCTAssertGreaterThan(objects.count, 1000)

        let frame = CGRect(origin: .zero, size: viewport)
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: windowScene)
        let controller = UIViewController()
        let view = SKView(frame: frame)
        controller.view.addSubview(view)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }

        print("MAP35 map width=\(map.dimensions.width) objects=\(map.objects.count) sprites=\(objects.count)")
        let artwork = TrackConnectivity.displayBounds(in: map.objects)
        XCTAssertFalse(artwork.isEmpty)
        for entry in 1...3 {
            let before = sceneEntryFootprintMiB()
            var scene: GameScene? = GameScene(level: map)
            weak var releasedScene = scene
            let start = CACurrentMediaTime()
            autoreleasepool { view.presentScene(scene) }
            let elapsed = CACurrentMediaTime() - start
            try await Task.sleep(for: .milliseconds(350))
            autoreleasepool {
                let sprites = scene?.children.compactMap { $0 as? SKSpriteNode } ?? []
                XCTAssertEqual(sprites.count, objects.count)
                var textureIDs: [String: Set<ObjectIdentifier>] = [:]
                for (object, sprite) in zip(objects, sprites) {
                    let physical = object.bounds(inMapHeight: map.canvasHeight)
                    let bounds = artwork[object.id] ?? physical
                    XCTAssertTrue(physical.contains(bounds))
                    XCTAssertEqual(physical.height, bounds.height)
                    XCTAssertEqual(sprite.size, bounds.size)
                    XCTAssertEqual(sprite.position, CGPoint(x: bounds.midX, y: map.canvasHeight - bounds.midY))
                    guard let texture = sprite.texture else {
                        XCTFail("Missing texture for \(object.kind)")
                        continue
                    }
                    textureIDs[object.kind.assetName, default: []].insert(ObjectIdentifier(texture))
                }
                let counts = textureIDs.mapValues(\.count)
                print("MAP35 entry=\(entry) present_ms=\(Int(elapsed * 1000)) footprint_mib_before=\(before) "
                    + "footprint_mib_rendered=\(sceneEntryFootprintMiB()) textures=\(counts.sorted { $0.key < $1.key })")
                XCTAssertEqual(counts, expectedTextureCounts)
                XCTAssertEqual(Set(textureIDs.values.flatMap { $0 }).count, expectedTextureCounts.count)
            }
            autoreleasepool { view.presentScene(nil) }
            scene = nil
            try await Task.sleep(for: .milliseconds(350))
            print("MAP35 exit=\(entry) released=\(releasedScene == nil) footprint_mib=\(sceneEntryFootprintMiB())")
            XCTAssertNil(releasedScene)
        }
    }

    private func sceneEntryFootprintMiB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
    }

    @MainActor
    func testMapMetadataTracksSavedRevisionsAndRules() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        var map = makeLevel()
        try store.save([map])
        let cache = MapMetadataCache(store: store)
        let rules = GameParameters.load()
        let ratio: CGFloat = 2
        cache.preload(ratio: ratio)
        XCTAssertTrue(cache.catalog.maps.contains { $0.id == map.id })
        let first = await cache.metadata(for: map, ratio: ratio, bundled: false, parameters: rules)
        let again = await cache.metadata(for: map, ratio: ratio, bundled: false, parameters: rules)
        XCTAssertTrue(first === again)
        var faster = rules
        faster.playerSpeed += 1
        let adjusted = await cache.metadata(for: map, ratio: ratio, bundled: false, parameters: faster)
        XCTAssertFalse(first === adjusted)
        let wider = await cache.metadata(for: map, ratio: 2.5, bundled: false, parameters: rules)
        XCTAssertFalse(first === wider)

        map.updatedAt.addTimeInterval(1)
        map.name = "Updated"
        map.objects = []
        try store.save([map])
        cache.preload(ratio: ratio, savedMaps: [map])
        XCTAssertEqual(cache.catalog.maps.first { $0.id == map.id }?.name, "Updated")
        let edited = await cache.metadata(for: map, ratio: ratio, bundled: false, parameters: rules)
        XCTAssertFalse(first === edited)
        XCTAssertEqual(edited.capacity, 0)
        try store.save([])
        cache.preload(ratio: ratio, savedMaps: [])
        XCTAssertFalse(cache.catalog.maps.contains { $0.id == map.id })
        cache.warmup?.cancel()
    }

    func testParameterButtonsMoveToAdjacentMultiplesAndRespectLimits() {
        for (range, step) in [(GameParameters.speedRange, 5), (GameParameters.boostRange, 5),
                              (GameParameters.strengthRange, 1)] {
            let stops = range.filter { $0.isMultiple(of: step) }
            for current in range {
                XCTAssertEqual(GameParameters.stepped(current, increasing: false, in: range),
                               stops.last { $0 < current } ?? range.lowerBound)
                XCTAssertEqual(GameParameters.stepped(current, increasing: true, in: range),
                               stops.first { $0 > current } ?? range.upperBound)
            }
        }
    }

    func testCustomGameParametersReachSimulationAndPersist() throws {
        let suite = "game-parameters-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(GameParameters.load(from: defaults), GameParameters())

        var rules = GameParameters()
        rules.playerSpeed = 210
        rules.computerSpeed = 150
        rules.singleWorldSpeed = 200
        rules.multiplayerWorldSpeed = 170
        rules.computerStrength = 5
        rules.boostIncrement = 25
        rules.save(to: defaults)
        XCTAssertEqual(GameParameters.load(from: defaults), rules)
        XCTAssertLessThan(rules.computerDecisionInterval, GameParameters().computerDecisionInterval)
        XCTAssertGreaterThan(rules.computerLookaheadTicks, GameParameters().computerLookaheadTicks)

        var level = makeLevel()
        level.objects.removeAll { $0.position == CGPoint(x: 60, y: 220) }
        level.objects.append(EditorObject(kind: .speed, position: CGPoint(x: 60, y: 220)))
        let runner = try RunSimulation(level: level, parameters: rules)
        XCTAssertEqual(runner.speed, 235)
        XCTAssertEqual(runner.effectiveWorldSpeed, 200)
        let roster = LocalRaceParticipant.configured(from: [.human, .computer, .empty, .empty])
        let starts = Array(try level.startConfigurations().prefix(2))
        let race = try LocalRace(level: level, starts: starts, participants: roster, parameters: rules)
        XCTAssertEqual(race.players.map(\.speed), [210, 150])
        XCTAssertEqual(rules.multiplayerValidation.singleWorldSpeed, 170)
    }

    func testGameParametersV1MigrationAndV2RoundTrip() throws {
        let suite = "game-parameters-migration-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(GameParameters.storageKey, "runner.gameParameters.v2")
        XCTAssertEqual(GameParameters.load(from: defaults), GameParameters())
        XCTAssertEqual(GameParameters().multiplayerWorldSpeed, 170)

        for oldMultiplayerSpeed in [180, 195] {
            defaults.removePersistentDomain(forName: suite)
            let legacy: [String: Int] = [
                "playerSpeed": 210, "computerSpeed": 150, "singleWorldSpeed": 200,
                "multiplayerWorldSpeed": oldMultiplayerSpeed, "computerStrength": 5, "boostIncrement": 25
            ]
            let data = try JSONSerialization.data(withJSONObject: legacy)
            defaults.set(data, forKey: "runner.gameParameters.v1")
            var expected = GameParameters(playerSpeed: 210, computerSpeed: 150, singleWorldSpeed: 200,
                                          multiplayerWorldSpeed: oldMultiplayerSpeed == 180 ? 170 : 195,
                                          computerStrength: 5, boostIncrement: 25)
            XCTAssertEqual(GameParameters.load(from: defaults), expected)
            let migratedData = try XCTUnwrap(defaults.data(forKey: GameParameters.storageKey))
            XCTAssertEqual(try JSONDecoder().decode(GameParameters.self, from: migratedData), expected)
            XCTAssertEqual(GameParameters.load(from: defaults), expected)
            XCTAssertEqual(defaults.data(forKey: "runner.gameParameters.v1"), data)
            expected.multiplayerWorldSpeed = 180
            expected.save(to: defaults)
            XCTAssertEqual(GameParameters.load(from: defaults), expected, "v2 手調 180 不再遷移")
            XCTAssertEqual(try JSONDecoder().decode(GameParameters.self, from:
                XCTUnwrap(defaults.data(forKey: GameParameters.storageKey))), expected)
        }
    }

    func testNewWorldParametersProduceActualSoloAndRaceDisplacement() throws {
        let rails = (0..<16).flatMap { column in
            [20, 380].map { y in
                EditorObject(kind: .platform, position: CGPoint(x: column * 120 + 60, y: y))
            }
        }
        var map = LevelDocument(name: "速度位移回歸", objects: rails + [
            EditorObject(kind: .finish, position: CGPoint(x: 1750, y: 200), spansMapHeight: true)
        ], mapSize: .xs, canvasHeight: 400)
        let starts = [
            StartConfiguration(position: CGPoint(x: 200, y: 346), gravity: 1),
            StartConfiguration(position: CGPoint(x: 200, y: 54), gravity: -1)
        ]
        for boosted in [false, true] {
            if boosted {
                map.objects = map.objects.map {
                    $0.kind == .platform && $0.position.y == 380
                        ? EditorObject(kind: .speed, position: $0.position) : $0
                }
            }
            var solo = try RunSimulation(level: map, start: starts[0], initialViewportWidth: 400)
            var race = try LocalRace(level: map, starts: starts)
            race.setViewportWidth(400)
            race.press(player: 0)
            race.press(player: 1)
            race.advance(3)
            for _ in 0..<60 {
                solo.step(RunSimulation.tick)
                race.advance(RunSimulation.tick)
            }
            XCTAssertEqual(solo.status, .running)
            XCTAssertEqual(race.phase, .running)
            XCTAssertEqual(solo.position.x - 200, boosted ? 120 : 90, accuracy: 1e-8)
            XCTAssertEqual(solo.worldProgress, boosted ? 100 : 92.5, accuracy: 1e-8)
            // 多人第一步以基速接觸加速面，第二步才用最快存活者的 240。
            XCTAssertEqual(race.worldProgress, boosted ? 99.75 : 85, accuracy: 1e-8)
            XCTAssertEqual(race.players[0].position.x - 200, boosted ? 119.5 : 90, accuracy: 1e-8)
            XCTAssertEqual(race.players[1].position.x - 200, 90, accuracy: 1e-8)
            if boosted {
                solo.setViewportWidth(20)
                let left = solo.worldProgress
                let x = solo.position.x
                solo.step(RunSimulation.tick)
                XCTAssertEqual(solo.worldProgress - left, 240 * RunSimulation.tick, accuracy: 1e-8)
                XCTAssertEqual(solo.position.x - x, 240 * RunSimulation.tick, accuracy: 1e-8)
                for _ in 0..<240 { race.advance(RunSimulation.tick) }
                XCTAssertTrue(race.players[0].isAtRightEdge)
                let progress = race.worldProgress
                race.advance(RunSimulation.tick)
                XCTAssertEqual(race.worldProgress - progress, 240 * RunSimulation.tick, accuracy: 1e-8)
            }
        }
    }

    func testDifferentHumanAndComputerSpeedsCanUseDifferentStarts() {
        let low = StartConfiguration(position: CGPoint(x: 100, y: 35), gravity: 1)
        let close = StartConfiguration(position: CGPoint(x: 100, y: 45), gravity: -1)
        let high = StartConfiguration(position: CGPoint(x: 100, y: 80), gravity: -1)
        let roster = LocalRaceParticipant.configured(from: [.computer, .human, .empty, .empty])
        XCTAssertEqual(LocalRaceParticipant.assignStarts(to: roster, human: [low], computer: [close, high]), [high, low])
        XCTAssertTrue(LocalRaceParticipant.assignStarts(to: roster, human: [low], computer: [close]).isEmpty)
    }

    private struct StartBranchRNG: RandomNumberGenerator {
        var choices: [UInt64]
        private var index = 0

        init(_ choices: [UInt64]) { self.choices = choices }

        mutating func next() -> UInt64 {
            defer { index += 1 }
            return index < choices.count ? choices[index] : 0
        }
    }

    func testStartAssignmentAlwaysFindsTheOnlyFeasibleConfiguration() {
        let low = StartConfiguration(position: CGPoint(x: 100, y: 35), gravity: 1)
        let blocked = StartConfiguration(position: CGPoint(x: 100, y: 45), gravity: -1)
        let high = StartConfiguration(position: CGPoint(x: 100, y: 80), gravity: -1)
        let roster = LocalRaceParticipant.configured(from: [.computer, .human, .empty, .empty])
        for choice: UInt64 in 0..<5 {
            var rng = StartBranchRNG(Array(repeating: choice, count: 4))
            // 電腦不能貪心拿低位附近的候選，否則真人將無處可放。
            XCTAssertEqual(LocalRaceParticipant.assignStarts(to: roster, human: [low],
                computer: [blocked, high], using: &rng), [high, low])
        }
        var rng = StartBranchRNG([0])
        XCTAssertTrue(LocalRaceParticipant.assignStarts(to: roster, human: [low],
            computer: [blocked], using: &rng).isEmpty)
    }

    func testEveryFeasibleStartAssignmentIsReachableWithoutRandomTrials() {
        let starts = [35, 75, 115].map {
            StartConfiguration(position: CGPoint(x: 100, y: $0), gravity: 1)
        }
        let roster = LocalRaceParticipant.configured(from: [.human, .human, .empty, .empty])
        var observed: Set<[Int]> = []
        // 三個候選最多走三層、每層最多三分支，窮舉注入的分支指令而非靠抽樣碰運氣。
        for first: UInt64 in 0..<3 {
            for second: UInt64 in 0..<3 {
                for third: UInt64 in 0..<3 {
                    var rng = StartBranchRNG([first, second, third])
                    let assigned = LocalRaceParticipant.assignStarts(to: roster, human: starts,
                                                                     computer: [], using: &rng)
                    XCTAssertEqual(assigned.count, 2)
                    observed.insert(assigned.map { starts.firstIndex(of: $0)! })
                }
            }
        }
        XCTAssertEqual(observed, Set([[0, 1], [1, 0], [0, 2], [2, 0], [1, 2], [2, 1]]))
    }

    func testRandomAssignmentExcludesOverlappingAndDuplicateCandidates() {
        let starts = [35, 45, 80].map {
            StartConfiguration(position: CGPoint(x: 100, y: $0), gravity: 1)
        }
        let roster = LocalRaceParticipant.configured(from: [.human, .computer, .empty, .empty])
        var observed: Set<[Int]> = []
        for first: UInt64 in 0..<3 {
            for second: UInt64 in 0..<3 {
                for third: UInt64 in 0..<3 {
                    var rng = StartBranchRNG([first, second, third])
                    let assigned = LocalRaceParticipant.assignStarts(to: roster,
                        human: starts + [starts[0]], computer: starts, using: &rng)
                    XCTAssertEqual(assigned.count, 2)
                    guard assigned.count == 2 else { continue }
                    XCTAssertGreaterThanOrEqual(abs(assigned[0].position.y - assigned[1].position.y),
                                                2 * RunSimulation.radius)
                    observed.insert(assigned.map { starts.firstIndex(of: $0)! })
                }
            }
        }
        XCTAssertEqual(observed, Set([[0, 2], [2, 0], [1, 2], [2, 1]]))
    }

    func testMixedSpeedCandidatesKeepAllAndOnlyEligibleAssignments() {
        let starts = [35, 75, 115].map {
            StartConfiguration(position: CGPoint(x: 100, y: $0), gravity: 1)
        }
        let roster = LocalRaceParticipant.configured(from: [.human, .computer, .empty, .empty])
        // 代表分別以真人、AI 速度通過驗證的候選；共同位置只算一個淨空。
        let human = Array(starts.prefix(2))
        let computer = Array(starts.suffix(2))
        var observed: Set<[Int]> = []
        for first: UInt64 in 0..<3 {
            for second: UInt64 in 0..<3 {
                for third: UInt64 in 0..<3 {
                    var rng = StartBranchRNG([first, second, third])
                    let assigned = LocalRaceParticipant.assignStarts(to: roster, human: human,
                                                                     computer: computer, using: &rng)
                    XCTAssertEqual(assigned.count, 2)
                    guard assigned.count == 2 else { continue }
                    XCTAssertTrue(human.contains(assigned[0]))
                    XCTAssertTrue(computer.contains(assigned[1]))
                    observed.insert(assigned.map { starts.firstIndex(of: $0)! })
                }
            }
        }
        XCTAssertEqual(observed, Set([[0, 1], [0, 2], [1, 2]]))
    }

    func testFourPlayerAssignmentDoesNotLoseFeasibleMixedRoster() {
        let starts = [35, 75, 115, 155, 195].map {
            StartConfiguration(position: CGPoint(x: 100, y: $0), gravity: 1)
        }
        let roster = LocalRaceParticipant.configured(from: [.computer, .human, .computer, .human])
        let human = [starts[0], starts[2]]
        let computer = [starts[0], starts[1], starts[3], starts[4]]
        for choice: UInt64 in 0..<5 {
            var rng = StartBranchRNG(Array(repeating: choice, count: 5))
            let assigned = LocalRaceParticipant.assignStarts(to: roster, human: human,
                                                             computer: computer, using: &rng)
            XCTAssertEqual(assigned.count, 4)
            XCTAssertEqual(Set(assigned.map(\.position.y)).count, 4)
            for (index, start) in assigned.enumerated() {
                XCTAssertTrue((roster[index].isComputer ? computer : human).contains(start))
            }
        }
    }

    func testWorldScrollFloorOffsetAndRightEdgeOverride() throws {
        XCTAssertEqual(RunSimulation.baseSpeed, 180)
        XCTAssertEqual(RunSimulation.worldFollowSpeedOffset, 40)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 180, rightEdgeReached: false), 185)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 180, rightEdgeReached: true), 185)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 190, rightEdgeReached: false), 185)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 225, rightEdgeReached: false), 185)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 226, rightEdgeReached: false), 186)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 240, rightEdgeReached: false), 200)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 300, rightEdgeReached: false), 260)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 240, rightEdgeReached: true), 240)

        var solo = try RunSimulation(level: makeLevel())
        solo.step(RunSimulation.tick)
        XCTAssertEqual(solo.worldProgress, 185 * RunSimulation.tick, accuracy: 1e-8)
        var practice = try RunSimulation(level: makeLevel(), isPractice: true)
        practice.step(RunSimulation.tick)
        XCTAssertEqual(practice.effectiveWorldSpeed, 0)

        var baseRace = try startRace(makeLevel(), count: 4)
        baseRace.advance(RunSimulation.tick)
        XCTAssertEqual(baseRace.worldProgress, 170 * RunSimulation.tick, accuracy: 1e-8)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 194, rightEdgeReached: false,
                                                     minimumSpeed: LocalRace.minimumWorldSpeed), 170)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 211, rightEdgeReached: false,
                                                     minimumSpeed: LocalRace.minimumWorldSpeed), 171)
        XCTAssertEqual(RunSimulation.worldScrollSpeed(fastestPlayerSpeed: 150, rightEdgeReached: true,
                                                     minimumSpeed: LocalRace.minimumWorldSpeed), 170)

        var map = makeLevel()
        map.objects.removeAll { $0.position == CGPoint(x: 60, y: 220) }
        map.objects.append(EditorObject(kind: .speed, position: CGPoint(x: 60, y: 220)))
        var race = try startRace(map, count: 4)
        race.advance(RunSimulation.tick)
        XCTAssertEqual(race.players.map(\.speed).max(), 240)
        let progress = race.worldProgress
        race.advance(RunSimulation.tick)
        XCTAssertEqual(race.worldProgress - progress, 200 * RunSimulation.tick, accuracy: 1e-8)
    }

    func testCenteredStartIgnoresLeftEdgeAndUsesActualViewportWidth() throws {
        var level = makeLevel()
        level.objects.removeAll { $0.kind == .finish }
        level.objects.append(EditorObject(kind: .finish, position: CGPoint(x: 580, y: 120), spansMapHeight: true))
        for width: CGFloat in [400, 480] {
            let starts = try level.runwayStarts(viewportWidth: width, isCancelled: { false })
            XCTAssertFalse(starts.isEmpty)
            XCTAssertTrue(starts.allSatisfy { $0.position.x == width / 2 })
            let run = try RunSimulation(level: level, initialViewportWidth: width)
            XCTAssertEqual(run.position.x, width / 2)
            XCTAssertEqual(run.visibleLeft, 0)
            let practice = try RunSimulation(level: level, isPractice: true, initialViewportWidth: width)
            XCTAssertEqual(practice.position.x, width / 2)
            XCTAssertEqual(practice.visibleLeft, 0)
        }
        let leftOnly = LevelDocument(name: "Left", objects: level.objects.filter {
            $0.kind == .finish || $0.position.x < 100
        }, canvasHeight: level.canvasHeight)
        XCTAssertFalse(try leftOnly.startConfigurations().isEmpty)
        XCTAssertThrowsError(try RunSimulation(level: leftOnly, initialViewportWidth: 480))
    }

    func testMultiplayerSlotsAndComputerReadiness() throws {
        XCTAssertEqual(LocalRaceSlot.human.next.next.next, .human)
        let participants = LocalRaceParticipant.configured(from: [.human, .empty, .computer, .empty])
        XCTAssertEqual(participants.map(\.slot), [0, 2])
        XCTAssertTrue(LocalRaceParticipant.canStart(participants))
        XCTAssertFalse(LocalRaceParticipant.canStart(.init(participants.prefix(1))))
        XCTAssertFalse(LocalRaceParticipant.canStart(
            LocalRaceParticipant.configured(from: [.computer, .computer, .empty, .empty])))
        XCTAssertTrue(LocalRaceParticipant.canStart(
            LocalRaceParticipant.configured(from: [.human, .computer, .computer, .computer])))

        let level = makeLevel()
        let starts = Array(try level.startConfigurations().prefix(2))
        var race = try LocalRace(level: level, starts: starts, participants: participants)
        XCTAssertEqual(race.ready, [1])
        race.press(player: 0)
        XCTAssertEqual(race.phase, .countdown(3))
        race.advance(3)
        XCTAssertEqual(race.phase, .running)
        let computerGravity = race.players[1].gravity
        let computerX = race.players[1].position.x
        race.press(player: 1)
        XCTAssertEqual(race.players[1].gravity, computerGravity)
        race.advance(0.1)
        XCTAssertGreaterThan(race.players[1].position.x, computerX)
    }

    func testTwoThroughFourPlayerTouchLayouts() {
        let size = CGSize(width: 400, height: 200)
        let points = [
            CGPoint(x: 100, y: 50), CGPoint(x: 300, y: 50),
            CGPoint(x: 100, y: 150), CGPoint(x: 300, y: 150)
        ]
        func humans(_ count: Int) -> [LocalRaceParticipant] {
            (0..<count).map { LocalRaceParticipant(slot: $0) }
        }
        let two = LocalRaceTouchLayout(size: size, participants: humans(2))
        XCTAssertEqual(two.players(at: Array(points.prefix(2))), [0, 1])
        XCTAssertEqual(two.players(at: points), [0, 0, 1, 1])
        XCTAssertEqual(LocalRaceTouchLayout(size: size, participants: humans(3)).players(at: points), [0, 1, 2])
        let four = LocalRaceTouchLayout(size: size, participants: humans(4))
        XCTAssertEqual(four.players(at: points), [0, 1, 2, 3])
        XCTAssertEqual(four.players(at: [points[0], points[0], CGPoint(x: 200, y: 100)]), [0, 0, 3])
        XCTAssertEqual(four.players(at: [CGPoint(x: -1, y: 30), CGPoint(x: 400, y: 50)]), [])
    }

    func testComputerPlayersNeverReserveTouchZones() {
        let size = CGSize(width: 400, height: 200)
        let corners = [CGPoint(x: 20, y: 20), CGPoint(x: 380, y: 20),
                       CGPoint(x: 20, y: 180), CGPoint(x: 380, y: 180)]
        let mixed = LocalRaceParticipant.configured(from: [.computer, .human, .computer, .human])
        let halves = LocalRaceTouchLayout(size: size, participants: mixed)
        XCTAssertEqual(halves.slotCount, 2)
        XCTAssertEqual(halves.rect(for: 0), CGRect(x: 0, y: 0, width: 200, height: 200))
        XCTAssertEqual(halves.rect(for: 1), CGRect(x: 200, y: 0, width: 200, height: 200))
        XCTAssertEqual(corners.map { halves.players(at: [$0]) }, [[1], [3], [1], [3]])

        let solo = LocalRaceParticipant.configured(from: [.computer, .computer, .empty, .human])
        let full = LocalRaceTouchLayout(size: size, participants: solo)
        XCTAssertEqual(full.slotCount, 1)
        XCTAssertEqual(full.rect(for: 0), CGRect(origin: .zero, size: size))
        XCTAssertEqual(corners.map { full.players(at: [$0]) }, [[2], [2], [2], [2]])
        XCTAssertEqual(full.players(at: [CGPoint(x: 401, y: 50)]), [])
    }

    func testRunningTouchBordersFollowOnlyTheOuterEdges() {
        let size = CGSize(width: 400, height: 200)
        let lineWidth = LocalRaceTouchLayout.runningBorderWidth
        let inset = lineWidth / 2
        XCTAssertEqual(lineWidth, 6)
        let corners = [CGPoint(x: 1, y: 1), CGPoint(x: 399, y: 1),
                       CGPoint(x: 1, y: 199), CGPoint(x: 399, y: 199)]
        let humans = (0..<4).map { LocalRaceParticipant(slot: $0) }
        let four = LocalRaceTouchLayout(size: size, participants: humans)
        XCTAssertEqual(corners.map { four.players(at: [$0]) }, [[0], [1], [2], [3]])
        for index in humans.indices {
            let border = four.perimeterPath(for: index, inset: inset)
                .strokedPath(.init(lineWidth: lineWidth))
            let area = four.rect(for: index)
            XCTAssertTrue(border.contains(CGPoint(x: corners[index].x, y: area.midY)))
            XCTAssertTrue(border.contains(CGPoint(x: area.midX, y: corners[index].y)))
            let nearEdge = CGPoint(x: index.isMultiple(of: 2) ? 5 : 395, y: area.midY)
            let beyondEdge = CGPoint(x: index.isMultiple(of: 2) ? 7 : 393, y: area.midY)
            XCTAssertTrue(border.contains(nearEdge))
            XCTAssertFalse(border.contains(beyondEdge))
            XCTAssertFalse(border.contains(CGPoint(x: 200, y: area.midY)))
            XCTAssertFalse(border.contains(CGPoint(x: area.midX, y: 100)))
        }

        let mixed = LocalRaceParticipant.configured(from: [.computer, .human, .computer, .human])
        let two = LocalRaceTouchLayout(size: size, participants: mixed)
        XCTAssertEqual(corners.map { two.players(at: [$0]) }, [[1], [3], [1], [3]])
        let leftBorder = two.perimeterPath(for: 0, inset: inset).strokedPath(.init(lineWidth: lineWidth))
        XCTAssertTrue(leftBorder.contains(CGPoint(x: 1, y: 100)))
        XCTAssertTrue(leftBorder.contains(CGPoint(x: 5, y: 100)))
        XCTAssertFalse(leftBorder.contains(CGPoint(x: 7, y: 100)))
        XCTAssertTrue(leftBorder.contains(CGPoint(x: 100, y: 199)))
        XCTAssertFalse(leftBorder.contains(CGPoint(x: 200, y: 100)))
    }

    func testTouchLayoutMatchesRacePhase() {
        XCTAssertEqual(LocalRace.Phase.waiting.touchLayout, .ready)
        for remaining in 1...3 {
            XCTAssertEqual(LocalRace.Phase.countdown(remaining).touchLayout, .perimeter)
        }
        XCTAssertEqual(LocalRace.Phase.running.touchLayout, .perimeter)
        XCTAssertEqual(LocalRace.Phase.finished(winners: []).touchLayout, .hidden)
    }

    func testAllPlayersReadyBeforeCountdownAndEachFlipIsIndependent() throws {
        var race = try makeRace(makeLevel(), count: 4)
        for index in [0, 0, 1, 2, 4] { race.press(player: index) }
        race.advance(20)
        XCTAssertEqual(race.phase, .waiting)
        XCTAssertEqual(race.ready, [0, 1, 2])
        XCTAssertEqual(race.worldProgress, 0)
        race.press(player: 3)
        XCTAssertEqual(race.phase, .countdown(3))
        race.advance(1)
        XCTAssertEqual(race.phase, .countdown(2))
        race.advance(1)
        XCTAssertEqual(race.phase, .countdown(1))
        let initial = race.players.map(\.gravity)
        race.press(player: 0)
        XCTAssertEqual(race.players.map(\.gravity), initial)
        race.advance(1)
        XCTAssertEqual(race.phase, .running)
        race.press(player: 0)
        XCTAssertEqual(race.players.map(\.gravity), [-initial[0]] + initial.dropFirst())
        for player in 1...3 { race.press(player: player) }
        XCTAssertEqual(race.players.map(\.gravity), initial.map { -$0 })

    }

    func testPlayersDoNotOverlapWhileRunning() throws {
        let wall = EditorObject(kind: .hazard, position: CGPoint(x: 157, y: 160), size: 40)
        var race = try startRace(makeLevel(extra: [wall]), count: 4)
        for _ in 0..<360 where race.phase == .running {
            race.advance(RunSimulation.tick)
            let running = race.players.filter { $0.status == .running }
            for (index, player) in running.enumerated() {
                for other in running.dropFirst(index + 1) {
                    let overlap = player.playerBounds.intersection(other.playerBounds)
                    XCTAssertTrue(overlap.isNull || overlap.width < 0.000001 || overlap.height < 0.000001)
                }
            }
        }
        guard case .finished = race.phase else { return XCTFail("比賽應結算") }
    }

    func testLastSurvivorWinsWhenNoOneFinishes() throws {
        var level = makeLevel()
        level.objects.removeAll { $0.kind == .finish || $0.position.y != 220 }
        level.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 60, y: 20)))
        level.objects.append(EditorObject(kind: .finish, position: CGPoint(x: 900, y: 120),
                                          spansMapHeight: true))
        var race = try startRace(level, count: 2)
        let upper = try XCTUnwrap(race.players.indices.first { race.players[$0].gravity < 0 })
        let lower = 1 - upper
        for _ in 0..<360 where race.phase == .running && race.players[upper].status == .running {
            race.advance(RunSimulation.tick)
        }
        XCTAssertEqual(race.phase, .running)
        XCTAssertEqual(race.players[upper].status, .dead)
        XCTAssertEqual(race.players[lower].status, .running)
        for _ in 0..<600 where race.phase == .running { race.advance(RunSimulation.tick) }
        XCTAssertEqual(race.phase, .finished(winners: [lower]))
    }

    @MainActor
    func testFallExitSceneIgnoresEarlyRetryThenRestarts() throws {
        let level = LevelDocument(name: "Exit", objects: [], canvasHeight: 320)
        let start = StartConfiguration(position: CGPoint(x: 425, y: 160), gravity: 1)
        let scene = GameScene(level: level, start: start)
        scene.resizeViewport(CGSize(width: 850, height: 320))
        scene.setActive(true)
        var time = 0.0
        for _ in 0..<180 where scene.exitAnimation == nil {
            time += 1.0 / 120
            scene.advance(to: time)
        }
        XCTAssertFalse(try XCTUnwrap(scene.exitAnimation).isComplete)
        scene.activate(at: time + 0.001)
        XCTAssertNotNil(scene.exitAnimation)
        for index in 1...10 { scene.advance(to: time + Double(index) / 20) }
        XCTAssertTrue(try XCTUnwrap(scene.exitAnimation).isComplete)
        scene.activate(at: time + 0.6)
        XCTAssertNil(scene.exitAnimation)
    }

    @MainActor
    func testFallExitRaceWaitsForLastSpriteAndFreezesOnPause() throws {
        // 同一排平台的兩面對稱起跑，確保兩人都從缺口出界，不會撞到另一排。
        var level = makeLevel()
        level.objects.removeAll { $0.kind == .finish || $0.position.y > 160 }
        for i in level.objects.indices { level.objects[i].position.y = 160 }
        level.objects.append(EditorObject(kind: .finish, position: CGPoint(x: 1600, y: 120),
                                          spansMapHeight: true))
        let starts = try level.startConfigurations(x: 300)
        XCTAssertEqual(starts.count, 2)
        var race = try LocalRace(level: level, starts: starts)
        race.press(player: 0)
        race.press(player: 1)
        race.advance(3)
        // 兩人朝外翻轉，避免離開平台後相互支撐。
        race.press(player: 0)
        race.press(player: 1)
        let scene = LocalRaceScene(race: race)
        var time = 0.0
        for _ in 0..<900 {
            time += 1.0 / 60
            scene.advance(to: time)
            if scene.exitAnimations.allSatisfy({ $0 != nil }) { break }
        }
        let last = try XCTUnwrap(scene.exitAnimations.compactMap { $0 }.first { !$0.isComplete })
        XCTAssertEqual(scene.presentedPhase, .running)
        scene.setActive(false)
        scene.advance(to: time + 2)
        scene.setActive(true)
        scene.advance(to: time + 3)
        XCTAssertTrue(scene.exitAnimations.contains { $0?.position == last.position })
        for index in 1...60 { scene.advance(to: time + 3 + Double(index) / 60) }
        XCTAssertTrue(scene.exitAnimations.allSatisfy { $0?.isComplete == true })
        guard case .finished = scene.presentedPhase else { return XCTFail("未結算") }
        scene.restart()
        XCTAssertTrue(scene.exitAnimations.allSatisfy { $0 == nil })
    }

    func testPlayersEliminatedOnSameTickTieWhenNoOneFinishes() throws {
        let wall = EditorObject(kind: .hazard, position: CGPoint(x: 300, y: 160), size: 320)
        var level = makeLevel(extra: [wall])
        level.objects.removeAll { $0.kind == .finish }
        level.objects.append(EditorObject(kind: .finish, position: CGPoint(x: 900, y: 120),
                                          spansMapHeight: true))
        var race = try startRace(level, count: 2)
        for _ in 0..<360 where race.phase == .running { race.advance(RunSimulation.tick) }
        XCTAssertEqual(race.phase, .finished(winners: [0, 1]))
        XCTAssertTrue(race.players.allSatisfy { $0.status == .dead })
    }

    @MainActor
    func testAudioAssetsDecodeAndSettingsPersistIndependently() throws {
        for name in ["AudioMenu", "AudioRace", "AudioSolo", "AudioGate", "AudioFinish", "AudioBoost"] {
            let asset = try XCTUnwrap(NSDataAsset(name: name), name)
            let player = try AVAudioPlayer(data: asset.data)
            XCTAssertGreaterThan(player.duration, 0.1, name)
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = GameAudio(defaults: defaults)
        audio.toggleMute()
        XCTAssertTrue(audio.isMuted)
        audio.toggleMute()
        XCTAssertTrue(audio.musicEnabled && audio.effectsEnabled)
        audio.effectsEnabled = false
        let restored = GameAudio(defaults: defaults)
        XCTAssertTrue(restored.musicEnabled)
        XCTAssertFalse(restored.effectsEnabled)
        restored.toggleMute()
        let reopened = GameAudio(defaults: defaults)
        XCTAssertTrue(reopened.isMuted)
        reopened.toggleMute()
        XCTAssertTrue(reopened.musicEnabled)
        XCTAssertFalse(reopened.effectsEnabled)
        reopened.musicEnabled = false
        reopened.effectsEnabled = true
        reopened.toggleMute()
        reopened.toggleMute()
        XCTAssertFalse(reopened.musicEnabled)
        XCTAssertTrue(reopened.effectsEnabled)
        reopened.effectsEnabled = false
        reopened.toggleMute()
        XCTAssertTrue(reopened.musicEnabled)
        XCTAssertFalse(reopened.effectsEnabled)
    }

    func testSoundEventsOncePerCrossing() throws {
        let gate = EditorObject(kind: .checkpoint, position: CGPoint(x: 160, y: 120),
                                size: 32, spansMapHeight: true)
        let adjacent = EditorObject(kind: .checkpoint, position: CGPoint(x: 192, y: 120),
                                    size: 32, spansMapHeight: true)
        let level = makeLevel(extra: [gate, adjacent])
        let start = try XCTUnwrap(drawStarts(in: level, count: 2).first)
        for practice in [false, true] {
            var run = try RunSimulation(level: level, isPractice: practice, start: start)
            for _ in 0..<500 { run.step(RunSimulation.tick) }
            XCTAssertEqual(run.soundEvents.gates, 2)
            XCTAssertEqual(run.soundEvents.finishes, 1)
        }
    }

    func testFinishEndsRaceAndCheckpointsAreIgnored() throws {
        let checkpoint = EditorObject(kind: .checkpoint, position: CGPoint(x: 160, y: 120),
                                      size: 32, spansMapHeight: true)
        var race = try startRace(makeLevel(extra: [checkpoint]), count: 2)
        XCTAssertFalse(race.level.objects.contains { $0.kind == .checkpoint })
        for _ in 0..<500 where race.phase == .running { race.advance(RunSimulation.tick) }
        XCTAssertEqual(race.phase, .finished(winners: [0, 1]))
        XCTAssertTrue(race.players.allSatisfy { $0.status == .won })
        XCTAssertTrue(race.players.allSatisfy { $0.soundEvents.finishes == 1 && $0.soundEvents.gates == 0 })
        let finishPositions = race.players.map(\.position)
        race.advance(30)
        XCTAssertEqual(race.players.map(\.position), finishPositions)
    }

    func testFinishEntryOrdersPlayersWithinATick() {
        let finish = CGRect(x: 30, y: 20, width: 10, height: 30)
        let start = CGRect(x: 0, y: 0, width: 28, height: 10)
        let early = start.offsetBy(dx: 5, dy: 20)
        let late = start.offsetBy(dx: 5, dy: 12)
        XCTAssertEqual(RunSimulation.entryFraction(from: start, to: early, into: finish), 0.5, accuracy: 0.000001)
        XCTAssertEqual(RunSimulation.entryFraction(from: start, to: late, into: finish), 10.0 / 12, accuracy: 0.000001)
    }

    func testOpponentTopSupportsLandingAndAllowsPlayerToFlipAway() throws {
        var level = makeLevel()
        level.objects.removeAll { $0.kind == .platform && $0.position.y == 80 }
        let start = StartConfiguration(position: CGPoint(x: 60, y: 100), gravity: 1)
        var player = try RunSimulation(level: level, raceStart: start)
        let opponent = CGRect(x: 0, y: 124, width: 160, height: 28)
        for _ in 0..<40 {
            player.advanceRaceTick(from: 0, to: 0, opponents: [opponent])
        }
        XCTAssertTrue(player.grounded)
        XCTAssertEqual(player.playerBounds.maxY, opponent.minY, accuracy: 0.000001)
        player.flip()
        player.advanceRaceTick(from: 0, to: 0, opponents: [opponent])
        XCTAssertLessThan(player.playerBounds.maxY, opponent.minY)
    }

    func testSingleSurfaceCannotBeUsedForMultiplayer() throws {
        let platform = EditorObject(kind: .platform, position: CGPoint(x: 135, y: 120), size: 90)
        let map = LevelDocument(name: "Compact", objects: [platform], canvasHeight: 175)
        XCTAssertEqual(LevelDocument.supportedStarts(from: try map.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).count, 1)
        XCTAssertTrue(try drawStarts(in: map, count: 2).isEmpty)
    }

    func testCoincidentClearanceCountsOnlyOnePlayer() throws {
        let floor = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 108))
        let ceiling = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 40))
        var extensionFloor = floor
        extensionFloor.id = UUID()
        extensionFloor.position.x += 120
        var extensionCeiling = ceiling
        extensionCeiling.id = UUID()
        extensionCeiling.position.x += 120
        let map = LevelDocument(name: "Exact gap", objects: [floor, ceiling, extensionFloor, extensionCeiling],
                                canvasHeight: 130)
        XCTAssertEqual(try map.startConfigurations().count, 2)
        XCTAssertEqual(LevelDocument.supportedStarts(from: try map.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).count, 1)
    }

    func testStartingOnSpeedBlockDoesNotPreBoostOnePlayer() throws {
        let speed = EditorObject(kind: .speed, position: CGPoint(x: 60, y: 80))
        var level = makeLevel()
        level.objects.removeAll { $0.position.y == 80 && $0.position.x == 60 }
        level.objects.append(speed)
        var race = try startRace(level, count: 4)
        XCTAssertTrue(race.players.allSatisfy { $0.speed == RunSimulation.baseSpeed })
        race.advance(RunSimulation.tick)
        XCTAssertEqual(race.players.filter { $0.speed > RunSimulation.baseSpeed }.count, 2)
        XCTAssertEqual(race.players.map(\.speed).sorted(), [180, 180, 240, 240])
    }

    func testRaceSpeedContactAwardsFirstThroughFourthAndDoesNotRepeatWhileSupported() throws {
        let lane: [EditorObjectKind] = [.platform, .speed, .speed]
        let roster = LocalRaceParticipant.configured(from: [.computer, .human, .human, .computer])
        // 四人的右緣都在第一步跨過 X=120，但步首 X 各異，且名次順序不同於座位。
        var race = try startSpeedRace(Array(repeating: lane, count: 4),
                                      startXs: [105.25, 104.75, 106, 105], participants: roster)
        XCTAssertEqual(race.players.map(\.speed), [180, 180, 180, 180])
        for _ in 0..<3 {
            race.advance(RunSimulation.tick)
            XCTAssertTrue(race.players.allSatisfy { $0.forwardState.onSpeedSurface })
            XCTAssertEqual(race.players.map(\.speed), [210, 230, 190, 220])
        }
    }

    func testRaceSpeedContactUsesTiedRanksFromBeforeAnyoneMoves() throws {
        let lane: [EditorObjectKind] = [.platform, .speed]
        var race = try startSpeedRace(Array(repeating: lane, count: 4), startXs: [106, 105, 106, 105])
        race.advance(RunSimulation.tick)
        XCTAssertTrue(race.players.allSatisfy { $0.forwardState.onSpeedSurface })
        // 各組第二位移動時，同組第一位已往前，但兩組仍分別並列第 1、3 名。
        XCTAssertEqual(race.players.map(\.speed), [190, 220, 190, 220])
    }

    func testRaceSpeedContactCountsNewlyEliminatedLeaderOnlyForThatTick() throws {
        var race = try startSpeedRace([[.platform, .platform], [.platform, .speed], [.platform, .speed]],
                                      startXs: [130, 105, 104])
        // 最上層領先者翻轉後本步即越界；兩位追趕者分別在本步與下一步踩上加速面。
        race.press(player: 0)
        race.advance(RunSimulation.tick)
        XCTAssertEqual(race.players[0].status, .dead)
        XCTAssertEqual(race.players.map(\.speed), [180, 210, 180])

        race.advance(RunSimulation.tick)
        XCTAssertGreaterThan(race.players[0].position.x, race.players[1].position.x)
        XCTAssertEqual(race.players.map(\.speed), [180, 210, 210])
    }

    func testRaceSpeedBonusDecaysOffSurfaceAndStacksOnRecontactUpToCap() throws {
        let leaderLane = Array(repeating: EditorObjectKind.platform, count: 5)
        var race = try startSpeedRace([leaderLane, [.speed, .platform, .speed]], startXs: [350, 80],
                                      boostIncrement: 65)
        race.advance(RunSimulation.tick)
        XCTAssertEqual(race.players[1].speed, 265)

        for _ in 0..<80 where race.players[1].forwardState.onSpeedSurface {
            race.advance(RunSimulation.tick)
        }
        XCTAssertFalse(race.players[1].forwardState.onSpeedSurface)
        XCTAssertTrue(race.players[1].grounded)
        XCTAssertEqual(race.players[1].speed, 265)
        race.advance(RunSimulation.tick)
        let expected = CGFloat(180 + 85 * pow(0.5, RunSimulation.tick / 0.5))
        XCTAssertEqual(race.players[1].speed, expected, accuracy: 1e-8)

        for _ in 0..<80 where !race.players[1].forwardState.onSpeedSurface {
            race.advance(RunSimulation.tick)
        }
        XCTAssertTrue(race.players[1].forwardState.onSpeedSurface)
        XCTAssertGreaterThan(race.players[0].position.x, race.players[1].position.x)
        XCTAssertEqual(race.players[1].speed, 300)
        race.advance(RunSimulation.tick)
        XCTAssertEqual(race.players[1].speed, 300)
    }

    func testSoundEventsOnContinuousBoost() throws {
        let course = speedCourse([speedRunway], startXs: [105])
        for practice in [false, true] {
            var run = try RunSimulation(level: course.level, isPractice: practice, start: course.starts[0])
            for _ in 0..<12 { run.step(RunSimulation.tick) }
            XCTAssertEqual(run.soundEvents.boosts, 1)
        }
    }

    func testSoloAndPracticeSpeedContactUseOnlyConfiguredBoost() throws {
        let course = speedCourse([speedRunway], startXs: [105])
        for isPractice in [false, true] {
            var run = try RunSimulation(level: course.level, isPractice: isPractice, start: course.starts[0],
                                        parameters: GameParameters(boostIncrement: 10))
            XCTAssertEqual(run.speed, 180)
            run.step(RunSimulation.tick)
            XCTAssertTrue(run.forwardState.onSpeedSurface)
            XCTAssertEqual(run.speed, 190)
        }
    }

    func testPlayabilityValidatesSpeedContactWithoutRaceRankBonus() throws {
        let course = speedCourse([speedRunway], startXs: [105])
        let report = PlayabilityAnalyzer.analyze(level: course.level, viewportWidth: 850,
                                                 continuingFrom: course.starts[0],
                                                 parameters: GameParameters(boostIncrement: 10).multiplayerValidation)
        XCTAssertEqual(report.verdict, .playable)
        let witness = try XCTUnwrap(report.witnesses.first)
        XCTAssertTrue(witness.flipTicks.isEmpty)
        // 第一步以 180 跨入加速面，其餘以 190 前進，到第 301 步才碰到終點。
        XCTAssertEqual(witness.finishTick, 301)
    }

    func testTwoPlatformsProvideFourSeparateFaces() throws {
        let level = makeLevel()
        XCTAssertEqual(try level.startConfigurations().count, 4)
        XCTAssertEqual(LevelDocument.supportedStarts(from: try level.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).count, 4)
        for count in 2...4 {
            let race = try makeRace(level, count: count)
            XCTAssertEqual(race.players.count, count)
            XCTAssertEqual(Set(race.players.map { $0.position.x }), [RunSimulation.radius])
            for (index, player) in race.players.enumerated() {
                let bounds = player.playerBounds
                XCTAssertTrue(CGRect(origin: .zero, size: level.dimensions).contains(bounds))
                let blockers = level.objects.filter { $0.kind.isSolid }.map(\.bounds)
                    + race.players.dropFirst(index + 1).map(\.playerBounds)
                for blocker in blockers {
                    let overlap = bounds.intersection(blocker)
                    XCTAssertTrue(overlap.isNull || overlap.width == 0 || overlap.height == 0)
                }
            }
        }
    }

    func testRandomStartSelectionFitsAllPlayersEvenWhenCandidateFacesOverlap() throws {
        let platforms = [40, 108].flatMap { y in
            [60, 180].map { x in EditorObject(kind: .platform, position: CGPoint(x: x, y: y)) }
        }
        let map = LevelDocument(name: "Overlapping starts", objects: platforms, canvasHeight: 200)
        let candidates = try map.startConfigurations()
        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(LevelDocument.supportedStarts(from: try map.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).count, 2)
        for _ in 0..<20 {
            let solo = try XCTUnwrap(drawStarts(in: map, count: 1).first)
            XCTAssertTrue(candidates.contains(solo))
            let pair = try drawStarts(in: map, count: 2)
            XCTAssertEqual(pair.count, 2)
            XCTAssertTrue(pair.allSatisfy(candidates.contains))
            XCTAssertEqual(Set(pair.map { $0.position.x }), [RunSimulation.radius])
            XCTAssertGreaterThanOrEqual(abs(pair[0].position.y - pair[1].position.y), RunSimulation.radius * 2)
        }
        XCTAssertTrue(try drawStarts(in: map, count: 3).isEmpty)
    }

    func testRandomStartAndCapacityExcludeSealedRunway() throws {
        let lowerFace = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 148))
        let wall = EditorObject(kind: .hazard, position: CGPoint(x: 42, y: 114), size: 28)
        let map = makeLevel(extra: [lowerFace, wall])
        XCTAssertTrue(try map.startConfigurations().contains { $0.position.y == 114 })
        XCTAssertEqual(LevelDocument.supportedStarts(from: try map.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).count, 3)
        for count in 1...3 {
            XCTAssertTrue(try drawStarts(in: map, count: count).allSatisfy { $0.position.y != 114 })
        }
        XCTAssertTrue(try drawStarts(in: map, count: 4).isEmpty)
    }

    func testVerifiedStartsRejectTrapsPastTheRunway() throws {
        let objects = [
            EditorObject(kind: .platform, position: CGPoint(x: 180, y: 540), size: 120),
            EditorObject(kind: .platform, position: CGPoint(x: 162, y: 345), size: 90),
            EditorObject(kind: .finish, position: CGPoint(x: 260, y: 466), size: 20),
            EditorObject(kind: .finish, position: CGPoint(x: 260, y: 404), size: 20),
            EditorObject(kind: .hazard, position: CGPoint(x: 160, y: 435), size: 24),
            EditorObject(kind: .platform, position: CGPoint(x: 150, y: 50), size: 100),
            EditorObject(kind: .hazard, position: CGPoint(x: 350, y: 200), size: 200)
        ]
        let centeredObjects = objects.map { object in
            var shifted = object
            shifted.position.x += LevelDocument.centeredStartX(viewportWidth: 850) - RunSimulation.radius
            return shifted
        }
        let map = LevelDocument(name: "Trapped", objects: centeredObjects, mapSize: .xs, canvasHeight: 600)
        let runway = try map.runwayStarts(viewportWidth: 850, isCancelled: { false })
        XCTAssertEqual(runway.count, 4)
        let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: 850, bundledMapID: nil)
        XCTAssertEqual(report.verdict, .playable)
        let verified = PlayabilityAnalyzer.verifiedStarts(in: map, runway: runway, viewportWidth: 850, report: report)
        XCTAssertEqual(Set(verified.map { $0.position.y }), [404, 466])
        let expired = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: 850, bundledMapID: nil, deadline: 0)
        XCTAssertEqual(expired.verdict, .inconclusive)
        XCTAssertEqual(expired.transitions, 0)
        XCTAssertTrue(PlayabilityAnalyzer.verifiedStarts(in: map, runway: runway, viewportWidth: 850,
                                                        report: report, deadline: 0).isEmpty)
    }

    func testStartCapacityHandlesOffMapObjectsWhileEditing() throws {
        let offMap = EditorObject(kind: .platform, position: CGPoint(x: 2400, y: 200))
        var map = makeLevel(extra: [offMap])
        map.mapSize = .xs
        XCTAssertThrowsError(try map.validateForPlay())
        XCTAssertEqual(LevelDocument.supportedStarts(from: try map.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).count, 4)
    }

    func testSingleRunKeepsSelectedUpsideDownStartOnRetry() throws {
        let level = makeLevel()
        let start = try XCTUnwrap(level.startConfigurations().first { $0.gravity < 0 })
        var run = try RunSimulation(level: level, start: start)
        XCTAssertEqual(run.position, start.position)
        XCTAssertEqual(run.gravity, -1)
        run.flip()
        run.step(RunSimulation.tick)
        run.restart()
        XCTAssertEqual(run.position, start.position)
        XCTAssertEqual(run.gravity, -1)
    }

    func testStartCapacityMatchesRaceWithMarkersNearTheLeftEdge() throws {
        let checkpoint = EditorObject(kind: .checkpoint, position: CGPoint(x: 14, y: 46), size: 28)
        let map = makeLevel(extra: [checkpoint])
        XCTAssertEqual(LevelDocument.supportedStarts(from: try map.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).count, 3)
        XCTAssertEqual(try drawStarts(in: map, count: 3).count, 3)
        XCTAssertTrue(try drawStarts(in: map, count: 4).isEmpty)

        let finish = EditorObject(kind: .finish, position: CGPoint(x: 20, y: 120), spansMapHeight: true)
        let shortMap = makeLevel(extra: [finish])
        XCTAssertTrue(LevelDocument.supportedStarts(from: try shortMap.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })).isEmpty)
        XCTAssertTrue(try drawStarts(in: shortMap, count: 2).isEmpty)
    }

    private var speedRunway: [EditorObjectKind] { [.platform, .speed, .speed, .speed, .speed] }

    private func speedCourse(_ lanes: [[EditorObjectKind]], startXs: [CGFloat])
        -> (level: LevelDocument, starts: [StartConfiguration]) {
        // 共平面的 120 點方塊讓角色走上與離開加速面；垂直分層避免參賽者互相阻擋。
        let objects = lanes.enumerated().flatMap { lane, tiles in
            tiles.enumerated().map { tile, kind in
                EditorObject(kind: kind, position: CGPoint(x: 60 + tile * 120, y: 49 + lane * 100))
            }
        }
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 600, y: 210), spansMapHeight: true)
        let level = LevelDocument(name: "Speed course", objects: objects + [finish], mapSize: .xs, canvasHeight: 420)
        let starts = startXs.enumerated().map { lane, x in
            StartConfiguration(position: CGPoint(x: x, y: CGFloat(15 + lane * 100)), gravity: 1)
        }
        return (level, starts)
    }

    private func startSpeedRace(_ lanes: [[EditorObjectKind]], startXs: [CGFloat],
                                participants: [LocalRaceParticipant]? = nil, boostIncrement: Int = 10) throws -> LocalRace {
        let course = speedCourse(lanes, startXs: startXs)
        var race = try LocalRace(level: course.level, starts: course.starts, participants: participants,
                                 parameters: GameParameters(boostIncrement: boostIncrement))
        for index in race.participants.indices { race.press(player: index) }
        race.advance(3)
        return race
    }

    private func makeLevel(extra: [EditorObject] = []) -> LevelDocument {
        let platforms = [80, 220].flatMap { y in
            (0..<5).map { index in
                EditorObject(kind: .platform, position: CGPoint(x: 60 + index * 120, y: y))
            }
        }
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 350, y: 120), spansMapHeight: true)
        return LevelDocument(name: "Race", objects: platforms + extra + [finish], canvasHeight: 320)
    }

    private func drawStarts(in map: LevelDocument, count: Int) throws -> [StartConfiguration] {
        let runway = try map.runwayStarts(startX: RunSimulation.radius, isCancelled: { false })
        return LevelDocument.randomStarts(from: runway, playerCount: count)
    }

    private func makeRace(_ level: LevelDocument, count: Int) throws -> LocalRace {
        let candidates = try level.startConfigurations().sorted { $0.position.y < $1.position.y }
        return try LocalRace(level: level, starts: Array(candidates.prefix(count)))
    }

    private func startRace(_ level: LevelDocument, count: Int) throws -> LocalRace {
        var race = try makeRace(level, count: count)
        for player in 0..<count { race.press(player: player) }
        race.advance(3)
        return race
    }

    func testGeneratedCheckpointCaptureRestartsOnAnchorFromAirInvertedAndBoosted() throws {
        let upper = (0..<13).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 40))
        }
        let lower = (0..<7).map {
            EditorObject(kind: .speed, position: CGPoint(x: 60 + $0 * 120, y: 260))
        }
        let marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 300, y: 150), spansMapHeight: true,
                                  respawnAnchor: CheckpointAnchor(supportID: upper[2].id, x: 300, gravity: -1))
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 1500, y: 74))
        var map = LevelDocument(name: "安全重生", objects: upper + lower + [marker, finish], mapSize: .xs, canvasHeight: 300)
        let witness = try certifyCheckpoint(marker, in: &map, viewportWidth: 240)
        let race = try makeRace(map, count: 2)
        XCTAssertFalse(race.level.objects.contains { $0.kind == .checkpoint })
        for (gravity, flip) in [(CGFloat(1), false), (1, true), (-1, false)] {
            let start = StartConfiguration(position: CGPoint(x: 240, y: gravity > 0 ? 226 : 74), gravity: gravity)
            var run = try RunSimulation(level: map, start: start, initialViewportWidth: 240)
            try applyCheckpointValidation(to: &run)
            if flip { run.flip() }
            for _ in 0..<100 where !marker.bounds(inMapHeight: 300).intersects(run.playerBounds) {
                run.step(RunSimulation.tick)
            }
            XCTAssertTrue(marker.bounds(inMapHeight: 300).intersects(run.playerBounds))
            XCTAssertEqual(run.gravity, flip ? -gravity : gravity)
            XCTAssertEqual(run.grounded, !flip)
            if gravity > 0 && !flip {
                XCTAssertGreaterThan(run.speed, RunSimulation.baseSpeed)
                for _ in 0..<900 where run.status == .running { run.step(RunSimulation.tick) }
                XCTAssertEqual(run.status, .dead)
            }
            for _ in 0..<5 {
                run.restart()
                XCTAssertEqual(run.position, CGPoint(x: 300, y: 74))
                XCTAssertEqual(run.gravity, -1)
                XCTAssertEqual(run.visibleLeft, 180)
                XCTAssertEqual(run.forwardState.verticalSpeed, 0)
                XCTAssertEqual(run.speed, RunSimulation.baseSpeed)
                XCTAssertTrue(run.grounded)
                for _ in 0..<200 where run.position.x < marker.position.x + RunSimulation.startRunwayDistance {
                    run.step(RunSimulation.tick)
                }
                XCTAssertTrue(run.replayToFinish(witness, isCancelled: { false }))
            }
        }
    }

    func testCheckpointSaveCompatibilityAndEditedSupportFallback() throws {
        let floor = (0..<7).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 260))
        }
        let support = EditorObject(kind: .speed, position: CGPoint(x: 420, y: 40))
        let upper = (4..<7).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 40))
        }
        let manual = EditorObject(kind: .checkpoint, position: CGPoint(x: 270, y: 226))
        let anchor = CheckpointAnchor(supportID: support.id, x: 420, gravity: -1)
        let marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 420, y: 150), spansMapHeight: true,
                                  respawnAnchor: anchor)
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 750, y: 150), spansMapHeight: true)
        let oldMap = LevelDocument(name: "手動", objects: floor + [manual, finish], mapSize: .xs, canvasHeight: 300)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let oldData = try encoder.encode(oldMap)
        XCTAssertFalse(String(decoding: oldData, as: UTF8.self).contains("respawnAnchor"))
        let decoded = try decoder.decode(LevelDocument.self, from: oldData)
        XCTAssertEqual(decoded.objects.first { $0.id == manual.id }, manual)

        var map = decoded
        map.objects += [support, marker] + upper
        try certifyCheckpoint(marker, in: &map, viewportWidth: 360)
        let roundTrip = try decoder.decode(LevelDocument.self, from: encoder.encode(map))
        let savedMarker = try XCTUnwrap(roundTrip.objects.first { $0.id == marker.id })
        XCTAssertEqual(savedMarker.respawnAnchor, map.objects.first { $0.id == marker.id }?.respawnAnchor)
        XCTAssertNotNil(savedMarker.respawnAnchor?.proof)
        func capturedRun(in map: LevelDocument) throws -> RunSimulation {
            var run = try RunSimulation(level: map, initialViewportWidth: 360)
            try applyCheckpointValidation(to: &run)
            for _ in 0..<400 where run.position.x < marker.position.x { run.step(RunSimulation.tick) }
            run.restart()
            return run
        }
        let legacy = try capturedRun(in: decoded)
        XCTAssertTrue(manual.bounds.intersects(legacy.playerBounds))
        XCTAssertEqual(legacy.gravity, 1)
        var unproven = roundTrip
        let markerIndex = try XCTUnwrap(unproven.objects.firstIndex { $0.id == marker.id })
        unproven.objects[markerIndex].respawnAnchor?.proof = nil
        XCTAssertEqual(try capturedRun(in: unproven).forwardState, legacy.forwardState)
        XCTAssertEqual(try capturedRun(in: roundTrip).position, CGPoint(x: 420, y: 74))
        XCTAssertEqual(try capturedRun(in: roundTrip).speed, RunSimulation.baseSpeed + RunSimulation.boostIncrement)

        var resized = roundTrip
        resized.objects = roundTrip.editorObjects(at: 400)
        resized.canvasHeight = 400
        let resizedSupport = try XCTUnwrap(resized.objects.first { $0.id == support.id })
        XCTAssertEqual(try capturedRun(in: resized).position.y, resizedSupport.bounds.maxY + RunSimulation.radius,
                       accuracy: 0.000001)

        var moved = support
        moved.position.x += 180
        var lifted = support
        lifted.position.y += 2
        var scaled = support
        scaled.size -= 2
        let blocker = EditorObject(kind: .hazard, position: CGPoint(x: 525, y: 85))
        for replacements in [[], [moved], [lifted], [scaled], [support, blocker]] {
            var edited = roundTrip
            let index = try XCTUnwrap(edited.objects.firstIndex { $0.id == support.id })
            edited.objects.replaceSubrange(index...index, with: replacements)
            XCTAssertEqual(try capturedRun(in: edited).forwardState, legacy.forwardState)
            edited.objects = edited.editorObjects(at: 400)
            edited.canvasHeight = 400
            let resizedMarker = try XCTUnwrap(edited.objects.first { $0.id == marker.id })
            XCTAssertNotNil(resizedMarker.respawnAnchor)
            XCTAssertNil(resizedMarker.respawnAnchor?.proof)
        }

        // 牆在緩衝以外；短程驗證仍成功，但已存的完整通關路線不可能穿越全高牆。
        var blocked = roundTrip
        blocked.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 830, y: 150), size: 300))
        let blockedInitial = try RunSimulation(level: blocked, initialViewportWidth: 360)
        var buffered = try XCTUnwrap(blockedInitial.checkpointRunway(for: savedMarker, isCancelled: { false }))
        let witness = try XCTUnwrap(savedMarker.respawnAnchor?.proof?.witness)
        XCTAssertFalse(buffered.replayToFinish(witness, isCancelled: { false }))
        XCTAssertEqual(try capturedRun(in: blocked).forwardState, legacy.forwardState)
    }

    func testGeneratedCheckpointRestartRevalidatesCapturedHistoryAfterResize() throws {
        let floor = (0..<12).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 260))
        }
        let ceiling = (0..<12).map {
            EditorObject(kind: .speed, position: CGPoint(x: 60 + $0 * 120, y: 40))
        }
        let earlier = EditorObject(kind: .checkpoint, position: CGPoint(x: 300, y: 150), spansMapHeight: true,
                                    respawnAnchor: CheckpointAnchor(supportID: ceiling[2].id, x: 300, gravity: -1))
        let latest = EditorObject(kind: .checkpoint, position: CGPoint(x: 660, y: 150), spansMapHeight: true,
                                   respawnAnchor: CheckpointAnchor(supportID: floor[5].id, x: 660, gravity: 1))
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 1360, y: 150), spansMapHeight: true)
        var map = LevelDocument(name: "視窗變動後的重生", objects: floor + ceiling + [earlier, latest, finish],
                                mapSize: .xs, canvasHeight: 300)
        let earlierWitness = try certifyCheckpoint(earlier, in: &map, viewportWidth: 360)
        let latestWitness = try certifyCheckpoint(latest, in: &map, viewportWidth: 360)

        func capture(in level: LevelDocument) throws -> RunSimulation {
            var run = try RunSimulation(level: level, initialViewportWidth: 360)
            try applyCheckpointValidation(to: &run)
            for _ in 0..<400 where run.position.x < latest.position.x + 20 {
                run.step(RunSimulation.tick)
            }
            XCTAssertEqual(run.status, .running)
            XCTAssertGreaterThan(run.position.x, latest.position.x)
            var restarted = run
            restarted.restart()
            XCTAssertEqual(restarted.position, CGPoint(x: 660, y: 226))
            return run
        }
        func assertContinuation(_ run: RunSimulation, at position: CGPoint, witness: RunWitness) {
            XCTAssertEqual(run.position, position)
            var replay = run.withoutCheckpointCapture()
            for _ in 0..<200 where replay.position.x - position.x < RunSimulation.startRunwayDistance {
                replay.step(RunSimulation.tick)
                XCTAssertEqual(replay.status, .running)
                XCTAssertFalse(replay.isBlocked)
            }
            XCTAssertGreaterThanOrEqual(replay.position.x - position.x, RunSimulation.startRunwayDistance)
            XCTAssertTrue(replay.replayToFinish(witness, isCancelled: { false }))
            XCTAssertEqual(replay.status, .won)
        }

        let captured = try capture(in: map)
        var wider = captured
        wider.setViewportWidth(480)
        XCTAssertFalse(wider.restart())
        try applyCheckpointValidation(to: &wider)
        XCTAssertTrue(wider.restart())
        assertContinuation(wider, at: CGPoint(x: 660, y: 226), witness: latestWitness)

        // 窄視窗下地板仍能跑滿 200 點，但續跑會被左界追上；天花板的加速可保住較早存點。
        var narrow = captured
        narrow.setViewportWidth(24)
        var lateBuffer = try XCTUnwrap(narrow.checkpointRunway(for: latest, isCancelled: { false }))
        XCTAssertFalse(lateBuffer.replayToFinish(latestWitness, isCancelled: { false }))
        XCTAssertEqual(lateBuffer.status, .dead)
        try applyCheckpointValidation(to: &narrow)
        for _ in 0..<2 {
            narrow.restart()
            assertContinuation(narrow, at: CGPoint(x: 300, y: 74), witness: earlierWitness)
        }
        narrow.setViewportWidth(360)
        try applyCheckpointValidation(to: &narrow)
        narrow.restart()
        assertContinuation(narrow, at: CGPoint(x: 660, y: 226), witness: latestWitness)

        // 先用不相容的畫框穿過光束前緣，再在離開光束前恢復；失敗不能永久登記 visited。
        var retry = try RunSimulation(level: map, initialViewportWidth: 360)
        try applyCheckpointValidation(to: &retry)
        while retry.position.x < latest.bounds.minX - RunSimulation.radius - 3 && retry.status == .running {
            retry.step(RunSimulation.tick)
        }
        retry.setViewportWidth(24)
        try applyCheckpointValidation(to: &retry)
        let beam = latest.bounds(inMapHeight: map.canvasHeight)
        for _ in 0..<10 where !beam.intersects(retry.playerBounds) { retry.step(RunSimulation.tick) }
        XCTAssertTrue(beam.intersects(retry.playerBounds))
        var rejected = retry
        rejected.restart()
        XCTAssertEqual(rejected.position.x, earlier.position.x)
        retry.setViewportWidth(360)
        try applyCheckpointValidation(to: &retry)
        retry.step(RunSimulation.tick)
        retry.restart()
        assertContinuation(retry, at: CGPoint(x: 660, y: 226), witness: latestWitness)

        var onlyLatest = map
        onlyLatest.objects.removeAll { $0.id == earlier.id }
        var noEarlier = try capture(in: onlyLatest)
        noEarlier.setViewportWidth(24)
        try applyCheckpointValidation(to: &noEarlier)
        noEarlier.restart()
        XCTAssertEqual(noEarlier.position, CGPoint(x: 180, y: 226))

        var tooNarrow = captured
        tooNarrow.setViewportWidth(1)
        XCTAssertNil(tooNarrow.checkpointRunway(for: latest, isCancelled: { false }))
        try applyCheckpointValidation(to: &tooNarrow)
        tooNarrow.restart()
        XCTAssertEqual(tooNarrow.position, CGPoint(x: 180, y: 226))

        // resize 後穿過光束並死亡，背景結果即使晚到，仍須保留實際碰到的存點。
        var floorOnly = LevelDocument(name: map.name, objects: floor + [latest, finish],
                                      mapSize: .xs, canvasHeight: 300)
        let floorWitness = try certifyCheckpoint(latest, in: &floorOnly, viewportWidth: 360)
        var dead = try RunSimulation(level: floorOnly, initialViewportWidth: 360)
        let staleValidation = try XCTUnwrap(dead.validateCheckpoints(isCancelled: { false }))
        dead.setViewportWidth(480)
        for _ in 0..<400 where dead.status == .running && dead.position.x < latest.bounds.maxX + RunSimulation.radius + 5 {
            dead.step(RunSimulation.tick)
        }
        XCTAssertGreaterThan(dead.playerBounds.minX, latest.bounds.maxX)
        dead.flip()
        for _ in 0..<150 where dead.status == .running { dead.step(RunSimulation.tick) }
        XCTAssertEqual(dead.status, .dead)
        let deathState = dead.forwardState
        XCTAssertFalse(dead.restart())
        dead.applyCheckpointValidation(staleValidation)
        XCTAssertFalse(dead.restart())
        XCTAssertEqual(dead.status, .dead)
        XCTAssertEqual(dead.forwardState, deathState)
        XCTAssertNil(dead.validateCheckpoints(isCancelled: { true }))
        try applyCheckpointValidation(to: &dead)
        XCTAssertTrue(dead.restart())
        assertContinuation(dead, at: CGPoint(x: 660, y: 226), witness: floorWitness)
    }

    func testCheckpointContinuationUsesTheStateAfterTheUninterruptedBuffer() throws {
        let floor = (0..<5).map {
            EditorObject(kind: $0 == 0 ? .platform : .speed, position: CGPoint(x: 60 + $0 * 120, y: 260))
        }
        let upper = (2..<8).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 40))
        }
        let marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 300, y: 150), spansMapHeight: true,
                                  respawnAnchor: CheckpointAnchor(supportID: floor[2].id, x: 300, gravity: 1))
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 850, y: 74))
        var map = LevelDocument(name: "連續通關", objects: floor + upper + [marker, finish], mapSize: .xs, canvasHeight: 300)
        try certifyCheckpoint(marker, in: &map, viewportWidth: 360, flipAtRestartBuffer: true)
        let initial = try RunSimulation(level: map, initialViewportWidth: 360)
        let buffered = try XCTUnwrap(initial.checkpointRunway(for: marker, isCancelled: { false }))
        XCTAssertGreaterThanOrEqual(buffered.position.x - marker.position.x, RunSimulation.startRunwayDistance)
        XCTAssertTrue(buffered.grounded)
        XCTAssertTrue(buffered.forwardState.onSpeedSurface)
        XCTAssertGreaterThan(buffered.visibleLeft, marker.position.x - 180)
        var actual = initial
        try applyCheckpointValidation(to: &actual)
        for _ in 0..<100 where !marker.bounds(inMapHeight: 300).intersects(actual.playerBounds) {
            actual.step(RunSimulation.tick)
        }
        actual.restart()
        XCTAssertEqual(actual.position.x, marker.position.x)
        for _ in 0..<200 where actual.position.x < marker.position.x + RunSimulation.startRunwayDistance {
            actual.step(RunSimulation.tick)
        }
        XCTAssertEqual(actual.forwardState, buffered.forwardState)
        var run = buffered
        run.flip()
        var ticks = 0
        while run.status == .running && ticks < 400 {
            run.step(RunSimulation.tick)
            ticks += 1
        }
        XCTAssertEqual(run.status, .won)
        let hint = PlayabilityAnalyzer.Witness(flipTicks: [0], finishTick: ticks)
        let limits = PlayabilityAnalyzer.Limits(maxTransitions: 16_000, maxFrontier: 12, timeLimit: 3)
        let report = PlayabilityAnalyzer.analyze(continuingFrom: buffered, limits: limits,
                                                 startingWitnesses: [hint], isCancelled: { false })
        XCTAssertEqual(report.verdict, .playable)
        let witness = try XCTUnwrap(report.witnesses.first)
        XCTAssertEqual(witness.flipTicks, hint.flipTicks)
        XCTAssertEqual(witness.finishTick, ticks)
        let cues = try XCTUnwrap(PlayabilityAnalyzer.flipCues(for: witness, from: buffered, stopped: { false }))
        XCTAssertNotNil(PlayabilityAnalyzer.replaySuffix(cues, from: buffered, tickLimit: 400, lead: 0, stopped: { false }))
        XCTAssertNil(initial.checkpointRunway(for: marker, isCancelled: { true }))

        // 分隔板前翻轉可以通關，但滿 200 點時已在板下，且角色不能往左回到入口。
        let divider = (4..<9).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 150))
        }
        let earlyOnly = LevelDocument(name: "必須提早翻轉", objects: map.objects + divider, mapSize: .xs, canvasHeight: 300)
        let earlyStart = StartConfiguration(position: CGPoint(x: 300, y: 226), gravity: 1)
        var earlyRun = try RunSimulation(level: earlyOnly, start: earlyStart, initialViewportWidth: 360)
        let tooLate = try XCTUnwrap(earlyRun.checkpointRunway(for: marker, isCancelled: { false }))
        earlyRun.flip()
        for _ in 0..<440 where earlyRun.status == .running { earlyRun.step(RunSimulation.tick) }
        XCTAssertEqual(earlyRun.status, .won)
        XCTAssertNotEqual(PlayabilityAnalyzer.analyze(continuingFrom: tooLate, limits: limits,
                                                       isCancelled: { false }).verdict, .playable)

        let farFinish = EditorObject(kind: .finish, position: CGPoint(x: 1700, y: 150), spansMapHeight: true)
        let trap = LevelDocument(name: "緩衝後全高空帶", objects: floor + [marker, farFinish],
                                 mapSize: .xs, canvasHeight: 300)
        let trapped = try RunSimulation(level: trap, initialViewportWidth: 360)
        let pastBuffer = try XCTUnwrap(trapped.checkpointRunway(for: marker, isCancelled: { false }))
        XCTAssertEqual(PlayabilityAnalyzer.analyze(continuingFrom: pastBuffer, limits: limits,
                                                    isCancelled: { false }).verdict, .unplayable)
    }

    func testGeneratedCheckpointSpacingAndBudgetAcrossSizesAndDifficulties() throws {
        let viewport = CGSize(width: 874, height: 402)
        let budgets: [MapSizeOption: TimeInterval] = [.xs: 30, .small: 40, .medium: 50, .large: 60, .extraLarge: 75]
        for size in MapSizeOption.allCases {
            for difficulty in MapRecipe.Difficulty.allCases {
                let context = "\(size.rawValue) / \(difficulty.rawValue) / seed 49"
                let recipe = MapRecipe(name: "生成檢查點", players: 4, size: size, difficulty: difficulty)
                var rng = MapRNG(state: 49)
                let began = ProcessInfo.processInfo.systemUptime
                let generated: (map: LevelDocument, entry: PlayabilityAnalyzer.Witness)
                do {
                    generated = try recipe.generateVerified(viewport: viewport, parameters: .init(), using: &rng)
                } catch {
                    XCTFail("\(context)：\(error.localizedDescription)")
                    continue
                }
                XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, (budgets[size] ?? 0) + 1, context)
                try assertGeneratedCheckpointReplay(in: generated.map, entry: generated.entry, viewport: viewport,
                                                    rules: .init(), context: context)
            }
        }
    }

    @MainActor
    func testGeneratedCheckpointsSurviveStoreEditorAndSingleRunSelection() async throws {
        let viewport = CGSize(width: 874, height: 402)
        let rules = GameParameters()
        let recipe = MapRecipe(name: "生成存點生命週期", players: 1, size: .small, difficulty: .easy)
        let generated = try await Task.detached {
            var rng = MapRNG(state: 49)
            return try recipe.generateVerified(viewport: viewport, parameters: rules, using: &rng).map
        }.value
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        try store.save([generated])
        let loaded = try XCTUnwrap(try store.load().first)
        XCTAssertEqual(loaded.objects, generated.objects)
        let editorSaved = SavedMap(id: loaded.id, name: loaded.name, objects: loaded.editorObjects(at: viewport.height),
                                   mapSize: loaded.mapSize, canvasHeight: viewport.height)
        try store.save([editorSaved])

        let cache = MapMetadataCache(store: store)
        let selected = try XCTUnwrap(cache.catalog.maps.first { $0.id == generated.id })
        let ratio = viewport.width / viewport.height
        let item = await cache.metadata(for: selected, ratio: ratio, bundled: false, parameters: rules)
        XCTAssertEqual(item.report.verdict, .playable)
        XCTAssertFalse(item.starts.isEmpty)
        let prepared = try await cache.singleRunMap(for: item)
        let entry = try XCTUnwrap(item.report.witnesses.first)
        try assertGeneratedCheckpointReplay(in: prepared, entry: entry,
                                            viewport: CGSize(width: ratio * viewport.height, height: viewport.height),
                                            rules: rules, context: "Single Run 從本機存檔選圖")
    }

    func testLegacyCheckpointPreparationUsesActualHeightAndRulesAcrossRepeatedDeaths() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let floor = (0..<83).map {
            EditorObject(kind: $0 == 44 ? .speed : .platform, position: CGPoint(x: 60 + $0 * 120, y: 630))
        }
        let marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 5100, y: 325), spansMapHeight: true,
                                  respawnAnchor: .init(supportID: floor[42].id, x: 5100, gravity: 1))
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 9680, y: 325), spansMapHeight: true)
        var map = LevelDocument(name: "舊版生成存點", objects: floor + [marker, finish], canvasHeight: 650)
        let legacyWidth: CGFloat = 874
        let initial = try RunSimulation(level: map, initialViewportWidth: legacyWidth)
        var runway = try XCTUnwrap(initial.checkpointRunway(for: marker, isCancelled: { false }))
        var ticks = 0
        while runway.status == .running && ticks < 8000 {
            runway.step(RunSimulation.tick)
            ticks += 1
        }
        XCTAssertEqual(runway.status, .won)
        let legacyWitness = RunWitness(flipTicks: [], finishTick: ticks)
        let legacyContext = CheckpointProof.Context(viewportWidth: legacyWidth, playerSpeed: 180, worldSpeed: 185,
                                                    boostIncrement: 60)
        let stamp = map.objects.checkpointTerrainStamp(height: map.canvasHeight)
        map.objects[floor.count].respawnAnchor?.proof = .init(terrain: stamp, mapSize: .small,
                                                             context: legacyContext, witness: legacyWitness)
        try store.save([map])
        let legacy = try XCTUnwrap(try store.load().first)
        XCTAssertEqual(legacy.objects[floor.count].respawnAnchor?.proof?.context, legacyContext)

        // 數值條件相同仍不能信任缺物理版本的舊證明。
        var stale = legacy
        stale.objects[floor.count].respawnAnchor?.proof = .init(terrain: stamp, mapSize: .small,
                                                               context: legacyContext,
                                                               witness: .init(flipTicks: [], finishTick: 1))
        var unprepared = try RunSimulation(level: stale, initialViewportWidth: legacyWidth)
        for _ in 0..<4000 where unprepared.status == .running && unprepared.position.x < marker.position.x {
            unprepared.step(RunSimulation.tick)
        }
        XCTAssertGreaterThanOrEqual(unprepared.position.x, marker.position.x)
        XCTAssertFalse(unprepared.restart())
        try applyCheckpointValidation(to: &unprepared)
        unprepared.restart()
        XCTAssertEqual(unprepared.position.x, legacyWidth / 2)
        let repairedStale = try MapRecipe.preparingCheckpoints(in: stale, viewportWidth: legacyWidth, parameters: .init())
        XCTAssertGreaterThan(repairedStale.objects[floor.count].respawnAnchor?.proof?.witness.finishTick ?? 0, 1)

        var custom = GameParameters()
        custom.playerSpeed = 205
        custom.singleWorldSpeed = 195
        custom.boostIncrement = 85
        for (height, width, rules) in [(CGFloat(650), legacyWidth, GameParameters()), (402, 874, .init()), (300, 560, custom)] {
            let editorSaved = SavedMap(name: legacy.name, objects: legacy.editorObjects(at: height), canvasHeight: height)
            try store.save([editorSaved])
            let saved = try XCTUnwrap(try store.load().first)
            let prepared = try MapRecipe.preparingCheckpoints(in: saved, viewportWidth: width, parameters: rules)
            let repaired = try XCTUnwrap(prepared.objects.first { $0.id == marker.id })
            let proof = try XCTUnwrap(repaired.respawnAnchor?.proof)
            XCTAssertNotNil(proof.context?.physicsVersion)
            XCTAssertEqual(proof.context?.worldFollowSpeedOffset, 40)
            XCTAssertEqual(proof.context?.viewportWidth, width)
            XCTAssertEqual(proof.context?.worldSpeed, CGFloat(rules.singleWorldSpeed))
            XCTAssertEqual(proof.context?.boostIncrement, CGFloat(rules.boostIncrement))
            if rules == custom { XCTAssertNotEqual(proof.witness, legacyWitness) }

            var run = try RunSimulation(level: prepared, initialViewportWidth: width, parameters: rules)
            try applyCheckpointValidation(to: &run)
            for _ in 0..<4000 where run.position.x < marker.position.x && run.status == .running {
                run.step(RunSimulation.tick)
            }
            XCTAssertGreaterThanOrEqual(run.position.x, marker.position.x)
            for _ in 0..<3 {
                run.restart()
                XCTAssertEqual(run.position.x, marker.position.x)
                for _ in 0..<300 where run.position.x < marker.position.x + 200 {
                    run.step(RunSimulation.tick)
                    XCTAssertEqual(run.status, .running)
                    XCTAssertFalse(run.isBlocked)
                }
                XCTAssertGreaterThanOrEqual(run.position.x - marker.position.x, 200)
                var completion = run
                XCTAssertTrue(completion.replayToFinish(proof.witness, isCancelled: { false }))
                run.flip()
                for _ in 0..<500 where run.status == .running { run.step(RunSimulation.tick) }
                XCTAssertEqual(run.status, .dead)
            }
        }

        var edited = legacy
        edited.objects.removeAll { $0.id == floor[42].id }
        XCTAssertThrowsError(try MapRecipe.preparingCheckpoints(in: edited, viewportWidth: legacyWidth, parameters: .init()))
        edited = legacy
        edited.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 7000, y: 325), size: 650))
        XCTAssertThrowsError(try MapRecipe.preparingCheckpoints(in: edited, viewportWidth: legacyWidth, parameters: .init()))
        XCTAssertNoThrow(try MapRecipe.preparingCheckpoints(in: legacy, viewportWidth: legacyWidth, parameters: .init()))

        // 只證明舊錨點能重生仍不夠：第一點太近就必須按整體間距重排。
        var crowded = legacy
        crowded.objects[floor.count].position.x = 3900
        crowded.objects[floor.count].respawnAnchor = .init(supportID: floor[32].id, x: 3900, gravity: 1)
        let rescheduled = try MapRecipe.preparingCheckpoints(in: crowded, viewportWidth: legacyWidth, parameters: .init())
        let newMarker = try XCTUnwrap(rescheduled.objects.first { $0.respawnAnchor != nil })
        XCTAssertTrue((4000...6000).contains(newMarker.position.x - legacyWidth / 2))
        XCTAssertLessThanOrEqual(finish.position.x - newMarker.position.x, 6000)
        XCTAssertNotNil(newMarker.respawnAnchor?.proof)
    }

    private func applyCheckpointValidation(to run: inout RunSimulation) throws {
        guard run.needsCheckpointValidation else { return }
        let validation = try XCTUnwrap(run.validateCheckpoints(isCancelled: { false }))
        run.applyCheckpointValidation(validation)
    }

    @discardableResult
    private func certifyCheckpoint(_ marker: EditorObject, in map: inout LevelDocument, viewportWidth: CGFloat,
                                   flipAtRestartBuffer: Bool = false) throws -> PlayabilityAnalyzer.Witness {
        let initial = try RunSimulation(level: map, initialViewportWidth: viewportWidth)
        var buffered = try XCTUnwrap(initial.checkpointRunway(for: marker, isCancelled: { false }))
        if flipAtRestartBuffer { buffered.flip() }
        var ticks = 0
        while buffered.status == .running && ticks < 1200 {
            buffered.step(RunSimulation.tick)
            ticks += 1
        }
        XCTAssertEqual(buffered.status, .won)
        let witness = PlayabilityAnalyzer.Witness(flipTicks: flipAtRestartBuffer ? [0] : [], finishTick: ticks)
        let index = try XCTUnwrap(map.objects.firstIndex { $0.id == marker.id })
        let terrain = map.objects.checkpointTerrainStamp(height: map.canvasHeight)
        map.objects[index].respawnAnchor?.proof = initial.checkpointProof(terrain: terrain, witness: witness)
        return witness
    }

    private func assertGeneratedCheckpointReplay(in map: LevelDocument, entry: PlayabilityAnalyzer.Witness,
                                                 viewport: CGSize, rules: GameParameters, context: String) throws {
        let markers = map.objects.filter { $0.kind == .checkpoint }.sorted { $0.position.x < $1.position.x }
        if map.mapSize == .xs {
            XCTAssertTrue(markers.isEmpty, context)
            return
        }
        XCTAssertFalse(markers.isEmpty, context)
        let initial = try RunSimulation(level: map, initialViewportWidth: viewport.width, parameters: rules)
        var previous = initial.position.x
        for marker in markers {
            XCTAssertTrue((4000...6000).contains(marker.position.x - previous), context)
            XCTAssertTrue(marker.isFullHeightMarker, context)
            XCTAssertEqual(marker.bounds(inMapHeight: map.canvasHeight).height, map.canvasHeight, context)
            previous = marker.position.x
        }
        let finish = try XCTUnwrap(map.objects.first { $0.kind == .finish }, context)
        XCTAssertGreaterThan(finish.position.x, previous, context)
        XCTAssertLessThanOrEqual(finish.position.x - previous, 6000, context)

        var run = initial
        try applyCheckpointValidation(to: &run)
        var inputs = entry.flipTicks[...]
        var pending = markers[...]
        for tick in 0..<entry.finishTick {
            if inputs.first == tick {
                run.flip()
                inputs.removeFirst()
            }
            run.step(RunSimulation.tick)
            guard let marker = pending.first,
                  marker.bounds(inMapHeight: map.canvasHeight).intersects(run.playerBounds) else { continue }
            pending.removeFirst()
            var restarted = run
            restarted.restart()
            let anchor = try XCTUnwrap(marker.respawnAnchor, context)
            XCTAssertEqual(restarted.position.x, anchor.x, context)
            XCTAssertEqual(restarted.gravity, anchor.gravity, context)
            // 與生成驗證比較完整狀態，再從實際 restart 的同一份狀態重播到終點。
            let expected = try XCTUnwrap(initial.checkpointRunway(for: marker, isCancelled: { false }), context)
            for _ in 0..<300 where restarted.position.x - anchor.x < RunSimulation.startRunwayDistance {
                restarted.step(RunSimulation.tick)
            }
            XCTAssertGreaterThanOrEqual(restarted.position.x - anchor.x, RunSimulation.startRunwayDistance, context)
            XCTAssertEqual(restarted.forwardState, expected.forwardState, context)
            let witness = try XCTUnwrap(anchor.proof?.witness, context)
            var replay = restarted.withoutCheckpointCapture()
            XCTAssertTrue(replay.replayToFinish(witness, isCancelled: { false }), context)
            XCTAssertEqual(replay.status, .won, context)
        }
        XCTAssertTrue(pending.isEmpty, context)
        XCTAssertEqual(run.status, .won, context)
    }
}

import Combine

// #6：使用正式 start → 落盤 → saved/failed 事件與編輯器共用的交付判斷，不另寫判斷副本。
final class MapGenerationHandoffTests: XCTestCase {
    private func map(_ name: String = "同名") -> SavedMap {
        SavedMap(name: name, objects: [], mapSize: .xs, canvasHeight: 402)
    }

    @MainActor
    private func context(_ map: SavedMap) -> MapGeneration.EditorHandoff.Context {
        .init(mapID: map.id, name: map.name, objects: map.objects, size: map.mapSize, height: map.canvasHeight,
              backdrop: map.backdrop, generatedDifficulty: map.generatedDifficulty)
    }

    @MainActor
    func testPersistedEventUsesExactIDAndIsConsumedOnlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let original = map()
        let generated = map()
        try store.save([original])
        let service = MapGeneration(store: store, produce: { _, _, _ in generated })
        let baseline = context(original)
        var handoff = MapGeneration.EditorHandoff()
        let delivered = expectation(description: "實際儲存事件")
        delivered.assertForOverFulfill = true
        let subscription = service.saved.sink { result in
            XCTAssertTrue(handoff.owns(result.requestID))
            XCTAssertEqual(result.map.id, generated.id)
            XCTAssertNotEqual(result.map.id, original.id)
            XCTAssertEqual(result.players, 4)
            XCTAssertEqual(result.size, .xs)
            XCTAssertEqual(result.message, "「同名」已儲存 · 4人 · XS")
            XCTAssertEqual(Set(result.maps.map(\.id)), Set([original.id, generated.id]))
            // 事件只能在真正寫入後送出。
            XCTAssertEqual(Set((try? store.load())?.map(\.id) ?? []), Set([original.id, generated.id]))
            handoff.receive(result)
            XCTAssertEqual(handoff.resume(context: baseline, available: true, maps: result.maps)?.map.id, generated.id)
            XCTAssertNil(handoff.resume(context: baseline, available: true, maps: result.maps))
            XCTAssertEqual(handoff.toast?.requestID, result.requestID)
            XCTAssertNil(handoff.openable)
            handoff.clearToast(UUID())
            XCTAssertNotNil(handoff.toast)
            handoff.clearToast(result.requestID)
            XCTAssertNil(handoff.toast)
            delivered.fulfill()
        }
        defer { subscription.cancel() }
        XCTAssertTrue(try service.startEditor(MapRecipe(name: "同名", players: 4, size: .xs),
                                             viewport: CGSize(width: 874, height: 402), context: baseline,
                                             currentMapID: original.id, storageReady: true, handoff: &handoff))
        XCTAssertFalse(service.start(MapRecipe(name: "重複"), viewport: .zero))
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertTrue(service.notices.isEmpty)
        XCTAssertEqual(try store.load().count, 2)
        // 模擬交付後沿用原 ID 自動存檔，不得再 append 第二份生成圖。
        try store.preserveForGeneration(generated, currentMapID: generated.id)
        XCTAssertEqual(try store.load().filter { $0.id == generated.id }.count, 1)
    }

    @MainActor
    func testBusyResumesButRealContextRevisionAndSessionChangesDoNotSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let original = map("原圖")
        let generated = map("新圖")
        try store.save([original])
        let baseline = context(original)
        let request = UUID()
        var pristine = MapGeneration.EditorHandoff()
        pristine.begin(request, context: baseline)
        // 真實內容快照變更後再改回；不以多次呼叫 changed() 冒充不同 UI 操作。
        var modified = original
        modified.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 200, y: 200)))
        let modifiedContext = context(modified)
        var edited = pristine
        edited.contentChanged(from: baseline, to: modifiedContext)
        edited.contentChanged(from: modifiedContext, to: baseline)
        XCTAssertEqual(edited.revision, 2)
        var departed = pristine
        departed.leave()
        var newSession = MapGeneration.EditorHandoff()
        newSession.begin(UUID(), context: baseline)
        var busy = pristine
        var changedWhileBusy = pristine
        var leftWhileBusy = pristine
        var deletedWhileBusy = pristine
        var snapshotMismatch = pristine
        var changedMap = original
        changedMap.name = "尚未送達 onChange 的改名"
        let changedContext = context(changedMap)
        let service = MapGeneration(store: store, produce: { _, _, _ in generated })
        let delivered = expectation(description: "受保護的結果仍落盤並列入清單")
        let subscription = service.saved.sink { result in
            edited.receive(result)
            XCTAssertNil(edited.resume(context: baseline, available: true, maps: result.maps))
            XCTAssertNil(edited.pending)
            XCTAssertEqual(edited.openable?.map.id, generated.id)
            XCTAssertNil(edited.toast)
            departed.receive(result)
            XCTAssertNil(departed.resume(context: baseline, available: true, maps: result.maps))
            newSession.receive(result)
            XCTAssertNil(newSession.resume(context: baseline, available: true, maps: result.maps))
            busy.receive(result)
            busy.contentChanged(from: baseline, to: baseline)
            XCTAssertEqual(busy.revision, 0)
            XCTAssertNil(busy.resume(context: baseline, available: false, maps: result.maps))
            XCTAssertTrue(busy.owns(request))
            XCTAssertEqual(busy.pending?.map.id, generated.id)
            XCTAssertNil(busy.toast)
            XCTAssertEqual(busy.resume(context: baseline, available: true, maps: result.maps)?.map.id, generated.id)
            XCTAssertEqual(busy.toast?.map.id, generated.id)
            busy.hideToast()
            XCTAssertNil(busy.toast)
            changedWhileBusy.receive(result)
            XCTAssertNil(changedWhileBusy.resume(context: baseline, available: false, maps: result.maps))
            changedWhileBusy.contentChanged(from: baseline, to: modifiedContext)
            XCTAssertNil(changedWhileBusy.resume(context: modifiedContext, available: true, maps: result.maps))
            XCTAssertEqual(changedWhileBusy.openable?.map.id, generated.id)
            leftWhileBusy.receive(result)
            XCTAssertNil(leftWhileBusy.resume(context: baseline, available: false, maps: result.maps))
            leftWhileBusy.leave()
            XCTAssertNil(leftWhileBusy.resume(context: baseline, available: true, maps: result.maps))
            XCTAssertNil(leftWhileBusy.pending)
            XCTAssertNil(leftWhileBusy.toast)
            deletedWhileBusy.receive(result)
            XCTAssertNil(deletedWhileBusy.resume(context: baseline, available: false, maps: result.maps))
            deletedWhileBusy.removed(generated.id)
            XCTAssertNil(deletedWhileBusy.resume(context: baseline, available: true, maps: result.maps))
            XCTAssertNil(deletedWhileBusy.openable)
            snapshotMismatch.receive(result)
            XCTAssertNil(snapshotMismatch.resume(context: changedContext, available: true, maps: result.maps))
            XCTAssertNil(snapshotMismatch.resume(context: baseline, available: true, maps: result.maps))
            XCTAssertEqual(snapshotMismatch.openable?.map.id, generated.id)
            snapshotMismatch.opened(generated.id)
            XCTAssertNil(snapshotMismatch.openable)
            XCTAssertEqual(Set(result.maps.map(\.id)), Set([original.id, generated.id]))
            delivered.fulfill()
        }
        defer { subscription.cancel() }
        service.start(MapRecipe(name: generated.name, size: .xs),
                      viewport: CGSize(width: 874, height: 402), requestID: request)
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertEqual(try store.load().count, 2)
        XCTAssertTrue(service.notices.isEmpty)
    }

    @MainActor
    func testQuotaFailureIsDeliveredOnceWithoutSuccessOrDuplicateHomeNotice() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let originals = (0..<LocalMapStore.maxMapCount).map { map("原圖 \($0)") }
        try store.save(Array(originals.dropLast()))
        let generated = map()
        let service = MapGeneration(store: store, produce: { _, _, _ in generated })
        let request = UUID()
        let failed = expectation(description: "前景只認領一次失敗")
        failed.assertForOverFulfill = true
        let success = service.saved.sink { _ in XCTFail("quota 失敗不得送成功") }
        let failure = service.failed.sink { event in
            XCTAssertEqual(event.requestID, request)
            XCTAssertTrue(event.message.contains(MapGeneration.fullMessage))
            event.claim()
            failed.fulfill()
        }
        defer { success.cancel(); failure.cancel() }
        service.start(MapRecipe(name: "失敗"), viewport: CGSize(width: 874, height: 402), requestID: request)
        // start 之後、生成完成之前達上限，必須在真正 append 時再次檢查。
        try store.save(originals)
        await fulfillment(of: [failed], timeout: 5)
        XCTAssertTrue(service.notices.isEmpty)
        XCTAssertEqual(Set(try store.load().map(\.id)), Set(originals.map(\.id)))
    }

    @MainActor
    func testUnclaimedErrorKeepsHomeNotification() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let service = MapGeneration(store: store, produce: { _, _, _ in
            throw LevelError.invalid("測試生成失敗")
        })
        let failed = expectation(description: "首頁備援錯誤")
        let success = service.saved.sink { _ in XCTFail("錯誤不得寫入成功") }
        let failure = service.failed.sink { _ in failed.fulfill() }
        defer { success.cancel(); failure.cancel() }
        service.start(MapRecipe(name: "錯誤"), viewport: CGSize(width: 874, height: 402))
        await fulfillment(of: [failed], timeout: 5)
        XCTAssertEqual(service.notices.count, 1)
        XCTAssertTrue(service.notices.first?.contains("測試生成失敗") == true)
        XCTAssertTrue(try store.load().isEmpty)
    }

    // producer 已開始且最後會成功回傳；只由測試控制放行，不靠 sleep 或 producer 丟錯。
    private final class ProducerGate: @unchecked Sendable {
        private let release = DispatchSemaphore(value: 0)
        func wait() { release.wait() }
        func finish() { release.signal() }
    }

    @MainActor
    func testCancelRunningSuccessfulProducerNeverWrites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let original = map("原圖")
        let generated = map("不得寫入")
        try store.save([original])
        let gate = ProducerGate()
        let entered = expectation(description: "producer 確實執行中")
        let returned = expectation(description: "producer 成功回傳")
        let service = MapGeneration(store: store, produce: { _, _, _ in
            entered.fulfill()
            gate.wait()
            returned.fulfill()
            return generated
        })
        defer { gate.finish() }
        let failed = expectation(description: "取消回饋")
        let success = service.saved.sink { _ in XCTFail("取消後成功回傳仍不得落盤") }
        let failure = service.failed.sink { event in
            XCTAssertEqual(event.message, "已取消生成。")
            failed.fulfill()
        }
        defer { success.cancel(); failure.cancel() }
        service.start(MapRecipe(name: generated.name), viewport: CGSize(width: 874, height: 402))
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertTrue(service.running)
        service.cancel()
        XCTAssertFalse(service.running, "取消應立即解鎖，不等待背景運算結束")
        gate.finish()
        await fulfillment(of: [returned, failed], timeout: 5)
        XCTAssertFalse(service.running)
        XCTAssertEqual(try store.load().map(\.id), [original.id])
        XCTAssertEqual(service.notices, ["已取消生成。"])
    }

    private struct EditorProbe: UIViewRepresentable {
        let control: UIControl

        func makeUIView(context: Context) -> UIControl { control }
        func updateUIView(_ view: UIControl, context: Context) {
            view.isEnabled = context.environment.isEnabled
        }
    }

    @MainActor
    func testGenerationLockBlocksEditorTouchesUntilCancel() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let gate = ProducerGate()
        let service = MapGeneration { _, _, _ in
            gate.wait()
            throw CancellationError()
        }
        defer { service.cancel(); gate.finish(); window.isHidden = true }
        let control = UIControl()
        let host = UIHostingController(rootView: EditorProbe(control: control)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(EditorGenerationLock(generation: service)))
        window.rootViewController = host
        window.isHidden = false
        func editorReceivesTouch() -> Bool {
            window.layoutIfNeeded()
            let bounds = host.view.bounds
            _ = UIGraphicsImageRenderer(size: bounds.size).image { _ in
                host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
            }
            let point = control.convert(CGPoint(x: 30, y: 30), to: window)
            return window.hitTest(point, with: nil) === control
        }
        XCTAssertTrue(editorReceivesTouch())
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(service.start(MapRecipe(name: "鎖定"), viewport: CGSize(width: 874, height: 402)))
        await Task.yield()
        XCTAssertFalse(editorReceivesTouch())
        XCTAssertFalse(control.isEnabled)
        service.cancel()
        await Task.yield()
        XCTAssertTrue(editorReceivesTouch())
        XCTAssertTrue(control.isEnabled)
    }

    @MainActor
    func testCancelledProducerCannotUnlockOrOverwriteImmediateRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let original = map("原圖"), stale = map("已取消"), fresh = map("重試")
        try store.save([original])
        let first = ProducerGate(), second = ProducerGate()
        defer { first.finish(); second.finish() }
        let entered = expectation(description: "第一次生成")
        let retrying = expectation(description: "不等舊運算結束便可重試")
        let returned = expectation(description: "舊運算延遲返回")
        let saved = expectation(description: "僅保存重試結果")
        let service = MapGeneration(store: store) { recipe, _, _ in
            if recipe.name == stale.name {
                entered.fulfill()
                first.wait()
                returned.fulfill()
                return stale
            }
            retrying.fulfill()
            second.wait()
            return fresh
        }
        let success = service.saved.sink { event in
            XCTAssertEqual(event.map.id, fresh.id)
            saved.fulfill()
        }
        defer { success.cancel() }
        let viewport = CGSize(width: 874, height: 402)
        XCTAssertTrue(service.start(MapRecipe(name: stale.name), viewport: viewport))
        await fulfillment(of: [entered], timeout: 5)
        let cancelled = try XCTUnwrap(service.cancel())
        XCTAssertNil(service.cancel())
        XCTAssertTrue(service.start(MapRecipe(name: fresh.name), viewport: viewport))
        await fulfillment(of: [retrying], timeout: 5)
        first.finish()
        await fulfillment(of: [returned], timeout: 5)
        await cancelled.value
        XCTAssertEqual(try store.load().map(\.id), [original.id])
        XCTAssertTrue(service.running)
        XCTAssertFalse(service.start(MapRecipe(name: "重複點擊"), viewport: viewport))
        second.finish()
        await fulfillment(of: [saved], timeout: 5)
        XCTAssertFalse(service.running)
        XCTAssertEqual(try store.load().map(\.id), [fresh.id, original.id])
        XCTAssertEqual(service.notices, ["已取消生成。"])
    }

    @MainActor
    func testLeavingEditorDoesNotCancelBackgroundPersistenceOrShowSuccessToast() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let original = map("草稿")
        let generated = map("背景完成")
        let gate = ProducerGate()
        defer { gate.finish() }
        let entered = expectation(description: "背景生成開始")
        let service = MapGeneration(store: store, produce: { _, _, _ in
            entered.fulfill()
            gate.wait()
            return generated
        })
        var handoff = MapGeneration.EditorHandoff()
        let baseline = context(original)
        let delivered = expectation(description: "離開後仍落盤")
        let success = service.saved.sink { result in
            handoff.receive(result)
            XCTAssertNil(handoff.resume(context: baseline, available: true, maps: result.maps))
            XCTAssertNil(handoff.toast)
            XCTAssertEqual(handoff.openable?.map.id, generated.id)
            delivered.fulfill()
        }
        let failure = service.failed.sink { _ in XCTFail("離開編輯器不是取消") }
        defer { success.cancel(); failure.cancel() }
        XCTAssertTrue(try service.startEditor(MapRecipe(name: generated.name),
                                             viewport: CGSize(width: 874, height: 402), context: baseline,
                                             currentMapID: nil, storageReady: true, handoff: &handoff))
        await fulfillment(of: [entered], timeout: 5)
        handoff.leave()
        XCTAssertTrue(service.running)
        gate.finish()
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertEqual(try store.load().map(\.id), [generated.id])
        XCTAssertEqual(try store.loadDraft()?.id, original.id)
        XCTAssertTrue(service.notices.isEmpty)
    }

    @MainActor
    func testEditorStartPreservesDraftAndSavedContentsBeforeProducing() async throws {
        for isDraft in [true, false] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = LocalMapStore(directory: directory)
            var original = map("原稿")
            original.generatedDifficulty = .easy
            let other = map("其他圖")
            try store.save(isDraft ? [other] : [original, other])
            original.name = "編輯後名稱"
            original.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 200, y: 200)))
            let baseline = context(original)
            let generated = map("生成圖")
            let gate = ProducerGate()
            defer { gate.finish() }
            let service = MapGeneration(store: store, produce: { _, _, _ in
                gate.wait()
                return generated
            })
            var handoff = MapGeneration.EditorHandoff()
            let delivered = expectation(description: isDraft ? "草稿保護後交付" : "存檔保護後交付")
            let subscription = service.saved.sink { result in
                handoff.receive(result)
                XCTAssertEqual(handoff.resume(context: baseline, available: true, maps: result.maps)?.map.id, generated.id)
                delivered.fulfill()
            }
            defer { subscription.cancel() }
            XCTAssertTrue(try service.startEditor(MapRecipe(name: generated.name),
                                                 viewport: CGSize(width: 874, height: 402), context: baseline,
                                                 currentMapID: isDraft ? nil : original.id,
                                                 storageReady: true, handoff: &handoff))
            // 尚未放行 producer 時即確認原稿已真正持久化。
            let preserved: SavedMap?
            if isDraft { preserved = try store.loadDraft() }
            else { preserved = try store.load().first { $0.id == original.id } }
            XCTAssertEqual(preserved?.name, original.name)
            XCTAssertEqual(preserved?.objects, original.objects)
            XCTAssertEqual(preserved?.generatedDifficulty, .easy)
            XCTAssertEqual(try store.load().filter { $0.id == original.id }.count, isDraft ? 0 : 1)
            gate.finish()
            await fulfillment(of: [delivered], timeout: 5)
            XCTAssertEqual(try store.load().count, isDraft ? 2 : 3)
            XCTAssertEqual(try store.load().filter { $0.id == generated.id }.count, 1)
        }
    }

    @MainActor
    func testPreservationFailureDoesNotStartProducerOrHandoff() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        try Data("blocked".utf8).write(to: path)
        let original = map("原稿")
        let baseline = context(original)
        let service = MapGeneration(store: LocalMapStore(directory: path), produce: { _, _, _ in
            XCTFail("保護原稿失敗不得啟動 producer")
            return original
        })
        var handoff = MapGeneration.EditorHandoff()
        for currentID in [nil, Optional(original.id)] {
            XCTAssertThrowsError(try service.startEditor(MapRecipe(name: "不應生成"), viewport: .zero,
                                                        context: baseline, currentMapID: currentID,
                                                        storageReady: true, handoff: &handoff))
            XCTAssertFalse(service.running)
            XCTAssertNil(handoff.pending)
            XCTAssertNil(handoff.toast)
        }
        XCTAssertEqual(try Data(contentsOf: path), Data("blocked".utf8))
    }

    @MainActor
    func testExistingMapPreservationWriteFailureDoesNotStart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let original = map("原圖")
        try store.save([original])
        // 主檔可讀，但備份位置被目錄佔住，確實走到既有存檔的寫入保護失敗。
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("maps.backup-1.json"), withIntermediateDirectories: true)
        var modified = original
        modified.name = "尚未成功儲存"
        let service = MapGeneration(store: store, produce: { _, _, _ in
            XCTFail("既有地圖保存失敗不得啟動 producer")
            return original
        })
        var handoff = MapGeneration.EditorHandoff()
        XCTAssertThrowsError(try service.startEditor(MapRecipe(name: "不應生成"), viewport: .zero,
                                                    context: context(modified), currentMapID: original.id,
                                                    storageReady: true, handoff: &handoff))
        XCTAssertFalse(service.running)
        XCTAssertNil(handoff.pending)
        XCTAssertNil(handoff.openable)
        XCTAssertEqual(try store.load().first?.name, original.name)
    }

    @MainActor
    func testWriteFailureNeverPublishesSuccess() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        // 以一般檔案阻擋建立存檔目錄，實際走 LocalMapStore 寫入失敗路徑。
        try Data("blocked".utf8).write(to: path)
        let store = LocalMapStore(directory: path)
        let generated = map()
        let service = MapGeneration(store: store, produce: { _, _, _ in generated })
        let failed = expectation(description: "寫入錯誤")
        failed.assertForOverFulfill = true
        let success = service.saved.sink { _ in XCTFail("寫入失敗不可交付地圖") }
        let failure = service.failed.sink { event in
            XCTAssertTrue(event.message.hasPrefix("生成失敗 · "))
            failed.fulfill()
        }
        defer { success.cancel(); failure.cancel() }
        service.start(MapRecipe(name: "無法落盤"), viewport: CGSize(width: 874, height: 402))
        await fulfillment(of: [failed], timeout: 5)
        XCTAssertEqual(service.notices.count, 1)
        XCTAssertEqual(try Data(contentsOf: path), Data("blocked".utf8))
    }

    @MainActor
    func testEditorStartRefreshesListBeforeRenameWhileGenerating() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        let original = map("原稿")
        try store.save([original])
        var savedMaps = try store.load()
        let other = map("清單快照之後新增")
        try store.save([original, other])
        var edited = original
        edited.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 200, y: 200)))
        let generated = map("生成圖")
        let gate = ProducerGate()
        defer { gate.finish() }
        let service = MapGeneration(store: store, produce: { _, _, _ in
            gate.wait()
            return generated
        })
        var handoff = MapGeneration.EditorHandoff()
        let delivered = expectation(description: "原稿改名後生成仍完成")
        let subscription = service.saved.sink { result in
            XCTAssertEqual(result.maps.first { $0.id == original.id }?.objects, edited.objects)
            XCTAssertEqual(result.maps.first { $0.id == original.id }?.name, "生成中改名")
            delivered.fulfill()
        }
        defer { subscription.cancel() }
        XCTAssertTrue(try service.startEditor(
            MapRecipe(name: generated.name), viewport: CGSize(width: 874, height: 402),
            context: context(edited), currentMapID: original.id, storageReady: true,
            handoff: &handoff, onPreserved: { savedMaps = $0 }))
        XCTAssertTrue(service.running)
        XCTAssertEqual(Set(savedMaps.map(\.id)), Set([original.id, other.id]))
        XCTAssertEqual(savedMaps.first { $0.id == original.id }?.objects, edited.objects)
        // 與正式 renameMap 一樣從編輯器清單改名並寫回整份，不另讀磁碟補救舊快照。
        let index = try XCTUnwrap(savedMaps.firstIndex { $0.id == original.id })
        savedMaps[index].name = "生成中改名"
        savedMaps[index].updatedAt = Date()
        try store.save(savedMaps)
        XCTAssertEqual(try store.load().first { $0.id == original.id }?.objects, edited.objects)
        gate.finish()
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertTrue(service.notices.isEmpty)
    }

    @MainActor
    func testExplicitOpenPreservesLatestSavedMapOrDraftBeforeLoading() throws {
        for isDraft in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = LocalMapStore(directory: directory)
            let original = map("目前畫布")
            let generated = map("新圖")
            try store.save(isDraft ? [generated] : [original, generated])
            var savedMaps = try store.load()
            var canvas = original
            canvas.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 200, y: 200)))
            let edited = canvas
            var undo = [original.objects]
            var redo = [generated.objects]
            var handoff = MapGeneration.EditorHandoff()
            let request = UUID()
            handoff.begin(request, context: context(original))
            handoff.contentChanged(from: context(original), to: context(canvas))
            handoff.receive(.init(requestID: request, map: generated, maps: savedMaps, players: 2, size: .xs))
            XCTAssertNil(handoff.resume(context: context(canvas), available: true, maps: savedMaps))
            XCTAssertNotNil(handoff.openable)
            let service = MapGeneration(store: store)
            var loads = 0
            XCTAssertTrue(try service.openGenerated(
                generated.id, context: context(canvas), currentMapID: isDraft ? nil : original.id,
                storageReady: true, onPreserved: { savedMaps = $0 }, load: { loaded in
                    // 共用正式入口必須先完成寫入及清單同步，才允許 loadMap 清畫布／歷史。
                    let preserved: SavedMap?
                    if isDraft { preserved = try? store.loadDraft() }
                    else { preserved = try? store.load().first { $0.id == original.id } }
                    XCTAssertEqual(preserved?.objects, edited.objects)
                    if !isDraft {
                        XCTAssertEqual(savedMaps.first { $0.id == original.id }?.objects, edited.objects)
                    }
                    XCTAssertEqual(loaded.id, generated.id)
                    handoff.opened(loaded.id)
                    canvas = loaded
                    undo.removeAll()
                    redo.removeAll()
                    loads += 1
                }))
            XCTAssertEqual(loads, 1)
            XCTAssertEqual(canvas.id, generated.id)
            XCTAssertTrue(undo.isEmpty)
            XCTAssertTrue(redo.isEmpty)
            XCTAssertNil(handoff.openable)
            XCTAssertEqual(try store.load().count, isDraft ? 1 : 2)
        }
    }

    @MainActor
    func testExplicitOpenWriteFailureRetainsCanvasEntryAndUndoForSavedMapAndDraft() throws {
        for isDraft in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = LocalMapStore(directory: directory)
            let original = map("目前畫布")
            let generated = map("新圖")
            try store.save(isDraft ? [generated] : [original, generated])
            var savedMaps = try store.load()
            var canvas = original
            canvas.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 200, y: 200)))
            let edited = canvas
            var undo = [original.objects]
            var redo = [generated.objects]
            let originalUndo = undo
            let originalRedo = redo
            var handoff = MapGeneration.EditorHandoff()
            let request = UUID()
            handoff.begin(request, context: context(original))
            handoff.contentChanged(from: context(original), to: context(canvas))
            handoff.receive(.init(requestID: request, map: generated, maps: savedMaps, players: 2, size: .xs))
            XCTAssertNil(handoff.resume(context: context(canvas), available: true, maps: savedMaps))
            // 清單仍可讀；僅阻擋原稿／草稿寫入，不能只測 storageReady 的提前返回。
            let blocker = directory.appendingPathComponent(isDraft ? "draft.json" : "maps.backup-1.json")
            try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
            let service = MapGeneration(store: store)
            var synchronized = false
            var loads = 0
            XCTAssertThrowsError(try service.openGenerated(
                generated.id, context: context(canvas), currentMapID: isDraft ? nil : original.id,
                storageReady: true, onPreserved: { savedMaps = $0; synchronized = true },
                load: { loaded in
                    loads += 1
                    canvas = loaded
                    handoff.opened(loaded.id)
                    undo.removeAll()
                    redo.removeAll()
                }))
            XCTAssertFalse(synchronized)
            XCTAssertEqual(loads, 0)
            XCTAssertEqual(canvas.id, edited.id)
            XCTAssertEqual(canvas.objects, edited.objects)
            XCTAssertEqual(undo, originalUndo)
            XCTAssertEqual(redo, originalRedo)
            XCTAssertEqual(handoff.openable?.map.id, generated.id)
            XCTAssertNil(handoff.toast)
            XCTAssertEqual(try store.load().first { $0.id == original.id }?.objects, isDraft ? nil : original.objects)
        }
    }

    @MainActor
    func testPendingResumeResolvesLatestIDAndNameOrRevokesDeletedResult() throws {
        for deleted in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = LocalMapStore(directory: directory)
            let original = map("原圖")
            let generated = map("舊名稱")
            let sameName = map("新版名稱")
            try store.save([original, sameName])
            let maps = try MapGeneration.append(generated, to: store)
            let request = UUID()
            let baseline = context(original)
            var handoff = MapGeneration.EditorHandoff()
            handoff.begin(request, context: baseline)
            handoff.receive(.init(requestID: request, map: generated, maps: maps, players: 4, size: .xs))
            XCTAssertNil(handoff.resume(context: baseline, available: false, maps: maps))
            XCTAssertEqual(handoff.pending?.map.name, "舊名稱")
            var latestMaps = try store.load()
            let index = try XCTUnwrap(latestMaps.firstIndex { $0.id == generated.id })
            if deleted {
                latestMaps.remove(at: index)
            } else {
                latestMaps[index].name = "新版名稱"
                latestMaps[index].objects.append(EditorObject(kind: .platform, position: CGPoint(x: 200, y: 200)))
                latestMaps[index].updatedAt = Date()
            }
            try store.save(latestMaps)
            latestMaps = try store.load()
            // 不先呼叫 removed，也不能信任 pending.map 或 pending.maps 的舊快照。
            let result = handoff.resume(context: baseline, available: true, maps: latestMaps)
            if deleted {
                XCTAssertNil(result)
                XCTAssertNil(handoff.toast)
                XCTAssertNil(handoff.openable)
            } else {
                XCTAssertEqual(result?.map.id, generated.id)
                XCTAssertNotEqual(result?.map.id, sameName.id)
                XCTAssertEqual(result?.map.name, "新版名稱")
                XCTAssertEqual(result?.map.objects, latestMaps.first { $0.id == generated.id }?.objects)
                XCTAssertEqual(handoff.toast?.message, "「新版名稱」已儲存 · 4人 · XS")
                // 交付後再存檔仍沿用最新版名稱，而非把 pending 舊名寫回。
                try store.preserveForGeneration(try XCTUnwrap(result?.map), currentMapID: generated.id)
                XCTAssertEqual(try store.load().first { $0.id == generated.id }?.name, "新版名稱")
            }
            XCTAssertNil(handoff.pending)
            XCTAssertFalse(handoff.owns(request))
            XCTAssertNil(handoff.resume(context: baseline, available: true, maps: latestMaps))
        }
    }
}

import SwiftUI

final class GeneratedEditorViewportTests: XCTestCase {
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64 = 49

        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    @MainActor
    func testGeneratedXLCanvasOpensFromSavedMap() throws {
        let gameViewport = CGSize(width: 874, height: 402)
        var rng = SeededGenerator()
        let recipe = MapRecipe(name: "XL editor", players: 4, size: .extraLarge, difficulty: .normal)
        let generated = try recipe.generateVerified(viewport: gameViewport, parameters: GameParameters(), using: &rng).map
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalMapStore(directory: directory)
        _ = try MapGeneration.append(generated, to: store)
        let service = MapGeneration(store: store)
        let draft = MapGeneration.EditorHandoff.Context(mapID: UUID(), name: "Draft", objects: [],
                                                        size: .small, height: gameViewport.height)
        var opened: SavedMap?
        XCTAssertTrue(try service.openGenerated(generated.id, context: draft, currentMapID: nil,
                                                storageReady: true, onPreserved: { _ in }, load: { opened = $0 }))
        let reopened = try XCTUnwrap(opened)
        XCTAssertEqual(reopened.generatedDifficulty, recipe.difficulty)
        let objects = reopened.editorObjects(at: gameViewport.height)
        XCTAssertTrue(objects == generated.objects)
        XCTAssertEqual(reopened.dimensions.width, 46_000)
        XCTAssertTrue(objects.contains { $0.kind.isSolid && $0.size == 20 })

        let viewport = CGSize(width: 740, height: 230)
        let zoom = viewport.height / gameViewport.height
        func grid(scale: CGFloat, offset: CGSize) -> EditorGrid {
            EditorGrid(objects: .constant(objects), selectedObjectID: .constant(nil),
                       viewport: EditorViewport(size: viewport, scale: scale, offset: offset),
                       mapSize: reopened.dimensions, startPosition: nil, startLineX: gameViewport.width / 2,
                       selectionScale: 1, onEditStart: {})
        }
        func frame(scale: CGFloat, offset: CGSize) -> some View {
            grid(scale: scale, offset: offset)
                .frame(width: viewport.width, height: viewport.height, alignment: .topLeading).clipped()
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let firstFrameStart = CFAbsoluteTimeGetCurrent()
        let host = UIHostingController(rootView: frame(scale: zoom, offset: .zero))
        window.rootViewController = host
        window.isHidden = false
        func drawFrame() {
            window.layoutIfNeeded()
            UIGraphicsImageRenderer(size: host.view.bounds.size).image { _ in
                XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
            }
        }
        drawFrame()
        let firstFrame = Int((CFAbsoluteTimeGetCurrent() - firstFrameStart) * 1000)
        let sweepStart = CFAbsoluteTimeGetCurrent()
        for step in 1...12 {
            let scale = step.isMultiple(of: 2) ? zoom : zoom * 1.8
            let travel = reopened.dimensions.width * scale - viewport.width
            host.rootView = frame(scale: scale, offset: CGSize(width: -travel * CGFloat(step) / 12, height: 0))
            drawFrame()
        }
        let sweep = Int((CFAbsoluteTimeGetCurrent() - sweepStart) * 1000)
        let entry = grid(scale: zoom, offset: .zero)
        let editorSize = UIHostingController(rootView: entry).sizeThatFits(in: viewport)
        let gridSize = UIHostingController(rootView: MapGrid(mapSize: reopened.dimensions, startPosition: nil,
                                                           viewport: entry.viewport)).sizeThatFits(in: viewport)
        let visibleCount = entry.visibleHandles.count
        print("XL editor: \(visibleCount)/\(objects.count) handles; canvas \(gridSize); first frame \(firstFrame) ms; 12 pan/zoom frames \(sweep) ms")
        XCTAssertEqual(editorSize, viewport)
        XCTAssertEqual(gridSize, viewport, "The editor must not lay out a full-width surface for generated XL maps")
        XCTAssertGreaterThan(visibleCount, 0)
        XCTAssertLessThan(visibleCount, objects.count / 5)
        let farRight = grid(scale: zoom, offset: CGSize(width: viewport.width - reopened.dimensions.width * zoom, height: 0))
        XCTAssertTrue(farRight.visibleHandles.contains { $0.object.kind == .finish })
    }

    @MainActor
    func testEdgesAndFullHeightMarkersStayVisibleAndDragBindingFollowsIdentity() throws {
        let mapSize = CGSize(width: 46_000, height: 402)
        let view = EditorViewport(size: CGSize(width: 500, height: 130), scale: 2,
                                  offset: CGSize(width: -91_500, height: -200))
        let distant = EditorObject(kind: .platform, position: CGPoint(x: 100, y: 120), size: 20)
        let leftEdge = EditorObject(kind: .platform, position: CGPoint(x: 45_745, y: 120), size: 20)
        let marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 45_990, y: 201), spansMapHeight: true)
        let legacy = EditorObject(kind: .checkpoint, position: marker.position)
        let rightEdge = EditorObject(kind: .speed, position: CGPoint(x: 45_970, y: 140), size: 20)
        var objects = [distant, leftEdge, marker, legacy, rightEdge]
        var selection: UUID?
        let grid = EditorGrid(objects: Binding(get: { objects }, set: { objects = $0 }),
                              selectedObjectID: Binding(get: { selection }, set: { selection = $0 }),
                              viewport: view, mapSize: mapSize, startPosition: nil, startLineX: nil,
                              selectionScale: 1, onEditStart: {})

        XCTAssertEqual(view.mapBounds, CGRect(x: 45_750, y: 100, width: 250, height: 65))
        XCTAssertEqual(view.viewPoint(for: CGPoint(x: 46_000, y: 165)), CGPoint(x: 500, y: 130))
        XCTAssertEqual(grid.visibleHandles.map(\.id), [leftEdge.id, marker.id, rightEdge.id])
        let handle = try XCTUnwrap(grid.visibleHandles.first)
        let drag = grid.binding(for: handle)
        selection = leftEdge.id
        objects.removeFirst()  // A deletion changed the captured index before the next drag update.
        drag.wrappedValue.position = CGPoint(x: 100, y: 120)
        XCTAssertEqual(objects.first?.id, leftEdge.id)
        XCTAssertEqual(objects.first?.position, CGPoint(x: 100, y: 120))
        XCTAssertEqual(objects[1], marker)
        XCTAssertEqual(grid.visibleHandles.map(\.id), [leftEdge.id, marker.id, rightEdge.id])

        selection = nil
        XCTAssertEqual(grid.visibleHandles.map(\.id), [marker.id, rightEdge.id])
        objects.removeFirst()
        drag.wrappedValue.position = .zero
        XCTAssertEqual(objects, [marker, legacy, rightEdge])
    }
}
