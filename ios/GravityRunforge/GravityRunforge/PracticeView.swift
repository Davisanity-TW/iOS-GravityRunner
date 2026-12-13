import SwiftUI

struct PracticeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var maps: [LevelDocument] = []
    @State private var sectionsByMap = [UUID: [RunSimulation.PracticeSection]]()
    @State private var selectedSectionID: UUID?
    @State private var checkedMapIDs: Set<UUID> = []
    @State private var selectedID: UUID?
    @State private var checkedRatio: CGFloat?
    @State private var scanID = UUID()
    @State private var scanComplete = false
    @State private var hasUnconfirmedMaps = false
    @State private var storageError: String?

    var body: some View {
        GeometryReader { screen in
            let width = screen.size.width + screen.safeAreaInsets.leading + screen.safeAreaInsets.trailing
            let height = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
            let ratio = height > 0 ? width / height : 0

            VStack(spacing: 12) {
                HStack {
                    BackButton { dismiss() }
                    Spacer()
                    Text("Practice")
                        .font(.title2.monospaced().bold())
                    Spacer()
                    Color.clear.frame(width: 56, height: 1)
                }
                Spacer(minLength: 0)
                if checkedRatio == ratio, !maps.isEmpty {
                    mapPicker
                    if let selected = maps.first(where: { $0.id == selectedID }) {
                        HStack(spacing: 12) {
                            let sections = sectionsByMap[selected.id] ?? []
                            if !sections.isEmpty {
                                Picker("練習起點", selection: $selectedSectionID) {
                                    Text("地圖起點").tag(UUID?.none)
                                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                                        Text("Checkpoint \(index + 1) · X \(Int(section.markerX))")
                                            .tag(Optional(section.id))
                                    }
                                }
                                .pickerStyle(.menu)
                                .accessibilityIdentifier("practice-start-picker")
                                .tint(.white)
                            }

                            NavigationLink {
                                GameView(level: selected, isPractice: true,
                                         practiceSection: sections.first(where: { $0.id == selectedSectionID }))
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.callout.bold())
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.cyan)
                            .foregroundStyle(.black)

                            NavigationLink {
                                PracticePreview(level: selected)
                            } label: {
                                Label("Preview", systemImage: "map")
                                    .font(.callout.bold())
                            }
                            .buttonStyle(.bordered)
                            .tint(.white)
                        }
                    }
                } else if checkedRatio != ratio || !scanComplete {
                    ProgressView("確認可通關地圖…")
                        .tint(.cyan)
                } else {
                    VStack(spacing: 7) {
                        Label("目前沒有已通過驗證的地圖", systemImage: "map")
                            .font(.headline)
                        if hasUnconfirmedMaps {
                            Text("部分地圖尚未找到足夠的通關路線。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
                if let storageError {
                    Text(storageError)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .task(id: ratio) { await checkMaps(viewportRatio: ratio) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            GeometryReader { screen in
                Image("PracticeBackground")
                    .resizable()
                    .scaledToFill()
                    .frame(width: screen.size.width, height: screen.size.height)
                    .clipped()
                    .overlay(.black.opacity(0.35))
            }
            .ignoresSafeArea()
            .background(.black)
        }
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var mapPicker: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(maps) { map in
                    let isSelected = selectedID == map.id
                    Button {
                        if selectedID != map.id { selectedSectionID = nil }
                        selectedID = map.id
                    } label: {
                        VStack(alignment: .leading, spacing: 9) {
                            PracticeMapThumbnail(level: map)
                                .frame(height: 58)
                                .clipShape(.rect(cornerRadius: 6))
                                .accessibilityHidden(true)
                            Text(map.name)
                                .font(.headline)
                                .lineLimit(1)
                            Text(map.mapSize.label)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        .padding(12)
                        .frame(width: 198, alignment: .leading)
                        .background(Color(red: 0.03, green: 0.08, blue: 0.13).opacity(0.95),
                                    in: .rect(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(.cyan.opacity(isSelected ? 1 : 0.35), lineWidth: isSelected ? 2 : 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(map.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func checkMaps(viewportRatio: CGFloat) async {
        guard viewportRatio.isFinite, viewportRatio > 0, !Task.isCancelled else { return }
        if checkedRatio != viewportRatio {
            maps = []
            sectionsByMap = [:]
            selectedSectionID = nil
            checkedMapIDs = []
            selectedID = nil
            checkedRatio = viewportRatio
            scanComplete = false
            hasUnconfirmedMaps = false
        }
        guard !scanComplete else { return }

        let requestID = UUID()
        scanID = requestID
        storageError = nil
        var candidates: [LevelDocument] = []
        var bundledMapID: UUID?
        do {
            let store = LocalMapStore.shared
            candidates = try store.load()
            storageError = store.recoveryNotice
        } catch {
            storageError = "無法讀取本機地圖。\(error.localizedDescription)"
        }
        do {
            let sample = try LevelDocument.sampleLevel()
            // 同一識別碼只顯示一次，保留已隨 App 發布的原始幾何。
            candidates.removeAll { $0.id == sample.id }
            candidates.insert(sample, at: 0)
            bundledMapID = sample.id
        } catch {
            if storageError == nil { storageError = "無法讀取內建地圖。\(error.localizedDescription)" }
        }

        for map in candidates {
            guard scanID == requestID, !Task.isCancelled else { return }
            guard !checkedMapIDs.contains(map.id) else { continue }

            let hints = map.id == bundledMapID ? PlayabilityAnalyzer.bundledSampleWitnesses : []
            let worker = Task.detached(priority: .utility) {
                let viewportWidth = viewportRatio * map.canvasHeight
                // 先縮小搜尋前緣，降低長地圖用完搜尋圖記憶體的機率。兩階段都必須重播兩條路線。
                let compactLimits = PlayabilityAnalyzer.Limits.forMap(map, compact: true)
                let scanStarted = ProcessInfo.processInfo.systemUptime
                let compact = PlayabilityAnalyzer.analyze(
                    level: map, viewportWidth: viewportWidth, limits: compactLimits,
                    requiresStartRunway: true, startingWitnesses: hints
                )
                var expandedLimits = compactLimits
                expandedLimits.maxFrontier = 256
                let remaining = max(24, compactLimits.timeLimit) - (ProcessInfo.processInfo.systemUptime - scanStarted)
                expandedLimits.timeLimit = min(expandedLimits.timeLimit, remaining)
                let report = compact.verdict == .inconclusive && expandedLimits.timeLimit > 0 && !Task.isCancelled
                    ? PlayabilityAnalyzer.analyze(level: map, viewportWidth: viewportWidth, limits: expandedLimits, requiresStartRunway: true)
                    : compact
                let sections = report.verdict == .playable
                    ? RunSimulation.verifiedPracticeSections(level: map, viewportWidth: viewportWidth,
                                                     witnesses: report.witnesses.map { ($0.flipTicks, $0.finishTick) },
                                                     isCancelled: { Task.isCancelled })
                    : nil
                return (report.verdict, sections)
            }
            let (verdict, sections) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard scanID == requestID, !Task.isCancelled else { return }

            checkedMapIDs.insert(map.id)
            if let sections {
                sectionsByMap[map.id] = sections
                maps.append(map)
            } else if verdict == .inconclusive || verdict == .playable {
                hasUnconfirmedMaps = true
            }
        }
        scanComplete = true
    }
}

private struct PracticeMapThumbnail: View {
    let level: LevelDocument

    var body: some View {
        Canvas { context, size in
            let scale = size.height / level.canvasHeight
            for object in level.objects where object.kind != .spawn && object.bounds.minX * scale < size.width {
                let bounds = object.bounds(inMapHeight: level.canvasHeight)
                let area = CGRect(x: bounds.minX * scale, y: bounds.minY * scale,
                                  width: bounds.width * scale, height: bounds.height * scale)
                context.fill(Path(area), with: .color(object.kind.color))
            }
        }
        .background(Color(red: 0.06, green: 0.12, blue: 0.18))
        .clipped()
    }
}

private struct PracticePreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var progress: Double = 0
    let level: LevelDocument
    private let startPosition: CGPoint?

    init(level: LevelDocument) {
        self.level = level
        startPosition = try? level.startPosition()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                BackButton { dismiss() }
                Text(level.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text("Preview")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            GeometryReader { viewport in
                let barHeight: CGFloat = 42
                let canvasHeight = max(viewport.size.height - barHeight, 0)
                let scale = canvasHeight / level.canvasHeight
                let travel = max(level.dimensions.width * scale - viewport.size.width, 0)
                let shift = travel * progress
                let mapX = scale > 0 ? Int(shift / scale) : 0

                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Slider(value: $progress)
                            .tint(.cyan)
                            .disabled(travel == 0)
                            .accessibilityLabel("地圖預覽進度")
                        Text("X \(mapX)")
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 58, alignment: .trailing)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: barHeight)

                    ZStack(alignment: .topLeading) {
                        MapGrid(mapSize: level.dimensions, startPosition: startPosition)
                            .scaleEffect(scale, anchor: .topLeading)
                            .offset(x: -shift)
                        mapTiles(scale: scale, shift: shift)
                    }
                    .frame(width: viewport.size.width, height: canvasHeight, alignment: .topLeading)
                    .clipped()
                    .allowsHitTesting(false)
                }
            }
        }
        .background(.black)
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func mapTiles(scale: CGFloat, shift: CGFloat) -> some View {
        Canvas { context, size in
            guard scale > 0 else { return }
            let visible = CGRect(x: shift / scale, y: 0, width: size.width / scale, height: level.canvasHeight)
            var drawing = context
            drawing.translateBy(x: -shift, y: 0)
            drawing.scaleBy(x: scale, y: scale)

            for object in level.objects where object.kind != .spawn {
                let bounds = object.bounds(inMapHeight: level.canvasHeight)
                guard visible.intersects(bounds) else { continue }
                if object.isFullHeightMarker {
                    object.kind.drawBeam(in: bounds, context: drawing)
                } else {
                    drawing.draw(object.kind.editorImage, in: bounds)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
