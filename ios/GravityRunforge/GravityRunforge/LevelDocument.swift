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

    // 保留出生點的解碼值以讀取舊地圖，新地圖不再提供此工具。
    static let paletteKinds = allCases.filter { $0 != .spawn }

    var aspectRatio: CGFloat {
        switch self {
        case .platform, .speed: 3
        case .checkpoint, .finish: 0.27
        case .hazard, .spawn: 1
        }
    }

    func snappedPlacement(_ point: CGPoint, tileSize: CGFloat = 40) -> CGPoint {
        guard aspectRatio > 1 || self == .hazard else { return point.snappedToGrid }
        let width = tileSize * aspectRatio
        return CGPoint(
            x: ((point.x - width / 2) / width).rounded() * width + width / 2,
            y: point.y
        )
    }
}

enum MapSizeOption: String, CaseIterable, Identifiable, Codable {
    case xs = "XS"
    case small = "S"
    case medium = "M"
    case large = "L"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .xs: "XS（2000）"
        case .small: "S（8000）"
        case .medium: "M（10000）"
        case .large: "L（12000）"
        }
    }

    func canvasSize(height: CGFloat) -> CGSize {
        switch self {
        case .xs: CGSize(width: 2000, height: height)
        case .small: CGSize(width: 8000, height: height)
        case .medium: CGSize(width: 10000, height: height)
        case .large: CGSize(width: 12000, height: height)
        }
    }
}

struct EditorObject: Identifiable, Codable, Equatable {
    var id = UUID()
    let kind: EditorObjectKind
    var position: CGPoint
    var size: CGFloat = 40
    // 舊地圖缺少此欄位，保留原本的局部觸發區。
    var spansMapHeight: Bool? = nil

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
    func fittingMapHeight(from oldHeight: CGFloat, to newHeight: CGFloat) -> [EditorObject] {
        guard oldHeight > 0, newHeight > 0, oldHeight != newHeight else { return self }
        return map { original in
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
            return object
        }
    }

    func normalizingTiles(in mapSize: CGSize? = nil) -> [EditorObject] {
        var seen = Set<String>()
        return compactMap { original in
            guard original.kind != .spawn else { return nil }
            guard original.kind.aspectRatio > 1 || original.kind == .hazard else { return original }
            var object = original
            object.position = object.kind.snappedPlacement(object.position, tileSize: object.size)
            if let mapSize { object.position = object.position.clampedToMap(size: mapSize, footprint: object.footprint) }
            let key = "\(object.kind.rawValue):\(object.position.x):\(object.position.y)"
            return seen.insert(key).inserted ? object : nil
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
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, objects: [EditorObject], mapSize: MapSizeOption = .small, canvasHeight: CGFloat, updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.objects = objects
        self.mapSize = mapSize
        self.canvasHeight = canvasHeight
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey { case formatVersion, id, name, objects, mapSize, canvasHeight, updatedAt }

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
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}


extension CGPoint {
    var snappedToGrid: CGPoint {
        CGPoint(x: (x / 40).rounded() * 40, y: (y / 40).rounded() * 40)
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
        (self / 40).rounded() * 40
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
        case .missingStart: return "地圖左端需要可安全站立或懸掛的平台、危險物或加速方塊，並保留起跑空間。"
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

struct StartConfiguration {
    let position: CGPoint
    let gravity: CGFloat
}

extension LevelDocument {
    var dimensions: CGSize { mapSize.canvasSize(height: canvasHeight) }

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

    func startPosition(isCancelled: () -> Bool = { false }) throws -> CGPoint {
        try startConfiguration(isCancelled: isCancelled).position
    }

    func startConfiguration(isCancelled: () -> Bool = { false }) throws -> StartConfiguration {
        if isCancelled() { throw CancellationError() }
        let radius = RunSimulation.radius
        let mapBounds = CGRect(origin: .zero, size: dimensions)
        let clearanceTolerance: CGFloat = 0.000001
        var supports = [CGRect]()
        var blockers = [CGRect]()
        for object in objects {
            if isCancelled() { throw CancellationError() }
            guard object.kind != .spawn && !object.isFullHeightMarker else { continue }
            let bounds = object.bounds
            if object.kind.isSolid, RunSimulation.overlapsSupport(from: 0, to: radius * 2, bounds: bounds) {
                supports.append(bounds)
            }
            // 排除接觸邊線；水平與垂直都必須有實際重疊。
            if bounds.maxY - bounds.minY > clearanceTolerance &&
                min(radius * 2, bounds.maxX) - max(0, bounds.minX) > clearanceTolerance {
                blockers.append(bounds)
            }
        }

        // 按高度掃描一次，避免每個候選起跑面都重掃全部障礙物。
        try blockers.sort {
            if isCancelled() { throw CancellationError() }
            return $0.minY < $1.minY
        }
        for gravity: CGFloat in [1, -1] {
            let faces = try supports.map { gravity > 0 ? $0.minY : $0.maxY }.sorted {
                if isCancelled() { throw CancellationError() }
                return $0 < $1
            }
            var blockerIndex = 0
            var bottommost = -CGFloat.infinity
            var lowestSafe: StartConfiguration?
            for face in faces {
                if isCancelled() { throw CancellationError() }
                let y = face - gravity * radius
                let player = CGRect(x: 0, y: y - radius, width: radius * 2, height: radius * 2)
                guard mapBounds.contains(player) else { continue }
                while blockerIndex < blockers.count &&
                    player.maxY - blockers[blockerIndex].minY > clearanceTolerance {
                    if isCancelled() { throw CancellationError() }
                    bottommost = max(bottommost, blockers[blockerIndex].maxY)
                    blockerIndex += 1
                }
                if bottommost - player.minY <= clearanceTolerance {
                    let start = StartConfiguration(position: CGPoint(x: radius, y: y), gravity: gravity)
                    if gravity < 0 { return start }
                    lowestSafe = start
                }
            }
            if let lowestSafe { return lowestSafe }
        }
        throw LevelError.missingStart
    }

    func validateForPlay(isCancelled: () -> Bool = { false }) throws {
        _ = try validatedStartConfiguration(isCancelled: isCancelled)
    }

    func validatedStartConfiguration(isCancelled: () -> Bool) throws -> StartConfiguration {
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
        return try startConfiguration(isCancelled: isCancelled)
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
