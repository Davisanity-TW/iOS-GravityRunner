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

    private struct TerrainSegment {
        enum Pattern: CaseIterable {
            case narrowing, channels, stairsUp, stairsDown, shift

            var minimumColumns: Int { self == .narrowing ? 2 : 3 }
        }

        let pattern: Pattern
        let columns: Range<Int>
        let shiftsUp: Bool

        func offsets(at column: Int) -> (upper: CGFloat, lower: CGFloat) {
            let step = CGFloat((column - columns.lowerBound) * 40)
            switch pattern {
            case .narrowing: return (40, -40)
            case .channels: return (0, 0)
            // 階梯的對側保留平跑道；階梯本身沿重力方向逐階退讓。
            case .stairsUp: return (80 - step, 0)
            case .stairsDown: return (0, step - 80)
            case .shift:
                // 先把其中一軌移入場內，兩軌隨後一起平移一階，通道寬度不變。
                let firstLevel = column - columns.lowerBound < columns.count / 2
                return firstLevel == shiftsUp ? (40, 0) : (0, -40)
            }
        }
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
        var remainingPatterns = size == .xs ? [] : TerrainSegment.Pattern.allCases
        for attempt in 1...3 {
            try checkBudget()
            let terrain = remainingPatterns.randomElement(using: &rng)
            remainingPatterns.removeAll { $0 == terrain }
            let map = try candidate(viewport: viewport, terrain: terrain, using: &rng)
            do {
                try verify(map, viewport: viewport, parameters: parameters, deadline: deadline)
            } catch {
                try checkBudget()
                guard error is LevelError, attempt < 3 else { throw error }
                continue
            }
            try checkBudget()
            return map
        }
        throw LevelError.invalid("無法生成可通關的地圖。")
    }

    private func candidate<R: RandomNumberGenerator>(viewport: CGSize, terrain: TerrainSegment.Pattern?,
                                                      using rng: inout R) throws -> LevelDocument {
        let height = viewport.height
        let start = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        let length = size.canvasSize(height: height).width
        guard height.isFinite, height >= 300, start > 0, length - start >= 900, (1...4).contains(players) else {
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
        let last = Int((finishX - 160) / 120)
        // XS 通常只剩八欄，按實際空間分配 2 / 3 / 4 個缺口。
        let compactCount = min(7 - spacing, 1 + (last - first) / 2)
        var gaps: [Int: Bool] = [:]
        var upper = Bool.random(using: &rng)
        var next = first
        while next <= last {
            let column = next - (upper && shift > 60 ? 1 : 0)
            let edge = CGFloat(column * 120) + (upper ? shift : 0)
            guard edge + 120 < finishX else { break }
            gaps[column] = upper
            upper.toggle()
            if size == .xs {
                guard gaps.count < compactCount else { break }
                next = first + (last - first) * gaps.count / (compactCount - 1)
            } else {
                next += Int.random(in: spacing...(spacing + 1), using: &rng)
            }
        }
        guard gaps.count >= 2 else {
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

        // 先排完原有的缺口、加速帶與障礙，再抽區段，避免區段抽樣改變障礙配置。
        var islandLayouts: [Int: (shallow: Bool, mirrored: Bool)] = [:]
        var shallowFirst = true
        for (island, column) in gaps.keys.sorted().enumerated() {
            if island.isMultiple(of: 2) { shallowFirst = Bool.random(using: &rng) }
            islandLayouts[column] = (island.isMultiple(of: 2) == shallowFirst, Bool.random(using: &rng))
        }

        // 區段以上下最接近的欄配對；實際上軌仍在原本的 shift 網格。
        let upperColumnOffset = shift > 60 ? 1 : 0
        let segment = terrainSegment(in: first...last, gaps: gaps, boosts: boosts, shift: shift,
                                     upperColumnOffset: upperColumnOffset, preferred: terrain, using: &rng)
        func segmentCovering(_ column: Int) -> TerrainSegment? {
            segment.flatMap { $0.columns.contains(column) ? $0 : nil }
        }
        for column in 0..<columns {
            let x = CGFloat(column * 120 + 60)
            let upperColumn = column + upperColumnOffset
            let upperTerrain = segmentCovering(upperColumn)
            let lowerTerrain = segmentCovering(column)
            if gaps[column] != false {
                tile(x, height - 20 + (lowerTerrain?.offsets(at: column).lower ?? 0), boost: boosts[column] == false)
            }
            if gaps[column] != true && column >= Int(ceilingStart / 120) && x + shift + 60 <= length {
                tile(x + shift, 20 + (upperTerrain?.offsets(at: upperColumn).upper ?? 0), boost: boosts[column] == true)
            }
            // 各層至少連續兩欄，起訖錯開一欄；300pt 高仍有至少 40pt 淨空。
            if let upperTerrain, upperTerrain.pattern == .channels, upperColumn < upperTerrain.columns.upperBound - 1 {
                tile(x + shift, 100)
            }
            if let lowerTerrain, lowerTerrain.pattern == .channels, column > lowerTerrain.columns.lowerBound {
                tile(x, height - 100)
            }
            if players >= 3 && column <= launch + 1 { tile(x, height / 2) }

            // 朝缺口保留完整落腳面，柱與階梯只向背面延伸，對側留一個身位。
            if let upperGap = gaps[column], let layout = islandLayouts[column] {
                let center = x + (upperGap ? shift : 0)
                let (shallow, mirrored) = layout
                let depth: CGFloat = difficulty == .easy ? height / 2 : (shallow ? 100 : 140)
                func y(_ distance: CGFloat) -> CGFloat { upperGap ? distance : height - distance }
                tile(center, y(depth), boost: boosts[column] == upperGap)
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
                    }
                }
                let farEdge = depth + CGFloat(profile.max() ?? 0) * 40 + 20
                if difficulty != .easy && farEdge + clearance <= height - 120 {
                    tile(center, y(height - 100))
                }
            }
        }
        tiles.append(EditorObject(kind: .finish, position: CGPoint(x: finishX, y: height / 2),
                                  spansMapHeight: true))
        return LevelDocument(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                             objects: tiles, mapSize: size, canvasHeight: height)
    }

    private func terrainSegment<R: RandomNumberGenerator>(in bounds: ClosedRange<Int>, gaps: [Int: Bool],
                                                           boosts: [Int: Bool],
                                                           shift: CGFloat, upperColumnOffset: Int,
                                                           preferred: TerrainSegment.Pattern?, using rng: inout R) -> TerrainSegment? {
        var runs: [Range<Int>] = []
        var start = bounds.lowerBound
        let stagger = upperColumnOffset == 0 ? 1 : -1
        for column in bounds {
            // 奇數人兩軌網格交錯，缺口的浮台及柱也可能伸進對軌的相鄰欄。
            let upperColumn = column - upperColumnOffset
            let touchesGap = gaps[column] == false || gaps[upperColumn] == true
                || (shift > 0 && (gaps[upperColumn - stagger] == true || gaps[column + stagger] == false))
            if touchesGap {
                if start < column { runs.append(start..<column) }
                start = column + 1
            }
        }
        if start <= bounds.upperBound { runs.append(start..<(bounds.upperBound + 1)) }

        // XS 的缺口前後仍預留三欄換線空間；放不下完整區段時保留原地形。
        if size == .xs {
            runs = runs.filter { $0.count >= 8 }.map { ($0.lowerBound + 3)..<($0.upperBound - 3) }
        }
        let available = runs.map(\.count).max() ?? 0
        let fitting = TerrainSegment.Pattern.allCases.filter { $0.minimumColumns <= available }
        let pattern = preferred.flatMap { fitting.contains($0) ? $0 : nil } ?? fitting.randomElement(using: &rng)
        guard let pattern else { return nil }
        let count: Int
        if pattern == .stairsUp || pattern == .stairsDown {
            count = 3
        } else {
            count = Int.random(in: pattern.minimumColumns...min(5, available), using: &rng)
        }
        // 在最寬裕的空帶中避開加速帶，盡量保留原有速度下的落腳面。
        let padding = available - count >= 2 ? 1 : 0
        let starts = runs.filter { $0.count == available }.flatMap { run in
            (run.lowerBound + padding)...(run.upperBound - count - padding)
        }
        let scoredStarts = starts.map { start in
            let boostCount = (start..<(start + count)).filter { column in
                boosts[column] == false || boosts[column - upperColumnOffset] == true
            }.count
            return (start: start, boostCount: boostCount)
        }
        guard let minimumBoostCount = scoredStarts.map({ $0.boostCount }).min(),
              let start = scoredStarts.filter({ $0.boostCount == minimumBoostCount }).randomElement(using: &rng)?.start
        else { return nil }
        return TerrainSegment(pattern: pattern, columns: start..<(start + count),
                              shiftsUp: pattern == .shift && Bool.random(using: &rng))
    }

    private func verify(_ map: LevelDocument, viewport: CGSize, parameters: GameParameters,
                        deadline: TimeInterval) throws {
        func stopped() -> Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }
        let start = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        try map.validateForPlay(startX: start, isCancelled: stopped)
        var modes = [parameters]
        if players > 1 && parameters.multiplayerValidation != parameters { modes.append(parameters.multiplayerValidation) }
        for rules in modes {
            let width = viewport.width
            let runway = try map.runwayStarts(viewportWidth: width, parameters: rules, isCancelled: stopped)
            let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: width, bundledMapID: nil,
                                                            parameters: rules, deadline: deadline)
            let verified = PlayabilityAnalyzer.verifiedStarts(in: map, runway: runway, viewportWidth: width,
                                                             report: report, parameters: rules, deadline: deadline)
            if stopped() { throw CancellationError() }
            guard report.verdict == .playable, LevelDocument.supportedStarts(from: verified).count == players else {
                throw LevelError.invalid("目前速度下未能確認兩條通關路線及指定人數，請調整參數再試。")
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
