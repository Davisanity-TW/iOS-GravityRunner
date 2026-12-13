"""以正式共用模型檢查地圖高度；所有產物寫入指定暫存路徑。"""
from pathlib import Path
import subprocess
import sys
import tempfile
from contextlib import nullcontext

root = Path(__file__).resolve().parents[1]
checks = r'''
for height: CGFloat in [240, 300, 402, 440, 650, 834, 900, 1024] {
    for (option, length) in zip(MapSizeOption.allCases, [2000, 10000, 20000, 30000, 46000]) {
        assert(option.canvasSize(height: height) == CGSize(width: CGFloat(length), height: height))
        assert(option.label == "\(option.rawValue)（\(length)）")
    }
    let original = [20.0, 325.0, 630.0].map {
        EditorObject(kind: .platform, position: CGPoint(x: 120, y: $0))
    }
    let resized = original.fittingMapHeight(from: 650, to: height)
    assert(resized.count == original.count)
    assert(resized[0].position.y == 20)
    assert(resized[1].position.y == height / 2)
    assert(resized[2].position.y == height - 20)
    for (old, new) in zip(original, resized) {
        assert(old.id == new.id && old.position.x == new.position.x)
        assert(new.position.y >= new.size / 2 && new.position.y <= height - new.size / 2)
    }
    let restored = resized.fittingMapHeight(from: height, to: 650)
    assert(abs(restored[1].position.y - 325) < 0.001)
    let map = SavedMap(name: "test", objects: resized, mapSize: .xs, canvasHeight: height)
    let data = try JSONEncoder().encode(map)
    let loaded = try JSONDecoder().decode(SavedMap.self, from: data)
    assert(loaded.canvasHeight == height && loaded.mapSize == .xs && loaded.objects.count == 3)
    var legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    legacy.removeValue(forKey: "canvasHeight")
    let legacyMap = try JSONDecoder().decode(SavedMap.self, from: JSONSerialization.data(withJSONObject: legacy))
    assert(legacyMap.canvasHeight == 650)
}
let legacyLengths: [(String, CGFloat)] = [("XS", 2000), ("S", 10000), ("M", 20000), ("L", 30000)]
for (rawValue, newWidth) in legacyLengths {
    let object = EditorObject(kind: .finish, position: CGPoint(x: 1234, y: 190))
    let original = LevelDocument(name: "既有地圖", objects: [object],
                                 mapSize: MapSizeOption(rawValue: rawValue)!, canvasHeight: 402)
    let stored = try JSONEncoder().encode(original)
    let loaded = try JSONDecoder().decode(LevelDocument.self, from: stored)
    assert(loaded.dimensions == CGSize(width: newWidth, height: 402))
    assert(loaded.objects == [object] && loaded.id == original.id)
}
for (rawValue, formerWidth) in [("S", 8000.0), ("M", 10000.0), ("L", 12000.0)] {
    let kind = MapSizeOption(rawValue: rawValue)!
    let obstacle = EditorObject(kind: .hazard, position: CGPoint(x: formerWidth - 60, y: 200), size: 120)
    let legacy = LevelDocument(name: "舊右邊界", objects: [obstacle], mapSize: kind, canvasHeight: 402)
    let loaded = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(legacy))
    for height: CGFloat in [100, 402, 440] {
        let edited = loaded.editorObjects(at: height)
        assert(edited.first?.position.x == obstacle.position.x)
        assert(edited.first?.id == obstacle.id)
        let savedAgain = LevelDocument(name: loaded.name, objects: edited, mapSize: loaded.mapSize, canvasHeight: height)
        let reopened = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(savedAgain))
        assert(reopened.editorObjects(at: height) == edited)
    }
}
let xl = LevelDocument(name: "XL", objects: [], mapSize: .extraLarge, canvasHeight: 402)
let reloadedXL = try JSONDecoder().decode(LevelDocument.self, from: JSONEncoder().encode(xl))
assert(reloadedXL.mapSize.rawValue == "XL" && reloadedXL.dimensions.width == 46000)
private let large = [EditorObject(kind: .platform, position: CGPoint(x: 100, y: 550), size: 200)]
private let tiny = large.fittingMapHeight(from: 650, to: 100)[0]
assert(tiny.size == 100 && tiny.position.y == 50)
print("PASS: adaptive map sizes, edge placement, resize, save/load, legacy migration")
'''
with (tempfile.TemporaryDirectory(prefix="gravity-map-check-") if len(sys.argv) == 1 else nullcontext(sys.argv[1])) as directory:
    scratch = Path(directory).resolve()
    scratch.mkdir(parents=True, exist_ok=True)
    main = scratch / "main.swift"
    main.write_text("import Foundation\nimport CoreGraphics\n" + checks)
    swift = Path("/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc")
    subprocess.run([str(swift), "-sdk", "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk",
        "-module-cache-path", str(scratch / "cache"), str(root / "GravityRunforge/LevelDocument.swift"),
        str(root / "GravityRunforge/RunSimulation.swift"), str(main), "-o", str(scratch / "height-checks")], check=True)
    subprocess.run([str(scratch / "height-checks")], check=True)
