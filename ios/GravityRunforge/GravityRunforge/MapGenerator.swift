import Combine
import SwiftUI

struct MapRecipe: Sendable {
    enum Difficulty: String, CaseIterable {
        case easy = "簡單", normal = "普通", hard = "困難"

        var spacing: Int {
            switch self {
            case .easy: 5
            case .normal: 4
            case .hard: 3
            }
        }
    }

    private static let launchDepth: CGFloat = 24
    private static let finishRunway: CGFloat = 120
    private static let edgeTolerance: CGFloat = 0.000001
    private static let terrainStep: CGFloat = 8
    private static let channelClearance: CGFloat = 40

    private struct Gap {
        // nil：兩側同時向內的接縫，也需要一次局部換線。
        let upper: Bool?
        let left: CGFloat
        var isSeam = false
    }

    enum Terrain: Hashable {
        case stairs(upper: Bool), channel(upper: Bool), narrowing, shift
    }

    struct TerrainSection {
        let terrain: Terrain
        let span: Range<CGFloat>
    }

    private static func isTrack(_ object: EditorObject) -> Bool {
        object.kind == .platform || object.kind == .speed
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
                                playable: Range<CGFloat>) -> [TerrainSection] {
        let tracks = objects.filter(isTrack).map(\.bounds)
        let solids = objects.filter { $0.kind.isSolid }.map(\.bounds)
        let byLeft = Dictionary(grouping: tracks, by: \.minX)
        func depth(_ bounds: CGRect, upper: Bool) -> CGFloat { upper ? bounds.minY : height - bounds.maxY }
        func touches(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= edgeTolerance }
        let rails = [true, false].map { upper in
            tracks.filter { (-edgeTolerance...(64 + edgeTolerance)).contains(depth($0, upper: upper)) }
                .sorted { $0.minX < $1.minX }
        }
        var sections: [TerrainSection] = []
        func record(_ terrain: Terrain, _ left: CGFloat, _ right: CGFloat) {
            let start = max(left, playable.lowerBound)
            let end = min(right, playable.upperBound)
            if start < end { sections.append(TerrainSection(terrain: terrain, span: start..<end)) }
        }
        func clear(_ left: CGFloat, _ right: CGFloat, _ top: CGFloat, _ bottom: CGFloat) -> Bool {
            guard right > left, bottom - top >= channelClearance - edgeTolerance else { return false }
            return !solids.contains {
                $0.maxX > left + edgeTolerance && $0.minX < right - edgeTolerance
                    && $0.maxY > top + edgeTolerance && $0.minY < bottom - edgeTolerance
            }
        }
        for (side, rail) in rails.enumerated() {
            let upper = side == 0
            var shelves: [(first: CGRect, last: CGRect)] = []
            for face in rail {
                if let previous = shelves.last, touches(previous.last.maxX, face.minX),
                   touches(depth(previous.first, upper: upper), depth(face, upper: upper)) {
                    shelves[shelves.count - 1].last = face
                } else {
                    shelves.append((face, face))
                }
            }
            for index in shelves.indices.dropLast(2) {
                let a = shelves[index], b = shelves[index + 1], c = shelves[index + 2]
                let da = depth(a.first, upper: upper), db = depth(b.first, upper: upper)
                let dc = depth(c.first, upper: upper)
                guard touches(a.last.maxX, b.first.minX), touches(b.last.maxX, c.first.minX),
                      da - db >= terrainStep - edgeTolerance, db - dc >= terrainStep - edgeTolerance else { continue }
                // 只取階梯的起步欄、中間平台及落地欄；同高的前後平軌不是階梯。
                let terrain = Terrain.stairs(upper: upper)
                let left = touches(da, launchDepth) ? b.first.minX : a.last.minX
                let right = touches(dc, launchDepth) ? b.last.maxX : c.first.maxX
                if touches(db, launchDepth) {
                    record(terrain, left, a.last.maxX)
                    record(terrain, c.first.minX, right)
                } else {
                    record(terrain, left, right)
                }
            }

            func inner(for outer: CGRect) -> CGRect? {
                byLeft[outer.minX]?.first {
                    touches($0.maxX, outer.maxX) &&
                        (upper ? $0.minY - outer.maxY : outer.minY - $0.maxY) >= channelClearance - edgeTolerance
                        && depth($0, upper: upper) <= 144 + edgeTolerance
                }
            }
            var index = 0
            while index < rail.count {
                let outer = rail[index]
                guard let first = inner(for: outer) else { index += 1; continue }
                let start = index
                let outerFace = upper ? outer.maxY : outer.minY
                let innerFace = upper ? first.minY : first.maxY
                index += 1
                while index < rail.count, touches(rail[index - 1].maxX, rail[index].minX),
                      touches(upper ? rail[index].maxY : rail[index].minY, outerFace),
                      let next = inner(for: rail[index]),
                      touches(upper ? next.minY : next.maxY, innerFace) {
                    index += 1
                }
                let right = rail[index - 1].maxX
                let approach = 2 * RunSimulation.radius
                // 外支撐面必須穿過開口並繼續至出口；兩端也須容得下完整角色。
                guard index - start >= 2, start > 0, index < rail.count else { continue }
                let entry = rail[start - 1], exit = rail[index]
                guard touches(entry.maxX, outer.minX), touches(exit.minX, right),
                      touches(upper ? entry.maxY : entry.minY, outerFace),
                      touches(upper ? exit.maxY : exit.minY, outerFace),
                      entry.width >= approach, exit.width >= approach,
                      clear(outer.minX - approach, right + approach, min(outerFace, innerFace),
                            max(outerFace, innerFace)) else { continue }
                record(.channel(upper: upper), outer.minX, right)
            }
        }

        // 雙軌形狀須在同一接縫連續存在；不以缺口前後端點推算中間的通道。
        let lowerAt = Dictionary(grouping: rails[1].indices, by: { rails[1][$0].minX })
        let upperRail = rails[0], lowerRail = rails[1]
        for i in upperRail.indices.dropFirst() {
            let a = upperRail[i - 1], b = upperRail[i]
            guard touches(a.maxX, b.minX), let matches = lowerAt[b.minX], matches.count == 1,
                  let j = matches.first, j > 0 else { continue }
            let c = lowerRail[j - 1], d = lowerRail[j]
            guard touches(c.maxX, d.minX) else { continue }
            let upperMove = b.maxY - a.maxY, lowerMove = d.minY - c.minY
            let shifts = abs(upperMove) >= terrainStep - edgeTolerance && touches(upperMove, lowerMove)
            let narrows = upperMove >= terrainStep - edgeTolerance && lowerMove <= -terrainStep + edgeTolerance
            guard shifts || narrows else { continue }
            let left = max(a.minX, c.minX), right = min(b.maxX, d.maxX)
            let top = max(a.maxY, b.maxY), bottom = min(c.minY, d.minY)
            guard min(b.minX - left, right - b.minX) >= 2 * RunSimulation.radius,
                  clear(left, b.minX, a.maxY, c.minY), clear(b.minX, right, b.maxY, d.minY),
                  bottom - top >= channelClearance - edgeTolerance else { continue }
            if shifts {
                record(.shift, b.minX, right)
            }
            if narrows, i + 1 < upperRail.count, j + 1 < lowerRail.count {
                let e = upperRail[i + 1], f = lowerRail[j + 1]
                let end = min(e.maxX, f.maxX)
                guard touches(right, e.minX), touches(right, f.minX),
                      e.maxY >= b.maxY - edgeTolerance, f.minY <= d.minY + edgeTolerance,
                      min(d.minY, f.minY) - max(b.maxY, e.maxY) >= channelClearance - edgeTolerance,
                      clear(right, end, e.maxY, f.minY) else { continue }
                record(.narrowing, b.minX, end)
            }
        }
        return sections
    }

    static func terrainCoverage(in objects: [EditorObject], height: CGFloat, playable: Range<CGFloat>) -> CGFloat {
        guard !playable.isEmpty else { return 0 }
        let intervals = terrainSections(in: objects, height: height, playable: playable).map(\.span)
        // 上下軌重疊的投影只算一次；沒有支撐的區域仍留在分母。
        var end = playable.lowerBound
        var covered: CGFloat = 0
        for interval in intervals.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            covered += max(0, interval.upperBound - max(end, interval.lowerBound))
            end = max(end, interval.upperBound)
        }
        return covered / (playable.upperBound - playable.lowerBound)
    }

    var name: String
    var players = 2
    var size = MapSizeOption.small
    var difficulty = Difficulty.normal

    func generate(viewport: CGSize, parameters: GameParameters) throws -> LevelDocument {
        var rng = SystemRandomNumberGenerator()
        return try generate(viewport: viewport, parameters: parameters, using: &rng)
    }

    static func boostLength<R: RandomNumberGenerator>(using rng: inout R) -> Int {
        Int.random(in: 0..<5, using: &rng) == 0 ? 1 : Int.random(in: 2...4, using: &rng)
    }

    func generate<R: RandomNumberGenerator>(viewport: CGSize, parameters: GameParameters,
                                             using rng: inout R) throws -> LevelDocument {
        let budget: TimeInterval = switch size {
        case .xs: 30
        case .small: 40
        case .medium: 50
        case .large: 60
        case .extraLarge: 75
        }
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        func checkBudget() throws {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw LevelError.invalid("生成逾時，無法確認通關路線及指定人數。")
            }
        }
        for attempt in 1...3 {
            try checkBudget()
            do {
                let result = try candidate(viewport: viewport, using: &rng)
                let now = ProcessInfo.processInfo.systemUptime
                // 留時間給後續候選，不讓首張的搜尋用完三次共用的時限。
                let attemptEnd = attempt == 3 ? deadline : now + (deadline - now) / 2
                try verify(result.map, gaps: result.gaps, viewport: viewport, parameters: parameters, deadline: attemptEnd)
                try checkBudget()
                return result.map
            } catch {
                try checkBudget()
                if error is CancellationError, attempt < 3 { continue }
                guard error is LevelError, attempt < 3 else { throw error }
            }
        }
        throw LevelError.invalid("無法生成可通關的地圖。")
    }

    private func candidate<R: RandomNumberGenerator>(viewport: CGSize,
                                                       using rng: inout R) throws -> (map: LevelDocument, gaps: [Gap]) {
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
        let ceilingStart = players.isMultiple(of: 2) ? 0 : start + RunSimulation.radius + 2
        let shift = ceilingStart.truncatingRemainder(dividingBy: 120)
        let ceilingEnd = ceilingStart + floor((length - ceilingStart) / 120) * 120
        let finishX = min(CGFloat(columns * 120), ceilingEnd) - 30
        let runwayEnd = start + RunSimulation.startRunwayDistance
        let first = Int(ceil((runwayEnd + 120) / 120))
        let finishRunway = finishX - Self.finishRunway
        let last = Int(floor((finishRunway - 120) / 120))
        // XS 通常只剩八欄，按實際空間分配 2 / 3 / 4 個缺口。
        let compactCount = min(7 - spacing, 1 + (last - first) / 2)
        var gaps: [Int: Bool] = [:]
        // 預設起點在下軌：第一個缺口留在上軌，開場可以直走或先探索上軌再折返。
        var upper = true
        var next = first
        while next <= last {
            let gridShift = upper ? shift : 0
            let latest = Int(floor((finishRunway - 120 - gridShift) / 120))
            let column = min(latest, next - (gridShift > 60 ? 1 : 0))
            let edge = CGFloat(column * 120) + gridShift
            guard edge >= runwayEnd, gaps[column] == nil else { break }
            gaps[column] = upper
            upper.toggle()
            if size == .xs {
                guard gaps.count < compactCount else { break }
                next = first + (last - first) * gaps.count / (compactCount - 1)
            } else {
                next += Int.random(in: spacing...(spacing + 1), using: &rng)
            }
        }
        guard gaps.count >= 2, size != .xs || gaps.count == compactCount else {
            throw LevelError.invalid("換線空間不足，請選擇更長的地圖。")
        }

        // 同組沿同一 X 網格，缺口由同欄浮台承接；尾端放不下整組就停止。
        var boosts: [Int: Bool] = [:]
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

        // 浮台和柱先定位，外軌依實際障礙邊緣預留對側淨空。
        var obstacles: [CGRect] = []
        var scheduledGaps: [Gap] = []
        var shallowFirst = true
        for (island, column) in gaps.keys.sorted().enumerated() {
            if island.isMultiple(of: 2) { shallowFirst = Bool.random(using: &rng) }
            if let upperGap = gaps[column] {
                let center = CGFloat(column * 120 + 60) + (upperGap ? shift : 0)
                scheduledGaps.append(Gap(upper: upperGap, left: center - 60))
                let shallow = island.isMultiple(of: 2) == shallowFirst
                let mirrored = Bool.random(using: &rng)
                let depth: CGFloat = difficulty == .easy ? height / 2 : (shallow ? 100 : 140)
                func y(_ distance: CGFloat) -> CGFloat { upperGap ? distance : height - distance }
                tile(center, y(depth), boost: boosts[column] == upperGap)
                obstacles.append(tiles[tiles.count - 1].bounds)
                let clearance = 2 * RunSimulation.radius
                let capacity = Int((height - 60 - clearance - depth) / 40)
                let profile: [Int]
                switch difficulty {
                case .easy: profile = [1, 1, 1]
                case .normal: profile = shallow ? [2, 1, 1] : [1, 2, 1]
                case .hard:
                    // 柱高受限時改加寬第二層，不壓縮對側通道。
                    profile = capacity == 2 ? [2, 2, 2] : (shallow ? [3, 1, 1] : [3, 2, 1])
                }
                for (offset, rows) in profile.enumerated() {
                    let dx = CGFloat((offset - 1) * (mirrored ? -40 : 40))
                    for row in 0..<min(rows, capacity) {
                        let point = CGPoint(x: center + dx, y: y(depth + CGFloat(row + 1) * 40))
                        tiles.append(EditorObject(kind: .hazard, position: point))
                        obstacles.append(tiles[tiles.count - 1].bounds)
                    }
                }
            }
        }
        var channels: [[EditorObject]] = []
        for upper in [false, true] {
            let gridShift = upper ? shift : 0
            let begin = upper ? Int(ceilingStart / 120) : 0
            let end = min(Int(floor((length - gridShift) / 120)), Int(ceil((finishX - gridShift) / 120)))
            let firstTerrain = Int(ceil((runwayEnd - gridShift) / 120))
            let lastTerrain = Int(floor((finishRunway - gridShift) / 120))
            func center(_ column: Int) -> CGFloat { CGFloat(column * 120 + 60) + gridShift }
            func place(_ column: Int, depth: CGFloat, boost: Bool) {
                tile(center(column), upper ? 20 + depth : height - 20 - depth, boost: boost)
            }
            for column in begin..<min(firstTerrain, end) {
                place(column, depth: Self.launchDepth, boost: false)
            }
            let breaks = gaps.keys.filter { gaps[$0] == upper }.sorted() + [end]
            var segmentStart = firstTerrain
            for stop in breaks {
                guard stop < end || segmentStart < end else { break }
                // 終點安全帶內若只剩可接續的一欄，也必須鋪上完整支撐。
                let slopedEnd = min(stop, max(segmentStart + 1, lastTerrain + 1))
                let columns = segmentStart..<slopedEnd
                if columns.isEmpty {
                    segmentStart = stop + 1
                    continue
                }
                let depthLimits = columns.map { column in
                    let left = center(column) - 60
                    let right = left + 120
                    return obstacles.reduce(CGFloat(96)) { limit, obstacle in
                        guard obstacle.minX < right - Self.edgeTolerance,
                              obstacle.maxX > left + Self.edgeTolerance else { return limit }
                        let edge = upper ? obstacle.minY : height - obstacle.maxY
                        return min(limit, edge - 72)
                    }
                }
                // 缺口之後可重設高度；缺口之間只往重力方向退階。
                let cap = Int(depthLimits.min() ?? 0)
                let maximum = min(segmentStart == firstTerrain ? 23 : 64, cap)
                guard maximum >= 0 else { throw LevelError.invalid("地形與對側障礙之間的淨空不足。") }
                let levels = (0...maximum).filter { $0 != Int(Self.launchDepth) }
                let desiredGroups = min(columns.count, 2 + (columns.count + 1) / 4)
                let minimumStep = Int(Self.terrainStep)
                let groups = min(desiredGroups, 1 + (levels.count - 1) / minimumStep)
                guard groups * 4 >= columns.count else {
                    throw LevelError.invalid("地形與對側障礙之間的階梯空間不足。")
                }
                let availableStep = (levels.count - 1) / max(1, groups - 1)
                let step = min(Int.random(in: 12...26, using: &rng), availableStep)
                let tail = min(Int.random(in: 2...8, using: &rng), levels.count - 1 - (groups - 1) * step)
                let depths = (0..<groups).map { CGFloat(levels[tail + (groups - 1 - $0) * step]) }
                let lastDepth = depths[groups - 1]
                var column = segmentStart
                var addedChannel = false
                for (group, depth) in depths.enumerated() {
                    let remainingGroups = groups - group - 1
                    let remainingColumns = slopedEnd - column
                    let count: Int
                    if group == 0 && remainingGroups > 1 {
                        // 把平段留在兩道階差之間，兩端只留必要的起步／落地欄。
                        count = min(4, max(1, remainingColumns - (remainingGroups - 1) * 4 - 1))
                    } else {
                        count = min(4, remainingColumns - remainingGroups)
                    }
                    let endOfShelf = column + count
                    // 內軌不要罩住缺口前的換線點。
                    let addChannel = !addedChannel && count == 4 && endOfShelf < stop &&
                        2 * (depth + 120) + Self.channelClearance <= height &&
                        depthLimits[(column + 1 - segmentStart)..<(endOfShelf - 1 - segmentStart)].allSatisfy { $0 >= depth + 80 }
                    for index in column..<endOfShelf {
                        place(index, depth: depth, boost: boosts[index] == upper)
                    }
                    if addChannel {
                        // 同高外支撐在內軌兩端各留一欄，可沿外支撐直接進出。
                        let y = upper ? depth + 100 : height - depth - 100
                        channels.append((column + 1..<endOfShelf - 1).map {
                            EditorObject(kind: .platform, position: CGPoint(x: center($0), y: y))
                        })
                        addedChannel = true
                    }
                    column = endOfShelf
                }
                // 終點保護帶沿用入口支撐面，讓碰線前沒有側牆或缺口。
                for column in slopedEnd..<stop {
                    place(column, depth: lastDepth, boost: boosts[column] == upper)
                }
                segmentStart = stop + 1
            }
        }
        if size == .small && difficulty == .easy && shift == 0 && height >= 360 {
            // 選兩個有完整雙軌且無柱的四欄窗口。只改中間欄，不動缺口及加速材質。
            let intervals = zip(scheduledGaps, scheduledGaps.dropFirst()).map { ($0.left + 120)..<$1.left }
            var addedNarrowing = false
            for space in intervals where space.upperBound - space.lowerBound >= 480 {
                let edge = space.lowerBound
                let tracks = (0..<4).map { offset in
                    tiles.indices.filter { index in
                        Self.isTrack(tiles[index]) && tiles[index].bounds.minX == edge + CGFloat(offset * 120)
                    }.sorted { tiles[$0].position.y < tiles[$1].position.y }
                }
                guard tracks.allSatisfy({ $0.count == 2 }) else { continue }
                let top = tiles[tracks[0][0]].bounds.minY
                let bottom = height - tiles[tracks[0][1]].bounds.maxY
                let exitTop = tiles[tracks[3][0]].bounds.minY
                let exitBottom = height - tiles[tracks[3][1]].bounds.maxY
                let upperDepth: CGFloat, lowerDepth: CGFloat
                let seam: Gap
                if !addedNarrowing {
                    upperDepth = max(top + Self.terrainStep, exitTop + 1)
                    lowerDepth = max(bottom + Self.terrainStep, exitBottom + 1)
                    seam = Gap(upper: nil, left: edge + 120, isSeam: true)
                } else {
                    upperDepth = top - Self.terrainStep
                    lowerDepth = bottom + Self.terrainStep
                    guard exitTop < upperDepth, exitBottom < lowerDepth else { continue }
                    seam = Gap(upper: false, left: edge + 120, isSeam: true)
                }
                guard (0...64).contains(upperDepth), (0...64).contains(lowerDepth) else { continue }
                for pair in tracks[1...2] {
                    tiles[pair[0]].position.y = upperDepth + 20
                    tiles[pair[1]].position.y = height - lowerDepth - 20
                }
                // 區段內不混用內軌；重疊時整組挪除，避免留下一塊封住進出口。
                channels.removeAll { channel in
                    channel.contains { $0.bounds.minX < edge + 480 && $0.bounds.maxX > edge }
                }
                scheduledGaps.append(seam)
                if addedNarrowing { break }
                addedNarrowing = true
            }
            scheduledGaps.sort { $0.left < $1.left }
        }
        tiles.append(contentsOf: channels.joined())
        if players >= 3 {
            for column in 0...(launch + 1) { tile(CGFloat(column * 120 + 60), height / 2) }
        }
        tiles.append(EditorObject(kind: .finish, position: CGPoint(x: finishX, y: height / 2),
                                  spansMapHeight: true))
        let playable = runwayEnd..<finishRunway
        guard Self.longestConnectedRun(in: tiles, playable: playable) <= 4 else {
            throw LevelError.invalid("存在超過四塊的同高相連跑道。")
        }
        let minimum: CGFloat = difficulty == .hard ? 0.8 : (difficulty == .normal ? 0.7 : 0)
        guard minimum == 0 || Self.terrainCoverage(in: tiles, height: height, playable: playable) >= minimum else {
            throw LevelError.invalid("上下邊界的地形變化覆蓋不足。")
        }
        let map = LevelDocument(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                objects: tiles, mapSize: size, canvasHeight: height)
        return (map, scheduledGaps)
    }

    private func routeHints(from initial: RunSimulation, gaps: [Gap], tickLimit: Int, witnessLimit: Int,
                            stopped: () -> Bool) -> [PlayabilityAnalyzer.Witness] {
        struct Candidate {
            var run: RunSimulation
            var tick = 0
            var flips: [Int] = []
            var nextGap = 0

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
        let landingDepth = 88 + 40 + RunSimulation.radius
        // 不同開場分開保留，避免整條長圖最後只剩同一條分路的微小時間差。
        let strategies: [(opening: CGFloat?, lead: Int)] = [
            (nil, 155), (0, 175), (85, 125), (145, 205), (nil, 235)
        ]
        func running(_ state: Candidate, before limit: Int) -> Bool {
            state.run.status == .running && state.tick < limit && !stopped()
        }
        for (opening, preferredLead) in strategies {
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
                for var state in active where running(state, before: tickLimit) {
                    let fromUpper = state.run.gravity < 0
                    guard let next = gaps.indices.dropFirst(state.nextGap).first(where: {
                        let gap = gaps[$0]
                        return (gap.upper == nil || gap.upper == fromUpper)
                            && gap.left + (gap.isSeam ? RunSimulation.radius : 120) > state.run.position.x
                    }) else {
                        while running(state, before: tickLimit) { state.step() }
                        if state.run.status == .won { winner = state; break }
                        continue
                    }
                    let gap = gaps[next]
                    let leads = gap.isSeam
                        ? [80, 110, 55, 135, 35, 160, 20, 190]
                        : [preferredLead, 105, 130, 180, 215, 255, 285, 75, 45, 20, 0]
                    let firstFlipX = gap.left - CGFloat(gap.isSeam ? 190 : 285)
                    while running(state, before: tickLimit) && !state.run.isBlocked
                        && state.run.position.x < firstFlipX {
                        state.step()
                    }
                    guard running(state, before: tickLimit) else { continue }
                    let limit = min(tickLimit, state.tick + 440)
                    if !gap.isSeam {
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
                    var triedTicks = Set<Int>()
                    for lead in leads {
                        var trial = state
                        while running(trial, before: limit) && !(trial.run.grounded &&
                            (trial.run.position.x >= gap.left - CGFloat(lead) || trial.run.isBlocked)) {
                            trial.step()
                        }
                        guard running(trial, before: limit), trial.run.grounded,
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
                // 最多保留三條；同一落地區的微小差異不擠掉較早／較晚的落點。
                for trial in landed.sorted(by: { $0.margin > $1.margin }) {
                    if active.contains(where: {
                        $0.nextGap == trial.nextGap && $0.run.gravity == trial.run.gravity
                            && abs($0.run.position.x - trial.run.position.x) < 32
                            && abs($0.run.position.y - trial.run.position.y) < Self.terrainStep
                            && abs($0.run.speed - trial.run.speed) < 20
                    }) { continue }
                    active.append(trial)
                    if active.count == 3 { break }
                }
            }
            if witnesses.count == witnessLimit { break }
        }
        return witnesses
    }

    private func verify(_ map: LevelDocument, gaps: [Gap], viewport: CGSize, parameters: GameParameters,
                        deadline: TimeInterval) throws {
        func stopped() -> Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }
        let start = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        try map.validateForPlay(startX: start, isCancelled: stopped)
        let starts = try map.startConfigurations(x: start, isCancelled: stopped)
        guard starts.count == players, let primary = starts.first else {
            throw LevelError.invalid("地圖的起跑面數量與指定人數不符。")
        }
        var modes = [parameters]
        if players > 1 && parameters.multiplayerValidation != parameters { modes.append(parameters.multiplayerValidation) }
        for rules in modes {
            let width = viewport.width
            let runway = try map.runwayStarts(viewportWidth: width, parameters: rules, isCancelled: stopped)
            guard runway == starts, LevelDocument.supportedStarts(from: runway).count == players else {
                throw LevelError.invalid("未能確認每位玩家的 200 點起跑安全距離。")
            }
            let tickLimit = Int(ceil(map.dimensions.width / (CGFloat(rules.singleWorldSpeed) * RunSimulation.tick))) + 2
            var primaryWitnesses: [PlayabilityAnalyzer.Witness] = []
            for configuration in starts {
                let initial = try RunSimulation(level: map, start: configuration, initialViewportWidth: width,
                                                parameters: rules, isCancelled: stopped)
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
                let hints = routeHints(from: initial, gaps: gaps, tickLimit: tickLimit,
                                       witnessLimit: isPrimary ? 3 : 1, stopped: stopped)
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
            }
        }
    }
}

@MainActor
final class MapGeneration: ObservableObject {
    static let shared = MapGeneration()
    static let fullMessage = "已經到達自製地圖儲存上限，請先刪除地圖後才能使用。"
    @Published private(set) var running = false
    @Published var notices: [String] = []
    let saved = PassthroughSubject<[SavedMap], Never>()

    func start(_ recipe: MapRecipe, viewport: CGSize) {
        guard !running else { return }
        running = true
        let rules = GameParameters.load()
        Task {
            defer { running = false }
            do {
                let generation = Task.detached(priority: .utility) {
                    try recipe.generate(viewport: viewport, parameters: rules)
                }
                let map = try await withTaskCancellationHandler {
                    try await generation.value
                } onCancel: { generation.cancel() }
                try Task.checkCancellation()
                // 生成期間玩家可能修改或刪除地圖。重新讀取後在主執行緒一次完成寫入。
                let maps = try Self.append(map, to: .shared)
                saved.send(maps)
                MapMetadataCache.shared.preload(ratio: viewport.width / viewport.height, savedMaps: maps)
                notices.append("「\(map.name)」已儲存 · \(recipe.players) 人 · \(recipe.size.rawValue)")
            } catch {
                notices.append("生成失敗 · " + error.localizedDescription)
            }
        }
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
                    choices("地圖難度", MapRecipe.Difficulty.allCases, $recipe.difficulty) { $0.rawValue }
                    Text("難度越高，缺口與加速帶越密集。翻轉重力可踩上危險物。")
                        .font(.caption).foregroundStyle(.cyan)
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            Button {
                MapGeneration.shared.start(recipe, viewport: viewport)
                dismiss()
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
