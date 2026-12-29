import AVFoundation
import Combine
import SwiftUI
import UIKit

@main
struct GravityRunforgeApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            GameAudio.shared.setScenePhase(phase)
        }
    }
}

@MainActor
final class GameAudio: ObservableObject {
    static let shared = GameAudio()

    enum Track: String, Sendable {
        case menu = "AudioMenu"
        case solo = "AudioSolo"
        case race = "AudioRace"
    }

    enum Cue: String, CaseIterable, Sendable {
        case boost = "AudioBoost"
        case gate = "AudioGate"
        case finish = "AudioFinish"
    }

    @Published var musicEnabled: Bool {
        didSet {
            guard musicEnabled != oldValue else { return }
            defaults.set(musicEnabled, forKey: Self.musicKey)
            if musicEnabled {
                defaults.removeObject(forKey: Self.restoreKey)
                resumeAllowed = true
            }
            updatePlayback()
        }
    }

    @Published var effectsEnabled: Bool {
        didSet {
            guard effectsEnabled != oldValue else { return }
            defaults.set(effectsEnabled, forKey: Self.effectsKey)
            if effectsEnabled {
                defaults.removeObject(forKey: Self.restoreKey)
                resumeAllowed = true
            }
            updatePlayback()
        }
    }

    var isMuted: Bool { !musicEnabled && !effectsEnabled }

    private static let restoreKey = "gameAudio.beforeMute"
    private static let musicKey = "gameAudio.musicEnabled"
    private static let effectsKey = "gameAudio.effectsEnabled"
    private let defaults: UserDefaults
    private let playback = Playback()
    private var selectedTrack: Track = .menu
    private var sceneIsActive = false
    private var isInterrupted = false
    private var resumeAllowed = true
    private var interruptionObserver: AnyCancellable?

    private var canPlay: Bool { sceneIsActive && !isInterrupted && resumeAllowed }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        musicEnabled = defaults.object(forKey: Self.musicKey) as? Bool ?? true
        effectsEnabled = defaults.object(forKey: Self.effectsKey) as? Bool ?? true
        interruptionObserver = NotificationCenter.default
            .publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                self?.handleInterruption(notification)
            }
    }

    func select(_ track: Track) {
        selectedTrack = track
        resumeAllowed = true
        updatePlayback()
    }

    private func play(_ cue: Cue, count: Int = 1) {
        guard canPlay, effectsEnabled else { return }
        playback.play(cue, count: count)
    }

    func playChanges(from old: RunSimulation.SoundEvents, to new: RunSimulation.SoundEvents) {
        if new.boosts > old.boosts { play(.boost) }
        // 一次畫面更新可能包含多個物理步，逐個播放已穿越的存點。
        if new.gates > old.gates { play(.gate, count: new.gates - old.gates) }
        if new.finishes > old.finishes { play(.finish) }
    }

    func toggleMute() {
        // 保留單獨關閉的項目，即使靜音後重開 App 也能還原。
        if isMuted {
            let previous = defaults.dictionary(forKey: Self.restoreKey)
            musicEnabled = previous?["music"] as? Bool ?? true
            // 暫停時手動關閉兩項，主頁解除靜音僅恢復音樂。
            effectsEnabled = previous?["effects"] as? Bool ?? false
        } else {
            defaults.set(["music": musicEnabled, "effects": effectsEnabled], forKey: Self.restoreKey)
            musicEnabled = false
            effectsEnabled = false
        }
    }

    fileprivate func setScenePhase(_ phase: ScenePhase) {
        sceneIsActive = phase == .active
        updatePlayback()
    }

    private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let value = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }

        switch type {
        case .began:
            isInterrupted = true
        case .ended:
            isInterrupted = false
            let options = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            resumeAllowed = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        @unknown default:
            return
        }
        updatePlayback()
    }

    private func updatePlayback() {
        playback.update(
            track: canPlay && musicEnabled ? selectedTrack : nil,
            effectsEnabled: canPlay && effectsEnabled,
            interrupted: isInterrupted
        )
    }

    // 播放器與音訊工作階段都由同一序列佇列操作，預載和播放不阻塞遊戲。
    private final class Playback: @unchecked Sendable {
        private let queue = DispatchQueue(label: "GravityRunforge.GameAudio", qos: .userInitiated)
        private let session = AVAudioSession.sharedInstance()
        private var sessionActive = false
        private var currentTrack: Track?
        private var music: [Track: AVAudioPlayer] = [:]
        private var effects: [Cue: AVAudioPlayer] = [:]
        private var extraGates: [AVAudioPlayer] = []
        private var effectsReady = false

        func update(track: Track?, effectsEnabled: Bool, interrupted: Bool) {
            queue.async {
                if self.currentTrack != track {
                    if let previousTrack = self.currentTrack {
                        self.music[previousTrack]?.pause()
                    }
                    self.currentTrack = track
                }

                if !effectsEnabled && self.effectsReady {
                    for player in Array(self.effects.values) + self.extraGates {
                        player.stop()
                        player.currentTime = 0
                    }
                    self.effectsReady = false
                }

                if interrupted {
                    // 中斷已由系統停用工作階段，等中斷結束再依系統提示恢復。
                    self.sessionActive = false
                    return
                }

                guard track != nil || effectsEnabled else {
                    if self.sessionActive {
                        try? self.session.setActive(false)
                        self.sessionActive = false
                    }
                    return
                }

                guard self.activateSession() else { return }
                if let track {
                    self.startMusic(track)
                }
                if effectsEnabled && !self.effectsReady {
                    self.prepareEffects()
                }
            }
        }

        func play(_ cue: Cue, count: Int) {
            queue.async {
                guard self.effectsReady, var player = self.effects[cue] else { return }
                // 相鄰存點可疊音，保留前一批的尾音；限制聲部避免密集地圖無限配置。
                if cue == .gate && player.isPlaying {
                    if let idle = self.extraGates.first(where: { !$0.isPlaying }) {
                        player = idle
                    } else if self.extraGates.count < 3, let voice = self.makePlayer(named: cue.rawValue) {
                        self.extraGates.append(voice)
                        player = voice
                    }
                }
                player.numberOfLoops = count - 1
                player.currentTime = 0
                player.play()
            }
        }

        private func activateSession() -> Bool {
            if sessionActive { return true }
            do {
                // ambient 遵守響鈴／靜音設定，也不會打斷其他 App 的聲音。
                try session.setCategory(.ambient)
                try session.setActive(true)
                sessionActive = true
                return true
            } catch {
                return false
            }
        }

        private func startMusic(_ track: Track) {
            if music[track] == nil, let player = makePlayer(named: track.rawValue) {
                player.volume = 0.33
                player.numberOfLoops = -1
                music[track] = player
            }
            // 暫停後沿用原播放器的位置；重選正在播放的曲目也不會重頭播放。
            if let player = music[track], !player.isPlaying {
                player.play()
            }
        }

        private func prepareEffects() {
            for cue in Cue.allCases {
                if effects[cue] == nil {
                    effects[cue] = makePlayer(named: cue.rawValue)
                }
                effects[cue]?.prepareToPlay()
            }
            effectsReady = true
        }

        private func makePlayer(named name: String) -> AVAudioPlayer? {
            guard let asset = NSDataAsset(name: name) else { return nil }
            return try? AVAudioPlayer(data: asset.data)
        }
    }
}
