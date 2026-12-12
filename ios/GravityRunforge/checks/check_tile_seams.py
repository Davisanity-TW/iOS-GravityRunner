"""檢查平台／危險物連接、吸附與舊地圖相容；產物只寫指定暫存目錄。"""
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
source = (root / "GravityRunforge/ContentView.swift").read_text()
marker = "func editorConnectedTile(_ image: CGImage) -> CGImage {"
if marker in source:
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    helper = source[start:end]
else:
    # 舊顯示直接使用完整圖片，先以原行為重現失敗。
    helper = "func editorConnectedTile(_ image: CGImage) -> CGImage { image }"

scratch = Path(sys.argv[1]).resolve()
scratch.mkdir(parents=True, exist_ok=True)
assets = root / "GravityRunforge/Assets.xcassets"
models = (root / "GravityRunforge/LevelDocument.swift").read_text()
models += (root / "GravityRunforge/RunSimulation.swift").read_text()

height_checks = (root / "checks/check_map_height.py").read_text().split("checks = r'''", 1)[1].split("'''", 1)[0]
body = r'''
import CoreGraphics
import ImageIO
import Foundation

__HELPER__
__MODELS__

func require(_ value: Bool, _ message: String) {
    guard value else { print("FAIL: " + message); exit(1) }
}
for name in ["GroundBlockV3", "SpeedBlockV3"] {
    let files = try FileManager.default.contentsOfDirectory(atPath: CommandLine.arguments[1] + "/" + name + ".imageset")
    let file = files.first { $0.hasSuffix(".png") }!
    let url = URL(fileURLWithPath: CommandLine.arguments[1] + "/" + name + ".imageset/" + file)
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let tile = editorConnectedTile(image)
    let expectedWidth = name == "GroundBlockV3" ? 568 : 532
    require(tile.width == expectedWidth && tile.height == 172, name + " 未去除素材留白")
    for zoom in [0.25, 0.75, 1.0, 2.0] {
        let width = Double(tile.width), height = Double(tile.height)
        let scale = min(120 * zoom / width, 40 * zoom / height)
        require(abs(120 * zoom - width * scale) < 0.001, name + " 相鄰格仍有橫向間隙")
    }
    print("PASS: \(name) \(tile.width)×\(tile.height)，25/75/100/200% 橫向填滿")
}
let hazardURL = URL(fileURLWithPath: CommandLine.arguments[1] + "/HazardBlockV3.imageset/hazard-block-v3.png")
let hazardSource = CGImageSourceCreateWithURL(hazardURL as CFURL, nil)!
let hazard = editorConnectedTile(CGImageSourceCreateImageAtIndex(hazardSource, 0, nil)!)
require(abs(Double(hazard.width) / Double(hazard.height) - 1) < 0.1, "危險物應接近正方形，避免大幅拉伸")
var hazardPixels = [UInt8](repeating: 0, count: hazard.width * hazard.height * 4)
hazardPixels.withUnsafeMutableBytes { bytes in
    let context = CGContext(data: bytes.baseAddress, width: hazard.width, height: hazard.height,
        bitsPerComponent: 8, bytesPerRow: hazard.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
    context.draw(hazard, in: CGRect(x: 0, y: 0, width: hazard.width, height: hazard.height))
}
func alpha(_ x: Int, _ y: Int) -> UInt8 { hazardPixels[(y * hazard.width + x) * 4 + 3] }
let midX = hazard.width / 2, midY = hazard.height / 2
let occupiedX = (0..<hazard.width).filter { alpha($0, midY) > 128 }
let occupiedY = (0..<hazard.height).filter { alpha(midX, $0) > 128 }
require(!occupiedX.isEmpty && !occupiedY.isEmpty, "危險物不得是空圖")
let horizontalPadding = max(occupiedX.first!, hazard.width - 1 - occupiedX.last!)
let verticalPadding = max(occupiedY.first!, hazard.height - 1 - occupiedY.last!)
require(Double(horizontalPadding) * 40 / Double(hazard.width) <= 0.5, "危險物左右留白仍會割裂")
require(Double(verticalPadding) * 40 / Double(hazard.height) <= 0.5, "危險物上下留白仍會割裂")
print("PASS: 平面危險物 \(hazard.width)×\(hazard.height)，四邊留白小於0.5點")
require(!EditorObjectKind.paletteKinds.contains(.spawn), "出生點不應出現在新增選單")
require(EditorObjectKind.paletteKinds.contains(.hazard), "必須保留危險物選項")
require(try JSONDecoder().decode(EditorObjectKind.self, from: Data("\"出生點\"".utf8)) == .spawn, "舊出生點必須仍可解碼")
let placed = EditorObjectKind.hazard.snappedPlacement(CGPoint(x: 120, y: 80))
require(placed.x == 140 && placed.y == 80, "危險物應貼齊格邊，不能跨在平台接縫正中")
require(EditorObjectKind.hazard.snappedPlacement(placed) == placed, "已對齊危險物不能在開始拖動時跳格")
let next = EditorObjectKind.hazard.snappedPlacement(CGPoint(x: 160, y: 80))
require(next.x - placed.x == 40, "相鄰危險物不可留縫")
let platform = EditorObjectKind.platform.snappedPlacement(CGPoint(x: 240, y: 80))
let rightHazard = EditorObjectKind.hazard.snappedPlacement(CGPoint(x: 360, y: 80))
require(platform.x + 60 == rightHazard.x - 20, "平台與危險物應可直接接邊")
let upper = EditorObjectKind.hazard.snappedPlacement(CGPoint(x: 120, y: 40))
require(placed.y - upper.y == 40, "垂直危險物應直接接邊")
let largeHazard = EditorObjectKind.hazard.snappedPlacement(CGPoint(x: 160, y: 80), tileSize: 80)
require(largeHazard.x == 200, "吸附應尊重物件實際尺寸")
private let legacy = [EditorObject(kind: .spawn, position: .zero), EditorObject(kind: .hazard, position: CGPoint(x: 120, y: 80))]
private let restored = try JSONDecoder().decode([EditorObject].self, from: JSONEncoder().encode(legacy)).normalizingTiles()
require(restored.count == 1 && restored[0].kind == .hazard && restored[0].position.x == 140, "舊地圖應可讀、退役出生點並對齊危險物")
private let savedMap = SavedMap(name: "legacy", objects: legacy, canvasHeight: 650)
private let mapRoundTrip = try JSONDecoder().decode(SavedMap.self, from: JSONEncoder().encode(savedMap))
require(mapRoundTrip.objects.count == 2 && mapRoundTrip.objects.normalizingTiles().count == 1, "整份舊地圖不得因退役出生點而無法讀取")
print("PASS: 水平／垂直接邊、不同尺寸、平台接邊、舊地圖解碼及出生點退役")
func fixture(_ opaque: (Int, Int) -> Bool) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: 8 * 6 * 4)
    for y in 0..<6 { for x in 0..<8 where opaque(x, y) {
        for channel in 0..<4 { bytes[(y * 8 + x) * 4 + channel] = 255 }
    } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: 8, height: 6, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 32,
                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}
let padded = editorConnectedTile(fixture { x, y in x >= 2 && x <= 5 && y >= 1 && y <= 3 })
require(padded.width == 4 && padded.height == 3, "不對稱透明邊距裁切錯誤")
var rendered = [UInt8](repeating: 0, count: 4 * 3 * 4)
rendered.withUnsafeMutableBytes { bytes in
    let context = CGContext(data: bytes.baseAddress, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 16,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(padded, in: CGRect(x: 0, y: 0, width: 4, height: 3))
}
require(stride(from: 3, to: rendered.count, by: 4).allSatisfy { rendered[$0] == 255 }, "裁切方向錯誤或包含透明邊")
let blank = editorConnectedTile(fixture { _, _ in false })
require(blank.width == 8 && blank.height == 6, "全透明圖應保留原圖")
let solid = editorConnectedTile(fixture { _, _ in true })
require(solid.width == 8 && solid.height == 6, "無留白圖尺寸不應改變")
print("PASS: 透明／無留白／不對稱留白退路")
__MAP_HEIGHT_CHECKS__
'''.replace("__HELPER__", helper).replace("__MODELS__", models).replace("__MAP_HEIGHT_CHECKS__", height_checks)
main = scratch / "main.swift"
main.write_text(body, encoding="utf-8")
env = dict(os.environ, TMPDIR=str(scratch))
subprocess.run([
    "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend", "-interpret",
    "-sdk", "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk",
    "-resource-dir", "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift",
    "-module-cache-path", str(scratch / "module-cache"), str(main), "--", str(assets)
], env=env, check=True)
