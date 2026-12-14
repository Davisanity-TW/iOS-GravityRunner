import SwiftUI

struct PracticeView: View {
    @Environment(\.dismiss) private var dismiss
    private let parameters = GameParameters.load()
    @State private var maps: [LevelDocument] = []
    @State private var sectionsByMap = [UUID: [RunSimulation.PracticeSection]]()
    @State private var capacitiesByMap: [UUID: Int] = [:]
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
                                         practiceSection: sections.first(where: { $0.id == selectedSectionID }),
                                         parameters: parameters)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.callout.bold())
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.cyan)
                            .foregroundStyle(.black)

                            NavigationLink {
                                PracticePreview(level: selected, viewportWidth: ratio * selected.canvasHeight)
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
        .background { MapPickerBackdrop() }
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var mapPicker: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(maps) { map in
                    let isSelected = selectedID == map.id
                    let capacityLabel = capacitiesByMap[map.id].map { LevelDocument.playerCapacityLabel($0) }
                    Button {
                        if selectedID != map.id { selectedSectionID = nil }
                        selectedID = map.id
                    } label: {
                        VStack(alignment: .leading, spacing: 9) {
                            MapThumbnail(level: map)
                                .frame(height: 72)
                                .clipShape(.rect(cornerRadius: 6))
                                .accessibilityHidden(true)
                            Text(map.name)
                                .font(.headline)
                                .lineLimit(1)
                            Text(map.mapSize.label)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.72))
                            if let capacityLabel {
                                Text(capacityLabel)
                                    .font(.caption)
                                    .accessibilityIdentifier("practice-player-capacity")
                            }
                        }
                        .padding(12)
                        .frame(width: 198, alignment: .leading)
                        .modifier(MapPickerCardSurface(isSelected: isSelected))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(map.name)
                    .accessibilityValue(capacityLabel ?? "")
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
            capacitiesByMap = [:]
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
        let (candidates, bundledMapID, notice) = LocalMapStore.shared.playCandidates()
        storageError = notice

        for map in candidates {
            guard scanID == requestID, !Task.isCancelled else { return }
            guard !checkedMapIDs.contains(map.id) else { continue }

            let worker = Task.detached(priority: .utility) {
                let viewportWidth = viewportRatio * map.canvasHeight
                let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: viewportWidth,
                                                                bundledMapID: bundledMapID, parameters: parameters)
                var sections: [RunSimulation.PracticeSection]?
                if report.verdict == .playable {
                    sections = practiceSections(for: map, viewportWidth: viewportWidth, report: report)
                }
                let runway = sections == nil ? [] :
                    (try? map.runwayStarts(viewportWidth: viewportWidth, parameters: parameters, isCancelled: { Task.isCancelled })) ?? []
                let starts = PlayabilityAnalyzer.verifiedStarts(in: map, runway: runway, viewportWidth: viewportWidth,
                                                                 report: report, parameters: parameters)
                let capacity = sections == nil ? nil : LevelDocument.supportedStarts(from: starts).count
                return (report.verdict, sections, capacity)
            }
            let (verdict, sections, capacity) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard scanID == requestID, !Task.isCancelled else { return }

            checkedMapIDs.insert(map.id)
            if let sections {
                sectionsByMap[map.id] = sections
                capacitiesByMap[map.id] = capacity
                maps.append(map)
            } else if verdict == .inconclusive || verdict == .playable {
                hasUnconfirmedMaps = true
            }
        }
        scanComplete = true
    }
    nonisolated private func practiceSections(for map: LevelDocument, viewportWidth: CGFloat,
                                              report: PlayabilityAnalyzer.Report) -> [RunSimulation.PracticeSection]? {
        func replay(_ witnesses: [PlayabilityAnalyzer.Witness]) -> [RunSimulation.PracticeSection]? {
            RunSimulation.verifiedPracticeSections(level: map, viewportWidth: viewportWidth,
                witnesses: witnesses.map { ($0.flipTicks, $0.finishTick) }, parameters: parameters, isCancelled: { Task.isCancelled })
        }
        if let sections = replay(report.witnesses) { return sections }
        guard !Task.isCancelled else { return nil }
        // 練習模式沒有遊戲世界的追速限制，翻轉時間可能不同。
        let practice = PlayabilityAnalyzer.analyze(level: map, viewportWidth: viewportWidth,
                limits: .forMap(map, compact: true), startingWitnesses: report.witnesses, isPractice: true,
                parameters: parameters)
        return practice.verdict == .playable ? replay(practice.witnesses) : nil
    }

}

struct MapPreviewTheme {
    var backgroundAsset = "PracticeBackground"
    var tileAssets: [EditorObjectKind: String] = [:]

    func image(for kind: EditorObjectKind) -> Image {
        if let asset = tileAssets[kind] { return Image(asset) }
        return kind.editorImage
    }
}

struct MapPickerBackdrop: View {
    var asset = "PracticeBackground"

    var body: some View {
        GeometryReader { screen in
            Image(asset)
                .resizable()
                .scaledToFill()
                .frame(width: screen.size.width, height: screen.size.height)
                .clipped()
                .overlay(.black.opacity(0.35))
        }
        .ignoresSafeArea()
        .background(.black)
        .accessibilityHidden(true)
    }
}

struct MapPickerCardSurface: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .background(Color(red: 0.025, green: 0.075, blue: 0.115).opacity(0.97),
                        in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.cyan.opacity(isSelected ? 1 : 0.5), lineWidth: isSelected ? 2 : 1)
            }
    }
}

struct MapThumbnail: View {
    let level: LevelDocument
    var theme = MapPreviewTheme()

    var body: some View {
        GeometryReader { viewport in
            let scale = viewport.size.height / level.canvasHeight
            ZStack {
                Image(theme.backgroundAsset)
                    .resizable()
                    .scaledToFill()
                    .frame(width: viewport.size.width, height: viewport.size.height)
                    .overlay(.black.opacity(0.32))
                MapPreviewTiles(level: level, scale: scale, theme: theme)
            }
            .clipped()
        }
        .accessibilityHidden(true)
    }
}

private struct MapPreviewTiles: View {
    let level: LevelDocument
    let scale: CGFloat
    var shift: CGFloat = 0
    var theme = MapPreviewTheme()

    var body: some View {
        Canvas { context, size in
            guard scale.isFinite, scale > 0 else { return }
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
                    drawing.draw(theme.image(for: object.kind), in: bounds)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct PracticePreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var progress: Double = 0
    let level: LevelDocument
    private let startPosition: CGPoint?

    init(level: LevelDocument, viewportWidth: CGFloat) {
        self.level = level
        startPosition = try? level.startConfiguration(x: LevelDocument.centeredStartX(viewportWidth: viewportWidth)).position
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
                        MapPreviewTiles(level: level, scale: scale, shift: shift)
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

}

struct RunMapPicker: View {
    private struct Entry: Identifiable {
        let map: LevelDocument
        let starts: [StartConfiguration]

        var id: UUID { map.id }
    }

    var participants: [LocalRaceParticipant]? = nil
    private let parameters = GameParameters.load()
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [Entry] = []
    @State private var selection: Entry?
    @State private var checkedRatio: CGFloat?
    @State private var scanID = UUID()
    @State private var finished = false
    @State private var notice: String?

    private var playerCount: Int { participants?.count ?? 1 }

    var body: some View {
        if let selection {
            if let participants {
                LocalRaceView(level: selection.map, starts: selection.starts, participants: participants, parameters: parameters)
            } else {
                GameView(level: selection.map, showsMapName: true, start: selection.starts.first, parameters: parameters)
            }
        } else {
            GeometryReader { screen in
                let width = screen.size.width + screen.safeAreaInsets.leading + screen.safeAreaInsets.trailing
                let height = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
                let ratio = height > 0 ? width / height : 0
                let current = checkedRatio == ratio
                let ready = current && finished

                VStack(spacing: 12) {
                    ZStack(alignment: .leading) {
                        Text("選擇地圖 · \(playerCount) 人")
                            .font(.title2.monospaced().bold())
                            .frame(maxWidth: .infinity)
                            .accessibilityAddTraits(.isHeader)
                        BackButton { dismiss() }
                    }
                    Spacer(minLength: 0)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            let canDraw = ready && !entries.isEmpty
                            Button {
                                selection = entries.randomElement()
                            } label: {
                                mapCard(title: "隨機", subtitle: "抽選符合人數的地圖") {
                                    Image(systemName: "questionmark")
                                        .font(.system(size: 36, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.cyan)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .background(.black.opacity(0.35))
                                        .accessibilityHidden(true)
                                }
                            }
                            .disabled(!canDraw)
                            .opacity(canDraw ? 1 : 0.55)
                            .accessibilityIdentifier("run-map-random")

                            if current {
                                ForEach(entries) { entry in
                                    Button {
                                        selection = entry
                                    } label: {
                                        mapCard(title: entry.map.name, subtitle: entry.map.mapSize.label) {
                                            MapThumbnail(level: entry.map)
                                        }
                                    }
                                    .accessibilityIdentifier("run-map-choice")
                                }
                            }
                        }
                        .buttonStyle(PressFeedbackStyle(showGlow: false))
                        .padding(.vertical, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("run-map-picker")
                    if !ready {
                        ProgressView("確認符合人數的地圖…")
                            .tint(.cyan)
                    } else if entries.isEmpty {
                        Text("目前沒有適合 \(playerCount) 人的可玩地圖")
                            .font(.headline)
                    }
                    if let notice {
                        Text(notice).font(.caption)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .task(id: ratio) { await checkMaps(viewportRatio: ratio) }
            }
            .background { MapPickerBackdrop() }
            .foregroundStyle(.white)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func mapCard<Preview: View>(title: String, subtitle: String,
                                        @ViewBuilder preview: () -> Preview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            preview()
                .frame(height: 72)
                .clipShape(.rect(cornerRadius: 6))
            Text(title)
                .font(.headline)
                .lineLimit(1)
            Text(subtitle)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
        }
        .padding(12)
        .frame(width: 198, alignment: .leading)
        .modifier(MapPickerCardSurface(isSelected: false))
    }

    private func checkMaps(viewportRatio: CGFloat) async {
        guard viewportRatio.isFinite, viewportRatio > 0, !Task.isCancelled else { return }
        let requestID = UUID()
        scanID = requestID
        checkedRatio = viewportRatio
        entries = []
        finished = false
        let (maps, bundledMapID, storageNotice) = LocalMapStore.shared.playCandidates()
        notice = storageNotice
        let count = playerCount
        let roster = participants
        let validation = participants == nil ? parameters : parameters.multiplayerValidation
        let needsComputerValidation = (roster?.contains(where: \.isComputer) ?? false)
            && validation.playerSpeed != validation.computerSpeed

        for map in maps {
            let worker = Task.detached(priority: .userInitiated) { () -> [StartConfiguration] in
                let width = viewportRatio * map.canvasHeight
                guard let runway = try? map.runwayStarts(viewportWidth: width, parameters: validation, isCancelled: { Task.isCancelled }),
                      LevelDocument.supportedStarts(from: runway).count >= (needsComputerValidation ? 1 : count)
                else { return [] }
                let report = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: width, bundledMapID: bundledMapID, parameters: validation)
                let verified = PlayabilityAnalyzer.verifiedStarts(in: map, runway: runway,
                                                                  viewportWidth: width, report: report, parameters: validation)
                guard let roster, needsComputerValidation else {
                    return LevelDocument.randomStarts(from: verified, playerCount: count)
                }
                guard !verified.isEmpty, !Task.isCancelled else { return [] }
                var computerRules = validation
                computerRules.playerSpeed = validation.computerSpeed
                guard let computerRunway = try? map.runwayStarts(viewportWidth: width, parameters: computerRules,
                                                               isCancelled: { Task.isCancelled }) else { return [] }
                let computerReport = PlayabilityAnalyzer.analyzeForPlay(map, viewportWidth: width,
                                                                       bundledMapID: bundledMapID, parameters: computerRules)
                let computerStarts = PlayabilityAnalyzer.verifiedStarts(in: map, runway: computerRunway,
                    viewportWidth: width, report: computerReport, parameters: computerRules)
                return LocalRaceParticipant.assignStarts(to: roster, human: verified, computer: computerStarts)
            }
            let starts = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard scanID == requestID, !Task.isCancelled else { return }
            if starts.count == count {
                entries.append(Entry(map: map, starts: starts))
            }
        }
        finished = true
    }
}
