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
        let height = viewport.height
        let start = LevelDocument.centeredStartX(viewportWidth: viewport.width)
        let length = size.canvasSize(height: height).width
        guard height >= 300, start > 0, length - start >= 900, (1...4).contains(players) else {
            throw LevelError.invalid("目前視窗無法容納這條賽道，請調整視窗或地圖尺寸。")
        }
        var tiles: [EditorObject] = []
        let columns = Int(length / 120)
        let launch = Int(start / 120)
        let spacing = difficulty.spacing
        let phase = Int.random(in: 0..<spacing)
        func tile(_ x: CGFloat, _ y: CGFloat, boost: Bool = false) {
            tiles.append(EditorObject(kind: boost ? .speed : .platform, position: CGPoint(x: x, y: y)))
        }

        // 起跑緩衝後交替挖空上下跑道，至少各一處。奇數人將上跑道向右移出起跑碰撞盒。
        let ceilingStart = players.isMultiple(of: 2) ? 0 : start + RunSimulation.radius + 2
        let shift = ceilingStart.truncatingRemainder(dividingBy: 120)
        let ceilingEnd = ceilingStart + floor((length - ceilingStart) / 120) * 120
        let finishX = min(CGFloat(columns * 120), ceilingEnd) - 30
        let lastGap = Int((finishX - 260 - shift) / 120)
        let firstGap = min(launch + 5, lastGap - 4)
        guard CGFloat(firstGap * 120) >= start + 260 else {
            throw LevelError.invalid("換線空間不足，請選擇更長的地圖。")
        }
        var gaps: [Int: Bool] = [:]
        var upper = Bool.random()
        var next = firstGap
        while next <= lastGap {
            gaps[next] = upper
            upper.toggle()
            let stride = Int.random(in: (spacing + 1)...(spacing + 2))
            next += gaps.count == 1 ? min(stride, lastGap - next) : stride
        }

        for column in 0..<columns {
            let x = CGFloat(column * 120 + 60)
            let boost = column >= launch + 2 && (column + phase) % spacing == 0
            if gaps[column] != false { tile(x, height - 20, boost: boost) }
            if gaps[column] != true && column >= Int(ceilingStart / 120) && x + shift + 60 <= length {
                tile(x + shift, 20, boost: boost)
            }
            if players >= 3 && column <= launch + 1 { tile(x, height / 2) }

            // 危險物的上下表面都能落腳。跨越缺口後可翻回原跑道，或順著重力落到對側。
            if let upperGap = gaps[column] {
                let edge = x - 60 + (upperGap ? shift : 0)
                let y = height * CGFloat.random(in: 0.45...0.55)
                for offset in [-20, 20, 60] {
                    tiles.append(EditorObject(kind: .hazard, position: CGPoint(x: edge + CGFloat(offset), y: y)))
                }
                tile(edge + 140, y, boost: true)
            }
        }
        tiles.append(EditorObject(kind: .finish, position: CGPoint(x: finishX, y: height / 2),
                                  spansMapHeight: true))
        let map = LevelDocument(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                objects: tiles, mapSize: size, canvasHeight: height)
        try map.validateForPlay(startX: start)
        var modes = [parameters]
        if players > 1 && parameters.multiplayerValidation != parameters { modes.append(parameters.multiplayerValidation) }
        for rules in modes {
            let width = viewport.width
            let runway = try map.runwayStarts(viewportWidth: width, parameters: rules, isCancelled: { Task.isCancelled })
            let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: width, bundledMapID: nil, parameters: rules)
            let verified = PlayabilityAnalyzer.verifiedStarts(in: map, runway: runway, viewportWidth: width,
                                                             report: report, parameters: rules)
            guard report.verdict == .playable, LevelDocument.supportedStarts(from: verified).count == players else {
                throw LevelError.invalid("目前速度下未能確認兩條通關路線及指定人數，請調整參數再試。")
            }
        }
        return map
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
                let map = try await Task.detached(priority: .utility) {
                    try recipe.generate(viewport: viewport, parameters: rules)
                }.value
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
