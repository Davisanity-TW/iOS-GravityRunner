import Foundation
import CoreFoundation

final class LocalMapStore {
    private(set) var recoveryNotice: String?
    static let maxMapCount = 10
    static let shared = LocalMapStore()
    private let directory: URL
    private let defaults: UserDefaults
    private let key = "gravity-runforge.saved-maps.v1"

    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GravityRunforge", isDirectory: true)
        self.defaults = defaults
    }

    private var draft: URL { directory.appendingPathComponent("draft.json") }
    private var primary: URL { directory.appendingPathComponent("maps.json") }
    private func backup(_ index: Int) -> URL { directory.appendingPathComponent("maps.backup-\(index).json") }

    private func decode(_ data: Data) throws -> [SavedMap] {
        // 先檢查全部版本，避免前一張壞地圖遮蔽後面的未知版本。
        if let rows = try JSONSerialization.jsonObject(with: data) as? [Any] {
            for case let row as [String: Any] in rows {
                if let number = row["formatVersion"] as? NSNumber,
                   CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let version = number as? Int, version != 1 {
                    throw LevelError.unsupportedVersion
                }
            }
        }
        let maps = try JSONDecoder().decode([SavedMap].self, from: data)
        guard maps.count <= Self.maxMapCount, Set(maps.map(\.id)).count == maps.count else {
            throw LevelError.invalid("地圖數量或識別碼無效。")
        }
        for map in maps { try map.validateStorage() }
        return maps.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func lastValidData() throws -> (data: Data, url: URL)? {
        var foundFile = false
        for url in [primary] + (1...3).map(backup) {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            foundFile = true
            guard let data = try? Data(contentsOf: url) else { continue }
            do {
                _ = try decode(data)
                if url != primary { recoveryNotice = "主存檔無法讀取，已載入最近的有效備份；部分最近編輯可能未保留。" }
                return (data, url)
            } catch LevelError.unsupportedVersion {
                // 新版本不是損壞；禁止降回舊備份後覆蓋較新的資料。
                throw LevelError.unsupportedVersion
            } catch { continue }
        }
        if foundFile { throw LevelError.invalid("地圖與備份無法讀取；已停止儲存，請保留檔案以便復原。") }
        return nil
    }

    func load() throws -> [SavedMap] {
        recoveryNotice = nil
        if let result = try lastValidData() { return try decode(result.data) }
        guard let legacy = defaults.data(forKey: key) else { return [] }
        let maps = try decode(legacy)
        try save(maps)
        // 原UserDefaults保留，只有新檔成功寫入後才視為遷移完成。
        return maps
    }

    func playCandidates() -> (maps: [LevelDocument], bundledMapID: UUID?, notice: String?) {
        var maps: [LevelDocument] = []
        var notice: String?
        do {
            maps = try load()
            notice = recoveryNotice
        } catch {
            notice = "無法讀取本機地圖。\(error.localizedDescription)"
        }
        do {
            let sample = try LevelDocument.sampleLevel()
            // 同一識別碼保留隨 App 發布的原始幾何和對應的通關見證。
            maps.removeAll { $0.id == sample.id }
            maps.insert(sample, at: 0)
            return (maps, sample.id, notice)
        } catch {
            return (maps, nil, notice ?? "無法讀取內建地圖。\(error.localizedDescription)")
        }
    }

    func loadDraft() throws -> SavedMap? {
        guard FileManager.default.fileExists(atPath: draft.path) else { return nil }
        let map = try JSONDecoder().decode(SavedMap.self, from: Data(contentsOf: draft))
        try map.validateStorage()
        return map
    }

    func saveDraft(_ map: SavedMap) throws {
        // 檔案損壞或來自新版時保留原檔，避免自動存檔蓋掉它。
        _ = try loadDraft()
        try map.validateStorage()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(map).write(to: draft, options: .atomic)
    }

    func preserveForGeneration(_ map: SavedMap, currentMapID: UUID?) throws {
        guard let currentMapID else {
            try saveDraft(map)
            return
        }
        // 以最新清單更新原 ID，不覆蓋背景生成的新圖，也不重複新增原圖。
        var maps = try load()
        guard map.id == currentMapID,
              let index = maps.firstIndex(where: { $0.id == currentMapID }) else {
            throw LevelError.invalid("原地圖已不存在，已停止生成以保護目前內容。")
        }
        maps[index] = map
        try save(maps)
    }

    func removeDraft(for id: UUID) throws {
        guard try loadDraft()?.id == id else { return }
        try FileManager.default.removeItem(at: draft)
    }

    func save(_ maps: [SavedMap]) throws {
        let data = try JSONEncoder().encode(maps)
        _ = try decode(data)
        let previous = try lastValidData()
        // 寫入前檢查三份備份；不支援的版本不可被舊版程式覆蓋。
        let older = try (1...3).map { index -> Data? in
            let url = backup(index)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            do { _ = try decode(data); return data }
            catch LevelError.unsupportedVersion { throw LevelError.unsupportedVersion }
            catch { return nil }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let previous, previous.url == primary {
            let versions = ([previous.data] + older.compactMap { $0 }).prefix(3)
            for (index, version) in versions.enumerated().reversed() {
                try version.write(to: backup(index + 1), options: .atomic)
            }
        }
        // 從備份復原時保留既有三代，只原子寫回新的主檔。
        try data.write(to: primary, options: .atomic)
    }
}
