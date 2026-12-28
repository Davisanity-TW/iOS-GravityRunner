import Foundation
import CoreGraphics

@main struct PlaytestChecks {
    static func require(_ ok: Bool, _ message: String) {
        if !ok { print("FAIL: " + message); exit(1) }
    }
    static func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); require(false, "未拒絕：" + message) } catch { }
    }
    static func fixture() -> LevelDocument {
        LevelDocument(name: "測試", objects: [
            EditorObject(kind: .platform, position: CGPoint(x: 300, y: 380), size: 200),
            EditorObject(kind: .finish, position: CGPoint(x: 550, y: 260), size: 80)
        ], mapSize: .xs, canvasHeight: 480)
    }
    static func main() throws {
        let map = fixture()
        try map.validateForPlay()
        let restored = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(map))
        require(restored.objects[0].id == map.objects[0].id, "物件識別碼必須穩定")
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(map)) as! [String: Any]
        legacy.removeValue(forKey: "formatVersion")
        legacy.removeValue(forKey: "canvasHeight")
        legacy["objects"] = (legacy["objects"] as! [[String: Any]]) + [["id": UUID().uuidString, "kind":"出生點", "position":[0,0], "size":40]]
        let old = try JSONDecoder().decode(LevelDocument.self, from: JSONSerialization.data(withJSONObject: legacy))
        require(old.canvasHeight == 650 && old.objects.count == 3, "舊地圖預設與出生點解碼")
        legacy["formatVersion"] = 999
        rejects("未來版本") { _ = try JSONDecoder().decode(LevelDocument.self, from: JSONSerialization.data(withJSONObject: legacy)) }
        var invalid = map
        invalid.objects.removeLast()
        rejects("無終點") { try invalid.validateForPlay() }
        var multipleFinishes = map
        multipleFinishes.objects.append(EditorObject(kind: .finish, position: CGPoint(x: 1500, y: 260), size: 80))
        try multipleFinishes.validateForPlay()
        invalid = map; invalid.objects[0].position.x = .infinity
        rejects("無限座標") { try invalid.validateForPlay() }
        invalid = map; invalid.objects[0].position.x = -100
        rejects("越界") { try invalid.validateForPlay() }
        invalid = map
        invalid.objects.append(EditorObject(kind: .checkpoint, position: try map.startPosition()))
        invalid.objects.append(EditorObject(kind: .checkpoint, position: CGPoint(x: 14, y: 494), size: 20))
        invalid.canvasHeight = 520
        rejects("起點上下均無淨空") { try invalid.validateForPlay() }
        var edgeMap = map
        edgeMap.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 1940, y: 380)))
        let edgeReload = edgeMap.editorObjects(at: edgeMap.canvasHeight)
        require(edgeReload.last!.position.x == 1940, "XS右邊界重載維持原位")
        var ceilingFirst = map
        ceilingFirst.objects[0] = EditorObject(kind: .platform, position: CGPoint(x: 60, y: 460))
        ceilingFirst.objects.insert(EditorObject(kind: .platform, position: CGPoint(x: 60, y: 20)), at: 0)
        try ceilingFirst.validateForPlay()
        require(try ceilingFirst.startPosition() == CGPoint(x: 14, y: 426), "左端有地板與貼頂平台時優先站在地板")
        print("PASS: 共用地圖、舊版本、穩定ID、XS邊界與安全起點")
        let sample = try JSONDecoder().decode(LevelDocument.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        try sample.validateForPlay()
        let sampleStart = try sample.startPosition()
        var sampleRun = try RunSimulation(level: sample)
        for _ in 0..<10 { sampleRun.step(1.0 / 120) }
        require(sampleRun.status == .running && sampleRun.position.x > sampleStart.x, "範本可起跑（非通關證明）")
        print("PASS: 範本載入與安全起跑；未宣稱可通關")
        let bundleRoot = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("bundles-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: bundleRoot) }
        for name in ["Missing", "Invalid"] {
            let url = bundleRoot.appendingPathComponent(name + ".bundle")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": "test.tcai." + name, "CFBundlePackageType": "BNDL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appendingPathComponent("Info.plist"))
            if name == "Invalid" { try Data("invalid JSON".utf8).write(to: url.appendingPathComponent("SampleLevel.json")) }
            guard let bundle = Bundle(url: url) else { throw LevelError.invalid("測試Bundle無法建立") }
            require((bundle.url(forResource: "SampleLevel", withExtension: "json") != nil) == (name == "Invalid"), "合成資源的存在狀態符合案例")
            do {
                _ = try LevelDocument.sampleLevel(in: bundle)
                require(false, "缺檔或無效格式必須失敗")
            } catch LevelError.invalid {
                require(name == "Missing", "只有缺檔案例回報找不到範本")
            } catch is DecodingError {
                require(name == "Invalid", "存在但無效的JSON應回報解碼失敗")
            }
        }
        if CommandLine.arguments.count > 3 {
            guard let bundle = Bundle(path: CommandLine.arguments[3]) else { throw LevelError.invalid("建置後App Bundle無法開啟") }
            let builtSample = try LevelDocument.sampleLevel(in: bundle)
            require(builtSample.objects.count == sample.objects.count && builtSample.objects.map(\.id) == sample.objects.map(\.id), "正式入口讀取建置後App Bundle")
            print("PASS: 建置後App Bundle透過正式入口載入範本，缺檔與無效格式拒絕")
        } else { print("SKIP: 未提供建置後App Bundle；核心與合成錯誤路徑仍執行") }



        let dir = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        let suite = "tcai-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LocalMapStore(directory: dir, defaults: defaults)
        defaults.set(try JSONEncoder().encode([old]), forKey: "gravity-runforge.saved-maps.v1")
        require(try store.load().count == 1, "舊資料遷移")
        require(defaults.data(forKey: "gravity-runforge.saved-maps.v1") != nil, "遷移不得刪除原資料")
        for n in 1...5 { var version = map; version.name = "版本\(n)"; try store.save([version]) }
        let fresh = LocalMapStore(directory: dir, defaults: defaults)
        require(try fresh.load()[0].name == "版本5", "新實例讀取原子存檔")
        require((1...3).allSatisfy { FileManager.default.fileExists(atPath: dir.appendingPathComponent("maps.backup-\($0).json").path) }, "保留三版備份")
        try Data("corrupt".utf8).write(to: dir.appendingPathComponent("maps.json"))
        require(try fresh.load()[0].name == "版本4", "主檔損壞讀取最新有效備份")
        require(fresh.recoveryNotice != nil, "備份復原必須通知使用者")
        let historyBefore = try (1...3).map { try Data(contentsOf: dir.appendingPathComponent("maps.backup-\($0).json")) }
        var replacement = map; replacement.name = "復原後儲存"
        try fresh.save([replacement])
        let historyAfter = try (1...3).map { try Data(contentsOf: dir.appendingPathComponent("maps.backup-\($0).json")) }
        require(historyBefore == historyAfter, "備份復原後儲存不得丟失第三代歷史")
        require(try fresh.load()[0].name == "復原後儲存", "復原後可安全存檔")
        var nullVersion = try JSONSerialization.jsonObject(with: JSONEncoder().encode([map])) as! [[String: Any]]
        nullVersion[0]["formatVersion"] = NSNull()
        try JSONSerialization.data(withJSONObject: nullVersion).write(to: dir.appendingPathComponent("maps.json"))
        let loadedNull = try fresh.load()[0]
        require(loadedNull.formatVersion == 1 && loadedNull.name == map.name && fresh.recoveryNotice == nil, "null版本應直接讀取主檔且沿用預設")
        nullVersion[0]["formatVersion"] = "bad-version"
        try JSONSerialization.data(withJSONObject: nullVersion).write(to: dir.appendingPathComponent("maps.json"))
        require(try fresh.load()[0].name == "版本4" && fresh.recoveryNotice != nil, "錯誤型別版本可回退有效備份")
        nullVersion[0]["formatVersion"] = false
        try JSONSerialization.data(withJSONObject: nullVersion).write(to: dir.appendingPathComponent("maps.json"))
        require(try fresh.load()[0].name == "版本4" && fresh.recoveryNotice != nil, "布林版本值應回退有效備份")
        try fresh.save([replacement])
        var future = try JSONSerialization.jsonObject(with: JSONEncoder().encode([map])) as! [[String: Any]]
        future[0]["formatVersion"] = 999
        let futureData = try JSONSerialization.data(withJSONObject: future)
        try futureData.write(to: dir.appendingPathComponent("maps.json"))
        rejects("未來版本不能降回舊備份") { _ = try fresh.load() }
        rejects("未來版本不能覆寫") { try fresh.save([map]) }
        require(try Data(contentsOf: dir.appendingPathComponent("maps.json")) == futureData, "原未來版本保持完整")
        try JSONEncoder().encode([map]).write(to: dir.appendingPathComponent("maps.json"))
        for n in 1...3 {
            let url = dir.appendingPathComponent("maps.backup-\(n).json")
            let oldBackup = try Data(contentsOf: url)
            try futureData.write(to: url)
            rejects("任一備份有未來版本都不得覆寫") { try fresh.save([map]) }
            require(try Data(contentsOf: url) == futureData, "未來版本備份保持完整")
            try oldBackup.write(to: url)
        }
        var badFirst = try JSONSerialization.jsonObject(with: JSONEncoder().encode(map)) as! [String: Any]
        badFirst.removeValue(forKey: "name")
        let mixed = try JSONSerialization.data(withJSONObject: [badFirst, future[0]])
        let firstBackup = dir.appendingPathComponent("maps.backup-1.json")
        try mixed.write(to: firstBackup)
        rejects("損壞地圖不能遮蔽後面的未知版本") { try fresh.save([map]) }
        require(try Data(contentsOf: firstBackup) == mixed, "混合未知版本不得被覆寫")
        let malformedRow = try JSONSerialization.data(withJSONObject: [42, future[0]])
        try malformedRow.write(to: firstBackup)
        rejects("非地圖項目不能遮蔽後面的未知版本") { try fresh.save([map]) }
        require(try Data(contentsOf: firstBackup) == malformedRow, "含非地圖項目的未知版本仍保持完整")
        for n in 1...3 {
            var history = map; history.name = "世代\(4-n)"
            try JSONEncoder().encode([history]).write(to: dir.appendingPathComponent("maps.backup-\(n).json"))
        }
        try Data("corrupt".utf8).write(to: firstBackup)
        var fifth = map; fifth.name = "世代5"
        try JSONEncoder().encode([fifth]).write(to: dir.appendingPathComponent("maps.json"))
        var sixth = map; sixth.name = "世代6"
        try fresh.save([sixth])
        let historyNames = try (1...3).map { n in
            try JSONDecoder().decode([LevelDocument].self, from: Data(contentsOf: dir.appendingPathComponent("maps.backup-\(n).json")))[0].name
        }
        require(historyNames == ["世代5", "世代2", "世代1"], "壞掉的中間備份不可排擠其他有效歷史")
        for file in ["maps.json", "maps.backup-1.json", "maps.backup-2.json", "maps.backup-3.json"] {
            try Data("corrupt".utf8).write(to: dir.appendingPathComponent(file))
        }
        rejects("全部損壞不能默默降回舊UserDefaults") { _ = try fresh.load() }
        rejects("全部損壞不能覆寫") { try fresh.save([map]) }
        print("PASS: 遷移、三版備份、重開載入、損壞復原與拒絕覆寫")

        let capacityDirectory = dir.appendingPathComponent("capacity")
        let capacityStore = LocalMapStore(directory: capacityDirectory, defaults: defaults)
        require(LocalMapStore.maxMapCount == 20, "本機容量必須為真實 20 張")
        let maps = (0...20).map { index in
            LevelDocument(name: "地圖 \(index + 1)", objects: map.objects, mapSize: map.mapSize,
                          canvasHeight: map.canvasHeight, updatedAt: Date(timeIntervalSince1970: Double(index)))
        }
        // 模擬舊版十張存檔；擴容與重開不得改動既有資料。
        let legacyLibrary = Array(maps.prefix(10))
        try capacityStore.save(legacyLibrary)
        let legacyData = try Data(contentsOf: capacityDirectory.appendingPathComponent("maps.json"))
        let legacyReloaded = try LocalMapStore(directory: capacityDirectory, defaults: defaults).load()
        require(legacyReloaded.count == 10 &&
                Set(legacyReloaded.map(\.id)) == Set(legacyLibrary.map(\.id)), "保留舊十張地圖")
        let fullLibrary = Array(maps.prefix(20))
        try capacityStore.save(fullLibrary)
        let primaryFile = capacityDirectory.appendingPathComponent("maps.json")
        let fullData = try Data(contentsOf: primaryFile)
        require(try capacityStore.load().count == 20, "實際成功保存二十張")
        require(try Data(contentsOf: capacityDirectory.appendingPathComponent("maps.backup-1.json")) == legacyData,
                "擴容保留舊十張原始備份")
        rejects("第 21 張不得覆寫地圖庫") { try capacityStore.save(maps) }
        require(try Data(contentsOf: primaryFile) == fullData, "超過上限時必須保留原存檔")
        require(try Data(contentsOf: capacityDirectory.appendingPathComponent("maps.backup-1.json")) == legacyData,
                "拒絕第二十一張不得輪替備份")

        var editedLibrary = fullLibrary
        editedLibrary[0].name = "更新後的地圖"
        editedLibrary[0].objects[0].position.x += 40
        editedLibrary[0].updatedAt = Date(timeIntervalSince1970: 100)
        try capacityStore.save(editedLibrary)
        let reopenedLibrary = try LocalMapStore(directory: capacityDirectory, defaults: defaults).load()
        require(reopenedLibrary.count == 20 &&
                Set(reopenedLibrary.map(\.id)) == Set(editedLibrary.map(\.id)), "更新既有地圖不可影響其餘十九張")
        require(reopenedLibrary[0].name == editedLibrary[0].name &&
                reopenedLibrary[0].updatedAt == editedLibrary[0].updatedAt &&
                reopenedLibrary[0].objects == editedLibrary[0].objects, "重開後復原名稱、更新時間及實際編輯內容")
        print("PASS: 地圖庫上限、既有地圖在滿額時可更新、重開復原")

        var run = try RunSimulation(level: map)
        let start = run.position
        run.step(1.0 / 120)
        require(run.position.x > start.x, "持續向右跑")
        run.flip()
        for _ in 0..<10 { run.step(1.0 / 120) }
        require(run.position.y < start.y, "翻轉後向上")
        run.restart(); require(run.position == start && run.status == .running, "重試回起點")
        for _ in 0..<600 { run.step(1.0 / 120) }
        require(run.status == .won, "穿越終點通關")
        var hazardMap = map
        hazardMap.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 140, y: 260)))
        run = try RunSimulation(level: hazardMap); run.setViewportWidth(200)
        for _ in 0..<200 { run.step(1.0 / 120) }
        require(run.status == .dead, "被危險物卡至畫面外死亡")
        var checkpointMap = hazardMap
        checkpointMap.objects.append(EditorObject(kind: .checkpoint, position: CGPoint(x: 100, y: 260), size: 80))
        run = try RunSimulation(level: checkpointMap); run.setViewportWidth(200)
        for _ in 0..<200 { run.step(1.0 / 120) }
        require(run.status == .dead, "checkpoint後卡至畫面外")
        run.restart(); require(run.position.x > start.x && run.position.x < 120, "從checkpoint復活")
        var gap = map; gap.objects[0].size = 40; gap.objects[0].position = CGPoint(x: 60, y: 380)
        run = try RunSimulation(level: gap)
        for _ in 0..<600 { run.step(1.0 / 120) }
        require(run.status == .dead, "掉出安全區死亡")
        var speedMap = map; speedMap.objects[0] = EditorObject(kind: .speed, position: map.objects[0].position, size: 200)
        var fast = try RunSimulation(level: speedMap)
        var normal = try RunSimulation(level: map)
        for _ in 0..<60 { fast.step(1.0 / 120); normal.step(1.0 / 120) }
        require(fast.position.x > normal.position.x + 29.9, "加速平台提高跑速")
        var ceilingMap = map
        ceilingMap.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 300, y: 100), size: 200))
        run = try RunSimulation(level: ceilingMap); run.flip()
        for _ in 0..<50 { run.step(1.0 / 120) }
        require(run.grounded && abs(run.position.y - 214) < 0.01, "天花板附著")
        run.flip()
        for _ in 0..<50 { run.step(1.0 / 120) }
        require(run.grounded && abs(run.position.y - 266) < 0.01, "翻轉回平台")
        var wallMap = map
        wallMap.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 260, y: 220), size: 80))
        run = try RunSimulation(level: wallMap)
        for _ in 0..<30 { run.step(0.1) }
        require(run.status == .dead && run.position.x < 150, "低幀率不可穿牆")
        var seam = map
        seam.objects = [
            EditorObject(kind: .platform, position: CGPoint(x: 60, y: 380)),
            EditorObject(kind: .speed, position: CGPoint(x: 180, y: 380)),
            EditorObject(kind: .finish, position: CGPoint(x: 550, y: 260), size: 80)
        ]
        var reversed = seam; reversed.objects.reverse()
        var left = try RunSimulation(level: seam), right = try RunSimulation(level: reversed)
        for _ in 0..<100 {
            left.step(1.0 / 120); right.step(1.0 / 120)
            require(left.position == right.position && left.status == right.status, "平台接縫加速不受放置順序影響")
        }
        var staggered = map
        staggered.objects = [
            EditorObject(kind: .platform, position: CGPoint(x: 60, y: 120)),
            EditorObject(kind: .platform, position: CGPoint(x: 240, y: 221)),
            EditorObject(kind: .speed, position: CGPoint(x: 240, y: 222)),
            map.objects[1]
        ]
        var staggeredReverse = staggered; staggeredReverse.objects.reverse()
        left = try RunSimulation(level: staggered); right = try RunSimulation(level: staggeredReverse)
        for _ in 0..<180 {
            left.step(1.0 / 120); right.step(1.0 / 120)
            require(left.position == right.position && left.status == right.status, "不同高度碰撞只採用最先到達的承重面")
        }
        print("PASS: 奔跑、翻轉、終點、危險物、checkpoint、落下、加速、天花板、低幀率及不同高度順序無關碰撞")
    }
}
