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
        race.press(player: 0)
        XCTAssertEqual(race.players.map(\.gravity), [1, 1, 1, 1])
        race.advance(1)
        XCTAssertEqual(race.phase, .running)
        race.press(player: 0)
        XCTAssertEqual(race.players.map(\.gravity), [-1, 1, 1, 1])
        for player in 1...3 { race.press(player: player) }
        XCTAssertEqual(race.players.map(\.gravity), [-1, -1, -1, -1])
    }

    func testPlayersBlockEachOtherAndRaceEndsWhenAllDie() throws {
        let wall = EditorObject(kind: .hazard, position: CGPoint(x: 157, y: 160), size: 40)
        var race = try startRace(makeLevel(extra: [wall]), count: 4)
        var sawRearRunnerBlockedByAnotherPlayer = false
        var sawEliminationBeforeEnd = false
        for _ in 0..<360 where race.phase == .running {
            race.advance(RunSimulation.tick)
            let running = race.players.filter { $0.status == .running }
            for (index, player) in running.enumerated() {
                for other in running.dropFirst(index + 1) {
                    let overlap = player.playerBounds.intersection(other.playerBounds)
                    XCTAssertTrue(overlap.isNull || overlap.width < 0.000001 || overlap.height < 0.000001)
                }
            }
            sawRearRunnerBlockedByAnotherPlayer = sawRearRunnerBlockedByAnotherPlayer
                || race.players[0].isBlocked && race.players[0].playerBounds.maxX < wall.bounds.minX - 10
            sawEliminationBeforeEnd = sawEliminationBeforeEnd || (race.phase == .running && running.count < 4)
        }
        XCTAssertTrue(sawRearRunnerBlockedByAnotherPlayer)
        XCTAssertTrue(sawEliminationBeforeEnd)
        XCTAssertEqual(race.phase, .finished(winners: []))
    }

    func testFinishEndsRaceAndCheckpointsAreIgnored() throws {
        let checkpoint = EditorObject(kind: .checkpoint, position: CGPoint(x: 160, y: 120),
                                      size: 32, spansMapHeight: true)
        var race = try startRace(makeLevel(extra: [checkpoint]), count: 2)
        XCTAssertFalse(race.level.objects.contains { $0.kind == .checkpoint })
        for _ in 0..<500 where race.phase == .running { race.advance(RunSimulation.tick) }
        XCTAssertEqual(race.phase, .finished(winners: [1]))
        XCTAssertEqual(race.players[0].status, .running)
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
        let level = makeLevel()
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

    func testTooFewStartsRejectsMapForSelectedCount() {
        var map = makeLevel()
        map.objects.removeAll { $0.kind == .platform }
        map.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 30, y: 200), size: 20))
        XCTAssertNotNil(LocalRace.starts(in: map, playerCount: 2))
        XCTAssertNil(LocalRace.starts(in: map, playerCount: 4))
    }

    func testBundledLevelSupportsFourStarts() throws {
        let level = try LevelDocument.sampleLevel(in: Bundle(for: GameScene.self))
        XCTAssertEqual(try LocalRace(level: level, playerCount: 4).players.count, 4)
    }

    private func makeLevel(extra: [EditorObject] = []) -> LevelDocument {
        let floor = (0..<5).map { index in
            EditorObject(kind: .platform, position: CGPoint(x: 60 + index * 120, y: 200))
        }
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 350, y: 120), spansMapHeight: true)
        return LevelDocument(name: "Race", objects: floor + extra + [finish], canvasHeight: 240)
    }

    private func startRace(_ level: LevelDocument, count: Int) throws -> LocalRace {
        var race = try LocalRace(level: level, playerCount: count)
        for player in 0..<count { race.press(player: player) }
        race.advance(3)
        return race
    }
}
