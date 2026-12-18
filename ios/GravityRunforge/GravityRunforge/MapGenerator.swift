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
            let map = try candidate(viewport: viewport, using: &rng)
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

    private func candidate<R: RandomNumberGenerator>(viewport: CGSize, using rng: inout R) throws -> LevelDocument {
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

        var island = 0
        var shallowFirst = true
        for column in 0..<columns {
            let x = CGFloat(column * 120 + 60)
            if gaps[column] != false { tile(x, height - 20, boost: boosts[column] == false) }
            if gaps[column] != true && column >= Int(ceilingStart / 120) && x + shift + 60 <= length {
                tile(x + shift, 20, boost: boosts[column] == true)
            }
            if players >= 3 && column <= launch + 1 { tile(x, height / 2) }

            // 朝缺口保留完整落腳面，柱與階梯只向背面延伸，對側留一個身位。
            if let upperGap = gaps[column] {
                let center = x + (upperGap ? shift : 0)
                if island.isMultiple(of: 2) { shallowFirst = Bool.random(using: &rng) }
                let shallow = island.isMultiple(of: 2) == shallowFirst
                let mirrored = Bool.random(using: &rng)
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
                island += 1
            }
        }
        tiles.append(EditorObject(kind: .finish, position: CGPoint(x: finishX, y: height / 2),
                                  spansMapHeight: true))
        return LevelDocument(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                             objects: tiles, mapSize: size, canvasHeight: height)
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
