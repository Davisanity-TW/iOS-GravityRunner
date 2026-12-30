import Foundation
import CoreGraphics

typealias SavedMap = LevelDocument

enum EditorObjectKind: String, CaseIterable, Identifiable, Codable {
    case platform = "平台"
    case hazard = "危險物"
    case speed = "加速方塊"
    case spawn = "出生點"
    case finish = "終點"
    case checkpoint = "Checkpoint"

    var id: String { rawValue }

    var isMarker: Bool { self == .checkpoint || self == .finish }

    var isSolid: Bool { self == .platform || self == .speed || self == .hazard }

    // 僅供手動編輯使用；不改模型預設值、既有存檔或其他 caller。
    var editorGridSpacing: CGFloat { isSolid ? 20 : 40 }
    var editorDefaultSize: CGFloat { editorGridSpacing }

    // 保留出生點的解碼值以讀取舊地圖，新地圖不再提供此工具。
    static let paletteKinds = allCases.filter { $0 != .spawn }

    var aspectRatio: CGFloat {
        switch self {
        case .platform, .speed: 3
        case .checkpoint, .finish: 0.27
        case .hazard, .spawn: 1
        }
    }

    func snappedPlacement(_ point: CGPoint, tileSize: CGFloat = 40, horizontalStep: CGFloat? = nil) -> CGPoint {
        guard aspectRatio > 1 || self == .hazard else { return point.snappedToGrid }
        let width = tileSize * aspectRatio
        let step = horizontalStep ?? width
        return CGPoint(
            x: ((point.x - width / 2) / step).rounded() * step + width / 2,
            y: point.y
        )
    }
}

enum MapSizeOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case xs = "XS"
    case small = "S"
    case medium = "M"
    case large = "L"
    case extraLarge = "XL"

    var id: String { rawValue }

    var label: String { "\(rawValue)（\(length)）" }

    private var length: Int {
        switch self {
        case .xs: 2000
        case .small: 10000
        case .medium: 20000
        case .large: 30000
        case .extraLarge: 46000
        }
    }

    func canvasSize(height: CGFloat) -> CGSize {
        CGSize(width: CGFloat(length), height: height)
    }
}

enum MapDifficulty: String, CaseIterable, Codable, Sendable {
    case easy, normal, hard

    var title: String {
        switch self {
        case .easy: "簡單"
        case .normal: "普通"
        case .hard: "困難"
        }
    }
}

struct CheckpointAnchor: Codable, Equatable, Sendable {
    let supportID: UUID
    let x: CGFloat
    let gravity: CGFloat
    var proof: CheckpointProof? = nil
}

struct CheckpointProof: Codable, Equatable, Sendable {
    struct EntryRoute: Codable, Equatable, Sendable {
        struct Cue: Codable, Equatable, Sendable {
            let x: CGFloat
            let gravity: CGFloat
        }

        let witness: RunWitness
        let cues: [Cue]
    }

    struct Context: Codable, Equatable, Sendable {
        let viewportWidth: CGFloat
        let playerSpeed: CGFloat
        let worldSpeed: CGFloat
        let boostIncrement: CGFloat
        // 舊存檔缺少的欄位解碼為 nil，須重播見證。
        var physicsVersion: Int? = nil
        var worldFollowSpeedOffset: CGFloat? = nil
        var distanceSpeed: GameParameters.DistanceSpeed? = nil
    }

    var terrain: UInt64
    let mapSize: MapSizeOption
    var context: Context?
    let witness: RunWitness
    // 只在一個標記上保存生成時的入口路線，供選圖在不同物理條件下重播。
    var entryRoutes: [EntryRoute]? = nil
}

struct EditorObject: Identifiable, Codable, Equatable {
    enum SpawnFace: String, Codable {
        case top, bottom
    }

    var id = UUID()
    let kind: EditorObjectKind
    var position: CGPoint
    var size: CGFloat = 40
    // 舊地圖缺少此欄位，保留原本的局部觸發區。
    var spansMapHeight: Bool? = nil
    // 舊存檔及手動 checkpoint 沒有錨點，照原方式記錄觸發當下的狀態。
    var respawnAnchor: CheckpointAnchor? = nil
    // 只限制生成起跑外軌的出生面；nil 仍可從兩面出生，不影響碰撞。
    struct RunwayAnchor: Codable, Equatable {
        let face: SpawnFace
        let center: CGPoint
    }
    var runwayAnchor: RunwayAnchor? = nil
    var spawnFace: SpawnFace? {
        get {
            // 拖曳時以原始格位判斷，微調仍保留方向，完全移出後可當雙面平台。
            guard let anchor = runwayAnchor,
                  abs(position.x - anchor.center.x) < footprint.width,
                  abs(position.y - anchor.center.y) < footprint.height else { return nil }
            return anchor.face
        }
        set { runwayAnchor = newValue.map { RunwayAnchor(face: $0, center: position) } }
    }

    var isFullHeightMarker: Bool { kind.isMarker && spansMapHeight == true }

    func bounds(inMapHeight height: CGFloat) -> CGRect {
        guard isFullHeightMarker else { return bounds }
        return CGRect(x: bounds.minX, y: 0, width: footprint.width, height: height)
    }

    var footprint: CGSize {
        CGSize(width: size * kind.aspectRatio, height: size)
    }
}

extension Array where Element == EditorObject {
    func checkpointTerrainStamp(height: CGFloat) -> UInt64 {
        // 固定順序與位元表示，避免 Swift Hasher 每次啟動更換種子。
        var stamp: UInt64 = 0xcbf29ce484222325
        func add(_ word: UInt64) {
            for shift in stride(from: 0, to: 64, by: 8) {
                stamp = (stamp ^ ((word >> shift) & 0xff)) &* 0x100000001b3
            }
        }
        func coordinate(_ value: CGFloat) -> UInt64 { value == 0 ? 0 : Double(value).bitPattern }
        add(coordinate(height))
        for object in self {
            switch object.kind {
            case .platform: add(1)
            case .speed: add(2)
            case .hazard: add(3)
            case .finish: add(object.isFullHeightMarker ? 4 : 5)
            case .checkpoint, .spawn: continue
            }
            var uuid = object.id.uuid
            Swift.withUnsafeBytes(of: &uuid) { bytes in
                for byte in bytes { stamp = (stamp ^ UInt64(byte)) &* 0x100000001b3 }
            }
            add(coordinate(object.position.x))
            add(coordinate(object.position.y))
            add(coordinate(object.size))
        }
        return stamp
    }

    func fittingMapHeight(from oldHeight: CGFloat, to newHeight: CGFloat) -> [EditorObject] {
        guard oldHeight > 0, newHeight > 0, oldHeight != newHeight else { return self }
        var fitted = map { original in
            var object = original
            if object.isFullHeightMarker {
                object.position.y = newHeight / 2
                return object
            }
            let oldInset = object.size / 2
            object.size = Swift.min(object.size, newHeight)
            let inset = object.size / 2
            // Keep floor/ceiling objects attached while preserving relative vertical placement.
            let fraction = (object.position.y - oldInset) / Swift.max(oldHeight - original.size, 1)
            object.position.y = inset + Swift.min(Swift.max(fraction, 0), 1) * (newHeight - object.size)
            // 錨點與方塊等距平移，保留玩家微調的實際距離，避免換螢幕後新增起跑面。
            if let anchor = original.runwayAnchor {
                let shift = object.position.y - original.position.y
                let center = CGPoint(x: anchor.center.x, y: anchor.center.y + shift)
                object.runwayAnchor = EditorObject.RunwayAnchor(face: anchor.face, center: center)
            }
            return object
        }
        let anchored = indices.filter { self[$0].respawnAnchor?.proof != nil }
        guard !anchored.isEmpty else { return fitted }
        let before = checkpointTerrainStamp(height: oldHeight)
        let after = fitted.checkpointTerrainStamp(height: newHeight)
        for index in anchored {
            guard var anchor = fitted[index].respawnAnchor, var proof = anchor.proof else { continue }
            // 高度適配只承接未編輯地形的見證；新高度仍須完整重播。失效錨點不可變成手工存點。
            if proof.terrain == before {
                proof.terrain = after
                proof.context = nil
                anchor.proof = proof
            } else {
                anchor.proof = nil
            }
            fitted[index].respawnAnchor = anchor
        }
        return fitted
    }


}

enum RunBackdrop: String, Codable, CaseIterable {
    case random, city, orbit, desert, aurora, abyss

    var title: String {
        switch self {
        case .random: "隨機"
        case .city: "霓光城"
        case .orbit: "星環港"
        case .desert: "赤沙遺跡"
        case .aurora: "極光哨站"
        case .abyss: "緋紅深海"
        }
    }

    func resolved() -> Self {
        self == .random ? Self.allCases.filter { $0 != .random }.randomElement() ?? .city : self
    }

    var assetName: String {
        switch self {
        case .city, .random: "RunCity"
        case .orbit: "RunOrbit"
        case .desert: "RunDesert"
        case .aurora: "RunAurora"
        case .abyss: "RunAbyss"
        }
    }
}

struct LevelDocument: Identifiable, Codable {
    var formatVersion = 1
    let id: UUID
    var name: String
    var objects: [EditorObject]
    var mapSize: MapSizeOption
    var canvasHeight: CGFloat
    var backdrop: RunBackdrop
    // 記錄生成時的選項；後續編輯不重新推算難度。
    var generatedDifficulty: MapDifficulty?
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, objects: [EditorObject], mapSize: MapSizeOption = .small,
         canvasHeight: CGFloat, backdrop: RunBackdrop = .random, generatedDifficulty: MapDifficulty? = nil,
         updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.objects = objects
        self.mapSize = mapSize
        self.canvasHeight = canvasHeight
        self.backdrop = backdrop
        self.generatedDifficulty = generatedDifficulty
        self.updatedAt = updatedAt
    }

    var mapDetailsLabel: String {
        Self.mapDetailsLabel(size: mapSize, difficulty: generatedDifficulty)
    }

    static func mapDetailsLabel(size: MapSizeOption, difficulty: MapDifficulty?) -> String {
        "難度 \(difficulty?.title ?? "未設定") · \(size.label)"
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, id, name, objects, mapSize, canvasHeight, backdrop, generatedDifficulty, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
        guard formatVersion == 1 else { throw LevelError.unsupportedVersion }
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        objects = try container.decode([EditorObject].self, forKey: .objects)
        mapSize = try container.decodeIfPresent(MapSizeOption.self, forKey: .mapSize) ?? .small
        // Maps saved before adaptive sizing used a fixed 650-point height.
        canvasHeight = try container.decodeIfPresent(CGFloat.self, forKey: .canvasHeight) ?? 650
        // 舊地圖及未知的新版主題均可沿用隨機背景。
        let choice = try container.decodeIfPresent(String.self, forKey: .backdrop)
        backdrop = choice.flatMap(RunBackdrop.init(rawValue:)) ?? .random
        let difficulty = try container.decodeIfPresent(String.self, forKey: .generatedDifficulty)
        generatedDifficulty = difficulty.flatMap(MapDifficulty.init(rawValue:))
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}


extension CGPoint {
    var snappedToGrid: CGPoint {
        snappedToGrid(spacing: 40)
    }

    func snappedToGrid(spacing: CGFloat) -> CGPoint {
        CGPoint(x: x.snappedToGrid(spacing: spacing), y: y.snappedToGrid(spacing: spacing))
    }

    func clampedToMap(size: CGSize, objectSize: CGFloat) -> CGPoint {
        let inset = objectSize / 2
        return CGPoint(
            x: min(max(x, inset), size.width - inset),
            y: min(max(y, inset), size.height - inset)
        )
    }

    func clampedToMap(size: CGSize, footprint: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(x, footprint.width / 2), size.width - footprint.width / 2),
            y: min(max(y, footprint.height / 2), size.height - footprint.height / 2)
        )
    }
}

extension CGFloat {
    var snappedToGrid: CGFloat {
        snappedToGrid(spacing: 40)
    }

    func snappedToGrid(spacing: CGFloat) -> CGFloat {
        (self / spacing).rounded() * spacing
    }
}


enum LevelError: LocalizedError {
    case invalid(String)
    case unsupportedVersion
    case missingStart
    case outOfBounds(EditorObject)

    var diagnosticTarget: LevelDocument.DiagnosticTarget? {
        switch self {
        case .missingStart: return .start
        case .outOfBounds(let object): return .object(object.id)
        default: return nil
        }
    }
    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        case .missingStart: return "起跑線需要可安全站立或懸掛的平台、危險物或加速方塊，並保留起跑空間。"
        case .outOfBounds: return "有物件超出地圖範圍，請移回範圍內。"
        case .unsupportedVersion: return "此地圖版本尚不支援，請保留原檔。"
        }
    }
}

extension EditorObject {
    var bounds: CGRect {
        CGRect(x: position.x - footprint.width / 2, y: position.y - size / 2,
               width: footprint.width, height: size)
    }
}

struct StartConfiguration: Equatable, Sendable {
    let position: CGPoint
    let gravity: CGFloat
}

extension LevelDocument {
    var dimensions: CGSize { mapSize.canvasSize(height: canvasHeight) }
    var hasGeneratedCheckpoints: Bool {
        objects.contains { $0.kind == .checkpoint && $0.respawnAnchor != nil }
    }

    func editorObjects(at height: CGFloat) -> [EditorObject] {
        // 載入存檔時保留 X；格點吸附只發生在使用者放置、拖曳或縮放時。
        objects.filter { $0.kind != .spawn }.fittingMapHeight(from: canvasHeight, to: height)
    }

    func validateStorage(isCancelled: () -> Bool = { false }) throws {
        if isCancelled() { throw CancellationError() }
        guard formatVersion == 1, canvasHeight.isFinite, canvasHeight >= 80, canvasHeight <= 10000,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              objects.count <= 10000 else {
            throw LevelError.invalid("地圖資料或版本無效，請保留原存檔。")
        }
        var ids = Set<UUID>()
        for object in objects {
            if isCancelled() { throw CancellationError() }
            guard ids.insert(object.id).inserted else {
                throw LevelError.invalid("地圖資料或版本無效，請保留原存檔。")
            }
            guard object.position.x.isFinite, object.position.y.isFinite,
                  object.size.isFinite, object.size > 0, object.size <= 10000 else {
                throw LevelError.invalid("地圖包含無效座標或尺寸。")
            }
        }
    }

    static func centeredStartX(viewportWidth: CGFloat) -> CGFloat { viewportWidth / 2 }

    func startPosition(isCancelled: () -> Bool = { false }) throws -> CGPoint {
        try startConfiguration(isCancelled: isCancelled).position
    }

    func startConfiguration(x: CGFloat = RunSimulation.radius,
                            isCancelled: () -> Bool = { false }) throws -> StartConfiguration {
        guard let first = try startConfigurations(x: x, isCancelled: isCancelled).first else {
            throw LevelError.missingStart
        }
        return first
    }

    func startConfigurations(x: CGFloat = RunSimulation.radius,
                             isCancelled: () -> Bool = { false }) throws -> [StartConfiguration] {
        if isCancelled() { throw CancellationError() }
        let radius = RunSimulation.radius
        let mapBounds = CGRect(origin: .zero, size: dimensions)
        let clearanceTolerance: CGFloat = 0.000001
        let left = x - radius
        let right = x + radius
        var topFaces = Set<CGFloat>()
        var bottomFaces = Set<CGFloat>()
        var blockers = [CGRect]()
        for object in objects {
            if isCancelled() { throw CancellationError() }
            guard object.kind != .spawn && !object.isFullHeightMarker else { continue }
            let bounds = object.bounds
            if object.kind.isSolid, RunSimulation.overlapsSupport(from: left, to: right, bounds: bounds) {
                if object.spawnFace != .bottom { topFaces.insert(bounds.minY) }
                if object.spawnFace != .top { bottomFaces.insert(bounds.maxY) }
            }
            // 排除接觸邊線；水平與垂直都必須有實際重疊。
            if bounds.maxY - bounds.minY > clearanceTolerance &&
                min(right, bounds.maxX) - max(left, bounds.minX) > clearanceTolerance {
                blockers.append(bounds)
            }
        }

        // 按高度掃描一次，避免每個候選起跑面都重掃全部障礙物。
        try blockers.sort {
            if isCancelled() { throw CancellationError() }
            return $0.minY < $1.minY
        }
        var starts: [StartConfiguration] = []
        for gravity: CGFloat in [1, -1] {
            let faces = try (gravity > 0 ? topFaces : bottomFaces).sorted {
                if isCancelled() { throw CancellationError() }
                return $0 < $1
            }
            var blockerIndex = 0
            var bottommost = -CGFloat.infinity
            var clearStarts: [StartConfiguration] = []
            for face in faces {
                if isCancelled() { throw CancellationError() }
                let y = face - gravity * radius
                let player = CGRect(x: left, y: y - radius, width: radius * 2, height: radius * 2)
                guard mapBounds.contains(player) else { continue }
                while blockerIndex < blockers.count &&
                    player.maxY - blockers[blockerIndex].minY > clearanceTolerance {
                    if isCancelled() { throw CancellationError() }
                    bottommost = max(bottommost, blockers[blockerIndex].maxY)
                    blockerIndex += 1
                }
                if bottommost - player.minY <= clearanceTolerance {
                    clearStarts.append(StartConfiguration(position: CGPoint(x: x, y: y), gravity: gravity))
                }
            }
            // 保持原有的單人驗證順序：優先最低的向下站立面，再找最高的倒掛面。
            starts.append(contentsOf: gravity > 0 ? Array(clearStarts.reversed()) : clearStarts)
        }
        return starts
    }

    func runwayStarts(viewportWidth: CGFloat = 850, startX: CGFloat? = nil,
                       parameters: GameParameters = .init(), isCancelled: () -> Bool) throws -> [StartConfiguration] {
        let candidates = try startConfigurations(x: startX ?? Self.centeredStartX(viewportWidth: viewportWidth), isCancelled: isCancelled)
        return try RunSimulation.safeRunwayStarts(in: self, candidates: candidates, viewportWidth: viewportWidth,
                                                  parameters: parameters, isCancelled: isCancelled)
    }

    static func supportedStarts(from candidates: [StartConfiguration]) -> [StartConfiguration] {
        let diameter = RunSimulation.radius * 2
        let sorted = candidates.sorted {
            $0.position.y == $1.position.y ? $0.gravity > $1.gravity : $0.position.y < $1.position.y
        }
        var starts: [StartConfiguration] = []
        // 同一 X 與等高碰撞盒，依 Y 從上往下挑可得最多互不重疊的起點。
        for start in sorted {
            if let previous = starts.last, start.position.y - previous.position.y < diameter {
                continue
            }
            starts.append(start)
            if starts.count == 4 { break }
        }
        return starts
    }

    static func randomStarts(from candidates: [StartConfiguration], playerCount: Int) -> [StartConfiguration] {
        guard (1...4).contains(playerCount) else { return [] }
        if playerCount == 1 { return candidates.randomElement().map { [$0] } ?? [] }

        let sorted = candidates.sorted { $0.position.y < $1.position.y }
        let diameter = RunSimulation.radius * 2
        var next = Array(repeating: sorted.count, count: sorted.count)
        var nextIndex = 0
        for index in sorted.indices {
            nextIndex = max(nextIndex, index + 1)
            while nextIndex < sorted.count && sorted[nextIndex].position.y - sorted[index].position.y < diameter {
                nextIndex += 1
            }
            next[index] = nextIndex
        }

        // 每次只從還能排下所有剩餘玩家的候選中抽，避免抽到相鄰的起點而讓最後一人無位可站。
        var capacity = Array(repeating: 0, count: sorted.count + 1)
        for index in sorted.indices.reversed() {
            capacity[index] = max(capacity[index + 1], 1 + capacity[next[index]])
        }
        guard capacity[0] >= playerCount else { return [] }
        var starts: [StartConfiguration] = []
        var firstIndex = 0
        for remaining in stride(from: playerCount - 1, through: 0, by: -1) {
            let eligible = (firstIndex..<sorted.count).filter { capacity[next[$0]] >= remaining }
            guard let index = eligible.randomElement() else { return [] }
            starts.append(sorted[index])
            firstIndex = next[index]
        }
        return starts.shuffled()
    }

    static func playerCapacityLabel(_ capacity: Int) -> String {
        switch capacity {
        case 0: "無可用起點"
        case 1: "僅可單人遊玩"
        default: "可供 1～\(capacity) 人遊玩"
        }
    }

    func validateForPlay(startX: CGFloat = RunSimulation.radius, isCancelled: () -> Bool = { false }) throws {
        _ = try validatedStartConfiguration(x: startX, isCancelled: isCancelled)
    }

    func validatedStartConfiguration(x: CGFloat = RunSimulation.radius, isCancelled: () -> Bool) throws -> StartConfiguration {
        try validateStorage(isCancelled: isCancelled)
        let hasFinish = try objects.contains {
            if isCancelled() { throw CancellationError() }
            return $0.kind == .finish
        }
        guard hasFinish else {
            throw LevelError.invalid("試玩需要至少一個終點方塊。")
        }
        let mapBounds = CGRect(origin: .zero, size: dimensions).insetBy(dx: -0.01, dy: -0.01)
        for object in objects {
            if isCancelled() { throw CancellationError() }
            guard object.kind == .spawn || mapBounds.contains(object.bounds(inMapHeight: canvasHeight)) else {
                throw LevelError.outOfBounds(object)
            }
        }
        return try startConfiguration(x: x, isCancelled: isCancelled)
    }
}


extension LevelDocument {
    enum DiagnosticTarget: Sendable {
        case start
        case object(UUID)
    }

    static func sampleLevel(in bundle: Bundle = .main) throws -> LevelDocument {
        guard let url = bundle.url(forResource: "SampleLevel", withExtension: "json") else {
            throw LevelError.invalid("找不到範本地圖，請返回後使用編輯器試玩。")
        }
        let map = try JSONDecoder().decode(LevelDocument.self, from: Data(contentsOf: url))
        try map.validateForPlay()
        return map
    }
}
