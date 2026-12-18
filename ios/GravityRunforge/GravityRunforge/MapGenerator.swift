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

        // 上下通道全程保留。奇數人時天花板從起點碰撞盒外開始，少一個起跑面。
        let ceilingStart = players.isMultiple(of: 2) ? 0 : start + RunSimulation.radius + 2
        for column in 0..<columns {
            let x = CGFloat(column * 120 + 60)
            let boost = column >= launch + 2 && (column + phase) % spacing == 0
            tile(x, height - 20, boost: boost)
            let upperX = x + ceilingStart.truncatingRemainder(dividingBy: 120)
            if column >= Int(ceilingStart / 120) && upperX + 60 <= length {
                tile(upperX, 20, boost: boost)
            }
            if players >= 3 && column <= launch + 2 {
                tile(x, height / 2)
            }
        }

        // 島嶼間留出換線空間，從任一面離開都會落回外側跑道。
        var column = launch + 5
        while column < columns - 1 {
            let y = height / 2 + CGFloat.random(in: -0.1...0.1) * height
            let islandLength = min(6 - spacing, columns - 1 - column)
            for offset in 0..<islandLength {
                tile(CGFloat((column + offset) * 120 + 60), y, boost: offset == 0)
            }
            column += islandLength + Int.random(in: (spacing - 1)...spacing)
        }
        let ceilingEnd = ceilingStart + floor((length - ceilingStart) / 120) * 120
        let finishX = min(CGFloat(columns * 120), ceilingEnd) - 30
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
                    Text("難度越高，加速帶越密集，換線空間越短。")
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
