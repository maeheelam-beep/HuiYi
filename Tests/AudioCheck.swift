import AVFoundation
import Foundation

/// Standalone, no microphone, network, API key or Apple account required.
@main struct AudioCheck {
    static func main() throws {
        let modelDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let inputURL = URL(fileURLWithPath: CommandLine.arguments[2])
        try checkVocabulary(modelDirectory)
        let fixture = try AVAudioFile(forReading: inputURL)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let rec = try PCMRecording(url: temporary)
        let engine = try BilingualRecognizer(modelDirectory: modelDirectory)
        var timeline = Timeline()
        timeline.beginRecording(at: 0)
        let original = Double(fixture.length) / fixture.processingFormat.sampleRate
        var changed = Set<String>()
        for pass in 0..<2 {
            fixture.framePosition = 0
            let offset = Double(rec.frames) / 16000
            let decoder = try SignalDecoder(format: fixture.processingFormat, asr: engine, writer: rec, offset: offset)
            let pcm = AVAudioPCMBuffer(pcmFormat: fixture.processingFormat, frameCapacity: 1024)!
            func apply(_ event: CaptionUpdate) {
                precondition(event.warning == nil)
                if !event.text.isEmpty { changed.insert(event.text) }
                timeline.recognize(event.text, since: event.start, final: event.final)
            }
            while fixture.framePosition < fixture.length {
                try fixture.read(into: pcm, frameCount: 1024)
                if pcm.frameLength == 0 { break }
                if let update = try decoder.decode(pcm) { apply(update) }
            }
            apply(decoder.finish())
            if pass == 0 { timeline.gap("暂停", at: original) }
        }
        try rec.close()
        let result = try AVAudioFile(forReading: temporary)
        let duration = Double(result.length) / result.processingFormat.sampleRate
        precondition(abs(duration - original * 2) < 0.08)
        let parts = timeline.lines.filter { $0.kind == .speech }
        let text = parts.map(\.text).joined(separator: " ")
        print("segments:", parts.count, "distinct partials:", changed.count, "seconds:", duration)
        print(text)
        let lower = text.lowercased()
        precondition(changed.count >= 3 && parts.count >= 2)
        precondition(lower.components(separatedBy: "monday").count == 3 && lower.contains("昨天"))
        precondition(parts.first!.time < 1.2 && parts.last!.time >= original - 0.1)
        print("PASS: offline mixed speech, pause/resume, WAV readback")
        if CommandLine.arguments.count >= 4 {
            try checkHotwords(engine, url: URL(fileURLWithPath: CommandLine.arguments[3]))
        }
    }

    private static func checkVocabulary(_ directory: URL) throws {
        guard let lexicon = HotwordTokens.Vocabulary(url: directory.appendingPathComponent("tokens.txt")) else {
            throw BilingualRecognizer.StartupError.invalidModel
        }
        precondition(lexicon.encode("少冰") == "▁少 ▁冰")
        precondition(lexicon.encode("latte") == "▁la t te")
        precondition(lexicon.encode("Alex") == "▁A le x")
        precondition(lexicon.encode("少冰  latte") == "▁少 ▁冰 ▁la t te")
        precondition(lexicon.list([" ", "少冰", "少 冰", "latte", "少冰"]) == "▁少 ▁冰/▁la t te")
        let invalid = ["", "test/word", "A\nB", "x:9", "🧊", "▁少", "<unk>", "A\u{0}B",
                       "3杯", "人#A", "少冰🧊", String(repeating: "a", count: HotwordTokens.maxLength + 1)]
        precondition(lexicon.list(invalid) == nil)
        precondition(lexicon.list(Array(repeating: "少冰", count: HotwordTokens.maxCount) + ["latte"]) == "▁少 ▁冰")
        print("PASS: X-ASR vocabulary, language changes, invalid terms, deduplication and limits")
    }

    /// Optional third argument: an offline mono 16 kHz WAV saying
    /// “我想要一杯 iced latte，少冰，谢谢。” No transcript text is printed here.
    private static func checkHotwords(_ engine: BilingualRecognizer, url: URL) throws {
        let fixture = try AVAudioFile(forReading: url)
        precondition(fixture.processingFormat.sampleRate == 16_000 && fixture.processingFormat.channelCount == 1)
        let pcm = AVAudioPCMBuffer(pcmFormat: fixture.processingFormat, frameCapacity: AVAudioFrameCount(fixture.length))!
        try fixture.read(into: pcm)
        let samples = Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)))
        func decode(_ audio: [Float]) -> [String] {
            var phrases = [String]()
            for i in stride(from: 0, to: audio.count, by: 1024) {
                let update = engine.accept(Array(audio[i..<min(i + 1024, audio.count)]))
                if update.final, !update.text.isEmpty { phrases.append(update.text) }
            }
            let last = engine.finish()
            if !last.isEmpty { phrases.append(last) }
            return phrases
        }
        let plain = decode(samples)
        try engine.updateHotwords(["bad/words", "🧊"])
        precondition(decode(samples) == plain)
        try engine.updateHotwords(["少冰", "latte"])
        let weighted = decode(samples)
        precondition(weighted.joined().contains("少冰") && weighted.joined().lowercased().contains("latte"))
        precondition(decode(samples) == weighted)
        let quiet = Array(repeating: Float(0), count: 48_000)
        let continuous = decode(samples + quiet + samples + quiet)
        precondition(continuous.count == 2 && continuous.allSatisfy {
            $0.lowercased().contains("latte") && $0.contains("少冰")
        })
        try engine.updateHotwords([])
        precondition(decode(samples) == plain)
        print("PASS: refresh, pause/resume, endpoint reset and clearing hotwords")
    }
}
