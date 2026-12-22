import Foundation
import CoreGraphics

@main struct RunRulesChecks {
    static func require(_ value: Bool, _ message: String) {
        guard value else { print("FAIL: " + message); exit(1) }
    }
    static func fixture() -> LevelDocument {
        LevelDocument(name: "碰撞契約", objects: [
            EditorObject(kind: .platform, position: CGPoint(x: 300, y: 380), size: 200),
            EditorObject(kind: .finish, position: CGPoint(x: 550, y: 260), size: 80)
        ], mapSize: .xs, canvasHeight: 480)
    }
    static func advance(_ run: inout RunSimulation, _ ticks: Int) {
        for _ in 0..<ticks { run.step(1.0 / 120) }
    }
    static func checkGrazingWall(mirrored: Bool) throws {
        func tile(_ kind: EditorObjectKind, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) -> EditorObject {
            EditorObject(kind: kind, position: CGPoint(x: x, y: mirrored ? 300 - y : y), size: size)
        }
        let wall = tile(.hazard, 119.9, 152.02, 40)
        let finish = tile(.finish, 150, 186, 20)
        let ceilingStartBlocker = mirrored ? [tile(.checkpoint, 14, 238, 20)] : []
        let supports = [
            [tile(.platform, 150, 250, 100)],
            [tile(.platform, 35.25, 211.75, 23.5), tile(.platform, 220.5, 250, 100)],
            [tile(.platform, 36, 212, 24)]
        ]
        for tiles in supports {
            let level = LevelDocument(name: "貼面擦牆", objects: tiles + [wall, finish] + ceilingStartBlocker,
                                      mapSize: .xs, canvasHeight: 300)
            var run = try RunSimulation(level: level)
            require(run.gravity == (mirrored ? -1 : 1), "擦牆案例應從指定支撐面開跑")
            advance(&run, 47)
            require(run.grounded && !run.isBlocked, "走過接縫仍附著且尚未碰牆")
            // 牆在第 48 步內，垂直只重疊 0.02；短支撐在該步終點才離面。
            for _ in 0..<8 {
                advance(&run, 1)
                let wallX = wall.bounds.minX - RunSimulation.radius
                require(run.status == .running && run.grounded && run.isBlocked && run.position.x == wallX,
                        "已有支撐時，連續步進都不可擦入側牆")
            }
        }
        let ledge = tile(.platform, 35.625, 211.875, 23.75)
        let level = LevelDocument(name: "先離面再掠過牆角", objects: [ledge, wall, finish] + ceilingStartBlocker,
                                  mapSize: .xs, canvasHeight: 300)
        var run = try RunSimulation(level: level)
        advance(&run, 47)
        require(run.grounded, "第 47 步仍在短支撐上")
        advance(&run, 1)
        require(run.status == .running && !run.grounded && !run.isBlocked && run.position.x + 14 > wall.bounds.minX,
                "同一步先離面、再有足夠垂直位移時，應能掠過牆角")
    }

    static func checkLandingBeforeWall(mirrored: Bool) throws {
        func tile(_ kind: EditorObjectKind, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) -> EditorObject {
            EditorObject(kind: kind, position: CGPoint(x: x, y: mirrored ? 300 - y : y), size: size)
        }
        let ledge = tile(.platform, 35, 190 + 35.0 / 3, 70.0 / 3)
        let landing = tile(.platform, 250, 250, 100)
        let finish = tile(.finish, 250, 186, 20)
        let ceilingStartBlocker = mirrored ? [tile(.checkpoint, 14, 235, 20)] : []
        for clearsWall in [false, true] {
            // 第 64 步先碰 y=200，再到 x=123.985。第二例的方塊與落地面共平面。
            let wall = tile(.hazard, 143.985, clearsWall ? 220 : 152.51481481481483, 40)
            let level = LevelDocument(name: "同一步先落地再到側牆",
                                      objects: [ledge, landing, wall, finish] + ceilingStartBlocker,
                                      mapSize: .xs, canvasHeight: 300)
            var run = try RunSimulation(level: level)
            require(run.gravity == (mirrored ? -1 : 1), "落地側撞案例應使用指定重力")
            advance(&run, 63)
            require(!run.grounded && !run.isBlocked, "進入碰撞步前應仍在空中")
            advance(&run, 1)
            let radius = RunSimulation.radius
            let landedY = mirrored ? landing.bounds.maxY + radius : landing.bounds.minY - radius
            require(run.status == .running && run.grounded && run.position.y == landedY, "應先落在支撐面")
            if clearsWall {
                require(!run.isBlocked && run.position.x + radius > wall.bounds.minX,
                        "落地後與共平面方塊僅相切，應能繼續前進")
            } else {
                require(run.isBlocked && run.position.x == wall.bounds.minX - radius,
                        "應用落地後的高度擋住側撞，不得穿入危險物")
                advance(&run, 40)
                require(run.status == .dead && run.position.x == wall.bounds.minX - radius,
                        "不翻轉時應一直卡到畫面左緣，不能穿牆到終點")
            }
        }
    }

    static func checkNarrowSupport(mirrored: Bool) throws {
        func tile(_ kind: EditorObjectKind, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) -> EditorObject {
            EditorObject(kind: kind, position: CGPoint(x: x, y: mirrored ? 220 - y : y), size: size)
        }
        // 天花板鏡像須貼近上界，讓左端上表面沒有合法起跑空間。
        let floorY: CGFloat = mirrored ? 200 : 150
        let floor = tile(.platform, 30, floorY, 20)
        let narrow = tile(.hazard, 100, floorY - 5, 0.0005)
        let finish = tile(.finish, 150, 160, 20)
        let bounds = narrow.bounds
        let width = 2 * RunSimulation.radius
        require(!RunSimulation.overlapsSupport(from: bounds.minX - width, to: bounds.minX, bounds: bounds)
                && !RunSimulation.overlapsSupport(from: bounds.maxX, to: bounds.maxX + width, bounds: bounds),
                "窄支撐的左右兩端皆不可僅靠邊線附著")
        require(RunSimulation.overlapsSupport(from: bounds.midX - width, to: bounds.midX, bounds: bounds)
                && RunSimulation.overlapsSupport(from: bounds.midX, to: bounds.midX + width, bounds: bounds),
                "窄支撐的左右兩端皆接受真重疊")
        let level = LevelDocument(name: "極窄正面接觸", objects: [floor, narrow, finish],
                                  mapSize: .xs, canvasHeight: 220)
        var run = try RunSimulation(level: level)
        require(run.gravity == (mirrored ? -1 : 1), "窄支撐案例應從指定支撐面開跑")
        advance(&run, 45)
        require(!run.grounded && !run.isBlocked, "走出支撐邊緣應離面")
        advance(&run, 12)
        let surfaceY = mirrored ? narrow.bounds.maxY + RunSimulation.radius
            : narrow.bounds.minY - RunSimulation.radius
        require(run.status == .running && run.grounded && !run.isBlocked && run.position.y == surfaceY,
                "正面碰到寬 0.0005 的危險物應正常附著")

        let radius = RunSimulation.radius
        for kind: EditorObjectKind in [.hazard, .speed] {
            for staysOnSupport in [false, true] {
                let target = tile(kind, staysOnSupport ? 100 : 77.5, floorY - 5, 0.0005)
                var sample = level
                sample.objects[1] = target
                run = try RunSimulation(level: sample)
                advance(&run, 51)
                require(!run.grounded && run.speed == RunSimulation.baseSpeed, "第 52 步前尚未接觸窄面")
                advance(&run, 1)
                let landedY = mirrored ? target.bounds.maxY + radius : target.bounds.minY - radius
                require(run.status == .running && run.position.y == landedY && run.position.x - radius == 78,
                        "第 52 步途中須碰到窄面，步末左緣位於 x=78")
                let speed = RunSimulation.baseSpeed + (kind == .speed ? RunSimulation.boostIncrement : 0)
                require(run.speed == speed, "一次真接觸只在加速面增加固定速度")
                require(run.grounded == staysOnSupport && run.forwardState.onSpeedSurface == (staysOnSupport && kind == .speed),
                        "步末附著及加速面狀態須以真重疊為準")
                var flipProbe = run
                flipProbe.flip()
                require(flipProbe.gravity == (staysOnSupport ? -run.gravity : run.gravity),
                        "只有步末仍有支撐時才允許翻轉")
                advance(&run, 1)
                let nextSpeed = kind == .speed && !staysOnSupport
                    ? RunSimulation.baseSpeed + RunSimulation.boostIncrement * exp(-log(2) * RunSimulation.tick / RunSimulation.speedHalfLife)
                    : speed
                require(abs(run.speed - nextSpeed) < 0.000001, "離面後照原半衰期衰減，留在加速面不重複增速")
            }
        }
        var transfer = level
        transfer.objects[1] = tile(.speed, 77.5, floorY - 5, 0.0005)
        transfer.objects.append(tile(.platform, 105.9, floorY - 5, 0.0005))
        run = try RunSimulation(level: transfer)
        advance(&run, 52)
        require(run.grounded && !run.forwardState.onSpeedSurface && run.speed == 240,
                "途中踩中加速面並在步末移到共平面普通支撐：應附著並增速一次")
    }

    static func checkFullHeightMarkers() throws {
        let floor = EditorObject(kind: .platform, position: CGPoint(x: 450, y: 470), size: 300)
        let checkpoint = EditorObject(kind: .checkpoint, position: CGPoint(x: 260, y: 310), spansMapHeight: true)
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 620, y: 310), spansMapHeight: true)
        let atStart = EditorObject(kind: .checkpoint, position: CGPoint(x: 14, y: 310), spansMapHeight: true)
        let map = LevelDocument(name: "全高標記", objects: [floor, atStart, checkpoint, finish],
                                mapSize: .xs, canvasHeight: 620)
        let decoded = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(map))
        require(decoded.objects == map.objects, "全高標記要能存檔與重載")
        require(checkpoint.bounds(inMapHeight: 402).minY == 0 &&
                checkpoint.bounds(inMapHeight: 402).maxY == 402, "標記跟隨地圖高度")

        var run = try RunSimulation(level: decoded)
        advance(&run, 260)
        run.restart()
        require(run.position.x > 200 && run.position.x < checkpoint.position.x,
                "跨過全高 Checkpoint 後，重試回到玩家通過標記的位置")
        advance(&run, 420)
        require(run.status == .won, "終點全高觸發，無須走到標記中心高度")

        var legacyMap = map
        legacyMap.objects = [floor, EditorObject(kind: .finish, position: CGPoint(x: 620, y: 80))]
        let legacy = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(legacyMap))
        require(legacy.objects[1].bounds(inMapHeight: 620) == legacy.objects[1].bounds,
                "未標記的舊終點保留原來觸發範圍")
        var legacyRun = try RunSimulation(level: legacy)
        advance(&legacyRun, 420)
        require(legacyRun.status == .running && legacyRun.position.x > 620, "舊終點不會在其他高度被觸發")
    }

    static func checkEditedGeneratedCheckpoint() throws {
        let floor = (0..<7).map {
            EditorObject(kind: .platform, position: CGPoint(x: 60 + $0 * 120, y: 260))
        }
        let manual = EditorObject(kind: .checkpoint, position: CGPoint(x: 220, y: 226))
        var marker = EditorObject(kind: .checkpoint, position: CGPoint(x: 300, y: 150), spansMapHeight: true,
                                  respawnAnchor: CheckpointAnchor(supportID: floor[2].id, x: 300, gravity: 1))
        let finish = EditorObject(kind: .finish, position: CGPoint(x: 750, y: 150), spansMapHeight: true)
        var map = LevelDocument(name: "檢查點地形編輯", objects: floor + [manual, marker, finish],
                                mapSize: .xs, canvasHeight: 300)
        let initial = try RunSimulation(level: map, initialViewportWidth: 360)
        guard var buffered = initial.checkpointRunway(for: marker, isCancelled: { false }) else {
            require(false, "基準檢查點須能無輸入前進 200 點")
            return
        }
        var ticks = 0
        while buffered.status == .running && ticks < 500 {
            buffered.step(RunSimulation.tick)
            ticks += 1
        }
        require(buffered.status == .won, "基準續跑須抵達終點")
        let witness = RunWitness(flipTicks: [], finishTick: ticks)
        marker.respawnAnchor?.proof = initial.checkpointProof(
            terrain: map.objects.checkpointTerrainStamp(height: map.canvasHeight), witness: witness
        )
        map.objects[floor.count + 1] = marker
        func applyValidation(to run: inout RunSimulation) {
            if run.needsCheckpointValidation, let validation = run.validateCheckpoints(isCancelled: { false }) {
                run.applyCheckpointValidation(validation)
            }
        }
        func capture(in level: LevelDocument) throws -> RunSimulation {
            var run = try RunSimulation(level: level, initialViewportWidth: 360)
            applyValidation(to: &run)
            advance(&run, 120)
            return run
        }
        func restarted(in level: LevelDocument) throws -> RunSimulation {
            var run = try capture(in: level)
            require(run.restart(), "存點驗證完成後應能重試")
            return run
        }
        let decoded = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(map))
        let original = try restarted(in: decoded)
        require(original.position.x == marker.position.x, "存檔往返後仍應採用錨點")

        let captured = try capture(in: decoded)
        var wider = captured
        wider.setViewportWidth(480)
        applyValidation(to: &wider)
        require(wider.restart(), "放寬畫框並重驗後應能重試")
        require(wider.position == original.position, "視窗放寬後仍應從已取得的錨點重生")
        for _ in 0..<200 where wider.position.x - marker.position.x < RunSimulation.startRunwayDistance {
            wider.step(RunSimulation.tick)
            require(wider.status == .running && !wider.isBlocked, "重生後無輸入緩衝必須安全")
        }
        require(wider.position.x - marker.position.x >= RunSimulation.startRunwayDistance &&
                wider.replayToFinish(witness, isCancelled: { false }), "重生緩衝後須能用已保存的輸入通關")

        var narrower = captured
        narrower.setViewportWidth(14)
        guard var narrowBuffer = narrower.checkpointRunway(for: marker, isCancelled: { false }) else {
            require(false, "窄視窗測例的 200 點緩衝必須仍然安全")
            return
        }
        require(!narrowBuffer.replayToFinish(witness, isCancelled: { false }) && narrowBuffer.status == .dead,
                "200 點後才被左界追上，仍不得採用此生成存點")
        applyValidation(to: &narrower)
        require(narrower.restart(), "窄畫框重驗完成後應能回退")
        require(manual.bounds.intersects(narrower.playerBounds), "續跑重驗失敗時保留原手工存點")

        var resized = decoded
        resized.objects = resized.editorObjects(at: 400)
        resized.canvasHeight = 400
        let adapted = try restarted(in: resized)
        require(adapted.position.x == marker.position.x && adapted.position.y != original.position.y,
                "未編輯的高度適配須使用新支撐面，並完整重播")

        var edited = decoded
        edited.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 730, y: 150), size: 300))
        let lateBlock = try RunSimulation(level: edited, initialViewportWidth: 360)
        require(lateBlock.checkpointRunway(for: marker, isCancelled: { false }) != nil, "後方牆不得破壞測試的 200 點緩衝")
        let fallback = try restarted(in: edited)
        require(manual.bounds.intersects(fallback.playerBounds), "後方封路時應沿用上一個手工存點")
        for (dy, scale) in [(CGFloat(2), CGFloat(1)), (0, 0.95)] {
            edited = decoded
            edited.objects[2].position.y += dy
            edited.objects[2].size *= scale
            let editedCapture = try restarted(in: edited)
            require(editedCapture.forwardState == fallback.forwardState, "同 ID 支撐移動或縮放後應沿用上一存點")
        }
    }

    static func checkParameterStorageVersions() throws {
        let suite = "run-rules-parameters-" + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else {
            require(false, "須能建立獨立設定測例")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        require(GameParameters.storageKey == "runner.gameParameters.v2", "新版使用 v2 儲存")
        require(GameParameters.load(from: defaults) == GameParameters(), "無存檔採用新預設")
        require(GameParameters().playerSpeed == 180 && GameParameters().singleWorldSpeed == 185 &&
                GameParameters().multiplayerWorldSpeed == 170 && RunSimulation.worldFollowSpeedOffset == 40,
                "新預設為玩家180、單人185、多人170、偏移40")
        for custom in [false, true] {
            defaults.removePersistentDomain(forName: suite)
            let legacy = custom
                ? GameParameters(playerSpeed: 205, computerSpeed: 155, singleWorldSpeed: 195,
                                 multiplayerWorldSpeed: 190, computerStrength: 4, boostIncrement: 35)
                : GameParameters(multiplayerWorldSpeed: 180)
            let data = try JSONEncoder().encode(legacy)
            defaults.set(data, forKey: "runner.gameParameters.v1")
            var expected = legacy
            if !custom { expected.multiplayerWorldSpeed = 170 }
            require(GameParameters.load(from: defaults) == expected, "v1 預設遷移，自訂欄位完整保留")
            require(GameParameters.load(from: defaults) == expected, "遷移後 v2 重載相同")
            guard let migrated = defaults.data(forKey: GameParameters.storageKey) else {
                require(false, "v1 遷移須立即寫入 v2")
                return
            }
            require(try JSONDecoder().decode(GameParameters.self, from: migrated) == expected, "v2 存檔往返")
            expected.multiplayerWorldSpeed = 180
            expected.save(to: defaults)
            require(GameParameters.load(from: defaults) == expected, "v2 手調180不受殘留v1影響")
        }
    }

    static func main() throws {
        try checkParameterStorageVersions()
        try checkFullHeightMarkers()
        try checkEditedGeneratedCheckpoint()
        for mirrored in [false, true] {
            try checkGrazingWall(mirrored: mirrored)
            try checkLandingBeforeWall(mirrored: mirrored)
        }
        for mirrored in [false, true] {
            try checkNarrowSupport(mirrored: mirrored)
        }
        var straight = fixture()
        straight.mapSize = .small
        straight.objects[1].position.x = 8200
        for x in stride(from: CGFloat(900), through: 8100, by: 600) {
            straight.objects.append(EditorObject(kind: .platform, position: CGPoint(x: x, y: 380), size: 200))
        }
        var cruising = try RunSimulation(level: straight)
        let initialX = cruising.position.x, initialLeft = cruising.visibleLeft
        advance(&cruising, 60)
        require(abs(cruising.visibleLeft - initialLeft - 92.5) < 0.000001, "世界以185下限從起跑捲動")
        require(abs(cruising.position.x - cruising.visibleLeft - (initialX - initialLeft) + 2.5) < 0.000001, "基速玩家每秒比世界慢5點")
        var multiplayerRules = try RunSimulation(level: straight, parameters: GameParameters().multiplayerValidation)
        advance(&multiplayerRules, 60)
        require(abs(multiplayerRules.worldProgress - 85) < 0.000001 &&
                abs(multiplayerRules.position.x - initialX - 90) < 0.000001,
                "多人驗證共用170下限，半秒世界85點、玩家90點")
        var accelerated = straight
        accelerated.objects = straight.objects.map {
            $0.kind == .platform ? EditorObject(kind: .speed, position: $0.position, size: $0.size) : $0
        }
        var boosted = try RunSimulation(level: accelerated); advance(&boosted, 60)
        require(abs(boosted.visibleLeft - 100) < 0.000001, "玩家速度240時世界半秒前進100點")
        require(boosted.speed == 240 && boosted.effectiveWorldSpeed == 200, "非右界以玩家速度240扣除偏移量40")
        require(abs(boosted.position.x - initialX - 120) < 0.000001, "新偏移不改變玩家240的實際位移")
        require(RunSimulation.worldSpeed == 185 && RunSimulation.baseSpeed == 180, "世界基速185、玩家基速180")
        require(abs((boosted.position.x - boosted.visibleLeft) -
                    (cruising.position.x - cruising.visibleLeft) - 22.5) < 0.000001,
                "新偏移下加速玩家半秒比基速玩家多追回22.5點")
        for width: CGFloat in [80, 200, 400] {
            boosted = try RunSimulation(level: accelerated); boosted.setViewportWidth(width)
            advance(&boosted, width == 400 ? 3100 : width == 200 ? 1500 : 360)
            require(boosted.status == .running && abs(boosted.position.x + 14 - boosted.visibleLeft - width * RunSimulation.rightEdgeFraction) < 0.000001, "整個玩家最多到畫面2/3")
            let left = boosted.visibleLeft, x = boosted.position.x, speed = boosted.speed
            advance(&boosted, 60)
            require(abs(boosted.visibleLeft - left - 120) < 0.000001 && abs(boosted.position.x - x - 120) < 0.000001, "右界240時世界240，玩家隨世界前進且不反覆累加")
            require(boosted.speed == speed, "右界限位不清除加速值")
            require(boosted.effectiveWorldSpeed == 240, "可讀當下右界240的有效世界速度240")
            let beforeResize = boosted.position
            boosted.setViewportWidth(80)
            require(boosted.position == beforeResize && boosted.position.x + 14 - boosted.visibleLeft <= (80 * RunSimulation.rightEdgeFraction + 0.000001), "縮窄視窗重框攝影機，不傳送玩家")
        }
        var edgeWall = accelerated
        edgeWall.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 780.9995, y: 260)))
        var blockedBoost = try RunSimulation(level: edgeWall); blockedBoost.setViewportWidth(80)
        var sawEdgeBoost = false
        for _ in 0..<480 {
            sawEdgeBoost = sawEdgeBoost || blockedBoost.effectiveWorldSpeed == 240
            advance(&blockedBoost, 1)
            if blockedBoost.isBlocked { break }
        }
        require(sawEdgeBoost && blockedBoost.status == .running && blockedBoost.isBlocked, "加速玩家先到右界再側撞，保留原碰撞")
        require(blockedBoost.speed == 240 && blockedBoost.effectiveWorldSpeed == 200, "側撞離開右界後採用200，不清除玩家加速")
        let blockedLeft = blockedBoost.visibleLeft
        advance(&blockedBoost, 1)
        require(abs(blockedBoost.visibleLeft - blockedLeft - (200.0 / 120.0)) < 0.000001, "側撞後下一120Hz步以200推進")
        var offsetStart = fixture()
        offsetStart.objects[0].position.x = 600
        offsetStart.objects[1].position.x = 1000
        do {
            _ = try RunSimulation(level: offsetStart)
            require(false, "左端無支撐，不能跳過空白從右側起跑")
        } catch let error as LevelError {
            require(error.localizedDescription.contains("起跑線"), "左端無支撐時應說明起點限制")
        }
        var checkpointMap = straight
        checkpointMap.objects.append(EditorObject(kind: .checkpoint, position: CGPoint(x: 500, y: 260), size: 80))
        checkpointMap.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 700, y: 260)))
        var saved = try RunSimulation(level: checkpointMap); saved.setViewportWidth(200)
        advance(&saved, 600); let beforeRestart = saved.position.x
        require(saved.status == .dead, "取得checkpoint後被牆卡至畫面外")
        saved.restart()
        require(saved.status == .running && saved.position.x > 400 && saved.position.x < beforeRestart && abs(saved.position.x - saved.visibleLeft - 100) < 0.000001, "checkpoint重試重框視野")
        let restartedLeft = saved.visibleLeft
        advance(&saved, 60)
        require(abs(saved.visibleLeft - restartedLeft - 92.5) < 0.000001, "checkpoint重試後世界仍等速")
        var map = fixture()
        map.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 140, y: 260)))
        var run = try RunSimulation(level: map)
        advance(&run, 65)
        require(run.status == .running, "側撞危險物不應立即死亡")
        require(abs(run.position.x - 106) < 0.01, "側撞應停在危險物左面")

        let blockedX = run.position.x, progress = run.worldProgress
        advance(&run, 10)
        require(run.position.x == blockedX && abs(run.worldProgress - progress - (185.0 / 12.0)) < 0.000001, "卡住仍推進世界")
        run.setViewportWidth(200)
        while run.visibleLeft < run.position.x { advance(&run, 1) }
        require(run.status == .running, "玩家部分裁切仍可脫困")
        advance(&run, 12)
        require(run.status == .dead, "整個玩家越過左緣才死亡")
        run.restart()
        require(run.status == .running && run.worldProgress == 0 && run.visibleLeft == 0, "重試重設世界進度")
        var escape = map
        escape.objects.append(EditorObject(kind: .platform, position: CGPoint(x: 300, y: 100), size: 200))
        run = try RunSimulation(level: escape, initialViewportWidth: 200)
        advance(&run, 10)
        require(run.isBlocked && run.grounded, "先確認已側撞卡住")
        run.flip(); advance(&run, 45)
        require(run.status == .running && run.position.x > 120, "側撞後翻轉可脫困")
        let recovered = run.position.x - run.visibleLeft, scroll = run.visibleLeft
        advance(&run, 60)
        require(run.status == .running && abs(run.position.x - run.visibleLeft - recovered + 2.5) < 0.000001,
                "脫困後半秒基速比世界少 2.5 點")
        require(abs(run.visibleLeft - scroll - 92.5) < 0.000001, "脫困不改世界速度")
        run.setViewportWidth(.nan)
        require(run.viewportWidth == 200, "拒絕非法視窗寬度")

        var corner = fixture()
        corner.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 140, y: 231.6)))
        run = try RunSimulation(level: corner); advance(&run, 61); run.flip(); advance(&run, 1)
        require(run.isBlocked && !run.grounded && run.position.x <= 106, "斜向先撞側面不可吸到下表面")
        // 翻轉首步前距側面 0.5 點，於該步 1/3 時到達角落。
        corner.objects[2].position.y = 231.47685185
        run = try RunSimulation(level: corner); advance(&run, 61); run.flip(); advance(&run, 1)
        require(run.isBlocked && run.position.x <= 106, "同時抵達角落優先側面阻擋，不穿入方塊")
        var legacy = fixture()
        legacy.objects[0] = EditorObject(kind: .platform, position: CGPoint(x: 180, y: 380))
        legacy.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 20, y: 60)))
        legacy.objects.append(EditorObject(kind: .hazard, position: CGPoint(x: 20, y: 100)))
        run = try RunSimulation(level: legacy)
        require(run.position == CGPoint(x: 14, y: 26) && run.gravity == 1 && run.grounded,
                "左端只有危險物也可站立起跑，堆疊地形須選有淨空的支撐面")

        var partlyBlocked = LevelDocument(name: "上表面受阻", objects: [
            EditorObject(kind: .platform, position: CGPoint(x: 60, y: 100)),
            EditorObject(kind: .checkpoint, position: CGPoint(x: 14, y: 66)),
            EditorObject(kind: .finish, position: CGPoint(x: 550, y: 260), size: 80)
        ], mapSize: .xs, canvasHeight: 480)
        run = try RunSimulation(level: partlyBlocked)
        require(run.position == CGPoint(x: 14, y: 134) && run.gravity == -1 && run.grounded,
                "同平台上表面受阻，應從下表面起跑")
        let bodyInterior = CGRect(x: run.position.x - 14, y: run.position.y - 14, width: 28, height: 28)
            .insetBy(dx: 0.01, dy: 0.01)
        require(!partlyBlocked.objects.contains { $0.bounds.intersects(bodyInterior) }, "起跑身體不能穿入物件")
        partlyBlocked.objects.append(EditorObject(kind: .checkpoint, position: CGPoint(x: 14, y: 134)))
        do {
            try partlyBlocked.validateForPlay()
            require(false, "固定左端上下兩面都受阻時不可玩")
        } catch is LevelError {}

        var leftSliver = LevelDocument(name: "極小水平支撐", objects: [
            EditorObject(kind: .platform, position: CGPoint(x: 87.998, y: 80)),
            EditorObject(kind: .finish, position: CGPoint(x: 550, y: 260), size: 80)
        ], mapSize: .xs, canvasHeight: 480)
        require(try leftSliver.startPosition() == CGPoint(x: 14, y: 46), "少量水平重疊可作起始支撐")
        run = try RunSimulation(level: leftSliver)
        advance(&run, 1)
        require(run.grounded && run.position.y == 46, "同一初始支撐面在物理步進仍可站立")
        leftSliver.objects[0].position.x = 87.9995
        run = try RunSimulation(level: leftSliver)
        advance(&run, 1)
        require(run.grounded && run.position.y == 46, "不足 0.001 點但有真重疊，仍可起跑及附著")
        leftSliver.objects[0].position.x = 88
        do {
            _ = try leftSliver.startPosition()
            require(false, "僅水平邊緣相切不能起跑")
        } catch is LevelError {}

        var ceilingOnly = fixture()
        ceilingOnly.objects[0].position.y = 100
        run = try RunSimulation(level: ceilingOnly)
        require(run.position == CGPoint(x: 14, y: 214) && run.gravity == -1 && run.grounded && run.speed == 180,
                "只有左端天花板時應以向上重力附著起跑")
        run.flip(); run.restart()
        require(run.position == CGPoint(x: 14, y: 214) && run.gravity == -1 && run.grounded,
                "未取得 checkpoint 時重試保留向上初始重力")
        ceilingOnly.objects[0] = EditorObject(kind: .speed, position: ceilingOnly.objects[0].position, size: 200)
        ceilingOnly.objects.append(EditorObject(kind: .checkpoint, position: CGPoint(x: 80, y: 214), size: 20))
        run = try RunSimulation(level: ceilingOnly)
        require(run.forwardState.onSpeedSurface && run.speed == 240 && run.effectiveWorldSpeed == 200,
                "向上起跑應立即採用下表面的加速和世界速度")
        advance(&run, 1)
        require(run.gravity == -1 && run.grounded && run.forwardState.onSpeedSurface &&
                run.speed == 240 && run.worldProgress == (200.0 / 120.0), "起跑與世界步進採用相同重力和速度支撐")
        advance(&run, 35); run.flip(); run.restart()
        require(run.position.x > 60 && run.gravity == -1 && run.grounded && run.speed == 240,
                "取得天花板 checkpoint 後重試恢復其向上附著和加速狀態")

        for mirrored in [false, true] {
            let tinyIntrusion = LevelDocument(name: "起點微量穿入", objects: [
                EditorObject(kind: .platform, position: CGPoint(x: 60, y: mirrored ? 20 : 120)),
                EditorObject(kind: .hazard, position: CGPoint(x: 47.995, y: mirrored ? 80 : 60)),
                EditorObject(kind: .finish, position: CGPoint(x: 550, y: 260), size: 80)
            ], mapSize: .xs, canvasHeight: 480)
            var safeStart = try RunSimulation(level: tinyIntrusion)
            for _ in 0..<2 {
                let body = CGRect(x: safeStart.position.x - 14, y: safeStart.position.y - 14, width: 28, height: 28)
                require(!tinyIntrusion.objects.contains { object in
                    let overlap = object.bounds.intersection(body)
                    return object.kind.isSolid && overlap.width > 0.000001 && overlap.height > 0.000001
                }, "起點及首步不能有微小穿入再擴大成穿牆")
                advance(&safeStart, 1)
            }
        }

        var top = fixture()
        top.objects = [
            EditorObject(kind: .platform, position: CGPoint(x: 60, y: 300)),
            EditorObject(kind: .hazard, position: CGPoint(x: 180, y: 340), size: 120),
            top.objects[1]
        ]
        run = try RunSimulation(level: top)
        advance(&run, 105)
        require(run.status == .running && run.grounded && abs(run.position.y - 266) < 0.01, "危險物上表面可正常站立")

        var bottom = fixture()
        bottom.objects = [
            EditorObject(kind: .platform, position: CGPoint(x: 60, y: 300)),
            EditorObject(kind: .hazard, position: CGPoint(x: 60, y: 60), size: 120),
            bottom.objects[1]
        ]
        run = try RunSimulation(level: bottom); run.flip()
        advance(&run, 45)
        require(run.status == .running && run.grounded && abs(run.position.y - 134) < 0.01, "危險物下表面可正常附著")
        var boost = fixture()
        boost.objects[0] = EditorObject(kind: .speed, position: boost.objects[0].position, size: 200)
        boost.objects[1].position.x = 1900
        boost.objects.append(EditorObject(kind: .speed, position: CGPoint(x: 300, y: 100), size: 200))
        for x: CGFloat in [900, 1500] {
            boost.objects.append(EditorObject(kind: .speed, position: CGPoint(x: x, y: 380), size: 200))
            boost.objects.append(EditorObject(kind: .speed, position: CGPoint(x: x, y: 100), size: 200))
        }
        run = try RunSimulation(level: boost)
        require(run.speed == 240, "首次加速固定增加60")
        advance(&run, 20)
        require(run.speed == 240, "持續站立不逐幀累加")
        var unboostedLanding = boost
        unboostedLanding.objects[2] = EditorObject(kind: .platform, position: CGPoint(x: 300, y: 100), size: 200)
        var comparison = try RunSimulation(level: unboostedLanding)
        advance(&comparison, 20); comparison.flip()
        run.flip(); run.step(1.0 / 120); comparison.step(1.0 / 120)
        require(run.speed < 240 && run.speed > 239, "離開後平滑衰減")
        for _ in 0..<119 {
            if run.grounded { break }
            advance(&run, 1); advance(&comparison, 1)
        }
        require(comparison.grounded, "對照普通天花板在同一步著陸")
        require(run.grounded && run.gravity == -1 && run.speed > 240 && run.speed < 300, "翻轉再次踩加速面疊加")
        require(abs(run.speed - comparison.speed - 60) < 0.000001, "再次踩上以當前速度固定加60")
        var reachedMaximum = false
        for _ in 0..<8 {
            run.flip(); advance(&run, 45)
            reachedMaximum = reachedMaximum || run.speed == 300
            require(run.status == .running && run.grounded && run.speed > 240 && run.speed <= RunSimulation.maximumSpeed, "多次翻轉仍運行且不超過上限")
        }
        require(reachedMaximum, "連續觸發可達300上限")
        var maximumEdge = try RunSimulation(level: boost); maximumEdge.setViewportWidth(20)
        var measuredMaximum = false
        for _ in 0..<8 {
            maximumEdge.flip(); advance(&maximumEdge, 45)
            require(maximumEdge.status == .running && maximumEdge.speed <= 300, "右界多次觸發不超玩家300上限")
            if maximumEdge.speed == 300 {
                require(maximumEdge.effectiveWorldSpeed == 300, "右界300時世界300")
                let maximumLeft = maximumEdge.visibleLeft
                advance(&maximumEdge, 12)
                require(abs(maximumEdge.visibleLeft - maximumLeft - 30) < 0.000001 && maximumEdge.effectiveWorldSpeed == 300, "右界300持續世界300，不反覆累加")
                measuredMaximum = true
            }
            require(maximumEdge.position.x + 14 - maximumEdge.visibleLeft <= (20 * RunSimulation.rightEdgeFraction + 0.000001), "最大加速仍不超過2/3右界")
        }
        require(measuredMaximum, "公開翻轉行為實際覆蓋右界300")
        var edgeFPS: RunSimulation?
        for fps in [30, 60, 120] {
            var sample = try RunSimulation(level: boost); sample.setViewportWidth(80)
            for _ in 0..<fps { sample.step(1.0 / Double(fps)) }
            sample.flip()
            for _ in 0..<fps { sample.step(1.0 / Double(fps)) }
            require(sample.status == .running && sample.position.x + 14 - sample.visibleLeft <= (80 * RunSimulation.rightEdgeFraction + 0.000001), "右界幀率測試保持運行與2/3限位")
            if let expected = edgeFPS {
                require(abs(sample.visibleLeft - expected.visibleLeft) < 0.000001 && abs(sample.position.x - expected.position.x) < 0.000001 && sample.position.y == expected.position.y && sample.speed == expected.speed && sample.effectiveWorldSpeed == expected.effectiveWorldSpeed, "右界加速與衰減30/60/120FPS一致")
            } else { edgeFPS = sample }
        }
        run = try RunSimulation(level: boost)
        let boostStart = run.position.x
        advance(&run, 340)
        require(run.status == .running && run.position.x > 600 && run.speed == 240 && abs(run.position.x - boostStart - 680) < 0.000001, "跨相鄰加速片不重複加速")
        var normalSeam = boost
        normalSeam.objects = boost.objects.map {
            $0.kind == .speed ? EditorObject(kind: .platform, position: $0.position, size: $0.size) : $0
        }
        run = try RunSimulation(level: normalSeam); advance(&run, 450)
        require(run.status == .running && !run.isBlocked && abs(run.position.x - boostStart - 675) < 0.000001, "普通平台接縫不損失位移")
        // 高天花板延長滯空，獨立量測半衰期，避免混入再次著地加速。
        var air = fixture(); air.canvasHeight = 650
        air.objects[0] = EditorObject(kind: .speed, position: CGPoint(x: 300, y: 550), size: 200)
        run = try RunSimulation(level: air)
        let airStart = run.position.x
        run.flip(); advance(&run, 60)
        require(abs(run.speed - 210) < 0.000001, "離開0.5秒額外速度減半")
        require(abs(run.position.x - (airStart + 90 + 30 / (log(2) / 0.5))) < 0.000001, "衰減距離使用解析積分")
        var edgeDecay = try RunSimulation(level: air); edgeDecay.setViewportWidth(20)
        require(edgeDecay.effectiveWorldSpeed == 240, "離面衰減測試從右界240開始")
        edgeDecay.flip()
        for _ in 0..<60 {
            let previousLeft = edgeDecay.visibleLeft
            advance(&edgeDecay, 1)
            require(abs(edgeDecay.effectiveWorldSpeed - edgeDecay.speed) < 0.000001 &&
                    edgeDecay.visibleLeft - previousLeft > 185.0 / 120.0 &&
                    abs(edgeDecay.position.x + 14 - edgeDecay.visibleLeft - 20 * RunSimulation.rightEdgeFraction) < 0.000001,
                    "右界衰減時世界跟玩家同走並維持接觸")
        }
        require(abs(edgeDecay.speed - 210) < 0.000001 && abs(edgeDecay.effectiveWorldSpeed - 210) < 0.000001, "右界正好210時世界也是210")
        advance(&edgeDecay, 1)
        require(edgeDecay.speed < 210 && edgeDecay.effectiveWorldSpeed == edgeDecay.speed, "右界衰減尾段跟隨當下速度")
        var baseEdge = try RunSimulation(level: straight); baseEdge.setViewportWidth(20)
        advance(&baseEdge, 12)
        require(baseEdge.speed == 180 && baseEdge.effectiveWorldSpeed == 185, "低速時世界保留185下限")
        for fps in [30, 60, 120] {
            var sample = try RunSimulation(level: air); sample.flip()
            for _ in 0..<(fps / 2) { sample.step(1.0 / Double(fps)) }
            require(abs(sample.position.x - run.position.x) < 0.000001 && sample.position.y == run.position.y && sample.speed == run.speed, "30/60/120FPS結果一致")
        }
        run.restart()
        require(run.speed == 240 && run.worldProgress == 0, "起跑加速面重試清除累積加速")
        print("PASS: 全高標記與舊存檔、固定左端起跑、貼面側撞與離面、同一步先落地後側撞、極窄上下附著、世界推進、左緣死亡、脫困、重試、加速疊加／半衰期／上限／幀率、2/3 右界、世界同速、離界與衰減")
    }
}
