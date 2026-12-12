import SpriteKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Foundation

// 只裁編輯器連續方塊的透明留白，不改素材或已存地圖的座標／尺寸。
func editorConnectedTile(_ image: CGImage) -> CGImage {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let bounds: CGRect? = pixels.withUnsafeMutableBytes { bytes in
        guard let context = CGContext(
            data: bytes.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where bytes[(y * width + x) * 4 + 3] > 16 {
                // 忽略極淡陰影，讓實體邊緣貼齊相鄰格。
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
    guard let bounds else { return image }
    return image.cropping(to: bounds) ?? image
}

// 每張素材只處理一次，避免拖曳、縮放時重複掃描像素。
let connectedEditorTiles: [String: UIImage] = {
    var tiles: [String: UIImage] = [:]
    for name in ["GroundBlockV3", "SpeedBlockV3", "HazardBlockV3"] {
        guard let image = UIImage(named: name), let cgImage = image.cgImage else { continue }
        tiles[name] = UIImage(cgImage: editorConnectedTile(cgImage), scale: image.scale, orientation: image.imageOrientation)
    }
    return tiles
}()

struct ContentView: View {
    var body: some View {
        NavigationStack {
            StartScreenView()
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

private struct StartScreenView: View {
    var body: some View {
        ScreenImage(name: "StartScreen") {
            GeometryReader { proxy in
                let mainButtonSize = CGSize(
                    width: proxy.size.width * 0.265,
                    height: proxy.size.height * 0.105
                )

                NavigationLink {
                    GameView()
                } label: {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: mainButtonSize.width, height: mainButtonSize.height)
                }
                .buttonStyle(PressFeedbackStyle())
                .position(x: proxy.size.width * 0.515, y: proxy.size.height * 0.54)
                .accessibilityLabel("Single Run")

                Button(action: {}) {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: mainButtonSize.width, height: mainButtonSize.height)
                }
                .buttonStyle(PressFeedbackStyle())
                .position(x: proxy.size.width * 0.515, y: proxy.size.height * 0.66)
                .accessibilityLabel("Multi Run")

                NavigationLink {
                    PracticeView()
                } label: {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: mainButtonSize.width, height: mainButtonSize.height)
                }
                .buttonStyle(PressFeedbackStyle())
                .position(x: proxy.size.width * 0.515, y: proxy.size.height * 0.78)
                .accessibilityLabel("Practice")

                NavigationLink {
                    SettingsView()
                } label: {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: mainButtonSize.width, height: mainButtonSize.height)
                }
                .buttonStyle(PressFeedbackStyle())
                .position(x: proxy.size.width * 0.515, y: proxy.size.height * 0.90)
                .accessibilityLabel("Settings")
            }
        }
    }
}

private struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            ScreenImage(name: "Settings") {
                GeometryReader { proxy in
                    NavigationLink {
                        EditorView()
                    } label: {
                        Color.clear
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressFeedbackStyle())
                    .frame(width: proxy.size.width * 0.58, height: proxy.size.height * 0.2)
                    .position(x: proxy.size.width * 0.5, y: proxy.size.height * 0.54)
                    .accessibilityLabel("Map Editor")

                    Button {
                        dismiss()
                    } label: {
                        Color.clear
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressFeedbackStyle(showGlow: false))
                    .frame(width: proxy.size.width * 0.1, height: proxy.size.height * 0.12)
                    .position(x: proxy.size.width * 0.05, y: proxy.size.height * 0.07)
                    .accessibilityLabel("返回")
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("返回", systemImage: "chevron.left")
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.black.opacity(0.65), in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(.cyan.opacity(0.75), lineWidth: 1)
                }
        }
        .buttonStyle(PressFeedbackStyle(showGlow: false))
        .accessibilityLabel("返回")
    }
}

private struct PressFeedbackStyle: ButtonStyle {
    var showGlow = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed && showGlow {
                    Image("ButtonPressedGlow")
                        .resizable()
                        .scaledToFill()
                        .opacity(0.9)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .shadow(color: .cyan.opacity(configuration.isPressed ? 0.8 : 0), radius: 14)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, isPressed in
                guard isPressed else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}

private struct ScreenImage<Overlay: View>: View {
    let name: String
    @ViewBuilder let overlay: () -> Overlay

    var body: some View {
        GeometryReader { proxy in
            let scale = min(
                proxy.size.width / 1669,
                proxy.size.height / 938
            )
            let imageSize = CGSize(
                width: 1669 * scale,
                height: 938 * scale
            )

            ZStack {
                Color.black

                ZStack(alignment: .topLeading) {
                    Image(name)
                        .resizable()
                        .scaledToFit()

                    overlay()
                }
                .frame(width: imageSize.width, height: imageSize.height)
            }
        }
        .ignoresSafeArea()
    }
}

struct GameView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var scene: GameScene

    init(level: LevelDocument? = nil, isPractice: Bool = false,
         practiceSection: RunSimulation.PracticeSection? = nil) {
        _scene = State(initialValue: GameScene(level: level, isPractice: isPractice,
                                              practiceSection: practiceSection))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GeometryReader { proxy in
                SpriteView(scene: scene)
                    .onAppear { scene.resizeViewport(proxy.size) }
                    .onChange(of: proxy.size) { _, size in scene.resizeViewport(size) }
                    .background(.black)
            }
            .ignoresSafeArea()

            HStack {
                BackButton { dismiss() }
                Spacer()
                Button("重新開始") { scene.restartFromBeginning() }
                Button("翻轉／重試") { scene.activate() }
            }
            .buttonStyle(.borderedProminent)
            .padding(.trailing, 16)
            .padding(.top, 12)
            .padding(.leading, 16)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct EditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var objects: [EditorObject] = []
    @State private var undoStack: [[EditorObject]] = []
    @State private var redoStack: [[EditorObject]] = []
    @State private var editBaseline: [EditorObject]?
    @State private var savedMaps: [SavedMap] = []
    @State private var storageReady = false
    @State private var editorError: String?
    @State private var playtestMap: SavedMap?
    @State private var analysisTask: Task<PlayabilityAnalyzer.Report, Never>?
    @State private var analysisMessage: String?
    @State private var analysisTarget: LevelDocument.DiagnosticTarget?
    @State private var analysisFocus: CGPoint?
    @State private var displayedStart: CGPoint?
    @State private var startTask: Task<CGPoint?, Never>?
    @State private var gameViewportSize: CGSize = .zero
    @State private var currentMapID: UUID?
    @State private var unnamedMapID = UUID()
    @State private var lastSavedObjects: [EditorObject] = []
    @State private var lastSavedMapSize: MapSizeOption = .small
    @State private var mapName = "未命名地圖"
    @State private var selectedObjectID: UUID?
    @State private var paintKind: EditorObjectKind?
    @State private var isEraseMode = false
    @State private var showMapLibrary = false
    @State private var showSavePrompt = false
    @State private var showLimitAlert = false
    @State private var showResetConfirmation = false
    @State private var draftMapName = ""
    @State private var mapHeight: CGFloat = 0
    @State private var fitScale: CGFloat = 1
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var mapSizeOption: MapSizeOption = .small
    @GestureState private var pinchZoom: CGFloat = 1
    private let scrollBarThickness: CGFloat = 9
    private let scrollBarGap: CGFloat = 6
    private let topScrollBarGap: CGFloat = 16
    private let bottomGestureClearance: CGFloat = 24

    var body: some View {
        GeometryReader { screen in
            let screenHeight = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    BackButton {
                        dismiss()
                    }

                    Text(mapName)
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: 104, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)

                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            Text("\(Int((zoom * fitScale * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button {
                                isEraseMode.toggle()
                                paintKind = nil
                                selectedObjectID = nil
                            } label: {
                                Label("橡皮擦", systemImage: isEraseMode ? "eraser.fill" : "eraser")
                                    .font(.caption.bold())
                                    .foregroundStyle(isEraseMode ? .black : .white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .background(isEraseMode ? Color.yellow : Color.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(PressFeedbackStyle(showGlow: false))
                            .accessibilityLabel(isEraseMode ? "關閉橡皮擦" : "開啟橡皮擦")
                            Button {
                                recordChangedEdit()
                                editBaseline = nil
                                guard let previous = undoStack.popLast() else { return }
                                redoStack.append(objects)
                                objects = previous
                                selectedObjectID = nil
                            } label: {
                                Label("復原", systemImage: "arrow.uturn.backward")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(PressFeedbackStyle(showGlow: false))
                            .disabled(undoStack.isEmpty)
                            Button {
                                recordChangedEdit()
                                editBaseline = nil
                                guard let next = redoStack.popLast() else { return }
                                undoStack.append(objects)
                                objects = next
                                selectedObjectID = nil
                            } label: {
                                Label("重做", systemImage: "arrow.uturn.forward")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(PressFeedbackStyle(showGlow: false))
                            .disabled(redoStack.isEmpty)
                            Button {
                                let width = screen.size.width + screen.safeAreaInsets.leading + screen.safeAreaInsets.trailing
                                analyzeMap(viewportWidth: width * mapHeight / screenHeight)
                            } label: {
                                Label(analysisTask == nil ? "檢查可玩性" : "分析中", systemImage: analysisTask == nil ? "checkmark.shield" : "hourglass")
                                    .labelStyle(.iconOnly)
                            }
                            .disabled(analysisTask != nil)
                            .accessibilityLabel(analysisTask == nil ? "檢查可玩性" : "正在分析地圖")
                            Button {
                                let map = SavedMap(name: mapName, objects: objects, mapSize: mapSizeOption, canvasHeight: mapHeight)
                                do {
                                    try map.validateForPlay()
                                    playtestMap = map
                                } catch { editorError = error.localizedDescription }
                            } label: {
                                Label("試玩", systemImage: "play.fill")
                                    .font(.caption.bold())
                            }
                            .buttonStyle(PressFeedbackStyle(showGlow: false))
                            Button {
                                saveMap()
                            } label: {
                                Label("儲存", systemImage: "square.and.arrow.down")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(PressFeedbackStyle(showGlow: false))
                            Button {
                                showMapLibrary = true
                            } label: {
                                Label("地圖", systemImage: "folder")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(PressFeedbackStyle(showGlow: false))
                            Menu {
                                ForEach(MapSizeOption.allCases) { option in
                                    Button {
                                        mapSizeOption = option
                                        offset = .zero
                                        zoom = 1
                                    } label: {
                                        Label(option.label, systemImage: mapSizeOption == option ? "checkmark" : "")
                                    }
                                }
                            } label: {
                                Label("長度 \(mapSizeOption.rawValue)", systemImage: "rectangle.resize")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(PressFeedbackStyle(showGlow: false))
                            Button("重設") {
                                if objects.count > 50 {
                                    showResetConfirmation = true
                                } else {
                                    resetViewport()
                                }
                            }
                            .alert("重設地圖視角？", isPresented: $showResetConfirmation) {
                                Button("取消", role: .cancel) { }
                                Button("恢復視角", action: resetViewport)
                            } message: {
                                Text("縮放和平移會恢復初始狀態，地圖方塊會保留。")
                            }
                        }
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .defaultScrollAnchor(.leading)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(EditorObjectKind.paletteKinds) { kind in
                            PaletteItem(kind: kind)
                                .onTapGesture {
                                    paintKind = kind
                                    isEraseMode = false
                                    selectedObjectID = nil
                                }
                                .overlay {
                                    if paintKind == kind {
                                        Capsule()
                                            .stroke(.yellow, lineWidth: 2)
                                            .allowsHitTesting(false)
                                    }
                                }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                .background(Color.black.opacity(0.9))

                GeometryReader { proxy in
                    let canvasOrigin = CGPoint(
                        x: scrollBarThickness + scrollBarGap,
                        y: scrollBarThickness + topScrollBarGap
                    )
                    let editorViewport = CGSize(
                        width: max(proxy.size.width - canvasOrigin.x, 0),
                        height: max(proxy.size.height - canvasOrigin.y - bottomGestureClearance, 0)
                    )
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.92)

                        ZStack(alignment: .topLeading) {
                            EditorGrid(
                                objects: $objects,
                                selectedObjectID: $selectedObjectID,
                                zoom: zoom * fitScale * pinchZoom,
                                mapSize: mapSizeOption.canvasSize(height: mapHeight),
                                startPosition: displayedStart,
                                contentOffset: offset,
                                paintKind: paintKind,
                                isErasing: isEraseMode,
                                onEditStart: beginEdit,
                                onPaintStart: beginEdit,
                                onPaint: { kind, points in
                                    let footprint = CGSize(width: 40 * kind.aspectRatio, height: 40)
                                    for point in points.map({ kind.snappedPlacement($0).clampedToMap(size: mapSizeOption.canvasSize(height: mapHeight), footprint: footprint) })
                                    where !objects.contains(where: { $0.kind == kind && $0.position == point }) {
                                        objects.append(EditorObject(kind: kind, position: point))
                                    }
                                },
                                onErase: { points in
                                    objects.removeAll { points.contains($0.position) }
                                    selectedObjectID = nil
                                },
                                onBlankTap: {
                                    paintKind = nil
                                    isEraseMode = false
                                    selectedObjectID = nil
                                },
                                onDelete: { id in
                                    guard objects.contains(where: { $0.id == id }) else { return }
                                    beginEdit()
                                    objects.removeAll { $0.id == id }
                                    selectedObjectID = nil
                                }
                            )
                                .scaleEffect(zoom * fitScale * pinchZoom, anchor: .topLeading)
                                .offset(
                                    x: offset.width,
                                    y: offset.height
                                )
                                .allowsHitTesting(paintKind == nil && !isEraseMode)
                                .simultaneousGesture(
                                    MagnificationGesture()
                                        .updating($pinchZoom) { value, state, _ in
                                            guard paintKind == nil && !isEraseMode else { return }
                                            state = value
                                        }
                                        .onEnded { value in
                                            guard paintKind == nil && !isEraseMode else { return }
                                            zoom = min(max(zoom * value, 0.5), 2.5)
                                            offset = clampedOffset(
                                                offset,
                                                viewport: editorViewport,
                                                scale: zoom * fitScale
                                            )
                                        }
                                )

                            if paintKind != nil || isEraseMode {
                                EditorPaintOverlay(
                                    zoom: zoom * fitScale * pinchZoom,
                                    contentOffset: offset,
                                    paintKind: paintKind,
                                    isErasing: isEraseMode,
                                    onPaintStart: beginEdit,
                                    onPaint: { kind, points in
                                        let footprint = CGSize(width: 40 * kind.aspectRatio, height: 40)
                                        for point in points.map({ kind.snappedPlacement($0).clampedToMap(size: mapSizeOption.canvasSize(height: mapHeight), footprint: footprint) })
                                        where !objects.contains(where: { $0.kind == kind && $0.position == point }) {
                                            objects.append(EditorObject(kind: kind, position: point))
                                        }
                                    },
                                    onErase: { points in
                                        objects.removeAll { object in points.contains(where: object.bounds.contains) }
                                        selectedObjectID = nil
                                    },
                                    onBlankTap: {
                                        paintKind = nil
                                        isEraseMode = false
                                        selectedObjectID = nil
                                    }
                                )
                                .frame(width: editorViewport.width, height: editorViewport.height, alignment: .topLeading)

                            }
                        }
                        .frame(width: editorViewport.width, height: editorViewport.height, alignment: .topLeading)
                        .clipped()
                        .contentShape(Rectangle())
                        .offset(x: canvasOrigin.x, y: canvasOrigin.y)

                        EditorScrollBars(
                            contentViewportSize: editorViewport,
                            canvasOrigin: canvasOrigin,
                            mapSize: mapSizeOption.canvasSize(height: mapHeight),
                            zoom: zoom * fitScale * pinchZoom,
                            contentOffset: offset,
                            onOffsetChange: { proposed in
                                offset = clampedOffset(
                                    proposed,
                                    viewport: editorViewport,
                                    scale: zoom * fitScale * pinchZoom
                                )
                            }
                        )
                    }
                    .clipped()
                    .onChange(of: analysisFocus) { _, point in
                        guard let point else { return }
                        let scale = zoom * fitScale
                        offset = clampedOffset(
                            CGSize(width: editorViewport.width / 2 - point.x * scale,
                                   height: editorViewport.height / 2 - point.y * scale),
                            viewport: editorViewport, scale: scale
                        )
                        analysisFocus = nil
                    }
                    .onChange(of: [editorViewport.height, editorViewport.width, screenHeight], initial: true) { _, _ in
                        guard editorViewport.height > 0, screenHeight > 0 else { return }
                        objects = objects.fittingMapHeight(from: mapHeight, to: screenHeight)
                        lastSavedObjects = lastSavedObjects.fittingMapHeight(from: mapHeight, to: screenHeight)
                        undoStack = undoStack.map { $0.fittingMapHeight(from: mapHeight, to: screenHeight) }
                        redoStack = redoStack.map { $0.fittingMapHeight(from: mapHeight, to: screenHeight) }
                        editBaseline = editBaseline?.fittingMapHeight(from: mapHeight, to: screenHeight)
                        mapHeight = screenHeight
                        fitScale = editorViewport.height / screenHeight
                        offset = clampedOffset(offset, viewport: editorViewport, scale: zoom * fitScale)
                    }
                    .overlay(alignment: .topLeading) {
                        Text("進度條平移 · 雙指縮放")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(10)
                            .offset(x: canvasOrigin.x, y: canvasOrigin.y)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text("安全區")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .padding(8)
                            .background(.black.opacity(0.5), in: Capsule())
                            .padding()
                    }
                }
            }
            .onChange(of: CGSize(width: screen.size.width + screen.safeAreaInsets.leading + screen.safeAreaInsets.trailing,
                                 height: screenHeight), initial: true) { _, size in
                gameViewportSize = size
                analysisTask?.cancel()
                analysisTask = nil
                analysisMessage = nil
            }
        }
        .background(Color.black)
        .foregroundStyle(.white)
        .onChange(of: objects, initial: true) { _, _ in
            recordChangedEdit()
            updateDisplayedStart()
        }
        .onChange(of: mapHeight) { _, _ in updateDisplayedStart() }
        .onChange(of: mapSizeOption) { _, _ in updateDisplayedStart() }
        .onAppear {
            updateDisplayedStart()
            guard !storageReady else { return }
            do {
                savedMaps = try LocalMapStore.shared.load()
                storageReady = true
                editorError = LocalMapStore.shared.recoveryNotice
                if let draft = try LocalMapStore.shared.loadDraft(),
                   !savedMaps.contains(where: { $0.id == draft.id }) {
                    if mapHeight <= 0 { mapHeight = draft.canvasHeight }
                    loadMap(draft, restoringDraft: true)
                }
            }
            catch { editorError = error.localizedDescription }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
                guard !Task.isCancelled else { return }
                autoSaveIfNeeded()
            }
        }
        .fullScreenCover(item: $playtestMap) { map in GameView(level: map) }
        .onDisappear { analysisTask?.cancel(); analysisTask = nil; startTask?.cancel(); startTask = nil }
        .alert("可玩性檢查", isPresented: Binding(
            get: { analysisMessage != nil }, set: { if !$0 { analysisMessage = nil } }
        )) {
            if let analysisTarget {
                Button("前往問題位置") { focusAnalysisTarget(analysisTarget) }
            }
            Button("知道了", role: .cancel) { analysisMessage = nil }
        } message: { Text(analysisMessage ?? "") }

        .alert("地圖操作未完成", isPresented: Binding(
            get: { editorError != nil }, set: { if !$0 { editorError = nil } }
        )) {
            Button("知道了", role: .cancel) { editorError = nil }
        } message: { Text(editorError ?? "") }
        .sheet(isPresented: $showMapLibrary) {
            MapLibraryView(
                maps: $savedMaps,
                currentMapID: currentMapID,
                onLoad: { loadMap($0) },
                onCreateNew: createNewMap,
                onDelete: deleteMap,
                onRename: renameMap
            )
        }
        .alert("儲存地圖", isPresented: $showSavePrompt) {
            TextField("地圖名稱", text: $draftMapName)
            Button("儲存", action: saveNewMap)
            Button("取消", role: .cancel) { }
        } message: {
            Text("最多可在本機保存 10 張地圖")
        }
        .alert("地圖數量已達上限", isPresented: $showLimitAlert) {
            Button("知道了", role: .cancel) { }
        } message: {
            Text("請先刪除一張地圖，再建立新的地圖。")
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func resetViewport() {
        zoom = 1
        offset = .zero
    }

    private func beginEdit() {
        recordChangedEdit()
        editBaseline = objects
    }

    private func recordChangedEdit() {
        // 空白處擦拭或拖曳沒有改變方塊時，保留既有的重做歷史。
        guard let baseline = editBaseline, baseline != objects else { return }
        undoStack.append(baseline)
        redoStack.removeAll()
        editBaseline = nil
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        editBaseline = nil
    }

    private func clampedOffset(_ proposed: CGSize, viewport: CGSize, scale: CGFloat) -> CGSize {
        let scaledMapSize = CGSize(
            width: mapSizeOption.canvasSize(height: mapHeight).width * scale,
            height: mapSizeOption.canvasSize(height: mapHeight).height * scale
        )
        let minX = min(0, viewport.width - scaledMapSize.width)
        let minY = min(0, viewport.height - scaledMapSize.height)
        return CGSize(
            width: min(max(proposed.width, minX), 0),
            height: min(max(proposed.height, minY), 0)
        )
    }

    @discardableResult
    private func persist(_ maps: [SavedMap]) -> Bool {
        guard storageReady else {
            editorError = "存檔尚未成功載入，為保護資料已停止寫入。請返回後重新開啟編輯器。"
            return false
        }
        do {
            try LocalMapStore.shared.save(maps)
            savedMaps = maps
            return true
        } catch { editorError = error.localizedDescription; return false }
    }

    private func updateDisplayedStart() {
        analysisTask?.cancel()
        analysisTask = nil
        analysisMessage = nil
        analysisTarget = nil
        startTask?.cancel()
        displayedStart = nil
        let map = SavedMap(name: mapName, objects: objects, mapSize: mapSizeOption, canvasHeight: mapHeight)
        let task = Task.detached(priority: .utility) {
            try? map.startPosition(isCancelled: { Task.isCancelled })
        }
        startTask = task
        Task { @MainActor in
            let position = await task.value
            guard !task.isCancelled else { return }
            displayedStart = position
            startTask = nil
        }
    }

    private func analyzeMap(viewportWidth: CGFloat) {
        let map = SavedMap(name: mapName, objects: objects, mapSize: mapSizeOption, canvasHeight: mapHeight)
        // 與正式試玩共用物理；搜尋放背景，編輯中變更的結果不套回草稿。
        let task = Task.detached(priority: .userInitiated) {
            PlayabilityAnalyzer.analyze(level: map, viewportWidth: viewportWidth,
                                        requiresStartRunway: true) { Task.isCancelled }
        }
        analysisTask = task
        Task { @MainActor in
            let report = await task.value
            guard !task.isCancelled else { return }
            analysisTask = nil
            guard objects == map.objects, mapHeight == map.canvasHeight, mapSizeOption == map.mapSize,
                  gameViewportSize.height > 0,
                  abs(gameViewportSize.width * mapHeight / gameViewportSize.height - viewportWidth) < 0.001 else {
                analysisTarget = nil
                analysisMessage = "地圖已更動，請重新檢查。"
                return
            }
            let title: String
            switch report.verdict {
            case .playable: title = "可玩：已重播兩條不同地形路線。"
            case .unplayable: title = "不可玩。"
            case .inconclusive: title = "尚未確認可玩性；仍可使用試玩自行測試。"
            }
            analysisTarget = report.diagnosticTarget
            analysisMessage = "\(title)\n\(report.reason)\n檢查視窗寬度：\(Int(viewportWidth)) 點；更換裝置或視窗後需重新檢查。"
        }
    }

    private func focusAnalysisTarget(_ target: LevelDocument.DiagnosticTarget) {
        isEraseMode = false
        paintKind = nil
        switch target {
        case .start:
            selectedObjectID = nil
            analysisFocus = displayedStart ?? CGPoint(x: 0, y: mapHeight / 2)
        case .object(let id):
            guard let object = objects.first(where: { $0.id == id }) else { return }
            selectedObjectID = id
            analysisFocus = object.position
        }
    }

    private func saveMap() {
        if let currentMapID,
           let index = savedMaps.firstIndex(where: { $0.id == currentMapID }) {
            saveCurrentMap(at: index)
        } else if savedMaps.count < LocalMapStore.maxMapCount {
            draftMapName = mapName
            showSavePrompt = true
        } else {
            showLimitAlert = true
        }
    }

    private func saveCurrentMap(at index: Int) {
        var maps = savedMaps
        maps[index].name = mapName
        maps[index].objects = objects
        maps[index].mapSize = mapSizeOption
        maps[index].canvasHeight = mapHeight
        maps[index].updatedAt = Date()
        if persist(maps) { recordSavedContents() }
    }

    private func autoSaveIfNeeded() {
        guard storageReady, mapHeight >= 80,
              objects != lastSavedObjects || mapSizeOption != lastSavedMapSize else { return }
        if let currentMapID {
            guard let index = savedMaps.firstIndex(where: { $0.id == currentMapID }) else { return }
            saveCurrentMap(at: index)
        } else {
            // 草稿獨立於地圖清單保存，手動儲存時仍可自行命名。
            let draft = SavedMap(id: unnamedMapID, name: mapName, objects: objects,
                                 mapSize: mapSizeOption, canvasHeight: mapHeight)
            do {
                try LocalMapStore.shared.saveDraft(draft)
                recordSavedContents()
            } catch { editorError = error.localizedDescription }
        }
    }

    private func recordSavedContents() {
        lastSavedObjects = objects
        lastSavedMapSize = mapSizeOption
    }

    private func saveNewMap() {
        let name = draftMapName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, savedMaps.count < LocalMapStore.maxMapCount else { return }
        let map = SavedMap(id: unnamedMapID, name: name, objects: objects, mapSize: mapSizeOption, canvasHeight: mapHeight)
        guard persist(savedMaps + [map]) else { return }
        currentMapID = map.id
        mapName = map.name
        mapSizeOption = map.mapSize
        recordSavedContents()
        do { try LocalMapStore.shared.removeDraft(for: map.id) }
        catch { editorError = error.localizedDescription }
    }

    private func loadMap(_ map: SavedMap, restoringDraft: Bool = false) {
        objects = map.objects
            .fittingMapHeight(from: map.canvasHeight, to: mapHeight)
            .normalizingTiles(in: map.mapSize.canvasSize(height: mapHeight))
        zoom = 1
        offset = .zero
        currentMapID = restoringDraft ? nil : map.id
        if restoringDraft { unnamedMapID = map.id }
        mapName = map.name
        mapSizeOption = map.mapSize
        recordSavedContents()
        paintKind = nil
        isEraseMode = false
        selectedObjectID = nil
        clearHistory()
    }

    private func createNewMap() {
        do {
            if storageReady, currentMapID == nil {
                try LocalMapStore.shared.removeDraft(for: unnamedMapID)
            }
            resetToUntitledMap()
        } catch { editorError = error.localizedDescription }
    }

    private func resetToUntitledMap() {
        objects = []
        currentMapID = nil
        unnamedMapID = UUID()
        mapName = "未命名地圖"
        mapSizeOption = .small
        recordSavedContents()
        paintKind = nil
        isEraseMode = false
        selectedObjectID = nil
        clearHistory()
    }

    private func deleteMap(_ map: SavedMap) {
        guard persist(savedMaps.filter { $0.id != map.id }) else { return }
        if currentMapID == map.id { resetToUntitledMap() }
    }

    private func renameMap(_ map: SavedMap, to name: String) {
        guard let index = savedMaps.firstIndex(where: { $0.id == map.id }) else { return }
        var maps = savedMaps
        maps[index].name = name
        maps[index].updatedAt = Date()
        guard persist(maps) else { return }
        if currentMapID == map.id { mapName = name }
    }
}

extension EditorObjectKind {
    var color: Color {
        switch self {
        case .platform: .mint
        case .hazard: .red
        case .speed: .green
        case .spawn: .blue
        case .finish: .yellow
        case .checkpoint: .orange
        }
    }

    var editorImage: Image {
        if let image = connectedEditorTiles[assetName] { return Image(uiImage: image) }
        return Image(assetName)
    }

    var assetName: String {
        switch self {
        case .platform: "GroundBlockV3"
        case .hazard: "HazardBlockV3"
        case .speed: "SpeedBlockV3"
        case .spawn: "GroundBlockV2"
        case .checkpoint: "CheckpointBeamV1"
        case .finish: "FinishBeamV1"
        }
    }

}

private struct MapLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var maps: [SavedMap]
    let currentMapID: UUID?
    let onLoad: (SavedMap) -> Void
    let onCreateNew: () -> Void
    let onDelete: (SavedMap) -> Void
    let onRename: (SavedMap, String) -> Void
    @State private var renameTarget: SavedMap?
    @State private var renameDraft = ""
    @State private var showRenamePrompt = false

    var body: some View {
        NavigationStack {
            Group {
                if maps.isEmpty {
                    ContentUnavailableView("尚未儲存地圖", systemImage: "map", description: Text("在編輯器中按下儲存即可建立地圖。"))
                } else {
                    List {
                        ForEach(maps.sorted { $0.updatedAt > $1.updatedAt }) { map in
                            HStack(spacing: 12) {
                                Button {
                                    onLoad(map)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(map.name)
                                            .foregroundStyle(.primary)
                                        Text("更新於 \(map.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(map.objects.count) 個方塊")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)

                                if currentMapID == map.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }

                                Menu {
                                    Button("重新命名", systemImage: "pencil") {
                                        renameTarget = map
                                        renameDraft = map.name
                                        showRenamePrompt = true
                                    }
                                    Button("刪除", systemImage: "trash", role: .destructive) { onDelete(map) }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.title3)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("我的地圖 (\(maps.count)/10)")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("新增", systemImage: "plus") {
                        onCreateNew()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重新命名地圖", isPresented: $showRenamePrompt) {
                TextField("地圖名稱", text: $renameDraft)
                Button("儲存") {
                    let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, let renameTarget else { return }
                    onRename(renameTarget, name)
                }
                Button("取消", role: .cancel) { }
            }
        }
    }
}

private struct PaletteItem: View {
    let kind: EditorObjectKind

    var body: some View {
        HStack(spacing: 6) {
            kind.editorImage
                .resizable()
                .aspectRatio(kind == .hazard ? 1 : nil, contentMode: .fit)
                .frame(width: 28, height: 28)
            Text(kind.rawValue)
        }
        .font(.caption.bold())
        .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.white.opacity(0.1), in: Capsule())
    }
}

private struct EditorPaintOverlay: View {
    let zoom: CGFloat
    let contentOffset: CGSize
    let paintKind: EditorObjectKind?
    let isErasing: Bool
    let onPaintStart: () -> Void
    let onPaint: (EditorObjectKind, [CGPoint]) -> Void
    let onErase: ([CGPoint]) -> Void
    let onBlankTap: () -> Void
    private let cell: CGFloat = 40
    @State private var lastPoint: CGPoint?
    @State private var isPainting = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: isErasing ? 0 : 12)
                    .onChanged { value in
                        if !isPainting {
                            isPainting = true
                            onPaintStart()
                        }

                        let points = paintPoints(from: lastPoint ?? value.startLocation, to: value.location)
                        if isErasing {
                            onErase(points)
                        } else if let paintKind {
                            onPaint(paintKind, points)
                        }
                        lastPoint = value.location
                    }
                    .onEnded { _ in
                        lastPoint = nil
                        isPainting = false
                    }
            )
            .simultaneousGesture(
                TapGesture()
                    .onEnded {
                        if !isErasing { onBlankTap() }
                    }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func paintPoints(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        let scale = max(zoom, 0.01)
        let dx = (end.x - start.x) / scale
        let dy = (end.y - start.y) / scale
        let startInMap = CGPoint(x: (start.x - contentOffset.width) / scale,
                                 y: (start.y - contentOffset.height) / scale)
        let distance = max(abs(dx), abs(dy))
        let steps = max(Int(distance / (cell / 2)), 1)
        var seen = Set<String>()

        return (0...steps).compactMap { index in
            let progress = CGFloat(index) / CGFloat(steps)
            let touch = CGPoint(x: startInMap.x + dx * progress, y: startInMap.y + dy * progress)
            let point = isErasing ? touch : touch.snappedToGrid
            let key = "\(point.x):\(point.y)"
            guard seen.insert(key).inserted else { return nil }
            return point
        }
    }
}

private struct EditorScrollBars: View {
    let contentViewportSize: CGSize
    let canvasOrigin: CGPoint
    let mapSize: CGSize
    let zoom: CGFloat
    let contentOffset: CGSize
    let onOffsetChange: (CGSize) -> Void
    private let barThickness: CGFloat = 9
    private let minimumThumbLength: CGFloat = 34

    var body: some View {
        ZStack(alignment: .topLeading) {
            horizontalBar
                .frame(width: contentViewportSize.width, height: barThickness)
                .offset(x: canvasOrigin.x)

            verticalBar
                .frame(width: barThickness, height: contentViewportSize.height)
                .offset(y: canvasOrigin.y)

            Color.black.opacity(0.5)
                .frame(width: barThickness, height: barThickness)
                .overlay {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
        }
        .allowsHitTesting(true)
    }

    private var horizontalBar: some View {
        GeometryReader { proxy in
            let trackLength = proxy.size.width
            let scaledLength = mapSize.width * zoom
            let thumbLength = thumbLength(trackLength: trackLength, scaledLength: scaledLength, viewportLength: contentViewportSize.width)
            let thumbCenter = thumbCenter(
                trackLength: trackLength,
                thumbLength: thumbLength,
                scaledLength: scaledLength,
                viewportLength: contentViewportSize.width,
                offset: contentOffset.width
            )

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.18))
                Capsule()
                    .fill(.cyan.opacity(0.9))
                    .frame(width: thumbLength)
                    .offset(x: thumbCenter - thumbLength / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let progress = min(max(value.location.x / max(trackLength, 1), 0), 1)
                        let targetCenter = progress * scaledLength
                        onOffsetChange(
                            CGSize(
                                width: contentViewportSize.width / 2 - targetCenter,
                                height: contentOffset.height
                            )
                        )
                    }
            )
        }
    }

    private var verticalBar: some View {
        GeometryReader { proxy in
            let trackLength = proxy.size.height
            let scaledLength = mapSize.height * zoom
            let thumbLength = thumbLength(trackLength: trackLength, scaledLength: scaledLength, viewportLength: contentViewportSize.height)
            let thumbCenter = thumbCenter(
                trackLength: trackLength,
                thumbLength: thumbLength,
                scaledLength: scaledLength,
                viewportLength: contentViewportSize.height,
                offset: contentOffset.height
            )

            ZStack(alignment: .top) {
                Capsule()
                    .fill(.white.opacity(0.18))
                Capsule()
                    .fill(.cyan.opacity(0.9))
                    .frame(height: thumbLength)
                    .offset(y: thumbCenter - thumbLength / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let progress = min(max(value.location.y / max(trackLength, 1), 0), 1)
                        let targetCenter = progress * scaledLength
                        onOffsetChange(
                            CGSize(
                                width: contentOffset.width,
                                height: contentViewportSize.height / 2 - targetCenter
                            )
                        )
                    }
            )
        }
    }

    private func thumbLength(trackLength: CGFloat, scaledLength: CGFloat, viewportLength: CGFloat) -> CGFloat {
        guard scaledLength > 0 else { return trackLength }
        return min(trackLength, max(minimumThumbLength, trackLength * viewportLength / scaledLength))
    }

    private func thumbCenter(
        trackLength: CGFloat,
        thumbLength: CGFloat,
        scaledLength: CGFloat,
        viewportLength: CGFloat,
        offset: CGFloat
    ) -> CGFloat {
        guard scaledLength > 0 else { return trackLength / 2 }
        let mapCenter = (-offset + viewportLength / 2) / scaledLength
        return min(max(mapCenter * trackLength, thumbLength / 2), trackLength - thumbLength / 2)
    }
}

struct MapGrid: View {
    let mapSize: CGSize
    let startPosition: CGPoint?
    private let cell: CGFloat = 40

    var body: some View {
        Canvas { context, _ in
            let rect = CGRect(origin: .zero, size: mapSize)
            context.fill(Path(rect), with: .color(Color(red: 0.04, green: 0.08, blue: 0.12)))

            var grid = Path()
            stride(from: CGFloat.zero, through: mapSize.width, by: cell).forEach { x in
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: mapSize.height))
            }
            stride(from: CGFloat.zero, through: mapSize.height, by: cell).forEach { y in
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: mapSize.width, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 1)

            for x in stride(from: CGFloat.zero, through: mapSize.width, by: 200) {
                var axis = Path()
                axis.move(to: CGPoint(x: x, y: 0))
                axis.addLine(to: CGPoint(x: x, y: mapSize.height))
                context.stroke(axis, with: .color(.cyan.opacity(0.5)), lineWidth: 2.5)
                context.draw(
                    Text("\(Int(x))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8)),
                    at: CGPoint(x: min(x + 18, mapSize.width - 18), y: 12)
                )
            }

            for y in stride(from: CGFloat.zero, through: mapSize.height, by: 200) {
                var axis = Path()
                axis.move(to: CGPoint(x: 0, y: y))
                axis.addLine(to: CGPoint(x: mapSize.width, y: y))
                context.stroke(axis, with: .color(.cyan.opacity(0.5)), lineWidth: 2.5)
                context.draw(
                    Text("\(Int(y))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8)),
                    at: CGPoint(x: 18, y: min(y + 12, mapSize.height - 12))
                )
            }
            // 起跑標記共用正式起點規則，不寫入地圖或攔截編輯操作。
            if let startPosition {
                let radius = RunSimulation.radius
                context.stroke(Path(CGRect(x: startPosition.x - radius, y: startPosition.y - radius,
                                           width: radius * 2, height: radius * 2)),
                               with: .color(.green), lineWidth: 3)
                context.draw(Text("起跑 (\(Int(startPosition.x)), \(Int(startPosition.y)))")
                    .font(.caption.bold()).foregroundStyle(.green),
                    at: CGPoint(x: max(75, startPosition.x), y: max(14, startPosition.y - 30)))
            }

        }
        .frame(width: mapSize.width, height: mapSize.height)
    }
}

private struct EditorGrid: View {
    @Binding var objects: [EditorObject]
    @Binding var selectedObjectID: UUID?
    let zoom: CGFloat
    let mapSize: CGSize
    let startPosition: CGPoint?
    let contentOffset: CGSize
    let paintKind: EditorObjectKind?
    let isErasing: Bool
    let onEditStart: () -> Void
    let onPaintStart: () -> Void
    let onPaint: (EditorObjectKind, [CGPoint]) -> Void
    let onErase: ([CGPoint]) -> Void
    let onBlankTap: () -> Void
    let onDelete: (UUID) -> Void
    private let cell: CGFloat = 40
    @State private var lastPaintPoint: CGPoint?
    @State private var isPainting = false

    var body: some View {
        MapGrid(mapSize: mapSize, startPosition: startPosition)
        .contentShape(Rectangle())
        .onTapGesture {
            onBlankTap()
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    guard paintKind != nil || isErasing else { return }
                    if !isPainting {
                        isPainting = true
                        onPaintStart()
                    }
                    let points = paintPoints(from: lastPaintPoint ?? value.location, to: value.location)
                    if isErasing {
                        onErase(points)
                    } else if let paintKind {
                        onPaint(paintKind, points)
                    }
                    lastPaintPoint = value.location
                }
                .onEnded { _ in
                    lastPaintPoint = nil
                    isPainting = false
                }
        )
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach($objects) { $object in
                    EditorObjectHandle(
                        object: $object,
                        zoom: zoom,
                        isErasing: isErasing,
                        isSelected: selectedObjectID == object.id,
                        mapSize: mapSize,
                        onSelect: { selectedObjectID = object.id },
                        onEditStart: onEditStart,
                        onDelete: onDelete
                    )
                    .offset(
                        x: object.position.x - object.footprint.width / 2,
                        y: object.position.y - object.footprint.height / 2
                    )
                }
            }
            .frame(width: mapSize.width, height: mapSize.height, alignment: .topLeading)
        }
    }

    private func paintPoints(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = max(abs(dx), abs(dy))
        let steps = max(Int(distance / (cell / 2)), 1)
        var seen = Set<String>()
        return (0...steps).compactMap { index in
            let progress = CGFloat(index) / CGFloat(steps)
            let touchPoint = CGPoint(
                x: start.x + dx * progress,
                y: start.y + dy * progress
            )
            let point = CGPoint(
                x: (touchPoint.x - contentOffset.width) / max(zoom, 0.01),
                y: (touchPoint.y - contentOffset.height) / max(zoom, 0.01)
            ).snappedToGrid
            let key = "\(point.x):\(point.y)"
            guard seen.insert(key).inserted else { return nil }
            return point
        }
    }
}

private struct EditorObjectHandle: View {
    @Binding var object: EditorObject
    let zoom: CGFloat
    let isErasing: Bool
    let isSelected: Bool
    let mapSize: CGSize
    let onSelect: () -> Void
    let onEditStart: () -> Void
    let onDelete: (UUID) -> Void
    @State private var dragStart: CGPoint?
    @State private var sizeStart: CGFloat?

    var body: some View {
        ZStack {
            object.kind.editorImage
                .resizable()
                .aspectRatio(object.kind == .hazard ? 1 : nil, contentMode: .fit)

            if isSelected {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(.black.opacity(0.7), in: Circle())
                            .offset(x: 9, y: 9)
                    }
            }
        }
        .frame(width: object.footprint.width, height: object.footprint.height)
        .contentShape(Rectangle())
        .onTapGesture {
            if isErasing {
                onDelete(object.id)
            } else {
                onSelect()
            }
        }
        .gesture(
            DragGesture()
                .onChanged { value in
                    guard !isErasing else { return }
                    if dragStart == nil {
                        dragStart = object.position
                        onEditStart()
                        onSelect()
                    }
                    guard let dragStart else { return }
                    object.position = CGPoint(
                        x: dragStart.x + value.translation.width / max(zoom, 0.01),
                        y: (dragStart.y + value.translation.height / max(zoom, 0.01)).snappedToGrid
                    )
                    object.position = object.kind.snappedPlacement(object.position, tileSize: object.size)
                        .clampedToMap(size: mapSize, footprint: object.footprint)
                }
                .onEnded { _ in
                    dragStart = nil
                }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    guard !isErasing else { return }
                    if sizeStart == nil {
                        sizeStart = object.size
                        onEditStart()
                        onSelect()
                    }
                    guard let sizeStart else { return }
                    object.size = min(max((sizeStart * value).snappedToGrid, 40), 200)
                    object.position = object.kind.snappedPlacement(object.position, tileSize: object.size)
                        .clampedToMap(size: mapSize, footprint: object.footprint)
                }
                .onEnded { _ in
                    sizeStart = nil
                }
        )
    }
}

private struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(.mint, in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(.black)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

private struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(.white.opacity(configuration.isPressed ? 0.25 : 0.12), in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(.white)
    }
}

#Preview {
    ContentView()
}
