import Combine
import SwiftUI

private extension GameParameters {
    // 幾何篩選涵蓋真人、電腦和加速面，保留原本 300 的保守下限。
    func runnerSpeedBound(through progress: CGFloat) -> CGFloat {
        let curve = distanceSpeed
        let player = CGFloat(Self.clamp(playerSpeed, to: Self.speedRange))
        let computer = CGFloat(Self.clamp(computerSpeed, to: Self.speedRange))
        let playerBound = curve.baseSpeed(initial: player, at: progress) + RunSimulation.boostCapacity(initial: player)
        let computerBound = curve.baseSpeed(initial: computer, at: progress) + RunSimulation.boostCapacity(initial: computer)
        return max(RunSimulation.maximumSpeed, playerBound, computerBound)
    }
}

struct DeadBranchPolicy {
    static let minimumDistance: CGFloat = 8000
    let maximumCount: Int

    init(size: MapSizeOption, difficulty: MapRecipe.Difficulty) {
        maximumCount = switch (size, difficulty) {
        case (.xs, _), (_, .easy), (.small, .normal): 0
        case (.small, .hard), (.medium, .normal): 1
        case (.medium, .hard): 2
        case (.large, .normal), (.extraLarge, .normal): 3
        case (.large, .hard), (.extraLarge, .hard): 4
        }
    }

    func permits(_ branches: Set<DeadBranchAnalyzer.BoundaryChute>, startX: CGFloat) -> Bool {
        branches.count <= maximumCount &&
            branches.allSatisfy { $0.entryX - startX >= Self.minimumDistance }
    }
}

// 貼邊雙柱是生成器允許安裝的必死入口。其他生成造型須通過出口檢查；
// 一般缺口離面及任意編輯地圖不適用這個分類。
enum DeadBranchAnalyzer {
    struct BoundaryChute: Hashable {
        let left: CGFloat
        let upper: Bool

        var entryX: CGFloat { left + 40 }
        private var right: CGFloat { left + 80 }
        private var gravity: CGFloat { upper ? -1 : 1 }

        private func depths(_ bounds: CGRect, height: CGFloat) -> (near: CGFloat, far: CGFloat) {
            upper ? (bounds.minY, bounds.maxY) : (height - bounds.maxY, height - bounds.minY)
        }

        func matches(in map: LevelDocument) -> Bool {
            // 兩面實牆從口緣延伸到邊界；槽內沒有能落腳翻轉的東西，也沒有終點。
            var walls: [[CGRect]] = [[], []]
            let targets = [left, right].map { CGRect(x: $0, y: 0, width: 40, height: 40) }
            for object in map.objects where object.kind.isSolid || object.kind == .finish {
                let bounds = object.bounds(inMapHeight: map.canvasHeight)
                let depth = depths(bounds, height: map.canvasHeight)
                if bounds.minX < right && bounds.maxX > entryX && depth.near < 40 && depth.far > 0 {
                    return false
                }
                guard object.kind.isSolid, depth.near < 40, depth.far > 0 else { continue }
                let rect = CGRect(x: bounds.minX, y: depth.near, width: bounds.width, height: bounds.height)
                for i in targets.indices {
                    let clipped = targets[i].intersection(rect)
                    if !clipped.isEmpty { walls[i].append(clipped) }
                }
            }
            return targets.indices.allSatisfy { i in
                let cells = walls[i]
                let edges = Set(cells.flatMap { [$0.minX, $0.maxX] }).sorted()
                guard edges.first == targets[i].minX, edges.last == targets[i].maxX else { return false }
                return zip(edges, edges.dropFirst()).allSatisfy { left, right in
                    var covered: CGFloat = 0
                    for cell in cells.sorted(by: { $0.minY < $1.minY })
                    where cell.minX <= left && right <= cell.maxX {
                        if cell.minY > covered { break }
                        covered = max(covered, cell.maxY)
                    }
                    return covered == 40
                }
            }
        }

        fileprivate func ownsBoundaryTile(_ bounds: CGRect, height: CGFloat) -> Bool {
            let depth = depths(bounds, height: height)
            return depth.near == 0 && depth.far <= 40 &&
                [left, right].contains { $0 <= bounds.minX && bounds.maxX <= $0 + 40 }
        }

        // 只在整個角色進入兩柱間且向外運動時才算承諾進槽；在原跑道上錯過翻轉不算。
        func containsEntry(_ run: RunSimulation) -> Bool {
            let body = run.playerBounds
            let depth = depths(body, height: run.level.canvasHeight)
            return run.status == .running && !run.grounded && run.gravity == gravity &&
                run.forwardState.verticalSpeed * gravity > 0 &&
                body.minX >= entryX && body.maxX <= right + 0.000001 && depth.far <= 40
        }

        // matches 已證明在槽內無支撐，故翻轉永遠不合法；完整後續只剩一條逐 tick 軌跡。
        fileprivate func provesDeath(from entry: RunSimulation, stopped: () -> Bool) -> Bool {
            guard containsEntry(entry) else { return false }
            var run = entry
            let ticks = Int(ceil(sqrt(80 / RunSimulation.gravityAcceleration) / RunSimulation.tick)) + 2
            for _ in 0..<ticks {
                guard !stopped(), containsEntry(run) else { return false }
                run.step(RunSimulation.tick)
                if run.status == .dead {
                    return depths(run.playerBounds, height: run.level.canvasHeight).near < 0 &&
                        run.playerBounds.maxX > run.visibleLeft
                }
            }
            return false
        }
    }

    // 嘗試從已知真實開跑輸入分岔。取樣只用於找正向見證；找不到就拒絕安裝。
    static func witnessedChutes(_ chutes: Set<BoundaryChute>, from initial: RunSimulation,
                                witness: RunWitness, stopped: () -> Bool) -> Set<BoundaryChute> {
        var remaining = chutes.filter { !stopped() && $0.matches(in: initial.level) }
            .sorted { $0.left < $1.left }
        var proven = Set<BoundaryChute>()
        var run = initial
        var flips = witness.flipTicks[...]
        var tried = Set<BoundaryChute>()
        for tick in 0..<witness.finishTick {
            guard !stopped(), run.status == .running, !remaining.isEmpty else { break }
            remaining.removeAll { run.position.x > $0.left + 80 }
            let plannedFlip = flips.first == tick
            for chute in remaining.prefix(while: { $0.left - run.position.x <= 300 }) {
                var entry = run
                if run.gravity == (chute.upper ? -1 : 1) {
                    // 同一段無輸入只試一次；原見證重選支撐後可再試。
                    guard plannedFlip || tried.insert(chute).inserted else { continue }
                } else {
                    // 從既有見證的對側支撐翻入，再放手讓角色落進槽內。
                    guard run.grounded, run.position.x < chute.left, tick.isMultiple(of: 8) else { continue }
                    entry.flip()
                }
                for _ in 0..<360 {
                    if stopped() || entry.status != .running || entry.position.x > chute.left + 80 { break }
                    if chute.containsEntry(entry) {
                        if chute.provesDeath(from: entry, stopped: stopped) { proven.insert(chute) }
                        break
                    }
                    entry.step(RunSimulation.tick)
                }
            }
            remaining.removeAll { proven.contains($0) }
            if plannedFlip {
                guard run.grounded else { break }
                run.flip()
                flips.removeFirst()
                tried.removeAll(keepingCapacity: true)
            }
            run.step(RunSimulation.tick)
        }
        return proven
    }

    static func coversBoundaryHazards(in map: LevelDocument, with chutes: Set<BoundaryChute>,
                                      stopped: () -> Bool) -> Bool {
        guard chutes.allSatisfy({ !stopped() && $0.matches(in: map) }) else { return false }
        for tile in map.objects where tile.kind == .hazard {
            if stopped() { return false }
            let bounds = tile.bounds
            if bounds.minY == 0 || bounds.maxY == map.canvasHeight {
                guard chutes.contains(where: { $0.ownsBoundaryTile(bounds, height: map.canvasHeight) }) else { return false }
            }
        }
        return !stopped()
    }
}

enum TrackConnectivity {
    static let displayGap: CGFloat = 14
    private static let tolerance: CGFloat = 0.000001

    static func components(in objects: [EditorObject]) -> [[Int]] {
        let indices = objects.indices.filter {
            objects[$0].kind == .platform || objects[$0].kind == .speed
        }
        let bounds = indices.map { objects[$0].bounds }
        var parents = Array(bounds.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parents[index] != index {
                parents[index] = parents[parents[index]]
                index = parents[index]
            }
            return index
        }
        var active: [Int] = []
        for index in bounds.indices.sorted(by: { bounds[$0].minX < bounds[$1].minX }) {
            let b = bounds[index]
            active.removeAll { bounds[$0].maxX < b.minX - tolerance }
            for other in active {
                let previous = bounds[other]
                let overlapX = min(previous.maxX, b.maxX) - max(previous.minX, b.minX)
                let overlapY = min(previous.maxY, b.maxY) - max(previous.minY, b.minY)
                // 平台與加速塊需共享一段邊；兩軸都只碰到端點時不連通。
                guard min(overlapX, overlapY) >= -tolerance,
                      max(overlapX, overlapY) > tolerance else { continue }
                let a = root(other), c = root(index)
                parents[c] = a
            }
            active.append(index)
        }
        var groups: [Int: [Int]] = [:]
        for index in bounds.indices {
            groups[root(index), default: []].append(indices[index])
        }
        return groups.values.sorted { $0[0] < $1[0] }
    }

    static func componentIDs(in objects: [EditorObject]) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for group in components(in: objects) {
            for index in group {
                result[objects[index].id] = group[0]
            }
        }
        return result
    }

    static func hasBridgeableSameRowGap(in objects: [EditorObject]) -> Bool {
        let tracks = objects.filter { $0.kind == .platform || $0.kind == .speed }.map(\.bounds)
        let rows = Dictionary(grouping: tracks, by: \.midY)
        for row in rows.values {
            var edge = -CGFloat.infinity
            for bounds in row.sorted(by: { $0.minX < $1.minX }) {
                let gap = bounds.minX - edge
                if gap > tolerance && gap <= 2 * RunSimulation.radius + tolerance { return true }
                edge = max(edge, bounds.maxX)
            }
        }
        return false
    }

    static func displayBounds(in objects: [EditorObject]) -> [UUID: CGRect] {
        displayBounds(in: objects, componentIDs: componentIDs(in: objects))
    }

    // 編輯器可只傳入視窗附近的物件，仍用全圖分組判斷是否在視窗外相連。
    static func displayBounds(in objects: [EditorObject], componentIDs: [UUID: Int]) -> [UUID: CGRect] {
        let tiles = objects.filter { componentIDs[$0.id] != nil }
            .map { (id: $0.id, bounds: $0.bounds) }.sorted { $0.bounds.minX < $1.bounds.minX }
        var active: [(id: UUID, bounds: CGRect)] = []
        var leading: [UUID: CGFloat] = [:], trailing: [UUID: CGFloat] = [:]
        var joinedLeft = Set<UUID>(), joinedRight = Set<UUID>()
        for right in tiles {
            active.removeAll { $0.bounds.maxX + displayGap <= right.bounds.minX }
            for left in active {
                let gap = right.bounds.minX - left.bounds.maxX
                let overlap = min(left.bounds.maxY, right.bounds.maxY) - max(left.bounds.minY, right.bounds.minY)
                // 上下錯位堆疊時，也不能裁掉只剩一小段的水平共邊。
                if abs(overlap) <= tolerance && gap < -tolerance && -gap <= displayGap {
                    joinedRight.insert(left.id)
                    joinedLeft.insert(right.id)
                }
                guard overlap > tolerance else { continue }
                if gap <= tolerance {
                    // 局部共邊也要保護，避免另一排的鄰居把共邊裁斷。
                    if right.bounds.maxX >= left.bounds.maxX - tolerance { joinedRight.insert(left.id) }
                    if right.bounds.minX >= left.bounds.minX + tolerance { joinedLeft.insert(right.id) }
                    continue
                }
                guard componentIDs[left.id] != componentIDs[right.id] else { continue }
                let inset = min((displayGap - gap) / 2, min(left.bounds.width, right.bounds.width) / 4)
                trailing[left.id] = max(trailing[left.id] ?? 0, inset)
                leading[right.id] = max(leading[right.id] ?? 0, inset)
            }
            active.append(right)
        }
        var result: [UUID: CGRect] = [:]
        for tile in tiles {
            let left = joinedLeft.contains(tile.id) ? 0 : leading[tile.id] ?? 0
            let right = joinedRight.contains(tile.id) ? 0 : trailing[tile.id] ?? 0
            guard left + right > 0 else { continue }
            var frame = tile.bounds
            frame.origin.x += left
            frame.size.width -= left + right
            result[tile.id] = frame
        }
        return result
    }
}

struct LowTolerancePolicy {
    static let minimumDistance: CGFloat = 8000
    let maximumCount: Int

    init(size: MapSizeOption, difficulty: MapRecipe.Difficulty) {
        maximumCount = switch (size, difficulty) {
        case (.xs, _), (_, .easy): 0
        case (.small, .normal): 1
        case (.medium, .normal), (.small, .hard): 2
        case (.large, .normal), (.extraLarge, .normal), (.medium, .hard): 4
        case (.large, .hard), (.extraLarge, .hard): 6
        }
    }

    func permits(_ sections: [Range<CGFloat>], startX: CGFloat) -> Bool {
        sections.count <= maximumCount &&
            sections.allSatisfy { $0.lowerBound >= startX + Self.minimumDistance }
    }
}

// 只重算改動橫向鄰域；#29 貼邊死槽仍由 DeadBranchAnalyzer 獨立驗證。
struct LowToleranceScan {
    private static let width: CGFloat = 120
    fileprivate static let buffer: CGFloat = 60
    private static let seam: CGFloat = 1.875
    private static let epsilon: CGFloat = 0.000001
    private static let radius = RunSimulation.radius
    private static let diameter = 2 * radius

    private let height: CGFloat
    private let playable: Range<CGFloat>
    private let mapSize: MapSizeOption
    private let parameters: GameParameters
    private let reach: Int
    private var buckets: [Int: [EditorObject]] = [:]
    private enum RunSurface: Hashable {
        case landing(upper: Bool, face: CGFloat)
        case passage(roof: CGFloat, floor: CGFloat)
    }

    private struct Finding {
        let surface: RunSurface
        let span: Range<CGFloat>
    }

    private var findings: [Int: [Finding]] = [:]

    init(map: LevelDocument, startX: CGFloat, parameters: GameParameters = .init()) {
        height = map.canvasHeight
        mapSize = map.mapSize
        let finish = map.objects.first { $0.kind == .finish }?.position.x ?? map.dimensions.width
        playable = startX..<max(startX, finish)
        self.parameters = parameters
        let speed = parameters.runnerSpeedBound(through: .greatestFiniteMagnitude)
        let time = sqrt(2 * height / RunSimulation.gravityAcceleration) + RunSimulation.tick
        reach = Int(ceil((speed * time + 2 * Self.width) / Self.width))
        update(adding: map.objects)
    }

    private static func column(_ x: CGFloat) -> Int { Int(floor(x / width)) }

    private static func columns(_ bounds: CGRect) -> ClosedRange<Int> {
        column(bounds.minX)...column(bounds.maxX)
    }

    mutating func update(adding added: [EditorObject], removing removed: [EditorObject] = []) {
        let initializing = buckets.isEmpty
        var changed = Set<Int>()
        for tile in removed where tile.kind.isSolid {
            for column in Self.columns(tile.bounds) {
                buckets[column]?.removeAll { $0.id == tile.id }
                changed.insert(column)
            }
        }
        for tile in added where tile.kind.isSolid {
            for column in Self.columns(tile.bounds) {
                buckets[column, default: []].append(tile)
                changed.insert(column)
            }
        }
        // 改掉加速塊或中間支撐時，餘速會影響同跑面末端，即使它已超出局部飛行視窗。
        if !initializing {
            var pending = (added + removed).filter { $0.kind.isSolid && $0.kind != .hazard }
            var visited = Set<UUID>()
            while let tile = pending.popLast() {
                guard visited.insert(tile.id).inserted else { continue }
                let b = tile.bounds
                let end = b.maxX + Self.seam + Self.epsilon
                for column in Self.column(b.maxX)...Self.column(end) {
                    for next in buckets[column, default: []] where next.kind != .hazard {
                        let c = next.bounds
                        guard c.minX <= end, c.maxX > b.maxX,
                              abs(c.minY - b.minY) < Self.epsilon || abs(c.maxY - b.maxY) < Self.epsilon else { continue }
                        changed.formUnion(Self.columns(c))
                        pending.append(next)
                    }
                }
            }
        }
        var affected = Set<Int>()
        for column in changed {
            affected.formUnion((column - reach)...(column + reach))
        }
        for column in affected {
            guard let tiles = buckets[column], !tiles.isEmpty else {
                findings[column] = nil
                continue
            }
            let anchors = tiles.filter { Self.column($0.bounds.minX) == column }
            guard !anchors.isEmpty else {
                findings[column] = nil
                continue
            }
            var seen = Set<UUID>()
            let nearby = ((column - reach)...(column + reach)).flatMap { buckets[$0, default: []] }
                .filter { seen.insert($0.id).inserted }
            let risks = risks(at: anchors, among: nearby)
            findings[column] = risks.isEmpty ? nil : risks
        }
    }

    var sections: [Range<CGFloat>] {
        // 只合併同一跑面；上下同 x 的落點仍各計一次，中道的兩向掃描則共用識別。
        let groups = Dictionary(grouping: findings.values.flatMap { $0 }, by: \.surface)
        return groups.values.flatMap { group -> [Range<CGFloat>] in
            let sorted = group.map(\.span).sorted { $0.lowerBound < $1.lowerBound }
            var merged: [Range<CGFloat>] = []
            for span in sorted {
                if let last = merged.last, span.lowerBound <= last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<max(span.upperBound, last.upperBound)
                } else {
                    merged.append(span)
                }
            }
            return merged
        }.sorted {
            $0.lowerBound == $1.lowerBound ? $0.upperBound < $1.upperBound : $0.lowerBound < $1.lowerBound
        }
    }

    // 合併前保留上下兩面的發現，修正其中一面時才看得出進展。
    fileprivate var landingAndPassageFindings: [Range<CGFloat>] { findings.values.flatMap { $0 }.map(\.span) }

    private struct Solid {
        let bounds: CGRect
        let hazard: Bool
        let boost: Bool
    }

    private func risks(at anchors: [EditorObject], among nearby: [EditorObject]) -> [Finding] {
        var result: [Finding] = []
        for upper in [true, false] {
            func oriented(_ tile: EditorObject) -> CGRect {
                let b = tile.bounds
                return upper ? b : CGRect(x: b.minX, y: height - b.maxY, width: b.width, height: b.height)
            }
            let solids = nearby.map { Solid(bounds: oriented($0), hazard: $0.kind == .hazard, boost: $0.kind == .speed) }
                .sorted { $0.bounds.minX < $1.bounds.minX }
            for tile in anchors where playable.contains(tile.bounds.minX) {
                let b = oriented(tile)
                if tile.kind == .hazard {
                    if let passage = closesPassage(b, among: solids) {
                        let surface = RunSurface.passage(
                            roof: upper ? passage.lowerBound : height - passage.upperBound,
                            floor: upper ? passage.upperBound : height - passage.lowerBound)
                        result.append(Finding(surface: surface, span: b.minX..<min(playable.upperBound, b.maxX)))
                    }
                } else if let end = tightLandingEnd(b, upper: upper, among: solids) {
                    let surface = RunSurface.landing(upper: upper, face: upper ? b.maxY : height - b.maxY)
                    result.append(Finding(surface: surface, span: b.minX..<min(playable.upperBound, end)))
                }
            }
        }
        return result
    }

    private func headroom(_ face: CGFloat, from left: CGFloat, to right: CGFloat, among solids: [Solid]) -> Bool {
        !solids.contains {
            let b = $0.bounds
            return b.maxX > left + Self.epsilon && b.minX < right - Self.epsilon &&
                b.maxY > face + Self.epsilon && b.minY < face + Self.diameter - Self.epsilon
        }
    }

    fileprivate static func flightTime(distance: CGFloat, impulse: CGFloat = 0) -> CGFloat {
        guard distance > 0 else { return 0 }
        let tick = CGFloat(RunSimulation.tick)
        let gravity = RunSimulation.gravityAcceleration
        // RunSimulation 先更新速度，再移動；接觸發生於最後一個 tick 內。
        let linear = impulse + gravity * tick / 2
        let root = 2 * distance / (linear + sqrt(linear * linear + 2 * gravity * distance))
        let whole = floor(root / tick)
        let traveled = whole * tick * (linear + gravity * whole * tick / 2)
        return whole * tick + (distance - traveled) / (impulse + gravity * (whole + 1) * tick)
    }

    private func clearFlight(from launch: CGFloat, bodyBottom start: CGFloat, speed: CGFloat,
                             impulse: CGFloat, time: CGFloat, among solids: [Solid]) -> Bool {
        func bottom(at t: CGFloat) -> CGFloat {
            let tick = CGFloat(RunSimulation.tick)
            let whole = floor(t / tick)
            let gravity = RunSimulation.gravityAcceleration
            let traveled = whole * tick * (impulse + gravity * tick * (whole + 1) / 2)
            return start - traveled - (t - whole * tick) * (impulse + gravity * tick * (whole + 1))
        }
        return !solids.contains { obstacle in
            let wall = obstacle.bounds
            let entry = max(0, (wall.minX - Self.radius - launch) / speed)
            let exit = min(time, (wall.maxX + Self.radius - launch) / speed)
            guard entry < exit - Self.epsilon else { return false }
            return wall.minY < bottom(at: entry) - Self.epsilon &&
                wall.maxY > bottom(at: exit) - Self.diameter + Self.epsilon
        }
    }

    // 上下跑道已鏡射成同一方向。局部重播沿用遊戲的接縫、加速衰減和碰撞順序。
    private func lastFlipLanding(from source: CGRect, onto shelf: Range<CGFloat>, face: CGFloat,
                                 upper: Bool, among solids: [Solid]) -> CGFloat? {
        // 同高連續跑面若剛離開加速塊，從加速塊開始跑，讓遊戲自行處理離塊衰減。
        var launchX = source.midX
        var edge = source.minX
        var approach: [Solid] = []
        let localEdge = solids.first?.bounds.minX ?? edge
        while edge > 0 {
            let x = edge - Self.seam - Self.epsilon
            guard let previous = buckets[Self.column(x)]?.first(where: { tile in
                let b = tile.bounds
                let face = upper ? b.minY : height - b.maxY
                return tile.kind != .hazard && abs(face - source.minY) < Self.epsilon &&
                    b.minX < edge && b.maxX >= x
            }) else { break }
            let b = previous.bounds
            edge = b.minX
            if previous.kind == .speed { launchX = b.midX }
            if edge < localEdge {
                let rect = CGRect(x: edge, y: source.minY, width: b.width, height: b.height)
                approach.append(Solid(bounds: rect, hazard: false, boost: previous.kind == .speed))
            }
        }
        let nearby = (approach.reversed() + solids).filter {
            $0.bounds.maxX > launchX - Self.width && $0.bounds.minX < shelf.upperBound + Self.diameter
        }
        let tiles = nearby.map { obstacle in
            let b = obstacle.bounds
            return EditorObject(kind: obstacle.hazard ? .hazard : (obstacle.boost ? .speed : .platform),
                                position: CGPoint(x: b.midX, y: b.midY), size: b.height)
        }
        let level = LevelDocument(name: "末幀翻轉", objects: tiles, mapSize: mapSize, canvasHeight: height)
        let start = StartConfiguration(position: CGPoint(x: launchX, y: source.minY - Self.radius),
                                       gravity: 1)
        var latest: CGFloat?
        for setting in Set([parameters.playerSpeed, parameters.computerSpeed]) {
            var rules = parameters
            rules.playerSpeed = setting
            // 沿用正式模式的距離曲線，含起跳或飛行途中跨過的加速門檻。
            guard var run = try? RunSimulation(level: level, start: start,
                                              initialViewportWidth: max(2 * playable.lowerBound, Self.width),
                                              parameters: rules)
            else { continue }
            while run.position.x - Self.radius < source.maxX {
                var next = run
                next.step(RunSimulation.tick)
                if !next.grounded || next.status != .running || next.isBlocked { break }
                run = next
            }
            // 邊緣前已撞牆或落到別處，不能把這一塊的幾何尾端當成起跳點。
            guard run.grounded, abs(run.position.y - start.position.y) < Self.epsilon,
                  run.position.x >= source.maxX + Self.radius - run.speed * RunSimulation.tick - Self.epsilon
            else { continue }
            run.flip()
            while run.status == .running && !run.grounded && !run.isBlocked && run.position.x < shelf.upperBound {
                run.step(RunSimulation.tick)
            }
            let contact = run.position.x
            guard run.status == .running, run.grounded, !run.isBlocked, contact + Self.radius > shelf.lowerBound,
                  abs(run.position.y - Self.radius - face) < Self.epsilon else { continue }
            latest = max(latest ?? contact, contact)
        }
        return latest
    }

    private func tightLandingEnd(_ shelf: CGRect, upper: Bool, among solids: [Solid]) -> CGFloat? {
        let face = shelf.maxY
        let left = shelf.minX
        let radius = Self.radius
        // 從左側凸出的跑面退階，或由其下方翻上短架；同高微縫只是一般接縫。
        guard height - face >= Self.diameter,
              !solids.contains(where: {
                  let b = $0.bounds
                  return !$0.hazard && abs(b.maxY - face) <= Self.epsilon && b.minX < left &&
                      b.maxX >= left - Self.seam - Self.epsilon
              })
        else { return nil }

        let dropLips = solids.filter {
            let b = $0.bounds
            return !$0.hazard && b.minX < left && b.maxX >= left - Self.seam - Self.epsilon &&
                b.maxX <= left + Self.buffer && b.maxY > face + Self.epsilon &&
                (b.minY < face + Self.diameter || b.maxY <= height / 2)
        }.map(\.bounds)
        let lipCandidates = dropLips.filter { $0.minY < face + Self.diameter }
        func earlierLip(_ a: CGRect, _ b: CGRect) -> Bool {
            if a.maxX == b.maxX { return a.maxY > b.maxY }
            return a.maxX < b.maxX
        }
        let lip = lipCandidates.max(by: earlierLip)
        var end = shelf.maxX
        for solid in solids where !solid.hazard && abs(solid.bounds.maxY - face) <= Self.epsilon {
            let b = solid.bounds
            guard b.maxX > end else { continue }
            if b.minX > end + Self.seam + Self.epsilon { break }
            end = b.maxX
        }

        let progress = max(0, left - playable.lowerBound)
        let bound = parameters.runnerSpeedBound(through: progress + CGFloat(reach) * Self.width)
        let initialSpeeds = Set([parameters.playerSpeed, parameters.computerSpeed])
        let lastBoostEdge = solids.lazy.filter { $0.boost && $0.bounds.minX < left }.map(\.bounds.maxX).max()
        let speeds = initialSpeeds.flatMap { setting -> [CGFloat] in
            let initial = CGFloat(GameParameters.clamp(setting, to: GameParameters.speedRange))
            let base = parameters.distanceSpeed.baseSpeed(initial: initial, at: progress)
            guard let lastBoostEdge else { return [base] }
            // 離開加速面後速度按遊戲半衰期衰減；最高估速只用來換算最短經過時間。
            let seconds = max(0, left - radius - lastBoostEdge) / bound
            let bonus = RunSimulation.boostCapacity(initial: initial) *
                exp(-log(2) * seconds / RunSimulation.speedHalfLife)
            return [base, base + bonus / 2, base + bonus]
        }
        let lipFace = lip?.maxY ?? face
        let lipEdge = lip?.maxX ?? left
        // 分開驗證不同速度的入口；最高速跨過短架時，低速仍可能落地。
        var flipContact: CGFloat?
        for solid in solids where !solid.hazard && solid.bounds.minY > lipFace + Self.diameter {
            let b = solid.bounds
            let rise = b.minY - face - Self.diameter
            let time = Self.flightTime(distance: rise, impulse: 180)
            let clearLip = Self.flightTime(distance: b.minY - lipFace - Self.diameter, impulse: 180)
            for speed in speeds {
                let launch = lipEdge + radius - speed * clearLip
                let hit = launch + time * speed
                guard b.minX <= launch, launch < b.maxX, hit - radius < end, hit + radius > left,
                      clearFlight(from: launch, bodyBottom: b.minY, speed: speed, impulse: 180, time: time,
                                  among: solids) else { continue }
                let tickEnd = launch + ceil(time / RunSimulation.tick) * speed * RunSimulation.tick
                flipContact = max(flipContact ?? tickEnd, tickEnd)
            }
        }
        // 從前一段支撐的最後一幀翻轉，不能用提早起跳的結果代替。
        let openShelf = headroom(face, from: left - radius, to: end, among: solids)
        for solid in solids where !solid.hazard && solid.bounds.minY > face + Self.diameter {
            let b = solid.bounds
            // 即使以速度上界飛行也有完整淨空時，省略重播。
            let flight = Self.flightTime(distance: b.minY - face - Self.diameter, impulse: 180)
            let farthest = b.maxX + radius + bound * (flight + RunSimulation.tick)
            if openShelf && farthest + Self.buffer + radius <= end { continue }
            guard b.maxX <= left + Self.seam + Self.epsilon,
                  farthest > left - radius,
                  !solids.contains(where: {
                      let next = $0.bounds
                      return !$0.hazard && abs(next.minY - b.minY) <= Self.epsilon &&
                          next.maxX > b.maxX && next.minX < b.maxX + Self.diameter
                  }),
                  headroom(b.minY - Self.diameter, from: b.maxX - radius, to: b.maxX + Self.diameter, among: solids)
            else { continue }
            if let contact = lastFlipLanding(from: b, onto: left..<end, face: face, upper: upper, among: solids) {
                flipContact = max(flipContact ?? contact, contact)
            }
        }
        // 背填與邊界夾出的窄縫站不進去，即使從邊緣往右看似可落地，也不是退階入口。
        let dropContact = dropLips.compactMap { b -> CGFloat? in
            guard (b.maxX <= left + Self.seam || flipContact == nil),
                  height - b.maxY >= Self.diameter,
                  headroom(b.maxY, from: max(b.minX, b.maxX - radius), to: b.maxX, among: solids) else { return nil }
            let time = Self.flightTime(distance: b.maxY - face)
            let launch = b.maxX + radius
            return speeds.compactMap { speed -> CGFloat? in
                guard b.maxX + time * speed < end,
                      clearFlight(from: launch, bodyBottom: b.maxY + Self.diameter,
                                  speed: speed, impulse: 0, time: time, among: solids) else { return nil }
                return launch + ceil(time / RunSimulation.tick) * speed * RunSimulation.tick
            }.max()
        }.max()
        guard dropContact != nil || flipContact != nil else { return nil }
        let contact = max(left, dropContact ?? left, flipContact ?? left)
        let required = contact + Self.buffer
        if end + Self.epsilon >= required &&
            headroom(face, from: contact - radius, to: required + radius, among: solids) { return nil }
        // 確實落得到卻沒有一格淨長，即使末端沒有坑牆也須計數。
        if lip == nil { return end }
        let tail = min(end, required)
        let hazardousExit = solids.first {
            let b = $0.bounds
            return $0.hazard && b.maxX > left + radius && b.minX <= tail + Self.buffer &&
                b.maxY > face && b.minY < face + Self.diameter - Self.epsilon
        }
        if let hazardousExit { return max(min(end, required), hazardousExit.bounds.maxX) }
        return dropContact != nil || (flipContact != nil && lipEdge > left + Self.seam &&
            end - left <= Self.width + Self.seam) ? end : nil
    }

    private func closesPassage(_ hazard: CGRect, among solids: [Solid]) -> ClosedRange<CGFloat>? {
        let radius = Self.radius
        guard hazard.minY > 0, hazard.maxY < height else { return nil }
        let tracks = solids.filter { !$0.hazard }.map(\.bounds)
        let column = solids.filter {
            $0.hazard && $0.bounds.minX <= hazard.midX && hazard.midX < $0.bounds.maxX
        }.map(\.bounds).sorted { $0.minY < $1.minY }
        var depth = hazard.minY...hazard.maxY
        for b in column.reversed() where b.minY <= depth.lowerBound && b.maxY >= depth.lowerBound - Self.epsilon {
            depth = b.minY...depth.upperBound
        }
        for b in column where b.minY <= depth.upperBound + Self.epsilon && b.maxY >= depth.upperBound {
            depth = depth.lowerBound...b.maxY
        }
        guard depth.lowerBound > 0, depth.upperBound < height else { return nil }
        // 找掉入危險物前本來可走的雙層間隙；孤立的尾擋及沒有支撐的邊界空間不是通道。
        guard let roof = tracks.filter({
            $0.minX <= hazard.midX && $0.maxX >= hazard.midX &&
                $0.maxY <= depth.lowerBound + Self.epsilon && depth.lowerBound - $0.maxY < Self.diameter
        }).max(by: { $0.maxY < $1.maxY }),
        let floor = tracks.filter({
            $0.minX <= hazard.midX && $0.maxX >= hazard.midX && $0.minY >= depth.upperBound - Self.epsilon
        }).min(by: { $0.minY < $1.minY }),
        floor.minY - roof.maxY >= Self.diameter,
        floor.minY - depth.upperBound < Self.diameter,
        min(roof.maxX, floor.maxX) - max(roof.minX, floor.minX) >= Self.diameter else { return nil }

        let left = hazard.minX - radius
        let right = hazard.maxX + radius
        func supported(face: CGFloat, above: Bool) -> Bool {
            var edge = left
            for tile in tracks where abs((above ? tile.minY : tile.maxY) - face) <= Self.epsilon {
                guard tile.maxX > edge else { continue }
                if tile.minX > edge + Self.seam + Self.epsilon { break }
                edge = tile.maxX
                if edge >= right { return true }
            }
            return false
        }
        let above = roof.minY >= Self.diameter && supported(face: roof.minY, above: true) &&
            !solids.contains {
                let b = $0.bounds
                return b.maxX > left + Self.epsilon && b.minX < right - Self.epsilon &&
                    b.minY < roof.minY - Self.epsilon && b.maxY > roof.minY - Self.diameter + Self.epsilon
            }
        let below = height - floor.maxY >= Self.diameter && supported(face: floor.maxY, above: false) &&
            headroom(floor.maxY, from: left, to: right, among: solids)
        return above != below ? roof.maxY...floor.minY : nil
    }
}

extension MapDifficulty {
    var spacing: Int {
        switch self {
        case .easy: 5
        case .normal: 4
        case .hard: 3
        }
    }

    var maximumTrackComponent: Int { 2 * spacing }

    func acceptsTrackComponents(in objects: [EditorObject]) -> Bool {
        TrackConnectivity.components(in: objects).allSatisfy { (2...maximumTrackComponent).contains($0.count) }
    }
}

struct MapRecipe: Sendable {
    typealias Difficulty = MapDifficulty

    private static let finishRunway: CGFloat = 120
    private static let tileSize: CGFloat = 20
    private static let trackWidth: CGFloat = 60
    private static let edgeTolerance: CGFloat = 0.000001
    private static let sealedGapMargin: CGFloat = 0.01
    // 保留舊圖的相鄰判讀；新生成的分組斷口直接留空一整欄。
    private static let legacySeam: CGFloat = 1.875
    private static let channelClearance: CGFloat = 40
    private static let maximumTerrainStep: CGFloat = 60

    static func shouldFillMiddle(clearance: CGFloat, roll: UInt64) -> Bool {
        clearance > 300 && roll.multipliedFullWidth(by: 5).high < 4
    }

    private static func minimumTerrainStep(height: CGFloat) -> CGFloat {
        min(40, 30 + max(0, height - 300) / 10)
    }

    private struct Gap {
        let upper: Bool
        let left: CGFloat
        var isSeam = false
        var landing: OuterLanding? = nil
        var isTrackBreak = false
    }

    enum Terrain: Hashable {
        case stairs(upper: Bool), channel(upper: Bool), narrowing, shift
    }

    struct TerrainSection: Hashable {
        let terrain: Terrain
        let span: Range<CGFloat>
        var stairDepth: CGFloat = 0
        var towardBoundary: Bool? = nil
    }

    struct OuterLanding {
        let span: CGRect
        let upper: Bool

        private static let diameter = 2 * RunSimulation.radius
        // 從最後一個有支撐的 tick 翻轉，第一步須能離開浮台尾端上方的實心物。
        private static let headroom: CGFloat = 2

        fileprivate static func flipTime(rise: CGFloat) -> CGFloat {
            let impulse: CGFloat = 180 // RunSimulation.flip()
            let acceleration = RunSimulation.gravityAcceleration
            return 2 * rise / (impulse + sqrt(impulse * impulse + 2 * acceleration * rise))
        }

        private func exitSpeed(over time: CGFloat, parameters: GameParameters) -> CGFloat {
            let limit = parameters.runnerSpeedBound(through: .greatestFiniteMagnitude)
            // 含角色右緣及飛行位移；仍存活時攝影機不會超過這個位置。
            let progressBound = span.maxX + Self.diameter + time * limit
            return parameters.runnerSpeedBound(through: progressBound)
        }

        private func exitSweep(rise: CGFloat, parameters: GameParameters) -> CGFloat {
            let time = Self.flipTime(rise: rise) + RunSimulation.tick
            return Self.diameter + time * exitSpeed(over: time, parameters: parameters)
        }

        func exitSweep(height: CGFloat, parameters: GameParameters) -> CGFloat {
            exitSweep(rise: height, parameters: parameters)
        }

        func exitClearance(outerFace: CGFloat, railFace: CGFloat, parameters: GameParameters) -> CGFloat {
            exitSweep(rise: max(0, outerFace - Self.diameter - railFace), parameters: parameters)
        }

        static func exitRailDepth(outerFace: CGFloat) -> CGFloat {
            outerFace - diameter - headroom - 40
        }

        func hasExit(in objects: [EditorObject], height: CGFloat, parameters: GameParameters = .init()) -> Bool {
            func near(_ b: CGRect) -> CGFloat { upper ? b.minY : height - b.maxY }
            func far(_ b: CGRect) -> CGFloat { upper ? b.maxY : height - b.minY }
            let face = near(span)
            let band = face - Self.diameter
            let tracks = objects.filter(MapRecipe.isTrack)
            let bearing = objects.filter {
                $0.kind.isSolid && abs(near($0.bounds) - face) <= MapRecipe.edgeTolerance &&
                    far($0.bounds) <= far(span) + MapRecipe.edgeTolerance
            }.map(\.bounds).sorted { $0.minX < $1.minX }
            guard bearing.contains(where: { $0.minX <= span.minX + MapRecipe.edgeTolerance &&
                $0.maxX > span.minX }) else { return false }
            var edge = span.minX
            for tile in bearing where tile.maxX > edge {
                if !MapRecipe.adjacent(edge, max(edge, tile.minX)) { break }
                edge = tile.maxX
            }
            guard edge >= span.maxX - MapRecipe.edgeTolerance else { return false }

            guard let exit = tracks.first(where: {
                $0.bounds.minX <= span.maxX + MapRecipe.legacySeam + MapRecipe.edgeTolerance &&
                    $0.bounds.maxX > span.maxX && far($0.bounds) <= band - Self.headroom + MapRecipe.edgeTolerance
            })?.bounds else { return false }
            let rise = band - far(exit)
            // 固定步進的加速度只會使接觸早於這個連續時間上界；再加一 tick 的水平位移。
            let time = Self.flipTime(rise: max(0, rise))
            let speed = exitSpeed(over: time + RunSimulation.tick, parameters: parameters)
            let maximumStep = speed * RunSimulation.tick
            let latestContactX = span.maxX + RunSimulation.radius + time * speed + maximumStep
            var exitEdge = exit.maxX
            for tile in tracks.map(\.bounds).sorted(by: { $0.minX < $1.minX }) where tile.maxX > exitEdge {
                if tile.minX > exitEdge + MapRecipe.legacySeam + MapRecipe.edgeTolerance { break }
                if abs(far(tile) - far(exit)) <= MapRecipe.edgeTolerance { exitEdge = tile.maxX }
            }
            guard latestContactX < exitEdge else { return false }

            func clear(left: CGFloat, right: CGFloat, outside: CGFloat) -> Bool {
                !objects.contains {
                    let b = $0.bounds
                    return b.maxX > left + MapRecipe.edgeTolerance && b.minX < right - MapRecipe.edgeTolerance &&
                        far(b) > outside + MapRecipe.edgeTolerance && near(b) < face - MapRecipe.edgeTolerance
                }
            }
            // 不輸入即可滑到尾端；翻轉起飛的第一步可與尾端相切，再在外軌下附著。
            return clear(left: span.minX, right: span.maxX, outside: band) &&
                clear(left: span.maxX - maximumStep, right: span.maxX, outside: band - Self.headroom) &&
                clear(left: span.maxX, right: latestContactX + RunSimulation.radius, outside: far(exit))
        }
    }

    static func validatesOuterLandings(_ landings: [OuterLanding], in map: LevelDocument,
                                        parameters: GameParameters = .init(),
                                        stopped: () -> Bool = { false }) -> Bool {
        var buckets: [Int: [EditorObject]] = [:]
        for object in map.objects where object.kind.isSolid {
            if stopped() { return false }
            let bounds = object.bounds
            for bucket in Int(floor(bounds.minX / 120))...Int(floor(bounds.maxX / 120)) {
                buckets[bucket, default: []].append(object)
            }
        }
        for landing in landings {
            if stopped() { return false }
            var seen = Set<UUID>()
            let first = Int(floor(landing.span.minX / 120))
            let end = landing.span.maxX + max(240, landing.exitSweep(height: map.canvasHeight, parameters: parameters))
            let last = Int(floor(end / 120))
            let nearby = (first...last).flatMap { buckets[$0, default: []] }
                .filter { seen.insert($0.id).inserted }
            guard landing.hasExit(in: nearby, height: map.canvasHeight, parameters: parameters) else { return false }
        }
        return !stopped()
    }

    private struct HazardMask {
        static let cell: CGFloat = 40
        let rows: [String]

        init(_ rows: [String]) { self.rows = rows }

        init(heights: [Int]) {
            rows = (0..<(heights.max() ?? 0)).map { row in
                heights.map { $0 > row ? "#" : "." }.joined()
            }
        }

        var width: CGFloat { CGFloat(rows.first?.count ?? 0) * Self.cell }
        var height: CGFloat { CGFloat(rows.count) * Self.cell }

        func tiles(left: CGFloat, depth: CGFloat, height: CGFloat, upper: Bool = true) -> [EditorObject] {
            let grid = rows.map { Array($0) }
            let centers = [MapRecipe.tileSize / 2, Self.cell - MapRecipe.tileSize / 2]
            return (0..<(grid.first?.count ?? 0)).flatMap { column in
                grid.indices.flatMap { row -> [EditorObject] in
                    guard grid[row][column] == "#" else { return [] }
                    return centers.flatMap { dx in
                        centers.map { dy in
                            let x = left + CGFloat(column) * Self.cell + dx
                            let y = depth + CGFloat(row) * Self.cell + dy
                            return EditorObject(kind: .hazard, position: CGPoint(x: x, y: upper ? y : height - y),
                                                size: MapRecipe.tileSize)
                        }
                    }
                }
            }
        }
    }

    private struct HazardSite {
        let span: CGRect
        let kind: EditorObjectKind
        let supports: Range<Int>
        let hazards: Range<Int>
        let upper: Bool
    }

    private struct VerifiedRun {
        let rules: GameParameters
        let start: StartConfiguration
        let witnesses: [PlayabilityAnalyzer.Witness]
        var checkpointHints: [PlayabilityAnalyzer.Witness] = []
    }

    private static func isTrack(_ object: EditorObject) -> Bool {
        object.kind == .platform || object.kind == .speed
    }

    private static func adjacent(_ left: CGFloat, _ right: CGFloat) -> Bool {
        (left - edgeTolerance...left + legacySeam + edgeTolerance).contains(right)
    }

    private static func laidTrack(_ tile: EditorObject, upper: Bool, twoFaces: Bool,
                                  keepOuterFaceOnly: Bool) -> [EditorObject] {
        // 外軌只鋪朝內的一排；浮台及中央起跑台保留完整的上下表面。
        let half = tileSize / 2
        let innerOffset = upper ? half : -half
        let offsets = keepOuterFaceOnly ? [-innerOffset] : (twoFaces ? [-half, half] : [innerOffset])
        return [-trackWidth / 2, trackWidth / 2].flatMap { dx in
            offsets.map { dy in
                EditorObject(kind: tile.kind, position: CGPoint(x: tile.position.x + dx, y: tile.position.y + dy),
                             size: tileSize)
            }
        }
    }

    private func groupedTracks(_ source: [EditorObject], upperIndices: Set<Int>, twoFaces: Set<Int>,
                                 outerFaceOnly: Set<Int>, outer: Range<Int>,
                                 start: CGFloat, runwayEnd: CGFloat, finishStart: CGFloat,
                                 landings: [OuterLanding], height: CGFloat, parameters: GameParameters,
                                 checkBudget: () throws -> Void
    ) throws -> (tiles: [EditorObject], ranges: [Range<Int>], breaks: [Gap]) {
        var objects: [EditorObject] = []
        var upperPieces = Set<Int>()
        let ranges = source.indices.map { index in
            let first = objects.count
            let tile = source[index]
            let upper = upperIndices.contains(index)
            objects += Self.isTrack(tile) ? Self.laidTrack(tile, upper: upper, twoFaces: twoFaces.contains(index),
                                                         keepOuterFaceOnly: outerFaceOnly.contains(index))
                : [tile]
            if upper { upperPieces.formUnion(first..<objects.count) }
            return first..<objects.count
        }
        let railPieces = ranges[outer.lowerBound].lowerBound..<ranges[outer.upperBound - 1].upperBound
        let columnWidth = Self.trackWidth
        func column(_ x: CGFloat) -> Int { Int(floor(x / columnWidth)) }
        let grids = [true, false].map { upper in
            railPieces.filter { upperPieces.contains($0) == upper }.map { objects[$0].bounds.minX }
        }
        let offsets = grids.map { ($0.min() ?? 0).truncatingRemainder(dividingBy: columnWidth) }
        let railColumns = zip(grids, offsets).map { starts, offset in
            Set(starts.map { Int((($0 - offset) / columnWidth).rounded()) })
        }
        var protected: [Bool: [Int: [Range<CGFloat>]]] = [:]
        for landing in landings {
            let span = landing.span
            let outerFace = landing.upper ? span.minY : height - span.maxY
            let exit = landing.exitClearance(outerFace: outerFace, railFace: 40, parameters: parameters)
            // 只保護翻回外軌的落地區，浮台本身已提供起飛前的支撐。
            let region = span.maxX..<(span.maxX + exit)
            for bucket in column(region.lowerBound)...column(region.upperBound) {
                protected[landing.upper, default: [:]][bucket, default: []].append(region)
            }
        }
        // 保留通道與兩端各一格，避免將可通行的區段切成死角。
        var landingColumns = [Bool: Set<Int>]()
        for landing in landings where landing.span.width >= 240 {
            let span = landing.span
            for x in stride(from: span.minX - columnWidth, through: span.maxX, by: columnWidth) {
                landingColumns[landing.upper, default: []].insert(column(x))
            }
        }
        var removed = Set<Int>()
        var breaks: [Gap] = []
        var cutColumns: [Bool: Set<Int>] = [:]
        for group in TrackConnectivity.components(in: objects) {
            try checkBudget()
            guard group.count > difficulty.maximumTrackComponent else { continue }
            guard railPieces.contains(group[0]) else {
                throw LevelError.invalid("浮台的平台群組超過難度上限。")
            }
            let columns = Dictionary(grouping: group, by: { objects[$0].bounds.minX })
            let starts = columns.keys.sorted()
            let upper = upperPieces.contains(group[0])
            let rows = starts.map { columns[$0, default: []] }
            var cuts = Array<Int?>(repeating: nil, count: rows.count)
            for i in rows.indices {
                let x = starts[i]
                let span = x..<(x + columnWidth)
                let bucket = column(x)
                guard span.upperBound <= finishStart,
                      !span.overlaps((start - RunSimulation.radius)..<runwayEnd),
                      !(protected[upper]?[bucket]?.contains(where: { $0.overlaps(span) }) ?? false),
                      !(protected[upper]?[bucket + 1]?.contains(where: { $0.overlaps(span) }) ?? false)
                else { continue }

                let side = upper ? 1 : 0
                let opposite = railColumns[side]
                let oppositeColumn = column(x - offsets[side] + Self.edgeTolerance)
                let room = [-1, 0, 1, 2].allSatisfy { opposite.contains(oppositeColumn + $0) }
                let oppositeCuts = cutColumns[!upper, default: []]
                let conflicts = ((bucket - 3)...(bucket + 3)).contains { oppositeCuts.contains($0) }
                // 先少挖欄，再優先保留對側的接應空間、完整的加速段與階梯肩部。
                let boost = rows[i].contains { objects[$0].kind == .speed }
                let edgeCost = i == 0 || i == rows.count - 1 ? 65 : (i == 1 || i == rows.count - 2 ? 8 : 0)
                let channelCost = landingColumns[upper]?.contains(bucket) == true ? 600 : 0
                let landingCost = i < 3 && starts[0] > runwayEnd ? (3 - i) * 75 : 0
                cuts[i] = channelCost + landingCost + 100 * rows.count + (room ? 0 : 20) + (conflicts ? 40 : 0) +
                    (boost ? 4 : 0) + edgeCost
            }
            // 分組保留 2...上限塊；切掉的欄不算支撐，也不把位移傳到後續地形。
            var costs = Array(repeating: Int.max, count: rows.count + 1)
            var ends = Array(repeating: rows.count, count: rows.count + 1)
            costs[rows.count] = 0
            for i in rows.indices.reversed() {
                var count = 0
                for j in (i + 1)...rows.count {
                    count += rows[j - 1].count
                    if count > difficulty.maximumTrackComponent { break }
                    guard count >= 2 else { continue }
                    if j == rows.count {
                        costs[i] = 0
                        ends[i] = j
                        break
                    }
                    guard let cut = cuts[j], costs[j + 1] < Int.max else { continue }
                    let cost = costs[j + 1] + cut
                    if cost <= costs[i] { costs[i] = cost; ends[i] = j }
                }
            }
            var first = 0
            if let cut = cuts[0], costs[1] < Int.max, cut + costs[1] < costs[0] {
                removed.formUnion(rows[0])
                cutColumns[upper, default: []].insert(column(starts[0]))
                first = 1
            }
            guard costs[first] < Int.max else { throw LevelError.invalid("無法在保護帶外安排合法的平台群組。") }
            if first == 1 && starts[0] >= runwayEnd {
                breaks.append(Gap(upper: upper, left: starts[0], isSeam: true, isTrackBreak: true))
            }
            var next = ends[first]
            while next < rows.count {
                removed.formUnion(rows[next])
                cutColumns[upper, default: []].insert(column(starts[next]))
                if starts[next] >= runwayEnd {
                    breaks.append(Gap(upper: upper, left: starts[next], isSeam: true, isTrackBreak: true))
                }
                next = ends[next + 1]
            }
        }
        var tiles: [EditorObject] = []
        let retained = ranges.map { range in
            let first = tiles.count
            tiles.append(contentsOf: range.lazy.filter { !removed.contains($0) }.map { objects[$0] })
            return first..<tiles.count
        }
        let solids = tiles.filter(\.kind.isSolid).map(\.bounds).sorted { $0.minX < $1.minX }
        for (i, a) in solids.enumerated() {
            guard a.minX >= 0, a.minY >= -Self.edgeTolerance, a.maxY <= height + Self.edgeTolerance else {
                throw LevelError.invalid("平台群組超出畫布邊界。")
            }
            for b in solids.dropFirst(i + 1) {
                if b.minX >= a.maxX - Self.edgeTolerance { break }
                guard min(a.maxY, b.maxY) - max(a.minY, b.minY) <= Self.edgeTolerance else {
                    throw LevelError.invalid("平台群組碰到其他實體。")
                }
            }
        }
        return (tiles, retained, breaks)
    }

    private static func outerRail(in tracks: [EditorObject], height: CGFloat, upper: Bool) -> [EditorObject] {
        func depth(_ tile: EditorObject) -> CGFloat {
            upper ? tile.bounds.minY : height - tile.bounds.maxY
        }
        let candidates = tracks.filter {
            let b = $0.bounds
            let face = depth($0) + b.height
            return depth($0) >= -edgeTolerance && face <= 220 + edgeTolerance &&
                face - 20 < height / 2
        }
        // 找每欄最外側的實心支撐；舊圖的多層軌道取該組朝內的跑面。
        let columns = Dictionary(grouping: candidates, by: { $0.bounds.minX })
        let outer = columns.keys.sorted().compactMap { x -> EditorObject? in
            let ordered = columns[x, default: []].sorted { depth($0) < depth($1) }
            guard var surface = ordered.first else { return nil }
            for tile in ordered.dropFirst() {
                let gap = depth(tile) - depth(surface) - surface.size
                // 角色無法穿過封閉的窄縫；同欄仍取朝內且真正可踩的面。
                guard abs(gap) <= edgeTolerance || (gap > 0 && tile.bounds.maxX == surface.bounds.maxX &&
                     gap + 2 * sealedGapMargin < 2 * RunSimulation.radius) else { break }
                surface = tile
            }
            return surface
        }
        var islands = Set<Int>()
        for i in outer.indices.dropLast() {
            let tile = outer[i], exit = outer[i + 1]
            let face = depth(tile) + tile.size
            guard adjacent(tile.bounds.maxX, max(tile.bounds.maxX, exit.bounds.minX)),
                  face - depth(exit) - exit.size > maximumTerrainStep + edgeTolerance else { continue }
            // 同一浮台的兩個實體欄都不屬於外軌。
            for j in (0...i).reversed() {
                guard tile.bounds.maxX - outer[j].bounds.minX <= 120 + edgeTolerance,
                      abs(depth(outer[j]) + outer[j].size - face) <= edgeTolerance,
                      j == i || adjacent(outer[j].bounds.maxX, outer[j + 1].bounds.minX) else { break }
                islands.insert(j)
            }
        }
        return outer.indices.filter { !islands.contains($0) }.map { outer[$0] }
    }

    static func longestConnectedRun(in objects: [EditorObject], playable: Range<CGFloat>) -> Int {
        let tracks = objects.filter {
            isTrack($0) && $0.bounds.minX < playable.upperBound && $0.bounds.maxX > playable.lowerBound
        }.map(\.bounds)
        var longest = 0
        for downward in [true, false] {
            let levels = Dictionary(grouping: tracks, by: { downward ? $0.minY : $0.maxY })
            for level in levels.values {
                var end = -CGFloat.infinity
                var count = 0
                for bounds in level.sorted(by: { $0.minX < $1.minX }) {
                    count = bounds.minX <= end + edgeTolerance ? count + 1 : 1
                    end = max(end, bounds.maxX)
                    longest = max(longest, count)
                }
            }
        }
        return longest
    }

    static func terrainSections(in objects: [EditorObject], height: CGFloat,
                                 playable: Range<CGFloat>, parameters: GameParameters = .init()) -> [TerrainSection] {
        let platforms = objects.filter(isTrack)
        let tracks = platforms.map(\.bounds)
        let solids = objects.filter { $0.kind.isSolid }
        var solidsByColumn: [Int: [CGRect]] = [:]
        for object in solids {
            let bounds = object.bounds
            let first = Int(floor(bounds.minX / 120)), last = Int(floor(bounds.maxX / 120))
            for column in first...last { solidsByColumn[column, default: []].append(bounds) }
        }
        func depth(_ bounds: CGRect, upper: Bool) -> CGFloat { (upper ? bounds.maxY : height - bounds.minY) - 40 }
        func touches(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= edgeTolerance }
        let step = minimumTerrainStep(height: height)
        let rails = [true, false].map { outerRail(in: platforms, height: height, upper: $0).map(\.bounds) }
        let breaks = rails.map { rail in
            zip(rail, rail.dropFirst()).compactMap { a, b in
                adjacent(a.maxX, b.minX) && b.minX > a.maxX + edgeTolerance ? a.maxX..<b.minX : nil
            }
        }
        let dualBreaks = (breaks[0] + breaks[1]).sorted { $0.lowerBound < $1.lowerBound }
        func isStep(_ delta: CGFloat) -> Bool {
            (step - edgeTolerance...maximumTerrainStep + edgeTolerance).contains(abs(delta))
        }
        var sections: [TerrainSection] = []
        func record(_ terrain: Terrain, _ left: CGFloat, _ right: CGFloat,
                    stairDepth: CGFloat = 0, towardBoundary: Bool? = nil) {
            var start = max(left, playable.lowerBound)
            let end = min(right, playable.upperBound)
            let gaps: [Range<CGFloat>]
            switch terrain {
            case .stairs(let upper), .channel(let upper): gaps = breaks[upper ? 0 : 1]
            case .narrowing, .shift: gaps = dualBreaks
            }
            // 幾何辨識可跨短縫，但覆蓋只計實際有支撐的投影。
            var low = 0, high = gaps.count
            while low < high {
                let mid = (low + high) / 2
                if gaps[mid].lowerBound < start - legacySeam - edgeTolerance { low = mid + 1 } else { high = mid }
            }
            for gap in gaps[low...] {
                let stop = gap.lowerBound
                if stop >= end { break }
                if start < stop {
                    sections.append(.init(terrain: terrain, span: start..<stop,
                                          stairDepth: stairDepth, towardBoundary: towardBoundary))
                }
                start = max(start, gap.upperBound)
            }
            if start < end {
                sections.append(TerrainSection(terrain: terrain, span: start..<end,
                                               stairDepth: stairDepth, towardBoundary: towardBoundary))
            }
        }
        func clear(_ left: CGFloat, _ right: CGFloat, _ top: CGFloat, _ bottom: CGFloat) -> Bool {
            guard right > left else { return false }
            for column in Int(floor(left / 120))...Int(floor(right / 120)) {
                if solidsByColumn[column, default: []].contains(where: {
                    $0.maxX > left + edgeTolerance && $0.minX < right - edgeTolerance &&
                        $0.maxY > top + edgeTolerance && $0.minY < bottom - edgeTolerance
                }) { return false }
            }
            return true
        }
        // 共面短縫可連續跑；下方的 record 仍扣除每一條真實接縫。
        func shelves(_ rail: [CGRect], face: (CGRect) -> CGFloat) -> [CGRect] {
            var result: [CGRect] = []
            for tile in rail {
                if let previous = result.last, adjacent(previous.maxX, tile.minX),
                   touches(face(previous), face(tile)) {
                    result[result.count - 1] = previous.union(tile)
                } else {
                    result.append(tile)
                }
            }
            return result
        }
        let shelvesBySide = [shelves(rails[0], face: \.maxY), shelves(rails[1], face: \.minY)]
        for (side, rail) in shelvesBySide.enumerated() {
            let upper = side == 0
            func clearRunningFace(_ tile: CGRect, left: CGFloat, right: CGFloat) -> Bool {
                let diameter = 2 * RunSimulation.radius
                return upper ? clear(left, right, tile.maxY, tile.maxY + diameter)
                    : clear(left, right, tile.minY - diameter, tile.minY)
            }
            for index in rail.indices.dropLast(2) {
                let a = rail[index], b = rail[index + 1], c = rail[index + 2]
                let da = depth(a, upper: upper), db = depth(b, upper: upper)
                let dc = depth(c, upper: upper)
                let left = max(a.minX, a.maxX - 120), right = min(c.maxX, c.minX + 120)
                guard adjacent(a.maxX, b.minX), adjacent(b.maxX, c.minX),
                      isStep(db - da), isStep(dc - db), (db - da) * (dc - db) > 0,
                       b.width <= 240 + legacySeam + edgeTolerance,
                      clearRunningFace(a, left: left, right: a.maxX),
                      clearRunningFace(b, left: b.minX, right: b.maxX),
                      clearRunningFace(c, left: c.minX, right: right) else { continue }
                // 只取起步的最後一欄、中間短平台、落地的第一欄。
                record(.stairs(upper: upper), left, right,
                       stairDepth: max(da, dc), towardBoundary: da > dc)
            }

            let innerRows = Dictionary(grouping: tracks.filter {
                let face = upper ? $0.minY : height - $0.maxY
                return face >= channelClearance && face + 20 < height / 2
            }, by: { upper ? $0.minY : $0.maxY })
            for row in innerRows.values {
                for inner in shelves(row.sorted(by: { $0.minX < $1.minX }), face: upper ? \.minY : \.maxY)
                where inner.width >= 240 - legacySeam - edgeTolerance {
                    let approach = 2 * RunSimulation.radius
                    guard let outer = rail.first(where: {
                        $0.minX <= inner.minX - approach && $0.maxX >= inner.maxX + approach
                    }) else { continue }
                    let outerFace = upper ? outer.maxY : outer.minY
                    let innerFace = upper ? inner.minY : inner.maxY
                    let landing = OuterLanding(span: inner, upper: upper)
                    let sweep = landing.exitSweep(height: height, parameters: parameters)
                    guard (upper ? innerFace - outerFace : outerFace - innerFace) >= channelClearance - edgeTolerance,
                           clear(inner.minX - approach, inner.maxX + approach, min(outerFace, innerFace),
                                 max(outerFace, innerFace)),
                           landing.hasExit(in: solids.filter { $0.bounds.maxX >= inner.minX - approach &&
                               $0.bounds.minX <= inner.maxX + max(120, sweep) },
                               height: height, parameters: parameters) else { continue }
                    record(.channel(upper: upper), inner.minX, inner.maxX)
                }
            }
        }

        // 雙軌形狀須在同一接縫連續存在；不以缺口前後端點推算中間的通道。
        let upperRail = shelvesBySide[0], lowerRail = shelvesBySide[1]
        var lowerStart = 1
        for i in upperRail.indices.dropFirst() {
            let a = upperRail[i - 1], b = upperRail[i]
            guard adjacent(a.maxX, b.minX), isStep(b.maxY - a.maxY) else { continue }
            while lowerStart < lowerRail.count && lowerRail[lowerStart].minX <= b.minX - 120 {
                lowerStart += 1
            }
            guard lowerStart < lowerRail.count else { break }
            for j in lowerStart..<lowerRail.count {
                let c = lowerRail[j - 1], d = lowerRail[j]
                if d.minX >= b.minX + 120 { break }
                let upperMove = b.maxY - a.maxY, lowerMove = d.minY - c.minY
                guard adjacent(c.maxX, d.minX), isStep(lowerMove) else { continue }
                let start = max(b.minX, d.minX), first = min(b.minX, d.minX)
                let left = max(a.minX, c.minX, a.maxX - 120, c.maxX - 120)
                let right = min(b.maxX, d.maxX, b.minX + 120, d.minX + 120)
                let beforeSeams = min(first, a.maxX, c.maxX)
                let top = max(a.maxY, b.maxY), bottom = min(c.minY, d.minY)
                guard min(first - left, right - start) >= 2 * RunSimulation.radius,
                       clear(left, beforeSeams, a.maxY, c.minY), clear(start, right, b.maxY, d.minY),
                      bottom - top >= channelClearance - edgeTolerance else { continue }
                if first < start, !clear(first, start, b.minX < d.minX ? b.maxY : a.maxY,
                                        d.minX < b.minX ? d.minY : c.minY) { continue }
                if touches(upperMove, lowerMove) { record(.shift, start, right) }
                if upperMove > 0, lowerMove < 0 {
                    let end = min(b.maxX, d.maxX, b.minX + 240, d.minX + 240)
                    guard b.width >= 240 - legacySeam - edgeTolerance, d.width >= 240 - legacySeam - edgeTolerance,
                          clear(right, end, b.maxY, d.minY) else { continue }
                    record(.narrowing, start, end)
                }
            }
        }
        return sections
    }

    static func terrainCoverage(in objects: [EditorObject], height: CGFloat, playable: Range<CGFloat>) -> CGFloat {
        horizontalCoverage(terrainSections(in: objects, height: height, playable: playable), within: playable)
    }

    private static func horizontalCoverage(_ sections: [TerrainSection], within playable: Range<CGFloat>) -> CGFloat {
        guard !playable.isEmpty else { return 0 }
        // 上下軌重疊的投影只算一次；沒有支撐的區域仍留在分母。
        var end = playable.lowerBound
        var covered: CGFloat = 0
        for interval in sections.map(\.span).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            covered += max(0, interval.upperBound - max(end, interval.lowerBound))
            end = max(end, interval.upperBound)
        }
        return covered / (playable.upperBound - playable.lowerBound)
    }

    var name: String
    var players = 2
    var size = MapSizeOption.small
    var difficulty = Difficulty.normal

    private func requiresDeepStair(height: CGFloat) -> Bool {
        size == .medium && difficulty != .easy && height >= 400
    }

    func generate(viewport: CGSize, parameters: GameParameters) throws -> LevelDocument {
        var rng = SystemRandomNumberGenerator()
        return try generate(viewport: viewport, parameters: parameters, using: &rng)
    }

    static func boostLength<R: RandomNumberGenerator>(using rng: inout R) -> Int {
        Int.random(in: 0..<5, using: &rng) == 0 ? 1 : Int.random(in: 2...4, using: &rng)
    }

    func generate<R: RandomNumberGenerator>(viewport: CGSize, parameters: GameParameters,
                                             using rng: inout R) throws -> LevelDocument {
        try generateVerified(viewport: viewport, parameters: parameters, using: &rng).map
    }

    func generateVerified<R: RandomNumberGenerator>(viewport: CGSize, parameters: GameParameters, using rng: inout R)
        throws -> (map: LevelDocument, entry: PlayabilityAnalyzer.Witness) {
        let budget: TimeInterval = switch size {
        case .xs: 30
        case .small: 40
        case .medium: 50
        case .large: 60
        case .extraLarge: 75
        }
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let startX = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        let lowTolerance = LowTolerancePolicy(size: size, difficulty: difficulty)
        func checkBudget() throws {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw LevelError.invalid("生成逾時，無法確認通關路線及指定人數。")
            }
        }
        // 先試可重播的快速提示。遇到地形或配額淘汰時，後續可直接做完整搜尋，
        // 所有候選仍共用原本的時間上限。
        let retryLowLong = size == .extraLarge && viewport.height < 360
        let acceleratedLong = (size == .large || size == .extraLarge) &&
            parameters.runnerSpeedBound(through: size.canvasSize(height: viewport.height).width) > RunSimulation.maximumSpeed
        let maxAttempts = 24
        // XS 同網格或僅有兩處缺口時，先固定加速配置，再嘗試替代地形。
        var compactBoosts: [Int: Bool] = [:]
        for attempt in 1...maxAttempts {
            try checkBudget()
            do {
                let result = try candidate(viewport: viewport, attempt: attempt, parameters: parameters, compactBoosts: &compactBoosts,
                                           using: &rng, checkBudget: checkBudget)
                let baseScan = LowToleranceScan(map: result.map, startX: startX, parameters: parameters)
                guard lowTolerance.permits(baseScan.sections, startX: startX) else {
                    throw LevelError.invalid("候選地圖的低容錯路徑不符距離或配額。")
                }
                let now = ProcessInfo.processInfo.systemUptime
                // 留時間給後續候選，不讓首張的搜尋用完共用時限。
                let attemptEnd = attempt == maxAttempts ? deadline : now + (deadline - now) / 2
                let requireHints = (retryLowLong || acceleratedLong) && attempt <= 3
                let runs = try verify(result.map, gaps: result.gaps, viewport: viewport,
                                      parameters: parameters, deadline: attemptEnd, requireHints: requireHints)
                let verifiedAt = ProcessInfo.processInfo.systemUptime
                let remaining = deadline - verifiedAt
                let checkpointBudget: TimeInterval = switch size {
                case .xs: 0
                case .small: 5
                case .medium: 8
                case .large: 12
                case .extraLarge: 18
                }
                // 共用原時限；長圖保留較多後綴重播時間，也保留危險物提案與分批驗證的時間。
                let reserve = max(remaining * 0.05, min(checkpointBudget, remaining * 0.4))
                let diversified = diversifiedTerrain(in: result.map, sites: result.sites,
                                                        outerLandings: result.outerLandings, runs: runs,
                                                        parameters: parameters, baseScan: baseScan,
                                                       viewport: viewport, deadline: deadline - reserve,
                                                      using: &rng)
                try checkBudget()
                guard let primary = diversified.runs.first, let entry = primary.witnesses.first else {
                    throw LevelError.invalid("未能確認最終地形的單人通關路線。")
                }
                guard difficulty.acceptsTrackComponents(in: diversified.map.objects),
                      !TrackConnectivity.hasBridgeableSameRowGap(in: diversified.map.objects) else {
                    throw LevelError.invalid("最終地圖的平台群組或斷口不符規格。")
                }
                // 存點不是實心物；兩條回傳路徑分別使用對應的地形驗證結果。
                let finalScan = LowToleranceScan(map: diversified.map, startX: startX, parameters: parameters)
                guard lowTolerance.permits(finalScan.sections, startX: startX) else {
                    throw LevelError.invalid("最終地圖的低容錯路徑不符距離或配額。")
                }
                try checkBudget()
                if size == .xs {
                    // XS 無存點可提供路線提示，確保一般選圖分析也能確認兩條路線。
                    func canSelect(_ map: LevelDocument, by end: TimeInterval) -> Bool {
                        let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: viewport.width,
                            bundledMapID: nil, parameters: parameters, deadline: end)
                        return report.verdict == .playable && report.witnesses.count == 2
                    }
                    let hasMiddleRow = diversified.map.objects.count > result.map.objects.count
                    let now = ProcessInfo.processInfo.systemUptime
                    let selectionEnd = hasMiddleRow ? now + (deadline - now) / 2 : deadline
                    if canSelect(diversified.map, by: selectionEnd) {
                        try checkBudget()
                        return (diversified.map, entry)
                    }
                    try checkBudget()
                    if hasMiddleRow, let baseEntry = runs.first?.witnesses.first,
                       lowTolerance.permits(baseScan.sections, startX: startX),
                       canSelect(result.map, by: deadline) {
                        try checkBudget()
                        return (result.map, baseEntry)
                    }
                    throw LevelError.invalid("未能由選圖分析確認兩條通關路線。")
                }
                guard let basePrimary = runs.first,
                      let finish = diversified.map.objects.first(where: { $0.kind == .finish }) else {
                    throw LevelError.invalid("缺少檢查點所需的起跑或終點資料。")
                }
                func stopped() -> Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }
                let initial = try RunSimulation(level: diversified.map, start: primary.start,
                                                initialViewportWidth: viewport.width, parameters: primary.rules,
                                                isCancelled: stopped)
                let tickLimit = Int(ceil(diversified.map.dimensions.width /
                     (initial.minimumProgressSpeed * RunSimulation.tick))) + 2
                var map = diversified.map
                // 多人仍移除檢查點；只在最後定案的地形與單人物理上證明重生續跑。
                map.objects += try Self.checkpoints(from: initial, finishX: finish.position.x, gaps: result.gaps,
                                                    witnesses: primary.witnesses + basePrimary.checkpointHints,
                                                    tickLimit: tickLimit, deadline: deadline)
                try map.validateForPlay(startX: primary.start.position.x, isCancelled: stopped)
                guard difficulty.acceptsTrackComponents(in: map.objects) else {
                    throw LevelError.invalid("最終地圖的平台連通群組不符難度。")
                }
                try checkBudget()
                return (map, entry)
            } catch {
                try checkBudget()
                if error is CancellationError, attempt < maxAttempts { continue }
                guard error is LevelError, attempt < maxAttempts else { throw error }
            }
        }
        throw LevelError.invalid("無法生成可通關的地圖。")
    }

    private func candidate<R: RandomNumberGenerator>(viewport: CGSize, attempt: Int, parameters: GameParameters, compactBoosts: inout [Int: Bool],
        using rng: inout R, checkBudget: () throws -> Void
    ) throws -> (map: LevelDocument, gaps: [Gap], sites: [HazardSite], outerLandings: [OuterLanding]) {
        let height = viewport.height
        let start = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        let length = size.canvasSize(height: height).width
        guard (300...10000).contains(height), start > 0, length - start >= 900, (1...4).contains(players) else {
            throw LevelError.invalid("目前視窗無法容納這條賽道，請調整視窗或地圖尺寸。")
        }
        var tiles: [EditorObject] = []
        let columns = Int(length / 120)
        let launch = Int(start / 120)
        let spacing = difficulty.spacing
        func tile(_ x: CGFloat, _ y: CGFloat, boost: Bool = false) {
            tiles.append(EditorObject(kind: boost ? .speed : .platform, position: CGPoint(x: x, y: y)))
        }

        // 起跑緩衝後交替挖空上下跑道，至少各一處。奇數人將上跑道向右移出起跑碰撞盒。
        let entry = start + RunSimulation.radius + 2
        // 奇數人短圖的上軌仍需避開起跑碰撞盒；把邊緣對到下軌網格，保留末幀換線的餘裕。
        let alignOpening = (size == .xs && difficulty == .hard) ||
            (size != .xs && height < 360 && attempt.isMultiple(of: 2))
        let ceilingStart = players.isMultiple(of: 2) ? 0 : (alignOpening ? ceil(entry / 120) * 120 : entry)
        let shift = ceilingStart.truncatingRemainder(dividingBy: 120)
        let ceilingEnd = ceilingStart + floor((length - ceilingStart) / 120) * 120
        let finishX = min(CGFloat(columns * 120), ceilingEnd) - 30
        let runwayEnd = start + RunSimulation.startRunwayDistance
        let finishRunway = finishX - Self.finishRunway
        let last = Int(floor((finishRunway - 120) / 120))
        let compact = size == .xs
        let upperOffset = shift > 60 ? shift - 120 : shift
        // 長圖在首個缺口前多留一欄，讓起跑帶的退階能先接回平面。
        let lowCompact = compact && height < 360
        // 矮三人圖的錯位格需要保留完整的第一段地形，重試時改提早上軌缺口。
        let tightLaunch = lowCompact && players == 3
        let varyGaps = compact && difficulty == .hard && !tightLaunch
        // 單層起跑軌的接縫較少。固定加速配置的前八次都失敗時，讓第一個缺口
        // 後移一欄，給退階多一段落腳空間，仍須通過原本的低容錯及路線驗證。
        let earlyStagger = players == 4 || (players == 2 && lowCompact)
        let stagger: CGFloat = varyGaps && attempt >= (earlyStagger ? 4 : 9) ? 120 : 0
        let gapLead = compact
            ? 120 + max(0, -upperOffset) + stagger
            : 240 + CGFloat(((attempt - 1) / 4) % 3) * 120
        let openingShift: Int
        if tightLaunch && attempt > 2 {
            openingShift = -1
        } else {
            openingShift = lowCompact && players == 4 ? 1 : 0
        }
        let first = min(last - 1, Int(ceil((runwayEnd + gapLead) / 120)) + openingShift)
        // 保留原 XS 的 2／3／4 級距；視窗吃掉可用欄位時，仍保留兩缺口及回軌欄。
        // 矮三人 XS 在密集缺口無法達成 80% 時，用三個較厚的浮台保留有效地形。
        let countLimit = tightLaunch && difficulty == .hard && attempt > 2
            ? 3 : 7 - spacing
        let compactCount = min(countLimit, max(2, 1 + (last - first) / 2))
        let compactEnd = min(last, max(first + 2 * (compactCount - 1), last - (attempt - 1) % 3))
        var gaps: [Int: Bool] = [:]
        // 預設起點在下軌：第一個缺口留在上軌，開場可以直走或先探索上軌再折返。
        var upper = true
        var next = first
        // 超長普通圖要兼顧雙側陷阱與低容錯配額，先試較密的缺口，保留更多可選入口。
        let spacingPhase = size == .extraLarge && difficulty == .normal ? 2 : 0
        while next <= last {
            let gridShift = upper ? shift : 0
            let latest = Int(floor((finishRunway - 120 - gridShift) / 120))
            let column = min(latest, next - (gridShift > 60 ? 1 : 0))
            let edge = CGFloat(column * 120) + gridShift
            guard edge >= runwayEnd, gaps[column] == nil else { break }
            gaps[column] = upper
            upper.toggle()
            if compact {
                guard gaps.count < compactCount else { break }
                // 重試時改變尾段長度及水平分布，仍使用相同缺口數與浮台規格。
                next = first + (compactEnd - first) * gaps.count / (compactCount - 1)
            } else {
                // 將相鄰缺口錯開，讓落地後仍有兩欄可接回平面。
                // 困難另有整格斷口，部分候選拉開浮台，保留階梯及落地緩衝。
                let intervals = difficulty == .hard ? [2, 3, 4, 5, 6, 3, 5, 4] : [2, 3, 1, 0]
                let extraRoom = intervals[(attempt - 1 + spacingPhase) % intervals.count]
                let interval = Int.random(in: spacing...(spacing + 1), using: &rng) + extraRoom
                // 只拉開一組早期缺口，讓深階有進階、退階及對側進入的空間。
                next += requiresDeepStair(height: height) && gaps.count == 4 ? 14 : interval
            }
        }
        guard gaps.count >= 2, size != .xs || gaps.count == compactCount else {
            throw LevelError.invalid("換線空間不足，請選擇更長的地圖。")
        }

        // 同組沿同一 X 網格，缺口由同欄浮台承接；尾端放不下整組就停止。
        var boosts: [Int: Bool] = [:]
        // 同一組的長度與間距沿用；重試時上下互換，避開末幀翻轉後太短的跑面。
        let reuseBoosts = varyGaps && shift == 0 && attempt <= 8
        if reuseBoosts && !compactBoosts.isEmpty {
            boosts = attempt.isMultiple(of: 2) ? compactBoosts.mapValues { !$0 } : compactBoosts
        } else {
            var onTop = Bool.random(using: &rng)
            var availableX = runwayEnd
            while availableX < finishX {
                let gridShift = onTop ? shift : 0
                let index = Int(ceil((availableX - gridShift) / 120))
                let count = Self.boostLength(using: &rng)
                let end = CGFloat((index + count) * 120) + gridShift
                guard end <= finishX else { break }
                for column in index..<(index + count) { boosts[column] = onTop }
                availableX = end + CGFloat((spacing - 2) * 120)
                onTop.toggle()
            }

            if compact && (shift == 0 || compactCount == 2) && attempt <= 8 {
                if compactBoosts.isEmpty { compactBoosts = boosts }
                boosts = compactBoosts
            }
        }

        // 浮台外側也能落腳。為其同側回軌留出整個角色寬度及翻轉餘裕。
        var obstacles: [CGRect] = []
        var scheduledGaps: [Gap] = []
        var gapTiles: [(tiles: Range<Int>, upper: Bool)] = []
        var upperTracks = Set<Int>()
        var twoFaces = Set<Int>()
        var outerLandings: [OuterLanding] = []
        var shallowFirst = true
        let gapColumns = gaps.keys.sorted()
        for (island, column) in gapColumns.enumerated() {
            try checkBudget()
            if island.isMultiple(of: 2) { shallowFirst = Bool.random(using: &rng) }
            if let upperGap = gaps[column] {
                let center = CGFloat(column * 120 + 60) + (upperGap ? shift : 0)
                let shallow = compact ? island == (varyGaps && shift == 0 ? (attempt - 1) % gapColumns.count : gapColumns.count - 1) :
                    island > 0 && island.isMultiple(of: 2) == shallowFirst
                let wideShoulder = Bool.random(using: &rng)
                let desiredDepth: CGFloat = switch (size, difficulty) {
                case (.xs, _):
                    height >= 360 ? (shallow ? 100 : 140) : min(shallow ? 100 : 140, height - (shallow ? 202 : 192))
                case (_, .hard) where height < 360:
                    min(shallow ? 124 : 140, height - 202)
                case (_, .easy): min(height / 2, 156)
                default: min(shallow ? 124 : 140, height - 172)
                }
                // XL 允許邊界孔時，先留一段可放入雙側入口的深浮台，再壓低高速段的飛行距離。
                let chuteRoom = size == .extraLarge && difficulty != .easy && height >= 360
                    && center < 2 * LowTolerancePolicy.minimumDistance
                let depth = compact || center < LowTolerancePolicy.minimumDistance || chuteRoom
                    ? desiredDepth : min(desiredDepth, 104)
                func y(_ distance: CGFloat) -> CGFloat { upperGap ? distance : height - distance }
                let firstTile = tiles.count
                if upperGap { upperTracks.insert(firstTile) }
                twoFaces.insert(firstTile)
                tile(center, y(depth), boost: boosts[column] == upperGap)
                let span = tiles[firstTile].bounds
                obstacles.append(span)
                let landing = OuterLanding(span: span, upper: upperGap)
                scheduledGaps.append(Gap(upper: upperGap, left: span.minX, landing: landing))
                outerLandings.append(landing)
                // 矮 XS 的深浮台保留較薄的柱，讓錯開的對側網格仍可退階及承接換線。
                let reserve: CGFloat = compact && height < 360 ? 30 : 0
                let availableRows = Int((height - depth - 20 - 72 - reserve) / 40)
                // 上下網格錯開時，一個高柱會限制對側兩欄；首處保留完整柱高。
                let capacity = compact && shift != 0 && island > 0 ? min(2, availableRows) : availableRows
                let profile: [Int]
                switch difficulty {
                case .easy: profile = [1, 1, 1]
                case .normal: profile = !shallow && wideShoulder ? [2, 2, 1] : [2, 1, 1]
                case .hard:
                    // 柱高受限時改加寬第二層，不壓縮對側通道。
                    profile = capacity == 2 ? [2, 2, 2] : (shallow ? [3, 1, 1] : [3, 2, 1])
                }
                // 內側柱從左到右只退階，向邊界附著時不會落地後被下一柱堵住。
                let mask = HazardMask(heights: profile.map { max(0, min($0, capacity)) })
                let hazards = mask.tiles(left: center - 60, depth: depth + 20, height: height,
                                          upper: upperGap)
                tiles.append(contentsOf: hazards)
                obstacles.append(contentsOf: hazards.map(\.bounds))
                gapTiles.append((firstTile..<tiles.count, upperGap))
            }
        }
        let minimumStep = Self.minimumTerrainStep(height: height)
        let variation = CGFloat(Int.random(in: 0...10, using: &rng))
        let openingLimit = (height / 2 - 60 - 2 * RunSimulation.radius) / 2
        let spawnDepth = height / 2 - 60 - 4 * RunSimulation.radius
        let variationLimit = players >= 3 && spawnDepth >= 2 * ceil(minimumStep)
            ? min(openingLimit, spawnDepth / 2) : openingLimit
        // 重試時保留一點階深變化，避免把短圖上下軌固定成同一個剖面。
        // 重試時保留種子帶來的階深變化，避免上下兩軌都退化為固定形狀。
        let retryVariation = shift == 0 ? CGFloat(attempt % 2) : min(1, variation)
        let compactStep: CGFloat = attempt > 1 ? ceil(minimumStep) + retryVariation : 45
        let step = min(compact ? compactStep : Self.maximumTerrainStep, floor(variationLimit),
                       ceil(minimumStep) + floor(min(1, (height - 300) / 100) * variation))
        let preferUpper = Bool.random(using: &rng)
        // 短圖若緩衝帶緊鄰缺口，直接沿著可容納的跑面起跑，避免在洞前才退階。
        func openingDepth(upper: Bool, maximum: Int) -> Int {
            guard compact else { return maximum }
            let grid = upper ? shift : 0
            let start = ceil((runwayEnd - grid) / 120) * 120 + grid
            let end = max(start + 240, (outerLandings.first?.span.maxX ?? start) + 120)
            var cap = CGFloat(maximum) * step
            for landing in outerLandings where landing.upper == upper && landing.span.minX < end {
                let face = upper ? landing.span.minY : height - landing.span.maxY
                cap = min(cap, face - 40 - 2 * RunSimulation.radius)
            }
            for obstacle in obstacles where obstacle.minX < end && obstacle.maxX > start {
                let near = upper ? obstacle.minY : height - obstacle.maxY
                cap = min(cap, near - 44 - 2 * RunSimulation.radius)
            }
            return max(0, Int(floor((cap + Self.edgeTolerance) / step)))
        }
        // 雙人上下格線對齊，兩側各退兩階後留得下通道，就能保留較密的缺口。
        let narrowRunway = players == 2 && compactCount < countLimit
        let hasRoom = narrowRunway && height >= 2 * (40 + 2 * step) + Self.channelClearance
        let deeperStart = compact && difficulty == .hard && (height >= 360 || hasRoom)
        let topOpening = deeperStart ? 2 : openingDepth(upper: true, maximum: 2)
        let bottomOpening: Int
        if players == 4 {
            let available = min(2, max(0, Int(floor((2 * spawnDepth + Self.edgeTolerance) / step)) - topOpening))
            bottomOpening = deeperStart ? available : openingDepth(upper: false, maximum: available)
        } else if players == 3 {
            // 保留中央台下方的離台淨空；下軌背面由出生面標記排除。
            let available = Int(floor((spawnDepth + Self.edgeTolerance) / step))
            bottomOpening = deeperStart ? available : openingDepth(upper: false, maximum: min(2, available))
        } else {
            bottomOpening = deeperStart ? 2 : openingDepth(upper: false, maximum: 2)
        }
        let layout = try terrainLayout(height: height, ceilingStart: ceilingStart, shift: shift,
                                       runwayEnd: runwayEnd, finishX: finishX, step: step,
                                        opening: (topOpening, bottomOpening),
                                          preferUpper: preferUpper,
                                          gaps: scheduledGaps, obstacles: obstacles, landings: outerLandings, boosts: boosts,
                                          avoidCompactWalls: compact && attempt > 3,
                                          attempt: attempt, parameters: parameters,
                                        checkBudget: checkBudget)
        let firstRail = tiles.count
        var railFaces: [[Int]] = [[], []]
        for cell in layout.cells {
            let index = tiles.count
            railFaces[cell.upper ? 0 : 1].append(index)
            let column = Int(round((cell.left - (cell.upper ? shift : 0)) / 120))
            tile(cell.left + 60, cell.upper ? cell.depth + 20 : height - cell.depth - 20,
                 boost: cell.left >= runwayEnd && boosts[column] == cell.upper)
            if cell.upper { upperTracks.insert(index) }
        }
        let firstChannel = tiles.count
        var outerFaceOnly = Set<Int>()
        for (index, channel) in layout.channels.enumerated() where channel.position.y < height / 2 {
            upperTracks.insert(firstChannel + index)
        }
        if difficulty.maximumTrackComponent < 8 {
            // 保留通道外側完整的 240 點落地面及原尾端。入口半段只少鋪內層兩塊。
            for index in layout.channels.indices where index.isMultiple(of: 2) {
                outerFaceOnly.insert(firstChannel + index)
            }
        }
        tiles.append(contentsOf: layout.channels)
        twoFaces.formUnion(firstChannel..<tiles.count)
        outerLandings.append(contentsOf: layout.landings)
        if players >= 3 {
            // 中央單層起跑台仍可由兩面起跑，整段六塊連接、不在起跑線上挖縫。
            // 離台後的 200 點緩衝及續跑仍由 verify 逐一起跑面重播。
            let diameter = 2 * RunSimulation.radius
            let tail = CGFloat((launch + 2) * 120)
            // 四人矮圖讓中央台與較深的上軌一起下移，四個起跑位置仍互不重疊。
            let centerY = height / 2 + (players == 4 ? CGFloat(topOpening - bottomOpening) * step / 2 : 0)
            let room = CGRect(x: start - RunSimulation.radius, y: centerY - 20 - diameter,
                               width: tail - start + RunSimulation.radius + diameter,
                               height: 40 + 2 * diameter)
            guard !tiles.contains(where: { $0.kind.isSolid && !$0.bounds.intersection(room).isEmpty }) else {
                throw LevelError.invalid("中央起跑台的上下面沒有足夠的離台淨空。")
            }
            for column in max(0, launch - 1)...(launch + 1) {
                tile(CGFloat(column * 120 + 60), centerY + Self.tileSize / 2)
            }
        }
        tiles.append(EditorObject(kind: .finish, position: CGPoint(x: finishX, y: height / 2),
                                  spansMapHeight: true))
        let playable = runwayEnd..<finishRunway
        let grouped = try groupedTracks(tiles, upperIndices: upperTracks, twoFaces: twoFaces,
                                         outerFaceOnly: outerFaceOnly, outer: firstRail..<firstChannel,
                                         start: start, runwayEnd: runwayEnd, finishStart: finishRunway,
                                         landings: outerLandings, height: height, parameters: parameters,
                                         checkBudget: checkBudget)
        let hazardSites = gapTiles.map { site in
            let support = site.tiles.lowerBound
            let supports = grouped.ranges[support]
            let span = grouped.tiles[supports].reduce(CGRect.null) { $0.union($1.bounds) }
            return HazardSite(span: span, kind: tiles[support].kind, supports: supports,
                              hazards: supports.upperBound..<grouped.ranges[site.tiles.upperBound - 1].upperBound,
                              upper: site.upper)
        }
        outerLandings = hazardSites.map { OuterLanding(span: $0.span, upper: $0.upper) }
        for landing in layout.landings {
            let span = layout.channels.indices.filter { landing.span.contains(layout.channels[$0].bounds) }
                .flatMap { grouped.tiles[grouped.ranges[firstChannel + $0]] }
                .reduce(CGRect.null) { $0.union($1.bounds) }
            outerLandings.append(OuterLanding(span: span, upper: landing.upper))
        }
        tiles = grouped.tiles
        let formedRails = railFaces.map { sourceIndices in
            sourceIndices.flatMap { grouped.ranges[$0] }
                .sorted { tiles[$0].bounds.minX < tiles[$1].bounds.minX }
        }
        for (side, rail) in formedRails.enumerated() {
            // 分組位移後才按實際位置標記：上軌朝下，下軌朝上。
            for index in rail.prefix(while: { tiles[$0].bounds.minX < runwayEnd }) {
                tiles[index].spawnFace = side == 0 ? .bottom : .top
            }
        }
        guard difficulty.acceptsTrackComponents(in: tiles),
              !TrackConnectivity.hasBridgeableSameRowGap(in: tiles) else {
            throw LevelError.invalid("候選地圖的平台群組或斷口不符規格。")
        }
        let minimum: CGFloat = difficulty == .hard ? 0.8 : (difficulty == .normal ? 0.7 : 0)
        let sections = Self.terrainSections(in: tiles, height: height, playable: playable, parameters: parameters)
        guard Self.horizontalCoverage(sections, within: playable) >= minimum,
              !requiresDeepStair(height: height) || sections.contains(where: {
                  $0.towardBoundary == true && $0.stairDepth >= 100
              }) else {
            throw LevelError.invalid("上下邊界的地形變化覆蓋不足。")
        }
        var map = LevelDocument(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                objects: tiles, mapSize: size, canvasHeight: height, generatedDifficulty: difficulty)
        try extendShortLandings(in: &map, rails: formedRails, start: start, playable: playable,
                                minimumCoverage: minimum, landings: outerLandings,
                                parameters: parameters, checkBudget: checkBudget)
        // 缺欄使用實際挖除位置；階梯則依修補後的實體邊緣提示換線。
        scheduledGaps += grouped.breaks
        for (side, rail) in formedRails.enumerated() {
            let upper = side == 0
            for (previous, current) in zip(rail, rail.dropFirst()) {
                let a = map.objects[previous].bounds, b = map.objects[current].bounds
                if playable.contains(b.minX), Self.adjacent(a.maxX, b.minX),
                   upper ? b.maxY > a.maxY : b.minY < a.minY {
                    scheduledGaps.append(Gap(upper: upper, left: b.minX, isSeam: true))
                }
            }
        }
        scheduledGaps.sort {
            if $0.left != $1.left { return $0.left < $1.left }
            if $0.isSeam != $1.isSeam { return !$0.isSeam }
            return $0.upper && !$1.upper
        }
        func stopped() -> Bool { (try? checkBudget()) == nil }
        guard Self.validatesOuterLandings(outerLandings, in: map, parameters: parameters, stopped: stopped),
              DeadBranchAnalyzer.coversBoundaryHazards(in: map, with: [], stopped: stopped) else {
            try checkBudget()
            throw LevelError.invalid("浮台外側沒有無阻擋的回軌出口。")
        }
        return (map, scheduledGaps, hazardSites, outerLandings)
    }

    private func extendShortLandings(in map: inout LevelDocument, rails: [[Int]], start: CGFloat,
                                      playable: Range<CGFloat>, minimumCoverage: CGFloat, landings: [OuterLanding],
                                      parameters: GameParameters, checkBudget: () throws -> Void) throws {
        let policy = LowTolerancePolicy(size: size, difficulty: difficulty)
        var scan = LowToleranceScan(map: map, startX: start, parameters: parameters)
        guard !policy.permits(scan.sections, startX: start) else { return }
        let anchors = Set(scan.landingAndPassageFindings.map(\.lowerBound)).sorted()
        let threshold = start + LowTolerancePolicy.minimumDistance
        // 翻轉後階梯的背面也能落腳。在前一階的高度續鋪兩塊，
        // 使背面平接；僅保留角色鑽不進去的窄縫，且不能封住浮台出口。
        for x in anchors {
            try checkBudget()
            for rail in rails {
                guard let index = rail.firstIndex(where: { map.objects[$0].bounds.minX == x }),
                      index > 0, index + 1 < rail.count else { continue }
                let shelf = map.objects[rail[index]]
                let source = map.objects[rail[index - 1]]
                let upper = shelf.position.y < map.canvasHeight / 2
                let rise = (shelf.position.y - source.position.y) * (upper ? 1 : -1)
                let depth = upper ? source.bounds.minY : map.canvasHeight - source.bounds.maxY
                let neighbor = map.objects[rail[index + 1]]
                guard depth > 0, rise >= Self.tileSize,
                      rise - Self.tileSize < 2 * RunSimulation.radius - Self.edgeTolerance,
                      Self.adjacent(source.bounds.maxX, x), Self.adjacent(shelf.bounds.maxX, neighbor.bounds.minX),
                      shelf.position.y == neighbor.position.y else { continue }
                let supports = [shelf, neighbor].map {
                    EditorObject(kind: .platform, position: CGPoint(x: $0.position.x, y: source.position.y),
                                 size: Self.tileSize)
                }
                guard supports.allSatisfy({ support in
                    !map.objects.contains { object in
                        object.kind.isSolid && !object.bounds.intersection(support.bounds).isEmpty
                    }
                }) else { continue }
                var trial = scan
                trial.update(adding: supports)
                let before = scan.sections, after = trial.sections
                guard after.count < before.count,
                      after.filter({ $0.lowerBound < threshold }).count <= before.filter({ $0.lowerBound < threshold }).count,
                      difficulty.acceptsTrackComponents(in: map.objects + supports) else { continue }
                var candidate = map
                candidate.objects += supports
                guard Self.validatesOuterLandings(landings, in: candidate, parameters: parameters,
                                                  stopped: { (try? checkBudget()) == nil }) else { continue }
                map = candidate
                scan = trial
            }
        }
        for x in anchors {
            try checkBudget()
            for rail in rails {
                let findings = scan.landingAndPassageFindings
                guard findings.contains(where: { $0.lowerBound == x }) else { break }
                guard let offset = rail.firstIndex(where: { map.objects[$0].bounds.minX == x }),
                      offset > 0 else { continue }
                let shelf = map.objects[rail[offset]]
                let lip = map.objects[rail[offset - 1]].bounds
                let upper = shelf.position.y < map.canvasHeight / 2
                // 缺口後的首階也可能接到末幀翻轉。只跳過已屬於同一跑面的接縫。
                guard !Self.adjacent(lip.maxX, x) ||
                        abs(lip.midY - shelf.position.y) > Self.edgeTolerance else {
                    continue
                }
                var tail = offset
                while tail + 1 < rail.count {
                    let a = map.objects[rail[tail]], b = map.objects[rail[tail + 1]]
                    guard a.position.y == b.position.y, Self.adjacent(a.bounds.maxX, b.bounds.minX) else { break }
                    tail += 1
                }
                // 後方先補半欄；若是缺口或淨空不足，再把退階提前半欄。
                let neighbors = [Array(rail.dropFirst(tail + 1).prefix(2)), Array(rail.prefix(offset).suffix(2).reversed())]
                let earlyBefore = findings.filter { $0.lowerBound < threshold }.count
                moves: for indices in neighbors {
                    guard let first = indices.first else { continue }
                    let donor = map.objects[first].bounds
                    let edge = map.objects[rail[tail]].bounds.maxX
                    guard Self.adjacent(edge, donor.minX) || Self.adjacent(donor.maxX, x) else { continue }
                    for count in 1...indices.count {
                        let moved = indices.prefix(count)
                        let previous = moved.map { map.objects[$0] }
                        guard previous.allSatisfy({ $0.bounds.minX >= playable.lowerBound &&
                            $0.bounds.maxX <= playable.upperBound && $0.position.y == donor.midY }),
                              count == 1 || Self.adjacent(min(previous[0].bounds.maxX, previous[1].bounds.maxX),
                                                         max(previous[0].bounds.minX, previous[1].bounds.minX)) else { break }
                        let extensions = previous.map { tile in
                            var shifted = tile
                            shifted.position.y = shelf.position.y
                            return shifted
                        }
                        // 延長一階不得把另一端變成超過原上限的斷層。
                        let movedIndices = Set(moved)
                        let steps = zip(rail, rail.dropFirst()).filter {
                            movedIndices.contains($0.0) != movedIndices.contains($0.1)
                        }
                        guard steps.allSatisfy({ left, right in
                            let a = map.objects[left], b = map.objects[right]
                            guard Self.adjacent(a.bounds.maxX, b.bounds.minX) else { return true }
                            let neighbor = movedIndices.contains(left) ? b : a
                            return abs(neighbor.position.y - shelf.position.y) <=
                                Self.maximumTerrainStep + Self.edgeTolerance
                        }) else { continue }
                        let removed = Set(previous.map(\.id))
                        let left = previous.map { $0.bounds.minX }.min()!
                        let right = previous.map { $0.bounds.maxX }.max()!
                        let nearby = map.objects.filter {
                            $0.kind.isSolid && $0.bounds.maxX > left && $0.bounds.minX < right
                        }
                        guard extensions.allSatisfy({ tile in
                            !nearby.contains { obstacle in
                                guard !removed.contains(obstacle.id) &&
                                    min(tile.bounds.maxX, obstacle.bounds.maxX) -
                                    max(tile.bounds.minX, obstacle.bounds.minX) > Self.edgeTolerance else { return false }
                                let b = obstacle.bounds
                                let separation = max(tile.bounds.minY - b.maxY, b.minY - tile.bounds.maxY)
                                if Self.isTrack(obstacle), upper != (b.midY < map.canvasHeight / 2) {
                                    return separation < Self.channelClearance - Self.edgeTolerance
                                }
                                return separation < -Self.edgeTolerance
                            }
                        }) else { continue }
                        var trialScan = scan
                        trialScan.update(adding: extensions, removing: previous)
                        let remaining = trialScan.landingAndPassageFindings
                        let earlyAfter = remaining.filter { $0.lowerBound < threshold }.count
                        guard x < threshold ? earlyAfter < earlyBefore :
                            (earlyAfter <= earlyBefore && remaining.count < findings.count) else { continue }
                        var trial = map
                        for (index, tile) in zip(moved, extensions) { trial.objects[index] = tile }
                        guard difficulty.acceptsTrackComponents(in: trial.objects) else { continue }
                        let sections = Self.terrainSections(in: trial.objects, height: trial.canvasHeight,
                                                            playable: playable, parameters: parameters)
                        guard Self.horizontalCoverage(sections, within: playable) >= minimumCoverage,
                              !requiresDeepStair(height: trial.canvasHeight) || sections.contains(where: {
                                  $0.towardBoundary == true && $0.stairDepth >= 100
                              }),
                              Self.validatesOuterLandings(landings, in: trial, parameters: parameters,
                                                          stopped: { (try? checkBudget()) == nil }) else { continue }
                        map = trial
                        scan = trialScan
                        break moves
                    }
                }
                if policy.permits(scan.sections, startX: start) { return }
            }
        }
    }

    private struct RailCell {
        let left: CGFloat
        let upper: Bool
        let depth: CGFloat
    }

    private struct TerrainLayout {
        var cells: [RailCell] = []
        var channels: [EditorObject] = []
        var landings: [OuterLanding] = []
    }

    private func terrainLayout(height: CGFloat, ceilingStart: CGFloat, shift: CGFloat, runwayEnd: CGFloat,
                               finishX: CGFloat, step: CGFloat, opening: (top: Int, bottom: Int),
                               preferUpper: Bool, gaps: [Gap], obstacles: [CGRect],
                               landings: [OuterLanding], boosts: [Int: Bool], avoidCompactWalls: Bool, attempt: Int,
                               parameters: GameParameters,
                               checkBudget: () throws -> Void) throws -> TerrainLayout {
        struct Levels: Hashable {
            var top = -1
            var bottom = -1
        }
        struct Window: Hashable {
            var earlier = Levels()
            var previous = Levels()
            var last = Levels()
            var covered = 0
        }
        final class Path {
            let previous: Path?
            let levels: Levels
            init(_ previous: Path?, _ levels: Levels) {
                self.previous = previous
                self.levels = levels
            }
        }
        struct Plan {
            let window: Window
            let score: Double
            let path: Path?
        }

        let finishStart = finishX - Self.finishRunway
        let needsDeepStair = requiresDeepStair(height: height)
        let clearance = height - 80 - Self.channelClearance
        // 用最接近的兩個實際接縫配對，奇數人的網格不必重合。
        let offset = shift > 60 ? shift - 120 : shift
        let firstColumn = 0
        let lastColumn = Int(ceil((finishX + abs(offset)) / 120))
        let gapAt = Dictionary(grouping: landings, by: \.upper)
        func left(_ column: Int, upper: Bool) -> CGFloat { CGFloat(column * 120) + (upper ? offset : 0) }
        var limit: [[CGFloat]] = []
        var present: [[Bool]] = []
        var blockedDrops: [[(inner: Set<Int>, outer: Set<Int>)]] = []
        var exitShelves: [[Int: OuterLanding]] = [[:], [:]]
        for upper in [true, false] {
            let side = upper ? 0 : 1
            let sideGaps = gapAt[upper, default: []]
            let start = upper ? ceilingStart : 0
            present.append((firstColumn...lastColumn).map { column in
                let x = left(column, upper: upper)
                return x >= start - Self.edgeTolerance && x < finishX &&
                    !sideGaps.contains { abs($0.span.minX - x) <= Self.edgeTolerance }
            })
            limit.append((firstColumn...lastColumn).map { column in
                let x = left(column, upper: upper)
                var cap = min(180, height / 2 - 21)
                for gap in sideGaps {
                    let face = upper ? gap.span.minY : height - gap.span.maxY
                    if abs(gap.span.maxX - x) <= Self.edgeTolerance {
                        cap = min(cap, OuterLanding.exitRailDepth(outerFace: face))
                    }
                    if (size != .xs || sideGaps.first?.span == gap.span) &&
                        abs(x + 120 - gap.span.minX) <= Self.edgeTolerance {
                        cap = min(cap, face - 40 - 2 * RunSimulation.radius)
                    }
                }
                for obstacle in obstacles where obstacle.minX < x + 120 - Self.edgeTolerance &&
                    obstacle.maxX > x + Self.edgeTolerance {
                    let near = upper ? obstacle.minY : height - obstacle.maxY
                    cap = min(cap, near - 40 - 2 * RunSimulation.radius - 4)
                }
                return cap
            })
            blockedDrops.append((firstColumn...lastColumn).map { column in
                let end = left(column, upper: upper) + 120
                let hazards = obstacles.filter {
                    $0.width == Self.tileSize && $0.maxX > end && $0.minX <= end + LowToleranceScan.buffer
                }
                func blocked(outward: Bool) -> Set<Int> {
                    Set((0...3).filter { level in
                        let depth = CGFloat(level) * step
                        let face = outward ? height - depth : depth + 2 * Self.tileSize
                        let diameter = 2 * RunSimulation.radius
                        guard face + diameter <= height else { return false }
                        return hazards.contains {
                            let near = upper != outward ? $0.minY : height - $0.maxY
                            let far = upper != outward ? $0.maxY : height - $0.minY
                            return far > face && near < face + diameter
                        }
                    })
                }
                return (blocked(outward: false), blocked(outward: true))
            })
            for gap in sideGaps {
                let face = upper ? gap.span.minY : height - gap.span.maxY
                let exit = Int(round((gap.span.maxX - (upper ? offset : 0)) / 120))
                let clearance = gap.exitClearance(outerFace: face, railFace: 40, parameters: parameters)
                var column = exit + 1
                // 以最淺外軌找出可能覆蓋的欄；定案時再按實際軌深判斷是否續平。
                while column <= lastColumn && left(column, upper: upper) < gap.span.maxX + clearance {
                    exitShelves[side][column] = gap
                    column += 1
                }
            }
        }

        // 長圖在少數缺口保留平直的對側跑面，讓孔、柱及階梯有真正可重播的繞行道。
        if (size == .large || size == .extraLarge) && height >= 360 {
            let chutePolicy = DeadBranchPolicy(size: size, difficulty: difficulty)
            for upper in [true, false] {
                let opposite = upper ? 1 : 0
                // 對側跑道也供一般柱、階梯繞行。提早保留平地，必死入口另依起點距離審核。
                let earliest = runwayEnd + CGFloat(chutePolicy.maximumCount == 0 ? 1200 : 5000)
                var nextRoom = earliest
                var rooms = 0
                for gap in gapAt[upper, default: []] where gap.span.minX >= nextRoom && rooms < 3 {
                    let start = gap.span.minX - 50
                    let end = gap.span.maxX + 2 * RunSimulation.radius
                    let columns = (firstColumn...lastColumn).filter { column in
                        let x = left(column, upper: !upper)
                        return x < end && start < x + 120
                    }
                    guard columns.allSatisfy({ present[opposite][$0] && limit[opposite][$0] >= 0 }) else { continue }
                    for column in columns { limit[opposite][column] = 0 }
                    nextRoom = gap.span.maxX + 1200
                    rooms += 1
                }
            }
        }

        var jointLevels: [Int: [Int]] = [:]
        var deepRoom: Range<CGFloat>?
        if needsDeepStair {
            // 深階在兩面都能落腳；每級留兩欄，讓退階後仍有一格淨長。
            let profile = [1, 1, 2, 2, 3, 3, 2, 2, 1, 1]
            let diameter = 2 * RunSimulation.radius
            for column in (firstColumn + 1)...(lastColumn - profile.count) {
                let rows = column..<(column + profile.count)
                let start = min(left(column, upper: true), left(column, upper: false)) - diameter
                let end = max(left(rows.upperBound, upper: true), left(rows.upperBound, upper: false)) + diameter
                guard start >= runwayEnd + 600, end <= finishStart - 120,
                      gapAt.values.allSatisfy({ ($0.first?.span.maxX ?? .infinity) <= start }),
                      !gaps.contains(where: { $0.left < end && $0.left + 120 > start }),
                      !obstacles.contains(where: { $0.minX < end && $0.maxX > start }),
                      3 * step <= clearance else { continue }
                for side in (preferUpper ? [0, 1] : [1, 0]) {
                    let levels = profile.map { side == 0 ? [$0, 0] : [0, $0] }
                    guard rows.allSatisfy({ row in
                        (0...1).allSatisfy {
                            present[$0][row] && CGFloat(levels[row - column][$0]) * step <= limit[$0][row]
                        }
                    }) else { continue }
                    for row in rows { jointLevels[row] = levels[row - column] }
                    // 共用窗口前一欄也須能接上：對側只准平接或往邊界退一階。
                    limit[1 - side][column - 1] = min(limit[1 - side][column - 1], step)
                    limit[side][column - 1] = min(limit[side][column - 1], 2 * step)
                    deepRoom = start..<end
                    break
                }
                if deepRoom != nil { break }
            }
            guard deepRoom != nil else {
                throw LevelError.invalid("沒有足夠淨空安排 100 點以上的深入階梯。")
            }
        }

        // 每個通道獨佔四欄（入口、兩欄內軌、出口）。錯開兩側，避開換線點。
        var channelStarts: [Int: Bool] = [:]
        if size != .xs {
            for upper in [true, false] {
                let side = upper ? 0 : 1
                for column in firstColumn...(lastColumn - 3) {
                    let x = left(column, upper: upper)
                    guard x >= runwayEnd + 360, x + 480 <= finishStart - 240,
                          !(deepRoom?.overlaps(x..<(x + 480)) ?? false),
                          !channelStarts.keys.contains(where: { abs($0 - column) < 6 }),
                          (column...(column + 3)).allSatisfy({ present[side][$0] }),
                          limit[side][(column + 1)...(column + 2)].allSatisfy({ $0 >= 80 }),
                          !gaps.contains(where: {
                              $0.left < x + 360 - Self.edgeTolerance &&
                                  $0.left + 120 > x + 120 + Self.edgeTolerance
                          }) else { continue }
                    // 網格錯開時，對軌柱可能位於內軌出口而非兩個內軌欄中。
                    // 選通道前先用實際碰撞盒確認出口，避免整張候選在最後才被淘汰。
                    let inner = ((column + 1)...(column + 2)).map {
                        EditorObject(kind: .platform, position: CGPoint(x: left($0, upper: upper) + 60,
                                                                        y: upper ? 100 : height - 100))
                    }
                    let exit = EditorObject(kind: .platform, position: CGPoint(x: x + 420,
                                                                                y: upper ? 20 : height - 20))
                    let nearby = obstacles.filter {
                        $0.maxX >= x && $0.minX <= x + 480
                    }.map {
                         EditorObject(kind: $0.width == Self.tileSize ? .hazard : .platform,
                                      position: CGPoint(x: $0.midX, y: $0.midY), size: $0.height)
                    }
                    let landing = OuterLanding(span: inner[0].bounds.union(inner[1].bounds), upper: upper)
                    guard !nearby.contains(where: { !$0.bounds.intersection(landing.span).isEmpty }),
                          landing.hasExit(in: inner + [exit] + nearby, height: height, parameters: parameters) else { continue }
                    channelStarts[column] = upper
                    break
                }
            }
        }
        // 大遮罩仍使用原物理提案。標準高度留出少量完整淨空窗口供它選用。
        var outlineRooms: [Range<CGFloat>] = []
        if size != .xs && height >= 360 {
            let count = switch size {
            case .xs, .small: 1
            case .medium: 2
            case .large: 4
            case .extraLarge: Self.outlines.count + 1
            }
            for column in firstColumn...lastColumn where outlineRooms.count < count {
                let x = CGFloat(column * 120)
                let room = (x - 50)..<(x + 188)
                guard x >= runwayEnd + 600, x + 360 <= finishStart,
                      !(deepRoom?.overlaps(room) ?? false),
                      outlineRooms.allSatisfy({ room.lowerBound - $0.upperBound >= 1200 }),
                      !channelStarts.keys.contains(where: { abs($0 - column) < 6 }),
                      !obstacles.contains(where: { $0.maxX > room.lowerBound && $0.minX < room.upperBound })
                else { continue }
                outlineRooms.append(room)
            }
        }
        // 在有足夠淨空的長圖保留雙軌形狀，避免分數只挑單軌階梯。
        if size != .xs {
            let patterns = [[[0, 0], [1, 1], [1, 1]], [[0, 1], [0, 1], [1, 0], [1, 0]]]
            for pattern in patterns {
                for column in firstColumn...(lastColumn - pattern.count) {
                    let x = CGFloat(column * 120)
                    let start = min(x, x + offset), end = max(x, x + offset) + CGFloat(pattern.count * 120)
                    let rows = column..<(column + pattern.count)
                    guard start >= runwayEnd + 600, end <= finishStart - 120,
                          let firstUpper = gapAt[true]?.first, let firstLower = gapAt[false]?.first,
                          start >= max(firstUpper.span.maxX, firstLower.span.maxX),
                          rows.allSatisfy({ jointLevels[$0] == nil }),
                          !channelStarts.keys.contains(where: { ((column - 4)...(column + pattern.count)).contains($0) }),
                          !outlineRooms.contains(where: { $0.lowerBound < end && start < $0.upperBound }),
                          !obstacles.contains(where: { $0.minX < end && $0.maxX > start }),
                          rows.allSatisfy({ row in
                              (0...1).allSatisfy { side in
                                  present[side][row] && CGFloat(pattern[row - column][side]) * step <= limit[side][row]
                              }
                          }) else { continue }
                    for row in rows { jointLevels[row] = pattern[row - column] }
                    break
                }
            }
        }

        let empty = Plan(window: Window(), score: 0, path: nil)
        var plans = [empty]
        let budget = size == .xs ? 256 : (height < 360 ? 96 : 48)
        let desiredCoverage: CGFloat = difficulty == .hard ? 0.8 : (difficulty == .normal ? 0.7 : 0)
        // 重試時保留覆蓋優先的候選；短退階仍須經實體分組後修補並通過同一驗證。
        let profile = size == .xs ? (attempt - 1) % 4 : 2
        let shortDropCost = switch profile {
        case 0: 0.65
        case 1: 0.0
        case 2: 3.0
        default: 0.25
        }
        // 矮三人長圖的錯位接縫較多，簡單難度優先保留通順換線路徑。
        let easyThreePlayer = difficulty == .easy && height < 360 && players == 3 && size != .xs
        let mainUpper = (firstColumn...lastColumn).map { column in
            gaps.last(where: { $0.left < left(column, upper: false) })?.upper == false
        }
        let speedScales = (firstColumn...lastColumn).map { column in
            let rightGrid = max(left(column, upper: true), left(column, upper: false))
            return parameters.runnerSpeedBound(through: rightGrid) / RunSimulation.maximumSpeed
        }
        let landingSpeeds = [true, false].map { upper in
            let grid = upper ? shift : 0
            let initial = CGFloat(GameParameters.clamp(max(parameters.playerSpeed, parameters.computerSpeed),
                                                       to: GameParameters.speedRange))
            var boostEdge: CGFloat?
            return (firstColumn...lastColumn).map { column in
                let source = left(column - 2, upper: upper)
                let index = Int(round((source - grid) / 120))
                if source >= runwayEnd && boosts[index] == upper {
                    boostEdge = source + 120
                }
                let launch = source + 120
                let base = parameters.distanceSpeed.baseSpeed(initial: initial, at: max(0, launch))
                guard let boostEdge else { return base }
                let bound = speedScales[column] * RunSimulation.maximumSpeed
                let seconds = max(0, launch - boostEdge - RunSimulation.radius) / bound
                return base + RunSimulation.boostCapacity(initial: initial) *
                    exp(-log(2) * seconds / RunSimulation.speedHalfLife)
            }
        }
        func shortDrop(from source: Int, onto shelf: Int, followedBy next: Int, speed: CGFloat) -> Bool {
            guard source >= 0, shelf >= 0, next != shelf else { return false }
            let drop = CGFloat(abs(shelf - source)) * step
            guard drop > 0, (source > shelf || (size == .xs ? height < 360 && shelf > source + 1 : CGFloat(source) * step >= 2 * RunSimulation.radius)) else {
                return false
            }
            let flight = LowToleranceScan.flightTime(distance: drop)
            return RunSimulation.radius + speed * (flight + RunSimulation.tick) + LowToleranceScan.buffer > 120
        }
        func fits(_ a: Int, _ b: Int) -> Bool { a < 0 || b < 0 || CGFloat(a + b) * step <= clearance }
        func valid(_ level: Int, after previous: Int, side: Int, column: Int) -> Bool {
            let upper = side == 0
            let x = left(column, upper: upper)
            guard present[side][column] else { return level == -1 }
            guard level >= 0, CGFloat(level) * step <= limit[side][column] + Self.edgeTolerance else { return false }
            if let landing = exitShelves[side][column], previous >= 0 {
                let face = upper ? landing.span.minY : height - landing.span.maxY
                let clearance = landing.exitClearance(outerFace: face, railFace: CGFloat(previous) * step + 40,
                                                      parameters: parameters)
                if x < landing.span.maxX + clearance && level != previous { return false }
            }
            if x < runwayEnd { return level == (upper ? opening.top : opening.bottom) }
            if x > finishStart + Self.edgeTolerance, previous >= 0 { return level == previous }
            if outlineRooms.contains(where: { $0.lowerBound < x + 120 && x < $0.upperBound }) {
                guard level == 0 else { return false }
            }
            if let joint = jointLevels[column], level != joint[side] { return false }
            if let start = channelStarts.keys.first(where: { ($0...($0 + 3)).contains(column) }) {
                if channelStarts[start] == upper { return level == 0 && previous <= 1 }
                if CGFloat(level) * step > height - 200 { return false }
            }
            guard previous >= 0 else { return true }
            let change = level - previous
            guard CGFloat(abs(change)) * step <= Self.maximumTerrainStep + Self.edgeTolerance else { return false }
            if change <= 0 { return true }
            // 起跑軌在第一個缺口前不放迎面牆；換線點對側也不能在落地時迎面碰牆。
            let landingRoom = difficulty == .normal ? 120 * speedScales[column] : 120
            guard let firstGap = gapAt[upper]?.first, x >= firstGap.span.maxX,
                  size == .xs || !gaps.contains(where: {
                      $0.upper != upper && abs(x - $0.left) < landingRoom - Self.edgeTolerance
                  }) else { return false }
            return true
        }
        func cutsExitShort(_ level: Int, _ previous: Int, _ side: Int, _ column: Int) -> Bool {
            guard level != previous, previous >= 0,
                  let landing = exitShelves[side][column] else { return false }
            let face = side == 0 ? landing.span.minY : height - landing.span.maxY
            let distance = landing.exitClearance(outerFace: face, railFace: CGFloat(previous) * step + 40,
                                                   parameters: parameters)
                - RunSimulation.radius + LowToleranceScan.buffer
            return left(column, upper: side == 0) < landing.span.maxX + distance
        }
        func stair(_ a: Int, _ b: Int, _ c: Int) -> Bool {
            a >= 0 && b >= 0 && c >= 0 && (b - a) * (c - b) > 0
        }
        for column in firstColumn...lastColumn {
            try checkBudget()
            var next: [Window: Plan] = [:]
            // 交錯缺口後，優先讓剛用來換線的對側仍可無阻擋前進。
            let mainWallCost = easyThreePlayer ? 0.65 : (avoidCompactWalls ? 0.30 : 0.06)
            // 高速時優先把迎面階梯排在非主換線軌；實際覆蓋率仍由成圖檢查。
            let fastWallCost = Double(speedScales[column] - 1)
            for plan in plans {
                let earlier = plan.window.earlier, a = plan.window.previous, b = plan.window.last
                let top = (-1...3).filter { valid($0, after: b.top, side: 0, column: column) }
                let bottom = (-1...3).filter { valid($0, after: b.bottom, side: 1, column: column) }
                for t in top {
                    for d in bottom where fits(t, d) && (offset >= 0 ? fits(b.top, d) : fits(t, b.bottom)) {
                        let before = (plan.window.covered << 1) & 15
                        var covered = before
                        let stairTop = stair(a.top, b.top, t), stairBottom = stair(a.bottom, b.bottom, d)
                        if stairTop || stairBottom { covered |= 7 }
                        let topShelf = a.top == b.top && stair(earlier.top, b.top, t)
                        let bottomShelf = a.bottom == b.bottom && stair(earlier.bottom, b.bottom, d)
                        if topShelf || bottomShelf { covered |= 15 }
                        let paired = b.top >= 0 && b.bottom >= 0 && t >= 0 && d >= 0
                        let shifted = paired && t != b.top && t - b.top == b.bottom - d
                        let narrowed = paired && t == b.top && d == b.bottom && a.top >= 0 && a.bottom >= 0 &&
                            b.top > a.top && b.bottom > a.bottom
                        if shifted { covered |= 1 }
                        if narrowed { covered |= 3 }
                        if channelStarts[column - 1] != nil || channelStarts[column - 2] != nil { covered |= 1 }
                        let gained = covered & ~before
                        var score = plan.score
                        if size != .xs {
                            if cutsExitShort(t, b.top, 0, column) || cutsExitShort(d, b.bottom, 1, column) {
                                score -= 4
                            }
                            let lowerEdge = b.bottom != a.bottom || earlier.bottom != a.bottom
                            let upperEdge = b.top != a.top || earlier.top != a.top
                            if b.top >= 0 && b.top != t && a.top != b.top && (a.top < 0 || lowerEdge) {
                                score -= 3
                            }
                            if b.bottom >= 0 && b.bottom != d && a.bottom != b.bottom && (a.bottom < 0 || upperEdge) {
                                score -= 3
                            }
                        }
                        // 優先讓兩面的退階落點續平，再依成圖幾何和實際重播驗證。
                        if shortDrop(from: a.top, onto: b.top, followedBy: t, speed: landingSpeeds[0][column]) {
                            score -= shortDropCost
                        }
                        if shortDrop(from: a.bottom, onto: b.bottom, followedBy: d, speed: landingSpeeds[1][column]) {
                            score -= shortDropCost
                        }
                        // 依實際網格檢查落點尾端；內面迎面階在外面是退階。
                        let topWall = b.top >= 0 && t > b.top, bottomWall = b.bottom >= 0 && d > b.bottom
                        let topDrops = blockedDrops[0][column], bottomDrops = blockedDrops[1][column]
                        if (b.top > t && topDrops.inner.contains(t)) ||
                            (b.bottom > d && bottomDrops.inner.contains(d)) ||
                            (topWall && topDrops.outer.contains(t)) ||
                            (bottomWall && bottomDrops.outer.contains(d)) {
                            score -= 3
                        }
                        for age in 0...3 where gained & (1 << age) != 0 {
                            let x = CGFloat((column - age) * 120)
                            score += Double(max(0, min(x + 120, finishStart) - max(x, runwayEnd)) / 120)
                        }
                        // 優先保留共用窗口，同分時少放迎面牆並保留大尺度深度。
                        if narrowed || shifted { score += 0.20 }
                        if topWall || bottomWall { score -= easyThreePlayer ? 0.65 : (avoidCompactWalls ? 0.45 : 0.12) }
                        if mainUpper[column] ? topWall : bottomWall { score -= mainWallCost + fastWallCost }
                        if stairTop || stairBottom || topShelf || bottomShelf {
                            score += 0.03 * Double(max(max(t, d), max(b.top, b.bottom)))
                            let preferredStair = preferUpper ? (stairTop || topShelf) : (stairBottom || bottomShelf)
                            if preferredStair { score += 0.01 }
                        }
                        // 雙欄階梯可同時保留覆蓋與落地緩衝；單欄階梯仍由實體碰撞判定。
                        if attempt % 3 == 1 && (topShelf || bottomShelf) { score += 0.15 }
                        let levels = Levels(top: t, bottom: d)
                        let window = Window(earlier: a, previous: b, last: levels, covered: covered)
                        if score > (next[window]?.score ?? -.infinity) {
                            next[window] = Plan(window: window, score: score, path: Path(plan.path, levels))
                        }
                    }
                }
            }
            plans = Array(next.values.sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                let a = $0.window, b = $1.window
                return [a.last.top, a.last.bottom, a.previous.top, a.previous.bottom, a.earlier.top, a.earlier.bottom,
                        a.covered]
                     .lexicographicallyPrecedes([b.last.top, b.last.bottom, b.previous.top, b.previous.bottom,
                                                b.earlier.top, b.earlier.bottom, b.covered])
            }.prefix(budget))
            guard !plans.isEmpty else { throw LevelError.invalid("地形窗口沒有足夠的局部淨空。") }
        }
        // 真正的覆蓋以成圖辨識；規劃分數只用來縮小候選集合。
        var best: (coverage: CGFloat, layout: TerrainLayout)?
        for plan in plans.prefix(size == .xs || height < 360 ? 32 : 12) {
            try checkBudget()
            var result = TerrainLayout()
            var path = plan.path
            for column in (firstColumn...lastColumn).reversed() {
                guard let node = path else { break }
                for (upper, level) in [(true, node.levels.top), (false, node.levels.bottom)] where level >= 0 {
                    let x = left(column, upper: upper)
                    result.cells.append(RailCell(left: x, upper: upper, depth: CGFloat(level) * step))
                }
                path = node.previous
            }
            for (column, upper) in channelStarts.sorted(by: { $0.key < $1.key }) {
                let inner = ((column + 1)...(column + 2)).map {
                    EditorObject(kind: .platform, position: CGPoint(x: left($0, upper: upper) + 60,
                                                                      y: upper ? 100 : height - 100))
                }
                result.channels += inner
                result.landings.append(OuterLanding(span: inner[0].bounds.union(inner[1].bounds), upper: upper))
            }
            let geometry = result.cells.map {
                EditorObject(kind: .platform, position: CGPoint(x: $0.left + 60,
                    y: $0.upper ? $0.depth + 20 : height - $0.depth - 20))
            }
            let hazards = obstacles.filter { $0.width == Self.tileSize }.map {
                EditorObject(kind: .hazard, position: CGPoint(x: $0.midX, y: $0.midY), size: Self.tileSize)
            }
            let bridges = landings.map {
                EditorObject(kind: .platform, position: CGPoint(x: $0.span.midX, y: $0.span.midY))
            }
            let playable = runwayEnd..<finishStart
            let sections = Self.terrainSections(in: geometry + result.channels + hazards + bridges,
                                                 height: height, playable: playable, parameters: parameters)
            if needsDeepStair && !sections.contains(where: { $0.towardBoundary == true && $0.stairDepth >= 100 }) {
                continue
            }
            let coverage = Self.horizontalCoverage(sections, within: playable)
            if coverage >= desiredCoverage + 0.02 { return result }
            if coverage > (best?.coverage ?? -1) { best = (coverage, result) }
        }
        guard let best else {
            throw LevelError.invalid("沒有足夠淨空安排 100 點以上的深入階梯。")
        }
        return best.layout
    }

    private struct HazardScene {
        let map: LevelDocument
        let rightLimit: CGFloat
        let viewportWidth: CGFloat
        let rules: [GameParameters]
        let stopped: () -> Bool

        func rails(upper: Bool) -> [EditorObject] {
            MapRecipe.outerRail(in: map.objects.filter(MapRecipe.isTrack), height: map.canvasHeight, upper: upper)
        }

        func continuousRail(from left: CGFloat, through right: CGFloat, upper: Bool) -> [EditorObject]? {
            let track = rails(upper: upper).filter { $0.bounds.minX < right && $0.bounds.maxX > left }
                .sorted { $0.bounds.minX < $1.bounds.minX }
            var end = left
            for tile in track {
                guard tile.bounds.minX <= end + MapRecipe.legacySeam + MapRecipe.edgeTolerance else { return nil }
                end = max(end, tile.bounds.maxX)
            }
            return end >= right - MapRecipe.edgeTolerance ? track : nil
        }

        func attached(_ run: RunSimulation, to bounds: CGRect, upper: Bool) -> Bool {
            let face = upper ? bounds.maxY : bounds.minY
            let edge = upper ? run.playerBounds.minY : run.playerBounds.maxY
            return run.status == .running && run.grounded && run.gravity == (upper ? -1 : 1) &&
                abs(edge - face) < MapRecipe.edgeTolerance &&
                RunSimulation.overlapsSupport(from: run.playerBounds.minX, to: run.playerBounds.maxX, bounds: bounds)
        }

        func onExitRail(_ run: RunSimulation, beyond edge: CGFloat, upper: Bool) -> Bool {
            let radius = RunSimulation.radius
            guard run.status == .running, run.grounded, run.playerBounds.minX >= edge,
                  let track = continuousRail(from: edge - radius, through: run.position.x, upper: upper)
            else { return false }
            return track.contains { attached(run, to: $0.bounds, upper: upper) }
        }

        func start(_ x: CGFloat, upper: Bool, on support: EditorObject? = nil,
                   rules: GameParameters) -> RunSimulation? {
            let radius = RunSimulation.radius
            guard let surface = support ?? rails(upper: upper).first(where: {
                $0.bounds.minX <= x && x < $0.bounds.maxX
            }) else { return nil }
            let y = upper ? surface.bounds.maxY + radius : surface.bounds.minY - radius
            return start(CGPoint(x: x, y: y), upper: upper, rules: rules)
        }

        func start(_ point: CGPoint, upper: Bool, rules: GameParameters) -> RunSimulation? {
            let radius = RunSimulation.radius
            let body = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
            guard !map.objects.contains(where: { $0.kind.isSolid && !body.intersection($0.bounds).isEmpty })
            else { return nil }
            return try? RunSimulation(level: map,
                                      start: .init(position: point, gravity: upper ? -1 : 1),
                                      initialViewportWidth: viewportWidth, parameters: rules, isCancelled: stopped)
        }

        func advance(_ run: inout RunSimulation, until done: (RunSimulation) -> Bool) -> Bool {
            for _ in 0..<480 {
                if stopped() || run.position.x >= rightLimit { return false }
                if done(run) { return true }
                if run.status != .running { return false }
                run.step(RunSimulation.tick)
            }
            return false
        }

        func bypass(_ span: CGRect, upper: Bool, rules: GameParameters) -> Bool {
            let entry = span.minX - 50
            guard continuousRail(from: entry, through: span.maxX + RunSimulation.radius, upper: upper) != nil,
                  var run = start(entry, upper: upper, rules: rules),
                  advance(&run, until: { onExitRail($0, beyond: span.maxX, upper: upper) }) else { return false }
            return continuousRail(from: entry, through: run.position.x, upper: upper) != nil
        }

        // 兩排的相向跑面都要能在重疊區翻轉落地，不能只靠外軌繞過。
        func canSwitchRows(_ first: CGRect, _ second: CGRect) -> Bool {
            let top = first.minY < second.minY ? first : second
            let bottom = first.minY < second.minY ? second : first
            let left = max(top.minX, bottom.minX)
            let right = min(top.maxX, bottom.maxX)
            let x = left + RunSimulation.radius + 2
            return rules.allSatisfy { parameters in
                [true, false].allSatisfy { fromTop in
                    let source = fromTop ? top : bottom
                    let target = fromTop ? bottom : top
                    let y = fromTop ? source.maxY + RunSimulation.radius : source.minY - RunSimulation.radius
                    guard var run = start(CGPoint(x: x, y: y), upper: fromTop, rules: parameters),
                          attached(run, to: source, upper: fromTop) else { return false }
                    run.flip()
                    return advance(&run) {
                        $0.isBlocked || $0.position.x >= right || attached($0, to: target, upper: !fromTop)
                    } && !run.isBlocked && run.position.x < right
                }
            }
        }

        func flipAcross(_ span: CGRect, fromUpper upper: Bool, rules: GameParameters) -> Bool {
            // 從缺口前仍可附著的外軌翻轉，不能靠撞到新圖案後再脫困。
            return stride(from: CGFloat(50), through: 210, by: 10).contains { lead in
                guard !stopped(), var run = start(span.minX - lead, upper: upper, rules: rules) else {
                    return false
                }
                run.flip()
                return advance(&run, until: { $0.isBlocked || onExitRail($0, beyond: span.maxX, upper: !upper) })
                    && !run.isBlocked
            }
        }

        // 翻過入口不代表落入內側柱階後仍可脫困。檢查每個可同時
        // 靠牆及附著的內側支撐面；方向鏡射時使用同一套碰撞判定。
        func escapesInnerWalls(of island: CGRect, upper: Bool, rules: GameParameters) -> Bool {
            let radius = RunSimulation.radius
            let solids = map.objects.filter { $0.kind.isSolid }.map(\.bounds)
            let innerFace = upper ? island.maxY : island.minY
            let supports = solids.filter {
                $0.maxX > island.minX && $0.minX < island.maxX &&
                    (upper ? $0.maxY >= innerFace : $0.minY <= innerFace)
            }
            for wall in solids where wall.minX > island.minX && wall.minX <= island.maxX {
                for support in supports {
                    if stopped() { return false }
                    let face = upper ? support.maxY : support.minY
                    let x = wall.minX - radius
                    guard RunSimulation.overlapsSupport(from: x - radius, to: x + radius, bounds: support)
                    else { continue }
                    let y = upper ? face + radius : face - radius
                    guard wall.minY < y + radius && wall.maxY > y - radius,
                          var run = start(CGPoint(x: x, y: y), upper: upper, rules: rules) else { continue }
                    run.flip()
                    guard advance(&run, until: { onExitRail($0, beyond: island.maxX, upper: !upper) }) else {
                        return false
                    }
                }
            }
            return true
        }

        func escapeBay(_ bounds: CGRect, top: Bool, rules: GameParameters, launchKind: EditorObjectKind?) -> Bool {
            let radius = RunSimulation.radius
            let mouth = top ? bounds.minY : bounds.maxY
            let slot = (bounds.minX + 40 + radius)...(bounds.minX + 80 - radius)
            let shelf = CGRect(x: bounds.minX + 40, y: top ? mouth + 40 : mouth - 80, width: 40, height: 40)
            let supports = map.objects.filter {
                $0.kind == .hazard && shelf.contains($0.bounds) &&
                    (top ? $0.bounds.minY == shelf.minY : $0.bounds.maxY == shelf.maxY)
            }.map(\.bounds)
            func attachedToShelf(_ run: RunSimulation) -> Bool {
                supports.contains { attached(run, to: $0, upper: !top) }
            }
            let initialSpeed = CGFloat(GameParameters.clamp(rules.playerSpeed, to: GameParameters.speedRange))
            let minimum = rules.distanceSpeed.baseSpeed(initial: initialSpeed, at: 0)
            let maximum = rules.runnerSpeedBound(through: map.dimensions.width)
            let padding = max(3, maximum * RunSimulation.tick)
            var reached = false
            for rail in rails(upper: top) {
                let face = top ? rail.bounds.maxY : rail.bounds.minY
                let clearance = (top ? mouth - face : face - mouth) - 2 * radius
                guard clearance > 0 else { continue }
                // 以口緣飛行時間縮小起跳搜尋範圍；實際進槽仍逐 tick 判定。
                let time = (sqrt(180 * 180 + 2 * RunSimulation.gravityAcceleration * clearance) - 180)
                    / RunSimulation.gravityAcceleration
                let left = max(rail.bounds.minX, slot.lowerBound - maximum * time - padding)
                let right = min(rail.bounds.maxX, slot.upperBound - minimum * time + padding)
                guard left <= right else { continue }
                var entry = self
                if let launchKind {
                    var fixture = map
                    // 只換入口跑道的材質，兩種速度都經正式碰撞取得，凹槽與鄰接幾何不變。
                    fixture.objects = map.objects.map {
                        guard MapRecipe.isTrack($0),
                              rail.bounds.insetBy(dx: -MapRecipe.edgeTolerance, dy: -MapRecipe.edgeTolerance)
                                  .contains($0.bounds) else { return $0 }
                        return EditorObject(id: $0.id, kind: launchKind, position: $0.position, size: $0.size)
                    }
                    entry = HazardScene(map: fixture, rightLimit: rightLimit, viewportWidth: viewportWidth,
                                        rules: self.rules, stopped: stopped)
                }
                for x in stride(from: left, through: right, by: 1) {
                    if stopped() { return false }
                    guard var run = entry.start(x, upper: top, on: rail, rules: rules) else { continue }
                    if launchKind == .speed && rules.boostIncrement > 0 && RunSimulation.boostCapacity(initial: initialSpeed) > 0 {
                        guard run.forwardState.bonusSpeed > 0 else { continue }
                    }
                    let normal = launchKind == .platform
                    guard !normal || run.forwardState.bonusSpeed == 0 else { continue }
                    run.flip()
                    for _ in 0..<120 {
                        if stopped() { return false }
                        run.step(RunSimulation.tick)
                        if run.status != .running || run.position.x > slot.upperBound + MapRecipe.edgeTolerance { break }
                        guard run.position.x >= slot.lowerBound - MapRecipe.edgeTolerance,
                               attachedToShelf(run) else {
                            if run.grounded { break }
                            continue
                        }
                        reached = true
                        // 從實際落點逐步檢查：立即翻與滑到右壁再翻都必須能回外軌。
                        for _ in 0..<16 {
                            var escape = run
                            escape.flip()
                            guard entry.advance(&escape, until: {
                                entry.onExitRail($0, beyond: bounds.maxX, upper: top)
                            }) else { return false }
                            if run.isBlocked { break }
                            run.step(RunSimulation.tick)
                            guard attachedToShelf(run) else { return false }
                        }
                        guard run.isBlocked else { return false }
                        break
                    }
                }
            }
            return reached
        }
    }

    private enum GapHazard: Equatable {
        case hole, platform, ordinaryStop, speedStop, stairs, column
    }

    private func validGapHazard(_ pattern: GapHazard, span: CGRect, upper: Bool,
                                added: [EditorObject], scene: HazardScene) -> Bool {
        let radius = RunSimulation.radius
        let height = scene.map.canvasHeight
        let edge = upper ? 0 : height
        guard let opposite = scene.continuousRail(from: span.minX - 50, through: span.maxX + radius,
                                                   upper: !upper) else { return false }
        // 外側加描時原浮台與內側柱不變；只對新形狀要求額外淨空，整個場景仍實測通過。
        let hazards = pattern == .stairs || pattern == .column ? added : scene.map.objects.filter {
            $0.kind == .hazard && $0.bounds.minX < span.maxX && $0.bounds.maxX > span.minX
        }
        guard opposite.allSatisfy({ track in
            hazards.allSatisfy {
                guard track.bounds.maxX > $0.bounds.minX - 2 * radius,
                      track.bounds.minX < $0.bounds.maxX + 2 * radius else { return true }
                return (upper ? track.bounds.minY - $0.bounds.maxY : $0.bounds.minY - track.bounds.maxY)
                    >= Self.channelClearance
            }
        }) else { return false }
        return scene.rules.allSatisfy { rules in
            guard scene.bypass(span, upper: !upper, rules: rules) else { return false }
            switch pattern {
            case .hole:
                guard var entering = scene.start(span.minX - 50, upper: upper, rules: rules) else { return false }
                return scene.advance(&entering) {
                    // 死因必須是從兩柱之間落出邊界，而非攝影機追上。
                    $0.status == .dead && abs($0.position.y - edge) < radius &&
                        $0.playerBounds.maxX > $0.visibleLeft &&
                        $0.position.x >= span.minX + 40 + radius &&
                        $0.position.x <= span.maxX - 40 - radius + Self.edgeTolerance
                }
            case .platform:
                // 從現有對側支撐翻入，必須真的附著在純危險物面上，才能翻回對側。
                return stride(from: CGFloat(48), through: 210, by: 6).contains { lead in
                    guard var run = scene.start(span.midX - lead, upper: !upper, rules: rules) else { return false }
                    run.flip()
                    guard scene.advance(&run, until: {
                        run in added.contains { scene.attached(run, to: $0.bounds, upper: upper) } &&
                             (span.minX..<span.maxX).contains(run.position.x)
                    }) else { return false }
                    run.flip()
                    return scene.advance(&run) { scene.onExitRail($0, beyond: span.maxX, upper: !upper) }
                }
            case .ordinaryStop, .speedStop:
                let x = span.minX + 16
                let supports = scene.map.objects.filter {
                    Self.isTrack($0) && span.contains($0.bounds) &&
                        (upper ? $0.bounds.maxY == span.maxY : $0.bounds.minY == span.minY)
                }
                guard let support = supports.first(where: { $0.bounds.minX <= x && x < $0.bounds.maxX }),
                      let approach = scene.start(x, upper: upper, on: support, rules: rules) else {
                    return false
                }
                var idle = approach
                let wall = span.maxX - 40
                guard scene.advance(&idle, until: {
                    run in run.isBlocked && supports.contains { scene.attached(run, to: $0.bounds, upper: upper) } &&
                        abs(run.playerBounds.maxX - wall) < Self.edgeTolerance
                }) else {
                    return false
                }
                var escape = approach
                escape.flip()
                for _ in 0..<480 {
                    guard !scene.stopped(), escape.status == .running, !escape.isBlocked,
                          escape.position.x < scene.rightLimit else { return false }
                    if scene.onExitRail(escape, beyond: span.maxX, upper: !upper) {
                        // 尾擋形成實際支線；到牆才翻也應能從支撐面離開。
                        idle.flip()
                        return scene.advance(&idle) {
                            scene.onExitRail($0, beyond: span.maxX, upper: !upper)
                        }
                    }
                    escape.step(RunSimulation.tick)
                }
                return false
            case .stairs, .column:
                return scene.flipAcross(span, fromUpper: upper, rules: rules) &&
                    scene.escapesInnerWalls(of: span, upper: upper, rules: rules)
            }
        }
    }

    // 白名單左邊界封實；P 的右下開口一路向右，H/A 的凹槽另驗證實際進出。
    private static let outlines: [(mask: HazardMask, baysAtTop: [Bool], rightShelf: Bool, enclosed: Bool)] = [
        (.init(["#.#", "###", "#.#"]), [true, false], false, false),   // H
        (.init(["###", "#.#", "###", "#.."]), [], true, true),        // P
        (.init(["###", "#.#", "###", "#.#"]), [false], false, true),  // A
        (.init(["###", "#.#", "###"]), [], false, true),
        (.init(["####", "#..#", "####"]), [], false, true)
    ]

    static func isSealedHazardPocket(at point: CGPoint, within bounds: CGRect, solids: [CGRect]) -> Bool {
        let radius = RunSimulation.radius
        // 角色碰撞盒是方形。以膨脹後的邊切分自由空間，沿共邊搜尋，避免用格點抽樣漏掉窄通道。
        let window = bounds.insetBy(dx: -2 * radius, dy: -2 * radius)
        let obstacles = solids.map { $0.insetBy(dx: -radius, dy: -radius) }.filter { $0.intersects(window) }
        let clipped = obstacles.map { $0.intersection(window) }
        func cuts(_ coordinates: [CGFloat]) -> [CGFloat] {
            let edges = Set(coordinates).sorted()
            // 也走切線：障礙恰好相隔一個角色寬時，不把可相切通過的孔誤判成封閉。
            return (edges + zip(edges, edges.dropFirst()).map { ($0 + $1) / 2 }).sorted()
        }
        let xs = cuts([window.minX, point.x, window.maxX] + clipped.flatMap { [$0.minX, $0.maxX] })
        let ys = cuts([window.minY, point.y, window.maxY] + clipped.flatMap { [$0.minY, $0.maxY] })
        func blocked(_ x: CGFloat, _ y: CGFloat) -> Bool {
            obstacles.contains { $0.minX < x && x < $0.maxX && $0.minY < y && y < $0.maxY }
        }
        guard window.contains(point), !blocked(point.x, point.y),
              let x = xs.firstIndex(of: point.x), let y = ys.firstIndex(of: point.y) else { return false }
        let columns = xs.count
        let rows = ys.count
        var pending = [y * columns + x]
        var visited = Set(pending)
        while let cell = pending.popLast() {
            let column = cell % columns, row = cell / columns
            if blocked(xs[column], ys[row]) { continue }
            if column == 0 || row == 0 || column == columns - 1 || row == rows - 1 { return false }
            for neighbor in [cell - 1, cell + 1, cell - columns, cell + columns] {
                if visited.insert(neighbor).inserted { pending.append(neighbor) }
            }
        }
        return true
    }

    private func validOutline(_ bounds: CGRect, baysAtTop: [Bool], rightShelf: Bool, enclosed: Bool,
                              scene: HazardScene) -> Bool {
        let radius = RunSimulation.radius
        if enclosed {
            let hole = CGPoint(x: bounds.midX, y: bounds.minY + 60)
            guard Self.isSealedHazardPocket(at: hole, within: bounds,
                solids: scene.map.objects.filter { $0.kind.isSolid }.map(\.bounds)) else { return false }
        }
        return scene.rules.allSatisfy { rules in
            guard scene.bypass(bounds, upper: true, rules: rules),
                  scene.bypass(bounds, upper: false, rules: rules) else { return false }
            if rightShelf {
                let point = CGPoint(x: bounds.midX, y: bounds.maxY - 40 + radius)
                guard var run = scene.start(point, upper: true, rules: rules),
                      scene.advance(&run, until: { $0.status == .running && $0.position.x >= bounds.maxX + radius })
                else { return false }
            }
            return baysAtTop.allSatisfy { top in
                let launchKinds: [EditorObjectKind?] = [nil, .platform, .speed]
                return launchKinds.allSatisfy { kind in
                    scene.escapeBay(bounds, top: top, rules: rules, launchKind: kind)
                }
            }
        }
    }

    private struct Placement {
        let x: CGFloat
        let added: [EditorObject]
        let removed: [EditorObject]
        let chute: DeadBranchAnalyzer.BoundaryChute?
        let validate: (HazardScene) -> Bool
    }

    private func diversifiedTerrain<R: RandomNumberGenerator>(in base: LevelDocument, sites: [HazardSite],
                                     outerLandings: [OuterLanding], runs: [VerifiedRun], parameters: GameParameters,
                                     baseScan: LowToleranceScan,
                                     viewport: CGSize, deadline: TimeInterval, using rng: inout R)
        -> (map: LevelDocument, runs: [VerifiedRun]) {
        // XS 的 2～4 個缺口留給難度與換線；矮圖則保留依高度上限調整過的短遮罩。
        let decoratesHazards = size != .xs && base.canvasHeight >= 360
        let fillsLongMap = size == .large || size == .extraLarge
        func stopped() -> Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }
        var placementDeadline = ProcessInfo.processInfo.systemUptime
        func placementStopped() -> Bool { stopped() || ProcessInfo.processInfo.systemUptime >= placementDeadline }
        // 不重新搜尋通關路線。先保留所有已重播見證沿途佔用的空間，再驗證修改後的地圖。
        var occupied: [Int: [CGRect]] = [:]
        for verified in runs {
            guard let initial = try? RunSimulation(level: base, start: verified.start,
                                                  initialViewportWidth: viewport.width, parameters: verified.rules,
                                                  isCancelled: stopped) else { return (base, runs) }
            for witness in verified.witnesses {
                var run = initial
                var swept: [Int: CGRect] = [:]
                var flips = witness.flipTicks.makeIterator()
                var next = flips.next()
                for tick in 0..<witness.finishTick {
                    if stopped() { return (base, runs) }
                    if next == tick { run.flip(); next = flips.next() }
                    let old = run.playerBounds
                    run.step(RunSimulation.tick)
                    let body = old.union(run.playerBounds).insetBy(dx: -0.02, dy: -0.02)
                    for column in Int(floor(body.minX / 40))...Int(floor(body.maxX / 40)) {
                        swept[column] = swept[column].map { $0.union(body) } ?? body
                    }
                }
                for (column, body) in swept { occupied[column, default: []].append(body) }
            }
        }

        let height = base.canvasHeight
        // 補齊跑面後最後一塊可能位於起跑區，生成範圍以真正的終點為準。
        guard let finish = base.objects.first(where: { $0.kind == .finish })?.position.x else { return (base, runs) }
        let startX = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        let left = startX + RunSimulation.startRunwayDistance
        let playable = left..<(finish - Self.finishRunway)
        let baseSections = Self.terrainSections(in: base.objects, height: height, playable: playable, parameters: parameters)
        let terrainKinds = Set(baseSections.map(\.terrain))
        let stairDepths = baseSections.reduce(into: [Bool: CGFloat]()) { depths, section in
            if let direction = section.towardBoundary {
                depths[direction] = max(depths[direction, default: 0], section.stairDepth)
            }
        }
        let minimumCoverage: CGFloat = difficulty == .hard ? 0.8 : (difficulty == .normal ? 0.7 : 0)
        let rules = runs.reduce(into: [GameParameters]()) { rules, run in
            if !rules.contains(run.rules) { rules.append(run.rules) }
        }
        var map = base
        let policy = DeadBranchPolicy(size: size, difficulty: difficulty)
        let lowTolerance = LowTolerancePolicy(size: size, difficulty: difficulty)
        var verifiedScan = baseScan
        var scan = baseScan
        var verified = base
        var verifiedRuns = runs
        var accepted: [Placement] = []
        var pending: [Placement] = []
        func touchesWitness(_ bounds: CGRect) -> Bool {
            return (Int(floor(bounds.minX / 40))...Int(floor(bounds.maxX / 40))).contains { column in
                occupied[column, default: []].contains { $0.intersects(bounds) }
            }
        }
        func scene(in source: LevelDocument, at x: CGFloat, stopped: @escaping () -> Bool) -> HazardScene {
            var local = source
            local.objects = source.objects.filter { $0.kind.isSolid && abs($0.position.x - x) < 420 }
            return HazardScene(map: local, rightLimit: x + 330, viewportWidth: viewport.width,
                               rules: rules, stopped: stopped)
        }
        func preservesTerrain(_ objects: [EditorObject]) -> Bool {
            let remaining = Self.terrainSections(in: objects, height: height, playable: playable, parameters: parameters)
            return terrainKinds.isSubset(of: Set(remaining.map(\.terrain))) &&
                stairDepths.allSatisfy { direction, depth in
                    remaining.contains { $0.towardBoundary == direction && $0.stairDepth >= depth - Self.edgeTolerance }
                } &&
                Self.horizontalCoverage(remaining, within: playable) >= minimumCoverage
        }
        func provesChutes(_ branches: Set<DeadBranchAnalyzer.BoundaryChute>, in trial: LevelDocument,
                          stopped: () -> Bool) -> Bool {
            guard policy.permits(branches, startX: startX) else { return false }
            var missing = branches
            for verified in runs where !missing.isEmpty {
                guard !stopped(),
                      let initial = try? RunSimulation(level: trial, start: verified.start,
                                                       initialViewportWidth: viewport.width,
                                                       parameters: verified.rules, isCancelled: stopped)
                else { return false }
                for witness in verified.witnesses where !missing.isEmpty {
                    missing.subtract(DeadBranchAnalyzer.witnessedChutes(missing, from: initial,
                                                                        witness: witness, stopped: stopped))
                }
            }
            return missing.isEmpty
        }
        func propose(_ added: [EditorObject], removing removed: [EditorObject] = [], at x: CGFloat,
                     retiling: Bool = false,
                     chute: DeadBranchAnalyzer.BoundaryChute? = nil,
                     deferMiddleChecks: Bool = false,
                     validate: @escaping (HazardScene) -> Bool) -> Bool {
            func matches(_ tile: EditorObject, in others: [EditorObject]) -> Bool {
                others.contains { $0.kind == tile.kind && $0.bounds == tile.bounds }
            }
            // 只有危險物遮罩等寬換掉普通平台時，才放行材質重鋪；其他改動仍避開見證。
            // 即使同樣無加速，接縫及分路判讀仍要通過正式重播。
            let changed = removed.filter { !(retiling && Self.isTrack($0)) && !matches($0, in: added) } +
                added.filter { !retiling && !matches($0, in: removed) }
            guard !placementStopped(), chute != nil || !changed.contains(where: { touchesWitness($0.bounds) }),
                   added.allSatisfy({
                       let b = $0.bounds
                       // 只有經入口／配額驗證的遮罩能觸碰外界；其餘造型走內側的檢查。
                       return b.minX >= playable.lowerBound && b.maxX <= playable.upperBound &&
                           (chute == nil ? b.minY > 0 && b.maxY < height : b.minY >= 0 && b.maxY <= height)
                  }) else { return false }
            let ids = Set(removed.map(\.id))
            let objects = ids.isEmpty ? map.objects : map.objects.filter { !ids.contains($0.id) }
            let nearby = objects.filter { $0.kind.isSolid && abs($0.position.x - x) < 420 }
            guard added.allSatisfy({ tile in
                !nearby.contains { !tile.bounds.intersection($0.bounds).isEmpty }
            }) else { return false }
            var trial = map
            trial.objects = objects + added
            // 長圖的純新增浮台先做局部檢查；整圖配額、既有造型與通關重播由 commit 一起驗證。
            if deferMiddleChecks {
                guard validate(scene(in: trial, at: x, stopped: placementStopped)), !placementStopped() else { return false }
                scan.update(adding: added, removing: [])
                guard lowTolerance.permits(scan.sections, startX: startX) else {
                    scan.update(adding: [], removing: added)
                    return false
                }
                map = trial
                pending.append(Placement(x: x, added: added, removed: [], chute: nil, validate: validate))
                return true
            }
            var chutes = Set((accepted + pending).compactMap(\.chute))
            if let chute { chutes.insert(chute) }
            guard difficulty.acceptsTrackComponents(in: trial.objects),
                   Self.validatesOuterLandings(outerLandings, in: trial, parameters: parameters, stopped: placementStopped),
                   policy.permits(chutes, startX: startX),
                   DeadBranchAnalyzer.coversBoundaryHazards(in: trial, with: chutes, stopped: placementStopped),
                   validate(scene(in: trial, at: x, stopped: placementStopped)),
                  preservesTerrain(trial.objects),
                  (accepted + pending).allSatisfy({ previous in
                      abs(previous.x - x) >= 540 ||
                          previous.validate(scene(in: trial, at: previous.x, stopped: placementStopped))
                  }), !placementStopped() else { return false }
            if let chute, !provesChutes([chute], in: trial, stopped: placementStopped) { return false }
            guard !placementStopped() else { return false }
            scan.update(adding: added, removing: removed)
            guard lowTolerance.permits(scan.sections, startX: startX), !placementStopped() else {
                scan.update(adding: removed, removing: added)
                return false
            }
            map = trial
            pending.append(Placement(x: x, added: added, removed: removed, chute: chute, validate: validate))
            return true
        }

        // 驗證一批後即保留該版本。批次不相容時切開重播，後來的圖案不能撤銷已驗證的圖案。
        func commit(_ placements: ArraySlice<Placement>, by end: TimeInterval) {
            func expired() -> Bool { stopped() || ProcessInfo.processInfo.systemUptime >= end }
            guard !placements.isEmpty, !expired() else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let batchEnd = placements.count == 1 ? end : now + (end - now) * 0.6
            func stoppedBatch() -> Bool { expired() || ProcessInfo.processInfo.systemUptime >= batchEnd }
            let ids = Set(placements.flatMap { $0.removed.map(\.id) })
            var trial = verified
            trial.objects = trial.objects.filter { !ids.contains($0.id) } + placements.flatMap(\.added)
            let affected = accepted.filter { previous in
                placements.contains { abs($0.x - previous.x) < 540 }
            } + Array(placements)
            let chutes = Set(accepted.compactMap(\.chute) + placements.compactMap(\.chute))
            var trialScan = verifiedScan
            trialScan.update(adding: placements.flatMap(\.added), removing: placements.flatMap(\.removed))
            // 較早的改動也可能破壞進槽的起跑前綴；每次提交都用整張候選圖重證入口。
            if difficulty.acceptsTrackComponents(in: trial.objects), policy.permits(chutes, startX: startX),
                lowTolerance.permits(trialScan.sections, startX: startX),
               DeadBranchAnalyzer.coversBoundaryHazards(in: trial, with: chutes, stopped: stoppedBatch),
                Self.validatesOuterLandings(outerLandings, in: trial, parameters: parameters, stopped: stoppedBatch),
                affected.allSatisfy({
                !stoppedBatch() && $0.validate(scene(in: trial, at: $0.x, stopped: stoppedBatch))
            }), preservesTerrain(trial.objects),
               let replayed = try? verifyTerrainVariant(trial, runs: runs, chutes: chutes, viewport: viewport,
                                                        stopped: stoppedBatch), !stoppedBatch() {
                verified = trial
                verifiedScan = trialScan
                verifiedRuns = replayed
                accepted.append(contentsOf: placements)
            } else if placements.count > 1 {
                let middle = placements.index(placements.startIndex, offsetBy: placements.count / 2)
                let splitTime = ProcessInfo.processInfo.systemUptime
                commit(placements[..<middle], by: splitTime + (end - splitTime) / 2)
                commit(placements[middle...], by: end)
            }
        }

        let gapStart = ProcessInfo.processInfo.systemUptime
        let gapEnd = gapStart + (deadline - gapStart) * 0.45
        placementDeadline = gapStart + (gapEnd - gapStart) / 2
        let patterns: [(GapHazard, Bool?)] = [
            (.hole, true), (.hole, false),
            (.speedStop, nil), (.ordinaryStop, nil), (.platform, nil), (.stairs, true), (.stairs, false),
            (.column, true), (.column, false)
        ]
        var used = Set<Int>()
        for (pattern, side) in patterns where decoratesHazards {
            if pattern == .hole && policy.maximumCount == 0 { continue }
            for index in sites.indices {
                if placementStopped() { break }
                let site = sites[index]
                guard !used.contains(index), side == nil || side == site.upper else { continue }
                let bounds = site.span
                let depth = site.upper ? bounds.minY : height - bounds.maxY
                var removed = Array(base.objects[site.hazards])
                let choices: [(mask: HazardMask, origin: CGFloat, removed: [EditorObject])]
                var chute: DeadBranchAnalyzer.BoundaryChute?
                switch pattern {
                case .hole:
                    let branch = DeadBranchAnalyzer.BoundaryChute(left: bounds.minX, upper: site.upper)
                    guard branch.entryX - startX >= DeadBranchPolicy.minimumDistance else { continue }
                    chute = branch
                    // 兩柱之間的外軌原本就是空的；浮台在孔底之外，不必移除見證可能踩到的面。
                    choices = [(.init(["#.#", "..#"]), 0, [])]
                case .platform:
                    guard site.kind == .platform else { continue }
                    removed += base.objects[site.supports]
                    choices = [(.init(["###"]), depth, removed)]
                case .ordinaryStop, .speedStop:
                    guard site.kind == (pattern == .speedStop ? .speed : .platform) else { continue }
                    choices = [
                        (.init(heights: [0, 0, 2]), depth + bounds.height, removed),
                        (.init(heights: [0, 0, 1]), depth + bounds.height, removed)
                    ]
                case .stairs, .column:
                    let mask = HazardMask(heights: pattern == .stairs ? [1, 2, 3] : [0, 2, 0])
                    // 不在浮台外側加造型：浮台與上升階梯可能夾住沿外側落下的角色。
                    // 改在內側；20 點造型縫比角色窄，仍不能形成可進入的支線。
                    choices = [(mask, depth + 60, removed), (mask, depth + 40, removed)]
                }
                guard choices.contains(where: { choice in
                    let added = choice.mask.tiles(left: bounds.minX, depth: choice.origin, height: height, upper: site.upper)
                    return propose(added, removing: choice.removed, at: bounds.midX,
                                   retiling: pattern == .platform, chute: chute) {
                        self.validGapHazard(pattern, span: bounds, upper: site.upper, added: added, scene: $0)
                    }
                }) else { continue }
                used.insert(index)
                break
            }
        }
        commit(pending[...], by: gapEnd)
        pending.removeAll()
        map = verified
        scan = verifiedScan

        let middleBudget: TimeInterval = switch size {
        case .xs: 0.8
        case .small, .medium: 3
        case .large, .extraLarge: 6
        }
        let now = ProcessInfo.processInfo.systemUptime
        // 長圖從造型階段保留原有中排時額，避免被字形用完；存點預留不動。
        let middleReserve = fillsLongMap ? min(middleBudget, max(0, deadline - now) / 2) : 0
        let outlineEnd = deadline - middleReserve
        placementDeadline = now + (outlineEnd - now) * 0.55
        // 每個字形至多一組；逐欄尋找，遇到既有支撐或見證時換位置，不裁切圖案。
        var missing = decoratesHazards ? Array(Self.outlines.indices) : []
        let firstOutline = ceil((left + 80) / 120) * 120
        for x in stride(from: firstOutline, to: playable.upperBound - 200, by: 120) {
            if missing.isEmpty || placementStopped() { break }
            for index in missing {
                let outline = Self.outlines[index]
                let placed = [CGFloat(0), -20, 20, -40, 40].contains { offset in
                    let bounds = CGRect(x: x, y: (height - outline.mask.height) / 2 + offset,
                                        width: outline.mask.width, height: outline.mask.height)
                    let room = bounds.insetBy(dx: -2 * RunSimulation.radius, dy: -Self.channelClearance)
                    guard !placementStopped(), room.minY >= 0, room.maxY <= height,
                          !map.objects.contains(where: { $0.kind.isSolid && !$0.bounds.intersection(room).isEmpty })
                    else { return false }
                    let added = outline.mask.tiles(left: x, depth: bounds.minY, height: height)
                    return propose(added, at: bounds.midX) {
                        self.validOutline(bounds, baysAtTop: outline.baysAtTop, rightShelf: outline.rightShelf,
                                          enclosed: outline.enclosed, scene: $0)
                    }
                }
                guard placed else { continue }
                missing.removeAll { $0 == index }
                break
            }
        }
        commit(pending[...], by: outlineEnd)
        pending.removeAll()
        map = verified
        scan = verifiedScan

        // 先保留原有危險物造型及 #29 支線。中間地形可獨立回退，且不使用存點的預留時間。
        let middleStart = ProcessInfo.processInfo.systemUptime
        let middleEnd = min(deadline, middleStart + middleBudget)
        placementDeadline = middleStart + min(1.5, (middleEnd - middleStart) / 2)
        let middlePlacementEnd = placementDeadline
        let short = size == .xs || height < 360
        let maximumRows: Int = switch size {
        case .xs: 1
        case .small: 2
        case .medium: 3
        case .large: 4
        case .extraLarge: 5
        }
        let maximumLength = short ? 3 : min(6, difficulty.maximumTrackComponent)
        let rowLimit = short ? min(2, maximumRows) : maximumRows
        var byColumn: [Int: [CGRect]] = [:]
        for object in verified.objects where object.kind.isSolid {
            if placementStopped() { break }
            let b = object.bounds
            for column in Int(floor(b.minX / 120))...Int(floor(b.maxX / 120)) {
                byColumn[column, default: []].append(b)
            }
        }
        let radius = RunSimulation.radius
        let first = Int(ceil((playable.lowerBound + 2 * radius) / Self.tileSize))
        let verticalOffsets = short && !fillsLongMap ? -5...5 : -8...8
        let existingTrackIDs = fillsLongMap ? Set(verified.objects.filter(Self.isTrack).map(\.id)) : []
        // 僅供中間地形：乘法高位近似均勻映射，每次只取一次亂數，恆零來源也不會拒絕重抽。
        // 各選項的來源數量至多差一；起跑與既有亂數邏輯維持不變。
        func middleChoice(in range: ClosedRange<Int>, using rng: inout R) -> Int {
            let count = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(rng.next().multipliedFullWidth(by: count).high)
        }
        // 與 witnessedChutes 的翻入範圍一致，連同玩家半徑保留支線入口。
        let entrances = accepted.compactMap(\.chute).map {
            ($0.left - 300 - radius)...($0.left + 80 + radius)
        }
        typealias MiddleRow = (span: CGRect, ids: Set<UUID>)
        func placeMiddleRow(at x: CGFloat, count: Int, pairedWith pair: MiddleRow?,
                            within gap: CGRect? = nil, using rng: inout R) -> MiddleRow? {
            let partner = pair != nil
            let width = CGFloat(count) * Self.trackWidth
            guard !placementStopped(), x >= playable.lowerBound + 2 * radius,
                  x + width <= playable.upperBound - 2 * radius,
                  !entrances.contains(where: { $0.overlaps(x...(x + width)) }) else { return nil }
            let stopAbove = !fillsLongMap && Bool.random(using: &rng)
            let hasStop = !fillsLongMap && !partner && Bool.random(using: &rng) && height >= 360
            let stopOffset = stopAbove ? -Self.tileSize : Self.tileSize
            var nearby = (Int(floor((x - 2 * radius) / 120))...Int(floor((x + width + 2 * radius) / 120)))
                .flatMap { byColumn[$0, default: []] }
            if partner && !fillsLongMap {
                nearby += pending.flatMap { $0.added.map(\.bounds) }
            }
            // 只針對尾擋保留額外淨空，不讓這一塊限制整排的可用高度。
            let slots = verticalOffsets.compactMap { offset -> (span: CGRect, room: CGRect, stopRoom: CGRect)? in
                let span = CGRect(x: x, y: height / 2 + CGFloat(offset) * 10 - Self.tileSize / 2,
                                  width: width, height: Self.tileSize)
                let stopBounds = CGRect(x: span.maxX - Self.tileSize, y: span.minY + stopOffset,
                                        width: Self.tileSize, height: Self.tileSize)
                if let gap {
                    guard gap.contains(span), !hasStop || gap.contains(stopBounds) else { return nil }
                }
                guard !touchesWitness(span), !hasStop || !touchesWitness(stopBounds) else { return nil }
                let room = span.insetBy(dx: -2 * radius, dy: -Self.channelClearance)
                let stopRoom = hasStop ? stopBounds.insetBy(dx: -2 * radius, dy: -Self.channelClearance) : room
                guard min(room.minY, stopRoom.minY) >= 0, max(room.maxY, stopRoom.maxY) <= height,
                      !nearby.contains(where: {
                          !$0.intersection(room).isEmpty || !$0.intersection(stopRoom).isEmpty
                      }) else { return nil }
                return (span, room, stopRoom)
            }
            guard !slots.isEmpty else { return nil }
            let orderedSlots = fillsLongMap ? slots.sorted {
                let center = pair?.span.midY ?? height / 2
                return abs($0.span.midY - center) < abs($1.span.midY - center)
            } : [slots[middleChoice(in: 0...(slots.count - 1), using: &rng)]]
            let material = fillsLongMap ? 2 : middleChoice(in: 0...2, using: &rng)
            let mixedAt = middleChoice(in: 1...(count - 1), using: &rng)
            let speedFirst = Bool.random(using: &rng)
            for (span, room, stopRoom) in orderedSlots {
                if placementStopped() { return nil }
                if let pair, fillsLongMap, abs(span.midY - pair.span.midY) > 90 { break }
                let stop = hasStop ? EditorObject(kind: .hazard,
                    position: CGPoint(x: span.maxX - Self.tileSize / 2, y: span.midY + stopOffset),
                    size: Self.tileSize) : nil
                let row = (0..<count).map { index in
                    let fast = material == 1 || (material == 2 && (index < mixedAt) == speedFirst)
                    return EditorObject(kind: fast ? .speed : .platform,
                        position: CGPoint(x: x + (CGFloat(index) + 0.5) * Self.trackWidth, y: span.midY), size: Self.tileSize)
                }
                let added = row + (stop.map { [$0] } ?? [])
                let ids = Set(added.map(\.id))
                let placed = propose(added, at: span.midX, deferMiddleChecks: fillsLongMap) { scene in
                    let neighbors = scene.map.objects.filter { !ids.contains($0.id) }
                    guard !neighbors.contains(where: {
                        !$0.bounds.intersection(room).isEmpty || !$0.bounds.intersection(stopRoom).isEmpty
                    }) else { return false }
                    // 上下兩側都須有現存跑面；短接縫可以跨過，缺欄不能拿新浮台冒充外軌。
                    for upper in [true, false] {
                        let tracks = neighbors.filter { tile in
                            let b = tile.bounds
                            return Self.isTrack(tile) && (!fillsLongMap || existingTrackIDs.contains(tile.id)) &&
                                (upper ? b.maxY <= room.minY : b.minY >= room.maxY)
                        }
                        let rail = Self.outerRail(in: tracks, height: height, upper: upper)
                        var edge = span.minX
                        for tile in rail where tile.bounds.maxX > edge {
                            guard tile.bounds.minX <= edge + Self.legacySeam + Self.edgeTolerance else { break }
                            edge = tile.bounds.maxX
                        }
                        guard edge >= span.maxX - Self.edgeTolerance else { return false }
                    }
                    if let pair {
                        // 批次拆開回退時，第四排只能保留在原先搭配的第三排仍完整的情況。
                        guard pair.ids.isSubset(of: Set(neighbors.map(\.id))),
                              scene.canSwitchRows(pair.span, span) else { return false }
                    }
                    if fillsLongMap, let support = row.first {
                        return scene.rules.allSatisfy { rules in
                            [true, false].allSatisfy { upper in
                                guard var run = scene.start(support.position.x, upper: upper, on: support, rules: rules)
                                else { return false }
                                run.step(RunSimulation.tick)
                                return !run.isBlocked && scene.attached(run, to: span, upper: upper)
                            }
                        }
                    }
                    guard stop != nil, let support = row.last else { return true }
                    // 尾擋只伸出一面。以實際材質滑到擋塊，從已卡住的狀態翻離。
                    let approachX = support.bounds.minX + radius + 2
                    return scene.rules.allSatisfy { rules in
                        guard var run = scene.start(approachX, upper: !stopAbove, on: support, rules: rules),
                              scene.advance(&run, until: { $0.isBlocked }),
                              scene.attached(run, to: support.bounds, upper: !stopAbove) else { return false }
                        run.flip()
                        return scene.advance(&run, until: { $0.playerBounds.minX >= span.maxX }) &&
                            !run.isBlocked && run.status == .running
                    }
                }
                if placed {
                    if fillsLongMap {
                        for bounds in added.map(\.bounds) {
                            for column in Int(floor(bounds.minX / 120))...Int(floor(bounds.maxX / 120)) {
                                byColumn[column, default: []].append(bounds)
                            }
                        }
                    }
                    return (span, Set(row.map(\.id)))
                }
            }
            return nil
        }

        if fillsLongMap {
            // 每段先找一組第三排。每輪掃過全圖，再往段內兩側找空位。
            let sectionWidth = 1440 / Int(Self.tileSize)
            let last = Int(floor((playable.upperBound - 2 * radius) / Self.tileSize))
            let sections = Array(stride(from: first, to: last, by: sectionWidth))
            let phase = middleChoice(in: 0...2, using: &rng)
            var bases: [Int: MiddleRow] = [:]
            placementDeadline = middleStart + (middlePlacementEnd - middleStart) * 0.75
            for offset in [0, -6, 6, -12, 12, -18, 18, -24, 24, -30, 30] {
                if placementStopped() { break }
                for (index, lower) in sections.enumerated() where bases[index] == nil {
                    if placementStopped() { break }
                    let upper = min(lower + sectionWidth, last)
                    let preferred = 2 + (index + phase) % 3
                    for count in stride(from: preferred, through: 2, by: -1) {
                        let width = count * Int(Self.trackWidth / Self.tileSize)
                        let column = (lower + upper - width) / 2 + offset
                        guard column >= lower + 3, column + width <= upper - 3 else { continue }
                        if let row = placeMiddleRow(at: CGFloat(column) * Self.tileSize, count: count,
                                                    pairedWith: nil, using: &rng) {
                            bases[index] = row
                            break
                        }
                    }
                }
            }
            placementDeadline = middlePlacementEnd
            for index in sections.indices {
                if placementStopped() { break }
                guard let base = bases[index] else { continue }
                // 兩格底座向左擴成三格，確保錯位後仍有兩格可翻轉。
                let count = max(3, Int(base.span.width / Self.trackWidth))
                let direction: CGFloat = index.isMultiple(of: 2) ? 1 : -1
                for offset in [direction, -direction] {
                    let x = base.span.minX + offset * Self.tileSize
                    guard base.span.maxX - x >= 2 * Self.trackWidth else { continue }
                    if placeMiddleRow(at: x, count: count, pairedWith: base, using: &rng) != nil { break }
                }
            }
        } else {
            var bases: [MiddleRow] = []
            let attempts = short ? 128 : 192
            var extraRows = 0
            for attempt in 0..<(attempts + (short ? 0 : rowLimit)) {
                if placementStopped() || extraRows == 2 { break }
                if attempt >= attempts {
                    let index = attempt - attempts
                    guard index < bases.count else { break }
                    let base = bases[index]
                    let count = base.span.width >= 3 * Self.trackWidth ? 2 : 3
                    let x = base.span.minX + (count == 2 ? Self.trackWidth : -Self.trackWidth)
                    if placeMiddleRow(at: x, count: count, pairedWith: base, using: &rng) != nil { extraRows += 1 }
                } else {
                    if bases.count == rowLimit { continue }
                    let count = middleChoice(in: 2...maximumLength, using: &rng)
                    let last = Int(floor((playable.upperBound - CGFloat(count) * Self.trackWidth - 2 * radius) / Self.tileSize))
                    guard last >= first else { continue }
                    let x = CGFloat(middleChoice(in: first...last, using: &rng)) * Self.tileSize
                    let center = x + CGFloat(count) * Self.trackWidth / 2
                    guard bases.allSatisfy({ abs($0.span.midX - center) >= 540 }) else { continue }
                    if let row = placeMiddleRow(at: x, count: count, pairedWith: nil, using: &rng) { bases.append(row) }
                }
            }
        }
        // 原中排安排完才取新樣本；補位不受舊排數上限限制，每個不重疊窗只抽一次。
        let windowWidth: CGFloat = 120
        // 每個候選窗互不重疊，補位不會伸入下一窗。索引既有地形避免 XL 反覆掃全圖。
        var windows: [Int: [EditorObject]] = [:]
        for object in map.objects where object.kind.isSolid {
            if placementStopped() { break }
            let bounds = object.bounds
            for index in Int(floor(bounds.minX / windowWidth))..<Int(ceil(bounds.maxX / windowWidth)) {
                windows[index, default: []].append(object)
            }
        }
        let firstWindow = ceil((playable.lowerBound + 2 * radius) / windowWidth) * windowWidth
        for x in stride(from: firstWindow, through: playable.upperBound - 2 * radius - windowWidth,
                        by: windowWidth) {
            if placementStopped() { break }
            let solids = windows[Int(x / windowWidth), default: []]
            let tracks = solids.filter(Self.isTrack)
            func coversWindow(_ tiles: [EditorObject]) -> Bool {
                var edge = x
                for tile in tiles.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
                    let bounds = tile.bounds
                    guard bounds.minX <= edge else { return false }
                    edge = max(edge, bounds.maxX)
                    if edge >= x + windowWidth { return true }
                }
                return false
            }
            // 以朝內實際面求淨空；整窗必須有上下跑面，不能跨過 #44 真缺口。
            let gap = Set(tracks.map { $0.bounds.maxY }).sorted().compactMap { top -> CGRect? in
                guard let bottom = tracks.map({ $0.bounds.minY }).filter({ $0 > top }).min(),
                      bottom - top > 300,
                      coversWindow(tracks.filter { $0.bounds.maxY <= top }),
                      coversWindow(tracks.filter { $0.bounds.minY >= bottom }) else { return nil }
                let room = CGRect(x: x, y: top, width: windowWidth, height: bottom - top)
                return solids.contains(where: { !$0.bounds.intersection(room).isEmpty }) ? nil : room
            }.first
            guard let gap, Self.shouldFillMiddle(clearance: gap.height, roll: rng.next()) else { continue }
            _ = placeMiddleRow(at: x, count: 2, pairedWith: nil, within: gap, using: &rng)
        }
        // 單一浮台可能遮掉既有通道。先用幾何檢查拆出衝突，避免反覆整圖重播耗盡第四排的驗證時間。
        if fillsLongMap, !pending.isEmpty, !preservesTerrain(map.objects) {
            var kept: [Placement] = []
            var compatible = verified
            func retainCompatible(_ batch: ArraySlice<Placement>) {
                func expired() -> Bool { stopped() || ProcessInfo.processInfo.systemUptime >= middleEnd }
                guard !batch.isEmpty, !expired() else { return }
                var trial = compatible
                trial.objects += batch.flatMap(\.added)
                if preservesTerrain(trial.objects) && batch.allSatisfy({ item in
                    !expired() && item.validate(scene(in: trial, at: item.x, stopped: expired))
                }) {
                    compatible = trial
                    kept.append(contentsOf: batch)
                } else if batch.count > 1 {
                    retainCompatible(batch.prefix(batch.count / 2))
                    retainCompatible(batch.dropFirst(batch.count / 2))
                }
            }
            retainCompatible(pending[...])
            pending = kept
        }
        commit(pending[...], by: middleEnd)
        return (verified, verifiedRuns)
    }

    private func verifyTerrainVariant(_ map: LevelDocument, runs: [VerifiedRun],
                                     chutes: Set<DeadBranchAnalyzer.BoundaryChute>, viewport: CGSize,
                                     stopped: () -> Bool) throws -> [VerifiedRun]? {
        let width = viewport.width
        let startX = LevelDocument.centeredStartX(viewportWidth: width)
        try map.validateForPlay(startX: startX, isCancelled: stopped)
        let starts = try map.startConfigurations(x: startX, isCancelled: stopped)
        guard starts.count == players else { return nil }
        var replayed: [VerifiedRun] = []
        var missing = chutes
        for run in runs {
            guard !stopped(), starts.contains(run.start) else { return nil }
            let initial = try RunSimulation(level: map, start: run.start, initialViewportWidth: width,
                                            parameters: run.rules, isCancelled: stopped)
            var idle = initial
            while idle.status == .running && !stopped() { idle.step(RunSimulation.tick) }
            guard idle.status == .dead, idle.position.x - startX >= RunSimulation.startRunwayDistance,
                  size != .xs || idle.position.y < RunSimulation.radius ||
                     idle.position.y > map.canvasHeight - RunSimulation.radius else { return nil }
            let primary = run.witnesses.count == 2
            var limits = PlayabilityAnalyzer.Limits.forMap(map, compact: true)
            // 只給原見證及起跑緩衝的步數；碰撞或分路改變時退回已驗證的候選。
            let runwayTicks = primary ? Int(ceil(RunSimulation.startRunwayDistance /
                 (initial.minimumMovementSpeed * RunSimulation.tick))) + 2 : 0
            limits.maxTransitions = runwayTicks + run.witnesses.reduce(0) { $0 + $1.finishTick }
            let report = PlayabilityAnalyzer.analyze(
                level: map, viewportWidth: width, limits: limits, requiresStartRunway: primary,
                startingWitnesses: run.witnesses, continuingFrom: primary ? nil : run.start,
                parameters: run.rules, isCancelled: stopped
            )
            guard report.verdict == .playable, report.witnesses.count == run.witnesses.count else { return nil }
            for witness in report.witnesses where !missing.isEmpty {
                missing.subtract(DeadBranchAnalyzer.witnessedChutes(missing, from: initial,
                                                                    witness: witness, stopped: stopped))
            }
            replayed.append(VerifiedRun(rules: run.rules, start: run.start, witnesses: report.witnesses))
        }
        return missing.isEmpty && !stopped() ? replayed : nil
    }

    private static func routeHints(from initial: RunSimulation, gaps: [Gap], tickLimit: Int, witnessLimit: Int,
                                   exploreOuterLanding: Bool = false,
                                   stopped: () -> Bool) -> [PlayabilityAnalyzer.Witness] {
        struct Candidate {
            var run: RunSimulation
            var tick = 0
            var flips: [Int] = []
            var nextGap = 0
            var tookOuterLanding = false

            var margin: CGFloat { run.position.x - run.visibleLeft }

            mutating func step() {
                run.step(RunSimulation.tick)
                tick += 1
            }

            mutating func flip() {
                run.flip()
                flips.append(tick)
            }
        }
        var witnesses: [PlayabilityAnalyzer.Witness] = []
        // 優先保留靠近對側外軌的落點，太靠中間的浮台可能接不回跑道。
        let landingDepth = min(initial.level.canvasHeight / 2 + RunSimulation.radius, 220 + RunSimulation.radius)
        // 不同開場分開保留，避免整條長圖最後只剩同一條分路的微小時間差。
        var strategies: [(opening: CGFloat?, lead: Int, outer: Bool)] = [
            (nil, 155, false), (0, 175, false), (85, 125, false), (145, 205, false), (nil, 235, false)
        ]
        if exploreOuterLanding {
            strategies.insert((nil, 155, true), at: 1)
            strategies.insert((85, 125, true), at: 2)
        }
        func running(_ state: Candidate, before limit: Int) -> Bool {
            state.run.status == .running && state.tick < limit && !stopped()
        }
        // 踩浮台外面並從尾端翻回外軌，能留下真正不同的通道見證；短縫本身不算分路。
        func viaOuterLanding(_ state: Candidate, landing: OuterLanding, limit: Int) -> Candidate? {
            let radius = RunSimulation.radius
            let face = landing.upper ? landing.span.minY : landing.span.maxY
            let y = face + (landing.upper ? -radius : radius)
            for offset in [4, -4, -12, 12, -20, -28] {
                var trial = state
                let x = landing.span.minX + CGFloat(offset)
                while running(trial, before: limit), !trial.run.isBlocked, trial.run.position.x < x { trial.step() }
                guard running(trial, before: limit), trial.run.grounded, !trial.run.isBlocked else { continue }
                trial.flip()
                while running(trial, before: limit), !trial.run.grounded, !trial.run.isBlocked,
                      trial.run.position.x < landing.span.maxX - radius { trial.step() }
                guard trial.run.grounded, abs(trial.run.position.y - y) <= edgeTolerance,
                      trial.run.position.x < landing.span.maxX - radius else { continue }
                while running(trial, before: limit), trial.run.grounded, !trial.run.isBlocked {
                    var next = trial
                    next.step()
                    if next.run.playerBounds.minX >= landing.span.maxX {
                        trial.flip()
                        while running(trial, before: limit), !trial.run.grounded, !trial.run.isBlocked { trial.step() }
                        if running(trial, before: limit), trial.run.grounded, !trial.run.isBlocked,
                           trial.run.position.x >= landing.span.maxX {
                            trial.tookOuterLanding = true
                            return trial
                        }
                        break
                    }
                    trial = next
                }
            }
            return nil
        }
        for (opening, preferredLead, outer) in strategies {
            var entry = Candidate(run: initial)
            if let opening {
                while entry.run.position.x - initial.position.x < opening && running(entry, before: tickLimit) {
                    entry.step()
                }
                if entry.run.grounded && running(entry, before: tickLimit) { entry.flip() }
            }
            var active = [entry]
            while !active.isEmpty && !stopped() {
                var landed: [Candidate] = []
                var winner: Candidate?
                var frontierLimit = 3
                for var state in active where running(state, before: tickLimit) {
                    let fromUpper = state.run.gravity < 0
                    guard let next = gaps.indices.dropFirst(state.nextGap).first(where: {
                        let gap = gaps[$0]
                        return gap.upper == fromUpper
                            && gap.left + (gap.isSeam ? RunSimulation.radius : 120) > state.run.position.x
                    }) else {
                        while running(state, before: tickLimit) { state.step() }
                        if state.run.status == .won { winner = state; break }
                        continue
                    }
                    let gap = gaps[next]
                    var leads = gap.isTrackBreak
                        ? [60, 90, 120, 145, 35, 165, 20, 195, 5]
                        : gap.isSeam
                        ? [80, 110, 55, 135, 35, 160, 20, 190]
                        : [preferredLead, 105, 130, 180, 215, 255, 285, 75, 45, 20, 0]
                    let speedBound = initial.maximumMovementSpeed(through: gap.left)
                    let accelerated = speedBound > RunSimulation.maximumSpeed
                    if accelerated {
                        // 提早試高速換線的翻轉點；原有時機仍保留給未踩加速面的路線。
                        let scale = speedBound / RunSimulation.maximumSpeed
                        leads += leads.map { Int((CGFloat($0) * scale).rounded(.up)) }
                        frontierLimit = 6
                    }
                    let firstFlipX = gap.left - CGFloat(leads.max() ?? 0)
                    while running(state, before: tickLimit) && !state.run.isBlocked
                        && state.run.position.x < firstFlipX {
                        state.step()
                    }
                    guard running(state, before: tickLimit) else { continue }
                    let limit = min(tickLimit, state.tick + 440)
                    if !gap.isSeam {
                        if outer, !state.tookOuterLanding, let landing = gap.landing,
                           var via = viaOuterLanding(state, landing: landing, limit: limit) {
                            via.nextGap = next + 1
                            landed.append(via)
                        }
                        // 浮台有時能接回原軌。只有實際越過整個缺口才保留這條分路。
                        var bridge = state
                        let farEdge = gap.left + 120 + RunSimulation.radius
                        while running(bridge, before: limit) && bridge.run.position.x < farEdge {
                            bridge.step()
                        }
                        if bridge.run.status == .won { winner = bridge; break }
                        if running(bridge, before: limit) && bridge.run.position.x >= farEdge {
                            bridge.nextGap = next + 1
                            landed.append(bridge)
                        }
                    }
                    // 共用無輸入的前綴，避免在同一段軌道反覆跑到各個翻轉點。
                    var launch = state
                    var launches: [Int: Candidate] = [:]
                    for lead in Set(leads).sorted(by: >) {
                        while running(launch, before: limit) && !(launch.run.grounded &&
                            (launch.run.position.x >= gap.left - CGFloat(lead) || launch.run.isBlocked)) {
                            launch.step()
                        }
                        guard running(launch, before: limit), launch.run.grounded else { break }
                        launches[lead] = launch
                    }
                    var triedTicks = Set<Int>()
                    for lead in leads {
                        guard var trial = launches[lead], !stopped(),
                              triedTicks.insert(trial.tick).inserted else { continue }
                        trial.flip()
                        while running(trial, before: limit) {
                            trial.step()
                            let depth = fromUpper ? initial.level.canvasHeight - trial.run.position.y : trial.run.position.y
                            let across = !gap.isSeam || trial.run.position.x >= gap.left + RunSimulation.radius
                            if trial.run.grounded && depth <= landingDepth && across { break }
                            if gap.isSeam && trial.run.grounded && trial.run.isBlocked && !across { break }
                        }
                        if trial.run.status == .won { winner = trial; break }
                        let depth = fromUpper ? initial.level.canvasHeight - trial.run.position.y : trial.run.position.y
                        guard running(trial, before: limit), trial.run.grounded, depth <= landingDepth,
                              !gap.isSeam || trial.run.position.x >= gap.left + RunSimulation.radius else { continue }
                        trial.nextGap = next + 1
                        landed.append(trial)
                    }
                    if winner != nil { break }
                }
                if let winner {
                    if !winner.flips.isEmpty && !witnesses.contains(where: { $0.flipTicks == winner.flips }) {
                        witnesses.append(.init(flipTicks: winner.flips, finishTick: winner.tick))
                    }
                    break
                }
                active.removeAll(keepingCapacity: true)
                // 高速段保留較多落點；同一落地區的微小差異不擠掉較早／較晚的分岔。
                for trial in landed.sorted(by: {
                    if $0.tookOuterLanding != $1.tookOuterLanding { return $0.tookOuterLanding }
                    return $0.margin > $1.margin
                }) {
                    if active.contains(where: {
                        $0.nextGap == trial.nextGap && $0.run.gravity == trial.run.gravity
                            && abs($0.run.position.x - trial.run.position.x) < 32
                            && abs($0.run.position.y - trial.run.position.y) < 8
                            && abs($0.run.speed - trial.run.speed) < 20
                    }) { continue }
                    active.append(trial)
                    if active.count == frontierLimit { break }
                }
            }
            if witnesses.count == witnessLimit { break }
        }
        return witnesses
    }

    // 呼叫端在背景執行；正式遊戲只使用已準備的證明或有界的精確重播。
    static func preparingCheckpoints(in map: LevelDocument, viewportWidth: CGFloat,
                                     parameters: GameParameters, witnesses: [RunWitness] = []) throws -> LevelDocument {
        let markers = map.objects.filter { $0.kind == .checkpoint && $0.respawnAnchor != nil }
            .sorted { $0.position.x < $1.position.x }
        guard !markers.isEmpty else { return map }
        let unavailable = LevelError.invalid("生成檢查點不可用：無法確認安全重生、通關後綴或檢查點間距。")
        let finishes = map.objects.filter { $0.kind == .finish }
        let supports = Set(map.objects.filter(isTrack).map(\.id))
        guard finishes.count == 1, let finish = finishes.first,
              markers.allSatisfy({ $0.isFullHeightMarker && $0.respawnAnchor?.x == $0.position.x &&
                  $0.respawnAnchor.map { supports.contains($0.supportID) } == true }) else {
            throw unavailable
        }

        let deadline = ProcessInfo.processInfo.systemUptime + PlayabilityAnalyzer.Limits.forMap(map, compact: true).timeLimit
        func stopped() -> Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }
        let initial = try RunSimulation(level: map, initialViewportWidth: viewportWidth, parameters: parameters,
                                        isCancelled: stopped)
        let tickLimit = Int(ceil(map.dimensions.width / (initial.minimumProgressSpeed * RunSimulation.tick))) + 2
        let terrain = map.objects.checkpointTerrainStamp(height: map.canvasHeight)
        let storedRoutes = markers.lazy.compactMap { $0.respawnAnchor?.proof?.entryRoutes }.first
        let spacing = zip([initial.position.x] + markers.map(\.position.x), markers.map(\.position.x))
        let hasRequiredSpacing = spacing.allSatisfy { (4000...6000).contains($0.1 - $0.0) }
            && (0...6000).contains(finish.position.x - markers[markers.count - 1].position.x)

        var buffered: [UUID: RunSimulation] = [:]
        var proven: [UUID: RunWitness] = [:]
        for marker in markers where !stopped() {
            guard let runway = initial.checkpointRunway(for: marker, isCancelled: stopped) else { continue }
            if let witness = marker.respawnAnchor?.proof?.witness, witness.finishTick <= tickLimit {
                var replay = runway
                if replay.replayToFinish(witness, isCancelled: stopped) {
                    proven[marker.id] = witness
                    continue
                }
            }
            buffered[marker.id] = runway
        }

        let needsRepair = proven.count != markers.count || !hasRequiredSpacing
        let hints = !needsRepair || !witnesses.isEmpty
            ? witnesses
            : PlayabilityAnalyzer.generatedEntryWitnesses(in: map, viewportWidth: viewportWidth,
                                                           parameters: parameters, stopped: stopped)
        if !buffered.isEmpty && !stopped() {
            let cues = hints.compactMap { PlayabilityAnalyzer.flipCues(for: $0, from: initial, stopped: stopped) }
            for marker in markers where !stopped() {
                guard let runway = buffered[marker.id] else { continue }
                let now = ProcessInfo.processInfo.systemUptime
                // 保留一半剩餘時間給整體重排，避免第一個失效錨點耗盡預算。
                let end = now + min(2.25, max(0, deadline - now) / Double(2 * buffered.count))
                func localStopped() -> Bool { stopped() || ProcessInfo.processInfo.systemUptime >= end }
                proven[marker.id] = suffixReplay(from: runway, cues: cues, tickLimit: tickLimit, stopped: localStopped)
                    ?? searchSuffix(from: runway, finishX: finish.position.x, gaps: nil, tickLimit: tickLimit,
                                    deadline: end, stopped: localStopped)
            }
        }

        try Task.checkCancellation()
        guard !stopped() else { throw unavailable }
        var prepared = map
        if hasRequiredSpacing && proven.count == markers.count {
            for index in prepared.objects.indices {
                guard let witness = proven[prepared.objects[index].id] else { continue }
                prepared.objects[index].respawnAnchor?.proof = initial.checkpointProof(terrain: terrain, witness: witness)
            }
        } else {
            // 重排只替換生成標記，手工標記與地形完整保留。
            let replacements = try checkpoints(from: initial, finishX: finish.position.x, gaps: nil,
                                               witnesses: hints, tickLimit: tickLimit, deadline: deadline,
                                               existing: markers, verified: proven)
            guard !replacements.isEmpty else { throw unavailable }
            prepared.objects.removeAll { $0.kind == .checkpoint && $0.respawnAnchor != nil }
            prepared.objects += replacements
        }
        if let first = prepared.objects.firstIndex(where: { $0.kind == .checkpoint && $0.respawnAnchor?.proof != nil }),
           prepared.objects[first].respawnAnchor?.proof?.entryRoutes == nil {
            prepared.objects[first].respawnAnchor?.proof?.entryRoutes = storedRoutes
        }
        return prepared
    }

    private static func suffixReplay(from runway: RunSimulation, cues: [[PlayabilityAnalyzer.FlipCue]],
                                     tickLimit: Int, stopped: () -> Bool) -> RunWitness? {
        for tape in cues where !stopped() {
            for lead: CGFloat in [0, 1, -1] where !stopped() {
                if let witness = PlayabilityAnalyzer.replaySuffix(tape, from: runway, tickLimit: tickLimit,
                                                                  lead: lead, stopped: stopped) { return witness }
            }
        }
        return nil
    }

    private static func searchSuffix(from runway: RunSimulation, finishX: CGFloat, gaps: [Gap]?, tickLimit: Int,
                                     deadline: TimeInterval, stopped: () -> Bool) -> RunWitness? {
        let now = ProcessInfo.processInfo.systemUptime
        let localBudget = 0.75 + min(1.5, TimeInterval(finishX - runway.position.x) / 20_000)
        let end = min(now + localBudget, deadline)
        func searchStopped() -> Bool { stopped() || ProcessInfo.processInfo.systemUptime >= end }
        if let gaps {
            let hintEnd = end - min(0.2, (end - now) * 0.2)
            let hints = routeHints(from: runway, gaps: gaps, tickLimit: tickLimit, witnessLimit: 1,
                                   stopped: { searchStopped() || ProcessInfo.processInfo.systemUptime >= hintEnd })
            if let hint = hints.first {
                var replay = runway
                if replay.replayToFinish(hint, isCancelled: searchStopped) { return hint }
            }
        }
        guard !searchStopped() else { return nil }
        var limits = PlayabilityAnalyzer.Limits.forMap(runway.level, compact: true)
        limits.maxTicks = tickLimit
        limits.timeLimit = end - ProcessInfo.processInfo.systemUptime
        let report = PlayabilityAnalyzer.analyze(continuingFrom: runway, limits: limits, isCancelled: searchStopped)
        return report.verdict == .playable && !searchStopped() ? report.witnesses.first : nil
    }

    private static func checkpoints(from initial: RunSimulation, finishX: CGFloat, gaps: [Gap]?,
                                    witnesses: [PlayabilityAnalyzer.Witness], tickLimit: Int,
                                    deadline: TimeInterval, existing: [EditorObject] = [],
                                    verified: [UUID: RunWitness] = [:]) throws -> [EditorObject] {
        let startX = initial.position.x
        let distance = finishX - startX
        let minimum: CGFloat = 4000
        let maximum: CGFloat = 6000
        let target: CGFloat = 5000
        guard initial.level.mapSize != .xs, distance > maximum else { return [] }
        let lastPossibleX = finishX - RunSimulation.startRunwayDistance - 2 * RunSimulation.radius
        let preferredCount = max(1, Int((distance / target).rounded()) - 1)
        let minimumCount = Int(ceil(distance / maximum)) - 1
        let maximumCount = Int((lastPossibleX - startX) / minimum)
        guard minimumCount <= maximumCount else {
            throw LevelError.invalid("沒有足夠距離安排安全檢查點。")
        }
        let counts = (minimumCount...maximumCount).sorted { abs($0 - preferredCount) < abs($1 - preferredCount) }
        func stopped() -> Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }

        let height = initial.level.canvasHeight
        let terrain = initial.level.objects.checkpointTerrainStamp(height: height)
        let supports = initial.level.objects.filter(Self.isTrack)
        func bucket(_ x: CGFloat) -> Int { Int(floor(x / 120)) }
        var supportsByColumn: [Int: [EditorObject]] = [:]
        for support in supports {
            let bounds = support.bounds
            for column in bucket(bounds.minX)...bucket(bounds.maxX) {
                supportsByColumn[column, default: []].append(support)
            }
        }
        struct Surface: Hashable {
            let support: UUID
            let gravity: CGFloat
        }
        var witnessed = Set<Surface>()
        var replayed: [PlayabilityAnalyzer.Witness] = []
        var cues: [[PlayabilityAnalyzer.FlipCue]] = []
        for witness in witnesses where !stopped() && !replayed.contains(witness) {
            var contacts = Set<Surface>()
            let tape = PlayabilityAnalyzer.flipCues(for: witness, from: initial, onGround: { position, gravity in
                guard position.x >= startX + minimum, position.x <= lastPossibleX else { return }
                let plane = position.y + gravity * RunSimulation.radius
                for support in supportsByColumn[bucket(position.x), default: []] {
                    let bounds = support.bounds
                    let face = gravity > 0 ? bounds.minY : bounds.maxY
                    if position.x > bounds.minX, position.x < bounds.maxX, abs(plane - face) <= Self.edgeTolerance {
                        contacts.insert(Surface(support: support.id, gravity: gravity))
                    }
                }
            }, stopped: stopped)
            guard let tape else { continue }
            witnessed.formUnion(contacts)
            replayed.append(witness)
            cues.append(tape)
        }
        guard !cues.isEmpty || !existing.isEmpty else { throw LevelError.invalid("未能重播最終地形的單人通關路線。") }
        var candidates = existing
        // 在 #3／#4 的最終地形上取樣，不加長平台或改動缺口、危險物與加速配置。
        for support in supports {
            if stopped() { break }
            let inward: CGFloat = support.position.y < height / 2 ? -1 : 1
            let sample = min(36, support.bounds.width * 0.3)
            for gravity in [inward, -inward] where gravity == inward ||
                witnessed.contains(Surface(support: support.id, gravity: gravity)) {
                for offset in [-sample, 0, sample] {
                    let x = support.position.x + offset
                    guard x >= startX + minimum, x <= lastPossibleX else { continue }
                    let anchor = CheckpointAnchor(supportID: support.id, x: x, gravity: gravity)
                    candidates.append(EditorObject(kind: .checkpoint, position: CGPoint(x: x, y: height / 2),
                                                   spansMapHeight: true, respawnAnchor: anchor))
                }
            }
        }
        let witnessedCandidates = Set(candidates.indices.filter { index in
            guard let anchor = candidates[index].respawnAnchor else { return false }
            return witnessed.contains(Surface(support: anchor.supportID, gravity: anchor.gravity))
        })

        var proven: [Int: RunWitness] = [:]
        for (index, marker) in existing.enumerated() { proven[index] = verified[marker.id] }
        var unsafeRunways = Set<Int>()
        var suffixTried = Set<Int>()
        var searchTried = Set<Int>()
        var deadEnds = Array(repeating: Set<CGFloat>(), count: maximumCount)
        func schedule(after previous: CGFloat, placing remaining: Int) -> [EditorObject]? {
            guard !stopped() else { return nil }
            if remaining == 0 { return finishX - previous <= maximum ? [] : nil }
            guard deadEnds[remaining - 1].insert(previous).inserted else { return nil }
            let lower = max(previous + minimum, finishX - maximum * CGFloat(remaining))
            let upper = min(previous + maximum, lastPossibleX - minimum * CGFloat(remaining - 1))
            guard lower <= upper else { return nil }
            let aim = min(upper, max(lower, previous + target))
            let window = candidates.indices.filter { (lower...upper).contains(candidates[$0].position.x) }
                .sorted {
                    let lhsExisting = $0 < existing.count && verified[candidates[$0].id] != nil
                    let rhsExisting = $1 < existing.count && verified[candidates[$1].id] != nil
                    if lhsExisting != rhsExisting { return lhsExisting }
                    let lhsWitnessed = witnessedCandidates.contains($0), rhsWitnessed = witnessedCandidates.contains($1)
                    if lhsWitnessed != rhsWitnessed { return lhsWitnessed }
                    return abs(candidates[$0].position.x - aim) < abs(candidates[$1].position.x - aim)
                }

            func place(_ index: Int, witness: PlayabilityAnalyzer.Witness) -> [EditorObject]? {
                proven[index] = witness
                var marker = candidates[index]
                guard let rest = schedule(after: marker.position.x, placing: remaining - 1) else { return nil }
                marker.respawnAnchor?.proof = initial.checkpointProof(terrain: terrain, witness: witness)
                return [marker] + rest
            }

            var searchOptions: [(Int, RunSimulation)] = []
            for index in window {
                guard !stopped() else { return nil }
                if let witness = proven[index] {
                    if let result = place(index, witness: witness) { return result }
                    continue
                }
                guard !unsafeRunways.contains(index), !searchTried.contains(index) else { continue }
                guard let runway = initial.checkpointRunway(for: candidates[index], isCancelled: stopped) else {
                    unsafeRunways.insert(index)
                    continue
                }
                if suffixTried.insert(index).inserted {
                    if let witness = suffixReplay(from: runway, cues: cues, tickLimit: tickLimit, stopped: stopped) {
                        if let result = place(index, witness: witness) { return result }
                        continue
                    }
                }
                if searchOptions.count < 6 && !searchOptions.contains(where: { _, other in
                    other.gravity == runway.gravity &&
                        abs(other.position.y - runway.position.y) <= Self.edgeTolerance &&
                        abs(other.position.x - runway.position.x) < 120
                }) {
                    searchOptions.append((index, runway))
                }
            }

            // 後綴重播找不到時才針對少量落點做局部引導和有限搜尋，仍沿用本候選時限。
            for (index, runway) in searchOptions where !stopped() && searchTried.insert(index).inserted {
                let now = ProcessInfo.processInfo.systemUptime
                let searchEnd = now + (deadline - now) / Double(remaining)
                let witness = searchSuffix(from: runway, finishX: finishX, gaps: gaps, tickLimit: tickLimit,
                                           deadline: searchEnd, stopped: stopped)
                if let witness, let result = place(index, witness: witness) { return result }
            }
            return nil
        }
        for count in counts where !stopped() {
            if var markers = schedule(after: startX, placing: count), !markers.isEmpty, !stopped() {
                if !cues.isEmpty {
                    markers[0].respawnAnchor?.proof?.entryRoutes = zip(replayed, cues).prefix(2).map {
                        CheckpointProof.EntryRoute(witness: $0.0, cues: $0.1)
                    }
                }
                return markers
            }
        }
        try Task.checkCancellation()
        throw LevelError.invalid("未能確認檢查點間距及安全重生後的通關路線。")
    }

    private func verify(_ map: LevelDocument, gaps: [Gap], viewport: CGSize, parameters: GameParameters,
                        deadline: TimeInterval, requireHints: Bool = false) throws -> [VerifiedRun] {
        func stopped() -> Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }
        let start = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        try map.validateForPlay(startX: start, isCancelled: stopped)
        let starts = try map.startConfigurations(x: start, isCancelled: stopped)
        guard starts.count == players, let primary = starts.first else {
            throw LevelError.invalid("地圖的起跑面數量與指定人數不符。")
        }
        var modes = [parameters]
        if players > 1 && parameters.multiplayerValidation != parameters { modes.append(parameters.multiplayerValidation) }
        var runs: [VerifiedRun] = []
        for rules in modes {
            let width = viewport.width
            let runway = try map.runwayStarts(viewportWidth: width, parameters: rules, isCancelled: stopped)
            guard runway == starts, LevelDocument.supportedStarts(from: runway).count == players else {
                throw LevelError.invalid("未能確認每位玩家的 200 點起跑安全距離。")
            }
            var primaryWitnesses: [PlayabilityAnalyzer.Witness] = []
            for configuration in starts {
                let initial = try RunSimulation(level: map, start: configuration, initialViewportWidth: width,
                                                parameters: rules, isCancelled: stopped)
                let tickLimit = Int(ceil(map.dimensions.width / (initial.minimumProgressSpeed * RunSimulation.tick))) + 2
                var idle = initial
                var ticks = 0
                while ticks < tickLimit && idle.status == .running && !stopped() {
                    idle.step(RunSimulation.tick)
                    ticks += 1
                }
                try Task.checkCancellation()
                guard !stopped() else { throw LevelError.invalid("候選地圖的驗證已達時限。") }
                guard idle.status == .dead else {
                    throw LevelError.invalid("起跑後必須換線才能通關。")
                }
                let isPrimary = configuration == primary
                let hints = Self.routeHints(from: initial, gaps: gaps, tickLimit: tickLimit,
                                       witnessLimit: isPrimary && size != .xs ? 4 : (isPrimary ? 3 : 1),
                                       exploreOuterLanding: isPrimary && size != .xs, stopped: stopped)
                if requireHints && isPrimary && hints.isEmpty {
                    // 早期候選若沒有可重播的提示，先嘗試不同地形；仍保留後段候選的完整搜尋。
                    throw LevelError.invalid("候選缺少快速路線見證，試下一張。")
                }
                var limits = PlayabilityAnalyzer.Limits.forMap(map, compact: true)
                limits.timeLimit = min(limits.timeLimit, deadline - ProcessInfo.processInfo.systemUptime)
                // 提示只提供輸入；既有分析器仍逐 tick 重播並判斷支撐面／通道是否分路。
                var report = PlayabilityAnalyzer.analyze(
                    level: map, viewportWidth: width, limits: limits, requiresStartRunway: isPrimary,
                    startingWitnesses: hints + primaryWitnesses, continuingFrom: isPrimary ? nil : configuration,
                    parameters: rules, isCancelled: stopped
                )
                if isPrimary && report.verdict == .inconclusive && !stopped() {
                    limits.maxFrontier = 256
                    limits.timeLimit = min(24, deadline - ProcessInfo.processInfo.systemUptime)
                    report = PlayabilityAnalyzer.analyze(
                        level: map, viewportWidth: width, limits: limits, requiresStartRunway: true,
                        startingWitnesses: hints + report.witnesses, parameters: rules, isCancelled: stopped
                    )
                }
                guard report.verdict == .playable, report.witnesses.count == (isPrimary ? 2 : 1) else {
                    throw LevelError.invalid("目前速度下未能確認兩條通關路線及指定人數：\(report.reason)")
                }
                if isPrimary { primaryWitnesses = report.witnesses }
                let checkpointHints = isPrimary && rules == parameters && size != .xs ? hints : []
                runs.append(VerifiedRun(rules: rules, start: configuration, witnesses: report.witnesses,
                                        checkpointHints: checkpointHints))
            }
        }
        return runs
    }
}

@MainActor
final class MapGeneration: ObservableObject {
    struct Success {
        let requestID: UUID
        let map: SavedMap
        let maps: [SavedMap]
        let players: Int
        let size: MapSizeOption

        var message: String { "「\(map.name)」已儲存 · \(players)人 · \(size.rawValue)" }
    }

    // 同步交付錯誤，由仍在前景的編輯器認領；未認領才留給首頁，避免顯示兩次。
    final class Failure {
        let requestID: UUID
        let message: String
        let isCancellation: Bool
        private(set) var handled = false

        init(requestID: UUID, message: String, isCancellation: Bool = false) {
            self.requestID = requestID
            self.message = message
            self.isCancellation = isCancellation
        }

        func claim() { handled = true }
    }

    struct EditorHandoff {
        struct Context: Equatable {
            let mapID: UUID
            let name: String
            let objects: [EditorObject]
            let size: MapSizeOption
            let height: CGFloat
            let backdrop: RunBackdrop
            let generatedDifficulty: MapDifficulty?

            // 舊呼叫未指定背景時，維持隨機背景。
            init(mapID: UUID, name: String, objects: [EditorObject], size: MapSizeOption,
                 height: CGFloat, backdrop: RunBackdrop = .random, generatedDifficulty: MapDifficulty? = nil) {
                self.mapID = mapID
                self.name = name
                self.objects = objects
                self.size = size
                self.height = height
                self.backdrop = backdrop
                self.generatedDifficulty = generatedDifficulty
            }
        }

        private(set) var sessionID = UUID()
        private(set) var revision: UInt64 = 0
        private var request: (id: UUID, session: UUID, revision: UInt64, context: Context)?
        private(set) var pending: Success?
        private(set) var openable: Success?
        private(set) var toast: Success?

        mutating func contentChanged(from old: Context, to new: Context) {
            // 只記錄真實內容差異；開啟命名、試玩或分析不算編輯。
            if old != new { revision &+= 1 }
        }
        mutating func leave() {
            sessionID = UUID()
            request = nil
            pending = nil
            toast = nil
        }
        mutating func begin(_ id: UUID, context: Context) {
            request = (id, sessionID, revision, context)
            pending = nil
            openable = nil
            toast = nil
        }
        func owns(_ id: UUID) -> Bool { request?.id == id }

        mutating func discardFailedRequest(_ id: UUID) -> Bool {
            guard owns(id) else { return false }
            request = nil
            pending = nil
            return true
        }

        mutating func receive(_ result: Success) {
            // 非原工作階段的結果仍可從地圖庫開啟，但不得自動切換。
            openable = result
            if owns(result.requestID) { pending = result }
        }

        // 忙碌只暫緩；恢復安全後重新核對原 session、revision 與內容快照。
        mutating func resume(context: Context, available: Bool, maps: [SavedMap]) -> Success? {
            guard let result = pending, let request else { return nil }
            guard let map = maps.first(where: { $0.id == result.map.id }) else {
                removed(result.map.id)
                return nil
            }
            guard request.id == result.requestID, request.session == sessionID,
                  request.revision == revision, request.context == context else {
                self.request = nil
                pending = nil
                return nil
            }
            guard available else { return nil }
            self.request = nil
            pending = nil
            openable = nil
            let latest = Success(requestID: result.requestID, map: map, maps: maps,
                                 players: result.players, size: result.size)
            toast = latest
            return latest
        }

        mutating func clearToast(_ id: UUID) {
            if toast?.requestID == id { toast = nil }
        }

        mutating func hideToast() { toast = nil }
        mutating func opened(_ id: UUID) {
            if openable?.map.id == id { openable = nil }
        }
        mutating func removed(_ id: UUID) {
            opened(id)
            if pending?.map.id == id { pending = nil; request = nil }
            if toast?.map.id == id { toast = nil }
        }
    }

    static let shared = MapGeneration()
    static let fullMessage = "已經到達自製地圖儲存上限，請先刪除地圖後才能使用。"
    @Published private(set) var running = false
    @Published var notices: [String] = []
    let saved = PassthroughSubject<Success, Never>()
    let failed = PassthroughSubject<Failure, Never>()
    private let store: LocalMapStore
    private let produce: @Sendable (MapRecipe, CGSize, GameParameters) throws -> SavedMap
    private var active: (token: UUID, requestID: UUID, task: Task<Void, Never>)?

    init(store: LocalMapStore = .shared,
         produce: @escaping @Sendable (MapRecipe, CGSize, GameParameters) throws -> SavedMap = {
             try $0.generate(viewport: $1, parameters: $2)
         }) {
        self.store = store
        self.produce = produce
    }

    // 編輯器與測試共用同一入口：原稿成功落盤後，才建立交付資格並啟動 producer。
    func startEditor(_ recipe: MapRecipe, viewport: CGSize, context: EditorHandoff.Context,
                     currentMapID: UUID?, storageReady: Bool,
                     handoff: inout EditorHandoff,
                     onPreserved: ([SavedMap]) -> Void = { _ in }) throws -> Bool {
        guard !running else { return false }
        let maps = try preserveEditor(context: context, currentMapID: currentMapID, storageReady: storageReady)
        onPreserved(maps)
        let id = UUID()
        handoff.begin(id, context: context)
        return start(recipe, viewport: viewport, requestID: id)
    }

    private func preserveEditor(context: EditorHandoff.Context, currentMapID: UUID?,
                                storageReady: Bool) throws -> [SavedMap] {
        guard storageReady, context.height >= 80 else {
            throw LevelError.invalid("目前地圖尚未就緒，已停止生成以保護內容。")
        }
        try store.preserveForGeneration(
            SavedMap(id: context.mapID, name: context.name, objects: context.objects,
                     mapSize: context.size, canvasHeight: context.height, backdrop: context.backdrop,
                     generatedDifficulty: context.generatedDifficulty),
             currentMapID: currentMapID)
        return try store.load()
    }

    // 明確開啟新圖也必須先保護最新畫布；失敗時不呼叫 load，不消耗入口或復原歷史。
    @discardableResult
    func openGenerated(_ id: UUID, context: EditorHandoff.Context, currentMapID: UUID?,
                       storageReady: Bool, onPreserved: ([SavedMap]) -> Void,
                       load: (SavedMap) -> Void) throws -> Bool {
        guard try store.load().contains(where: { $0.id == id }) else { return false }
        let maps = try preserveEditor(context: context, currentMapID: currentMapID, storageReady: storageReady)
        guard let map = maps.first(where: { $0.id == id }) else { return false }
        onPreserved(maps)
        load(map)
        return true
    }

    @discardableResult
    func start(_ recipe: MapRecipe, viewport: CGSize, requestID: UUID = UUID()) -> Bool {
        guard !running else { return false }
        let token = UUID()
        let rules = GameParameters.load()
        let produce = produce
        let task = Task {
            do {
                try Task.checkCancellation()
                let generation = Task.detached(priority: .utility) {
                    try produce(recipe, viewport, rules)
                }
                let map = try await withTaskCancellationHandler {
                    try await generation.value
                } onCancel: { generation.cancel() }
                // 舊 producer 即使忽略取消，也不能落盤或清掉重試。核對與寫入之間不讓出主執行緒。
                guard active?.token == token else { return }
                let maps = try Self.append(map, to: store)
                clearActiveRequest()
                saved.send(Success(requestID: requestID, map: map, maps: maps,
                                   players: recipe.players, size: recipe.size))
                MapMetadataCache.shared.preload(ratio: viewport.width / viewport.height, savedMaps: maps)
            } catch {
                guard active?.token == token else { return }
                clearActiveRequest()
                reportFailure(requestID: requestID, error: error)
            }
        }
        active = (token, requestID, task)
        running = true
        return true
    }

    @discardableResult
    func cancel() -> Task<Void, Never>? {
        guard let active else { return nil }
        clearActiveRequest()
        active.task.cancel()
        reportFailure(requestID: active.requestID, error: CancellationError())
        return active.task
    }

    private func clearActiveRequest() {
        active = nil
        running = false
    }

    private func reportFailure(requestID: UUID, error: Error) {
        let isCancellation = error is CancellationError
        let failure = Failure(requestID: requestID,
                              message: isCancellation ? "已取消生成。" : "生成失敗 · " + error.localizedDescription,
                              isCancellation: isCancellation)
        failed.send(failure)
        if !failure.handled { notices.append(failure.message) }
    }

    static func append(_ map: SavedMap, to store: LocalMapStore) throws -> [SavedMap] {
        let maps = try store.load()
        guard maps.count < LocalMapStore.maxMapCount else { throw LevelError.invalid(fullMessage) }
        let updated = [map] + maps
        try store.save(updated)
        return updated
    }
}

struct MapGeneratorForm: View {
    @Environment(\.dismiss) private var dismiss
    @State var recipe: MapRecipe
    let viewport: CGSize
    let onGenerate: (MapRecipe) -> Bool

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Text("自動生成地圖").font(.title2.bold())
                HStack {
                    BackButton { dismiss() }
                    Spacer()
                }
            }
            ScrollView {
                VStack(spacing: 10) {
                    HStack {
                        Text("地圖名稱").frame(width: 86, alignment: .leading)
                        TextField("地圖名稱", text: $recipe.name)
                            .padding(10)
                            .modifier(MapPickerCardSurface(isSelected: false))
                            .submitLabel(.done)
                    }
                    choices("遊玩人數", Array(1...4), $recipe.players) { "\($0) 人" }
                    choices("地圖尺寸", MapSizeOption.allCases, $recipe.size) { $0.rawValue }
                    choices("地圖難度", MapRecipe.Difficulty.allCases, $recipe.difficulty) { $0.title }
                    Text("難度越高，缺口與加速帶越密集。翻轉重力可踩上危險物。")
                        .font(.caption).foregroundStyle(.cyan)
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            Button {
                if onGenerate(recipe) { dismiss() }
            } label: {
                MainMenuButtonLabel("生成")
            }
            .disabled(recipe.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .frame(maxWidth: 250)
        }
        .buttonStyle(PressFeedbackStyle(showGlow: false))
        .frame(maxWidth: 580)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background { MapPickerBackdrop() }
    }

    private func choices<Value: Hashable>(_ title: String, _ values: [Value],
                                          _ selection: Binding<Value>, label: @escaping (Value) -> String) -> some View {
        HStack {
            Text(title).frame(width: 86, alignment: .leading)
            ForEach(values, id: \.self) { value in
                let selected = selection.wrappedValue == value
                Button { selection.wrappedValue = value } label: {
                    Text(label(value))
                        .font(.headline.monospaced())
                        .foregroundStyle(selected ? Color.cyan : .white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .modifier(MapPickerCardSurface(isSelected: selected))
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
