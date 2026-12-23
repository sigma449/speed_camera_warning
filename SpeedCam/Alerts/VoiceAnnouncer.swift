import AVFoundation
import Combine
import Foundation
import os
import SpeedCamCore

/// 語音與提示音。
/// - 播報時把其他音訊（音樂、Podcast）暫時調小聲（ducking），播完再恢復。
/// - 嗶聲用程式產生的 WAV，不需要另外的音檔。
@MainActor
final class VoiceAnnouncer: NSObject, AVSpeechSynthesizerDelegate {
    private var synthesizer = AVSpeechSynthesizer()
    /// 換下來的語音引擎：留著讓它停完，下次更換才釋放。
    private var retiredSynthesizer: AVSpeechSynthesizer?
    /// 插播時最多等舊語音幾秒；近距提醒不能一直等。
    private let stopTimeout: TimeInterval
    private let voice = AVSpeechSynthesisVoice(language: "zh-TW")
    private var beepPlayer: AVAudioPlayer?
    private var passPlayer: AVAudioPlayer?
    private var deactivateTask: Task<Void, Never>?
    private var playbackState = SpeechPlaybackState()
    private var speechHold = SpeechHold<AVSpeechUtterance>()
    private var speechHoldTimeout: Task<Void, Never>?
    private var fixedBeepSchedule = FixedCameraBeepSchedule()
    private var fixedBeepPlayer: AVAudioPlayer?
    private var fixedBeepPulsePlayer: AVAudioPlayer?
    private var fixedBeepTask: Task<Void, Never>?
    private var fixedBeepGeneration = UUID()
    private var fixedBeepExpiryTask: Task<Void, Never>?
    private var interruptionSubscription: AnyCancellable?
    private var audioInterrupted = false

    var voiceEnabled = true
    var beepEnabled = true {
        didSet { if !beepEnabled { stopFixedCameraBeep() } }
    }

    init(stopTimeout: TimeInterval = 1) {
        self.stopTimeout = stopTimeout
        super.init()
        synthesizer.delegate = self
        beepPlayer = try? AVAudioPlayer(data: ToneGenerator.overspeedBeep())
        passPlayer = try? AVAudioPlayer(data: ToneGenerator.doubleBeep())
        beepPlayer?.prepareToPlay()
        passPlayer?.prepareToPlay()
        interruptionSubscription = NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .sink { [weak self] notification in
                guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else {
                    Logger(subsystem: "tw.speedcammap.app", category: "audio")
                        .error("音訊中斷通知缺少有效類型")
                    return
                }
                let interrupted = type == .began
                Task { @MainActor [weak self] in
                    self?.audioInterrupted = interrupted
                    self?.stopFixedCameraBeep()
                }
            }
    }

    /// urgent 只允許打斷同等或較低優先度；未插播的內容仍交給原本的語音引擎。
    func speak(_ text: String, urgent: Bool = false, priority: SpeechPriority = .navigation) {
        guard voiceEnabled, !text.isEmpty else { return }
        activateSession()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = 0.53
        utterance.volume = 1.0
        // 舊的已經在停了就不算還在念，同一批的第二句緊急語音才不會把第一句換掉
        let interrupts = playbackState.submit(ObjectIdentifier(utterance), priority: priority, urgent: urgent,
                                              isSpeaking: synthesizer.isSpeaking && !speechHold.isWaiting)
        updateFixedBeepVolume()
        if interrupts {
            interruptSpeech(with: utterance)
        } else if speechHold.passes(utterance) {
            synthesizer.speak(utterance)
        }
    }

    /// 舊的念到字尾才停，停了才念新的；等太久就直接切斷。
    private func interruptSpeech(with utterance: AVSpeechUtterance) {
        let alreadyStopping = speechHold.isWaiting
        speechHold.interrupt(with: utterance)
        guard !alreadyStopping else { return }
        guard synthesizer.stopSpeaking(at: .word) || synthesizer.isSpeaking else {
            speakHeld()
            return
        }
        speechHoldTimeout = Task { @MainActor [weak self, stopTimeout = self.stopTimeout] in
            try? await Task.sleep(nanoseconds: UInt64(stopTimeout * 1_000_000_000))
            guard !Task.isCancelled, let self, self.speechHold.isWaiting else { return }
            self.speakHeld()
        }
    }

    private func speakHeld() {
        speechHoldTimeout?.cancel()
        speechHoldTimeout = nil
        replaceSynthesizer()
        for utterance in speechHold.release() { synthesizer.speak(utterance) }
    }

    /// 切斷過的語音引擎不再用：切斷後馬上交給它的新語音可能卡住不念，再下一句也會不見
    /// （2026-12-23 iOS 26 模擬器實測）。
    private func replaceSynthesizer() {
        synthesizer.stopSpeaking(at: .immediate)
        retiredSynthesizer = synthesizer
        synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
    }

    func synchronizeFixedCameraBeep(target: CameraTarget?, fix: VehicleFix?,
                                    interval: TimeInterval, gpsGapSeconds: TimeInterval) {
        let previousExpiry = fixedBeepSchedule.expiresAt
        let change = fixedBeepSchedule.update(target: beepEnabled && !audioInterrupted ? target : nil, fix: fix,
            interval: interval, now: Date(), gpsGapSeconds: gpsGapSeconds)
        switch change {
        case .unchanged:
            break
        case .stop:
            stopFixedCameraBeep()
            return
        case let .start(playback):
            cancelFixedBeepPlayback()
            do {
                let continuous = FixedCameraBeepSchedule.keepsAudioDuckedBetweenBeeps(interval: playback.interval)
                let data = continuous ? ToneGenerator.repeatingOverspeedBeep(interval: playback.interval)
                    : ToneGenerator.overspeedBeep()
                let player = try AVAudioPlayer(data: data)
                if continuous {
                    player.numberOfLoops = -1
                    player.volume = playbackState.hasCriticalSpeech ? 0 : 1
                    player.prepareToPlay()
                    guard activateSession() else {
                        stopFixedCameraBeep()
                        return
                    }
                    let delay = max(0, playback.firstBeepAt.timeIntervalSinceNow)
                    guard player.play(atTime: player.deviceCurrentTime + delay) else {
                        Logger(subsystem: "tw.speedcammap.app", category: "audio")
                            .error("固定照相嗶聲循環無法開始播放")
                        stopFixedCameraBeep()
                        return
                    }
                    fixedBeepPlayer = player
                } else {
                    fixedBeepPulsePlayer = player
                    // 從循環切換時先放開舊 session；首聲若已到期，啟用會取消這份停用工作。
                    scheduleDeactivate(after: 0.25)
                    scheduleFixedBeepPulses(playback)
                }
            } catch {
                Logger(subsystem: "tw.speedcammap.app", category: "audio")
                    .error("固定照相嗶聲建立失敗：\(error.localizedDescription, privacy: .public)")
                stopFixedCameraBeep()
                return
            }
        }
        if fixedBeepSchedule.expiresAt != previousExpiry { scheduleFixedBeepExpiry() }
    }

    private func scheduleFixedBeepPulses(_ playback: FixedCameraBeepSchedule.Playback) {
        let generation = fixedBeepGeneration
        let leadTime: TimeInterval = 0.05
        fixedBeepTask = Task { @MainActor [weak self] in
            var nextBeepAt = playback.firstBeepAt
            while !Task.isCancelled {
                let wait = nextBeepAt.timeIntervalSinceNow - leadTime
                if wait > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(ceil(wait * 1_000_000_000)))
                }
                guard !Task.isCancelled, let self,
                      self.fixedBeepGeneration == generation, self.fixedBeepSchedule.playback == playback,
                      let player = self.fixedBeepPulsePlayer else { return }
                let now = Date()
                if self.fixedBeepSchedule.expire(at: now) == .stop {
                    self.stopFixedCameraBeep()
                    return
                }
                // 語音略過的節拍不補播；下一聲仍對齊原網格。
                if let expiry = self.fixedBeepSchedule.expiresAt, nextBeepAt < expiry,
                   !self.playbackState.hasCriticalSpeech {
                    guard self.activateSession() else {
                        self.stopFixedCameraBeep()
                        return
                    }
                    player.currentTime = 0
                    player.prepareToPlay()
                    let delay = max(0, nextBeepAt.timeIntervalSinceNow)
                    guard player.play(atTime: player.deviceCurrentTime + delay) else {
                        Logger(subsystem: "tw.speedcammap.app", category: "audio")
                            .error("固定照相逐聲嗶聲無法開始播放")
                        self.stopFixedCameraBeep()
                        return
                    }
                    self.scheduleDeactivate(after: delay + player.duration + 0.25)
                }
                // 從兩聲間查下一聲，避免小數間隔累加誤差跳過網格邊界。
                nextBeepAt = playback.nextBeep(atOrAfter:
                    max(Date(), nextBeepAt.addingTimeInterval(playback.interval / 2)))
            }
        }
    }

    private func scheduleFixedBeepExpiry() {
        fixedBeepExpiryTask?.cancel()
        guard let expiry = fixedBeepSchedule.expiresAt else { return }
        // 定位失聯有獨立截止鬧鐘，不必等下一聲才停止。
        fixedBeepExpiryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let remaining = expiry.timeIntervalSinceNow
                if remaining <= 0 { break }
                try? await Task.sleep(nanoseconds: UInt64(ceil(remaining * 1_000_000_000)))
            }
            guard !Task.isCancelled, let self, self.fixedBeepSchedule.expiresAt == expiry else { return }
            if self.fixedBeepSchedule.expire(at: Date()) == .stop { self.stopFixedCameraBeep() }
        }
    }

    private func stopFixedCameraBeep() {
        let hadPlayback = fixedBeepSchedule.playback != nil || fixedBeepPlayer != nil || fixedBeepPulsePlayer != nil
        fixedBeepSchedule.stop()
        fixedBeepExpiryTask?.cancel()
        fixedBeepExpiryTask = nil
        cancelFixedBeepPlayback()
        if hadPlayback { scheduleDeactivate(after: 0.4) }
    }

    private func cancelFixedBeepPlayback() {
        fixedBeepGeneration = UUID()
        fixedBeepTask?.cancel()
        fixedBeepTask = nil
        fixedBeepPlayer?.stop()
        fixedBeepPlayer = nil
        fixedBeepPulsePlayer?.stop()
        fixedBeepPulsePlayer = nil
    }

    private func updateFixedBeepVolume() {
        // 近距／超速語音優先；略過的嗶聲不補播，也不移動下一聲節拍。
        fixedBeepPlayer?.volume = playbackState.hasCriticalSpeech ? 0 : 1
        if playbackState.hasCriticalSpeech { fixedBeepPulsePlayer?.stop() }
    }

    /// 超速嗶聲。
    func beep() {
        guard beepEnabled, let player = beepPlayer else { return }
        activateSession()
        player.currentTime = 0
        player.play()
        scheduleDeactivate(after: 0.6)
    }

    /// 通過照相點的雙嗶聲。
    func passTone() {
        guard beepEnabled, let player = passPlayer else { return }
        activateSession()
        player.currentTime = 0
        player.play()
        scheduleDeactivate(after: 0.8)
    }

    func stopAll() {
        playbackState.reset()
        speechHold.reset()
        speechHoldTimeout?.cancel()
        speechHoldTimeout = nil
        replaceSynthesizer()
        beepPlayer?.stop()
        passPlayer?.stop()
        stopFixedCameraBeep()
        deactivateIfIdle()
    }

    // MARK: - 音訊工作階段

    @discardableResult
    private func activateSession() -> Bool {
        deactivateTask?.cancel()
        let session = AVAudioSession.sharedInstance()
        do {
            // 2026-12-07 使用者回報：媒體音量 0、靜音模式時「測速照相啟動」仍很大聲。
            // .voicePrompt 是導航提示模式，系統可能用導航提示自己的音量、不跟媒體音量（Apple 文件沒寫，待實機確認）。
            // 只有接 CarPlay／車用音響時用它，讓車機用導航音量播；手機喇叭和耳機改用一般播放，跟媒體音量走。
            // 類別維持 .playback：靜音模式下照常提醒（行車提醒不能因為靜音就沒聲音）。
            let inCar = session.currentRoute.outputs.contains { $0.portType == .carAudio }
            try session.setCategory(.playback, mode: inCar ? .voicePrompt : .default,
                                    options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try session.setActive(true)
            return true
        } catch {
            Logger(subsystem: "tw.speedcammap.app", category: "audio")
                .error("音訊工作階段啟用失敗：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func scheduleDeactivate(after seconds: Double, speechGapChecked: Bool = false) {
        deactivateTask?.cancel()
        deactivateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.deactivateIfIdle(speechGapChecked: speechGapChecked)
        }
    }

    private func deactivateIfIdle(speechGapChecked: Bool = false) {
        if let playback = fixedBeepSchedule.playback,
           FixedCameraBeepSchedule.keepsAudioDuckedBetweenBeeps(interval: playback.interval),
           fixedBeepPlayer != nil { return }
        let busy = synthesizer.isSpeaking || speechHold.isWaiting
            || (beepPlayer?.isPlaying ?? false) || (passPlayer?.isPlaying ?? false)
            || (fixedBeepPulsePlayer?.isPlaying ?? false)
        guard !busy else {
            scheduleDeactivate(after: 0.5)
            return
        }
        // 前一句剛念完、下一句還沒開始時，語音引擎會回報沒在念；這時關音訊可能害下一句聽不到。
        // 系統丟掉的語音不會回報念完，所以隔 0.3 秒還是沒在念就關，不一直等。
        if playbackState.hasUnfinishedSpeech, !speechGapChecked {
            scheduleDeactivate(after: 0.3, speechGapChecked: true)
            return
        }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            Logger(subsystem: "tw.speedcammap.app", category: "speech").notice("session off")
        } catch {
            Logger(subsystem: "tw.speedcammap.app", category: "audio")
                .error("音訊工作階段停用失敗：\(error.localizedDescription, privacy: .public)")
            scheduleDeactivate(after: 0.5)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let source = ObjectIdentifier(synthesizer)
        Task { @MainActor [weak self] in self?.speechEnded(utterance, from: source, result: "finished") }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let source = ObjectIdentifier(synthesizer)
        Task { @MainActor [weak self] in self?.speechEnded(utterance, from: source, result: "cancelled") }
    }

    private func speechEnded(_ utterance: AVSpeechUtterance, from source: ObjectIdentifier, result: String) {
        // 只記字數、不記內容；CI 靠這行確認插播的語音有念完
        Logger(subsystem: "tw.speedcammap.app", category: "speech")
            .notice("\(result, privacy: .public) \(utterance.speechString.count)")
        playbackState.finish(ObjectIdentifier(utterance))
        // 換下來的引擎晚到的回報，不能當成正在念的這句停了
        if speechHold.isWaiting, source == ObjectIdentifier(synthesizer) { speakHeld() }
        updateFixedBeepVolume()
        scheduleDeactivate(after: 0.4)
    }
}
