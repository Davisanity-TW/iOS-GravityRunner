import XCTest
@testable import GravityRunforge

final class GravityRunforgeTests: XCTestCase {
    func testTwoThroughFourPlayerTouchLayouts() {
        let size = CGSize(width: 400, height: 200)
        let points = [
            CGPoint(x: 100, y: 50), CGPoint(x: 300, y: 50),
            CGPoint(x: 100, y: 150), CGPoint(x: 300, y: 150)
        ]
        let two = LocalRaceTouchLayout(size: size, playerCount: 2)
        XCTAssertEqual(two.players(at: Array(points.prefix(2))), [0, 1])
        XCTAssertEqual(two.players(at: points), [0, 0, 1, 1])
        XCTAssertEqual(LocalRaceTouchLayout(size: size, playerCount: 3).players(at: points), [0, 1, 2])
        let four = LocalRaceTouchLayout(size: size, playerCount: 4)
        XCTAssertEqual(four.players(at: points), [0, 1, 2, 3])
        XCTAssertEqual(four.players(at: [points[0], points[0], CGPoint(x: 200, y: 100)]), [0, 0, 3])
        XCTAssertEqual(four.players(at: [CGPoint(x: -1, y: 30), CGPoint(x: 400, y: 50)]), [])
    }

    func testAllPlayersReadyBeforeCountdownAndEachFlipIsIndependent() throws {
        var race = try LocalRace(level: makeLevel(), playerCount: 4)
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

    func testFinishEndsRaceAndCheckpointsAreIgnored() throws {
        let checkpoint = EditorObject(kind: .checkpoint, position: CGPoint(x: 160, y: 120),
                                      size: 32, spansMapHeight: true)
        var race = try startRace(makeLevel(extra: [checkpoint]), count: 2)
        XCTAssertFalse(race.level.objects.contains { $0.kind == .checkpoint })
        for _ in 0..<500 where race.phase == .running { race.advance(RunSimulation.tick) }
        XCTAssertEqual(race.phase, .finished(winners: [0, 1]))
        XCTAssertTrue(race.players.allSatisfy { $0.status == .won })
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
            player.advanceRaceTick(worldProgress: 0, opponents: [opponent])
        }
        XCTAssertTrue(player.grounded)
        XCTAssertEqual(player.playerBounds.maxY, opponent.minY, accuracy: 0.000001)
        player.flip()
        player.advanceRaceTick(worldProgress: 0, opponents: [opponent])
        XCTAssertLessThan(player.playerBounds.maxY, opponent.minY)
    }

    func testSingleSurfaceCannotBeUsedForMultiplayer() throws {
        let platform = EditorObject(kind: .platform, position: CGPoint(x: 30, y: 70), size: 20)
        let map = LevelDocument(name: "Compact", objects: [platform], canvasHeight: 100)
        XCTAssertEqual(try map.supportedStarts().count, 1)
        XCTAssertNil(LocalRace.starts(in: map, playerCount: 2))
    }

    func testCoincidentClearanceCountsOnlyOnePlayer() throws {
        let floor = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 108))
        let ceiling = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 40))
        let map = LevelDocument(name: "Exact gap", objects: [floor, ceiling], canvasHeight: 130)
        XCTAssertEqual(try map.startConfigurations().count, 2)
        XCTAssertEqual(try map.supportedStarts().count, 1)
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
    }

    func testTwoPlatformsProvideFourSeparateFaces() throws {
        let level = makeLevel()
        XCTAssertEqual(try level.startConfigurations().count, 4)
        XCTAssertEqual(try level.supportedStarts().count, 4)
        for count in 2...4 {
            let race = try LocalRace(level: level, playerCount: count)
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

    func testStartCapacityMatchesRaceWithMarkersNearTheLeftEdge() throws {
        let checkpoint = EditorObject(kind: .checkpoint, position: CGPoint(x: 14, y: 46), size: 28)
        let map = makeLevel(extra: [checkpoint])
        XCTAssertEqual(try map.supportedStarts().count, 3)
        XCTAssertNotNil(LocalRace.starts(in: map, playerCount: 3))
        XCTAssertNil(LocalRace.starts(in: map, playerCount: 4))

        let finish = EditorObject(kind: .finish, position: CGPoint(x: 20, y: 120), spansMapHeight: true)
        let shortMap = makeLevel(extra: [finish])
        XCTAssertTrue(try shortMap.supportedStarts().isEmpty)
        XCTAssertNil(LocalRace.starts(in: shortMap, playerCount: 2))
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

    private func startRace(_ level: LevelDocument, count: Int) throws -> LocalRace {
        var race = try LocalRace(level: level, playerCount: count)
        for player in 0..<count { race.press(player: player) }
        race.advance(3)
        return race
    }
}
