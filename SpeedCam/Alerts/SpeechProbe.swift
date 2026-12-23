import AVFoundation
import os
import SpeedCamCore

/// CI 用（`-speechProbe`）：導航念到一半時插播，看緊急語音有沒有念完。結果只寫 log，平常立刻返回。
@MainActor
enum SpeechProbe {
    private static let log = Logger(subsystem: "tw.speedcammap.app", category: "speech")
    /// 四句字數都不同，log 只記字數就分得出來。
    private static let speaking = "前方五百公尺靠右進入交流道，然後沿著匝道繼續行駛一公里，接著靠左匯入主線車道"
    private static let queued = "接著請在下一個路口左轉進入市民大道"
    private static let critical = "100公尺，超速"
    private static let section = "進入區間測速，速限70"

    static func runIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-speechProbe") else { return }
        let announcer = VoiceAnnouncer()
        let immediate = ImmediateSpeaker()
        for wait in [1.0, 1.3, 1.6, 2.0, 2.5] {
            log.notice("round app \(speaking.count) \(queued.count) \(critical.count) \(section.count)")
            announcer.speak(speaking)
            announcer.speak(queued)
            await pause(wait)
            announcer.speak(critical, urgent: true, priority: .critical)
            announcer.speak(section, urgent: true, priority: .section)
            await pause(9)
            announcer.stopAll()

            log.notice("round immediate \(speaking.count) \(queued.count) \(critical.count) \(section.count)")
            immediate.speak([speaking, queued])
            await pause(wait)
            immediate.interrupt(with: [critical, section])
            await pause(9)
            immediate.stop()
        }
        log.notice("probe done")
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// 對照組：舊寫法，不等舊語音停下來就送出新的。
@MainActor
private final class ImmediateSpeaker: NSObject, AVSpeechSynthesizerDelegate {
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

    func interrupt(with texts: [String]) {
        synthesizer.stopSpeaking(at: .word)
        speak(texts)
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Logger(subsystem: "tw.speedcammap.app", category: "speech").notice("finished \(utterance.speechString.count)")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Logger(subsystem: "tw.speedcammap.app", category: "speech").notice("cancelled \(utterance.speechString.count)")
    }
}
