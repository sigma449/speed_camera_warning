import AVFoundation
import os
import SpeedCamCore

/// CI 用（`-speechProbe all` 或一種情境）：導航念到一半時插播，看緊急語音有沒有念完。結果只寫 log，平常立刻返回。
@MainActor
enum SpeechProbe {
    private enum Scenario: String, CaseIterable {
        /// 正式寫法：等舊語音念到字尾，最多 1 秒。
        case app
        /// 正式寫法，但不等就切斷：平常要等滿 1 秒才會走到。
        case cutoff
        /// 停止巡航後馬上又開始念。
        case restart
        /// 對照：同一個語音引擎，不等字尾就送新的。
        case reuseWord
        /// 對照：同一個語音引擎，切斷後馬上送新的。
        case reuseCut
    }

    private struct Speaker {
        let start: () -> Void
        let interrupt: () -> Void
        let stop: () -> Void
    }

    private static let log = Logger(subsystem: "tw.speedcammap.app", category: "speech")
    /// 四句字數都不同，log 只記字數就分得出來。
    private static let speaking = "前方五百公尺靠右進入交流道，然後沿著匝道繼續行駛一公里，接著靠左匯入主線車道"
    private static let queued = "接著請在下一個路口左轉進入市民大道"
    private static let critical = "100公尺，超速"
    private static let section = "進入區間測速，速限70"

    static func runIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-speechProbe"), i + 1 < arguments.count else { return }
        let single = Scenario(rawValue: arguments[i + 1])
        let speakers = (single.map { [$0] } ?? Scenario.allCases).map { ($0.rawValue, makeSpeaker($0)) }
        let waits = single == nil ? [1.0, 1.6, 2.3] : [1.0]
        for wait in waits {
            for (name, speaker) in speakers {
                log.notice("round \(name, privacy: .public) \(speaking.count) \(queued.count) \(critical.count) \(section.count)")
                speaker.start()
                await pause(wait)
                speaker.interrupt()
                // 卡住的語音要到這裡停掉才會回報；要比 speech-check.py 的時限久，才分得出卡住和念得慢
                await pause(10)
                speaker.stop()
                // 等這一輪的音訊關掉，才不會影響下一輪
                await pause(1.5)
            }
        }
        log.notice("probe done")
    }

    private static func makeSpeaker(_ scenario: Scenario) -> Speaker {
        switch scenario {
        case .app, .cutoff, .restart:
            let announcer = scenario == .cutoff ? VoiceAnnouncer(stopTimeout: 0) : VoiceAnnouncer()
            return Speaker(start: {
                announcer.speak(speaking)
                announcer.speak(queued)
            }, interrupt: {
                // 停止本來就會關音訊，停好才開始計時
                if scenario == .restart { announcer.stopAll() }
                log.notice("interrupt")
                announcer.speak(critical, urgent: true, priority: .critical)
                announcer.speak(section, urgent: true, priority: .section)
            }, stop: {
                announcer.stopAll()
            })
        case .reuseWord, .reuseCut:
            let engine = ReusedEngine()
            return Speaker(start: {
                engine.speak([speaking, queued])
            }, interrupt: {
                log.notice("interrupt")
                engine.stop(at: scenario == .reuseCut ? .immediate : .word)
                engine.speak([critical, section])
            }, stop: {
                engine.stop(at: .immediate)
            })
        }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// 對照組：切斷後繼續用同一個語音引擎，不等它停好就送出新的。
@MainActor
private final class ReusedEngine: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ texts: [String]) {
        for text in texts {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-TW")
            utterance.rate = 0.53
            synthesizer.speak(utterance)
        }
    }

    func stop(at boundary: AVSpeechBoundary) { synthesizer.stopSpeaking(at: boundary) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Logger(subsystem: "tw.speedcammap.app", category: "speech").notice("finished \(utterance.speechString.count)")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Logger(subsystem: "tw.speedcammap.app", category: "speech").notice("cancelled \(utterance.speechString.count)")
    }
}
