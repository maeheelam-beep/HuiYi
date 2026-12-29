import Foundation
@preconcurrency import AVFoundation

struct CaptionUpdate: Sendable {
    let time: Double
    let start: Double
    let text: String
    let final: Bool
    let level: Float
    let warning: String?
    var points: [SpeechPoint] = []
    var beforeModeSwitch = false
}

enum CaptureIssue: LocalizedError {
    case denied, audio, format, recording
    var errorDescription: String? {
        switch self {
        case .denied: return "请在系统设置中允许麦克风访问。仍可打字展示。"
        case .audio: return "没有可用的麦克风，请检查音频设备。"
        case .format: return "音频设备已变化，请重新开始收音。"
        case .recording: return "录音写入失败，已暂停。请检查存储空间。"
        }
    }
}

/// Resample once for the recognizer and the on-disk file. Always use the same clock.
final class SignalDecoder: @unchecked Sendable {
    private let output: AVAudioFormat
    private let converter: AVAudioConverter
    private let recognizer: BilingualRecognizer
    private let writer: PCMRecording?
    private let offset: Double
    private let speakerInput: SpeakerInput?
    private var frames = 0
    private var lastEmission = -1.0
    private var lastText = ""
    private var streamOrigin: Double
    private var timingMode: Bool?
    private var voiced: Double?
    private var quietSince: Double?
    private var segmentFloor: Double
    private var ended = false
    private var time: Double { offset + Double(frames) / 16000 }
    init(format: AVAudioFormat, asr: BilingualRecognizer, writer: PCMRecording?, offset: Double, speakerInput: SpeakerInput? = nil) throws {
        guard format.sampleRate > 0, format.channelCount > 0,
              let out = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: format, to: out) else { throw CaptureIssue.format }
        self.output = out
        self.converter = converter
        self.recognizer = asr
        self.writer = writer
        self.offset = offset
        streamOrigin = offset
        self.speakerInput = speakerInput
        segmentFloor = offset
    }

    func decode(_ input: AVAudioPCMBuffer, beforeChange: (CaptionUpdate) -> Void = { _ in }) throws -> CaptionUpdate? {
        guard !ended else { return nil }
        guard input.format == converter.inputFormat,
              let mono = AVAudioPCMBuffer(pcmFormat: output,
                frameCapacity: AVAudioFrameCount(ceil(Double(input.frameLength) * 16000 / input.format.sampleRate)) + 128)
        else { throw CaptureIssue.format }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: mono, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, error == nil else { throw CaptureIssue.format }
        guard mono.frameLength > 0, let data = mono.floatChannelData else { return nil }
        let samples = Array(UnsafeBufferPointer(start: data[0], count: Int(mono.frameLength)))
        let timed = speakerInput?.enabled == true
        // Change only the decoder stream at a mode boundary. Capture and the
        // recording writer stay open; no already-shown text is re-attributed.
        if let oldMode = timingMode, oldMode != timed {
            let tail = recognizer.finish(timed: oldMode)
            let prior = tail.isEmpty ? lastText : tail
            beforeChange(CaptionUpdate(time: time, start: voiced ?? segmentFloor, text: prior,
                                       final: true, level: 0, warning: nil, beforeModeSwitch: true))
            voiced = nil
            quietSince = nil
            lastText = ""
            streamOrigin = time
            segmentFloor = time
        }
        timingMode = timed
        let energy = sqrt(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count))
        if energy > 0.007 {
            if voiced == nil { voiced = max(segmentFloor, time - 0.12) }
            quietSince = nil
        } else {
            if quietSince == nil { quietSince = time }
            if time - (quietSince ?? time) > 0.7 && lastText.isEmpty { voiced = nil }
        }
        do { try writer?.append(samples) } catch { throw CaptureIssue.recording }
        if timed { speakerInput?.accept(samples, at: time) }
        frames += samples.count
        let r = recognizer.accept(samples, timed: timed)
        let stamp = voiced ?? max(segmentFloor, time - 0.6)
        let needsPoints = timed && !r.text.isEmpty && (r.final || r.text != lastText)
        let emit = r.final || r.text != lastText || time - lastEmission >= 0.105
        lastText = r.text
        if r.final {
            lastText = ""
            segmentFloor = time
            voiced = nil
            quietSince = nil
        }
        guard emit else { return nil }
        lastEmission = time
        return CaptionUpdate(time: time, start: stamp, text: r.text, final: r.final,
                             level: min(1, sqrt(energy * 5)), warning: nil,
                             points: needsPoints ? (recognizer.timing?.points(for: r.text, offset: streamOrigin) ?? []) : [])
    }

    func finish() -> CaptionUpdate {
        ended = true
        let timed = speakerInput?.enabled == true
        let text = recognizer.finish(timed: timed)
        var warning: String?
        do { try writer?.checkpoint() } catch { warning = CaptureIssue.recording.localizedDescription }
        return CaptionUpdate(time: time, start: voiced ?? max(segmentFloor, time - 0.6),
                             text: text.isEmpty ? lastText : text, final: true, level: 0, warning: warning,
                             points: timed ? (recognizer.timing?.points(for: text.isEmpty ? lastText : text, offset: streamOrigin) ?? []) : [])
    }
}

/// A separate 15 ms RMS history, independent of ASR chunk size. Only numerical
/// levels leave the meter queue. Never store the input buffer or a simulated signal.
enum MicrophoneEnvelope {
    static func read(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return [] }
        let size = max(1, Int(buffer.format.sampleRate * 0.015))
        let count = Int(buffer.frameLength)
        let strideLength = buffer.stride
        let samples = channels[0]
        var result: [Float] = []
        result.reserveCapacity(count / size + 1)
        for start in stride(from: 0, to: count, by: size) {
            let end = min(count, start + size)
            var power: Float = 0
            for i in start..<end {
                let sample = samples[i * strideLength]
                power += sample * sample
            }
            let rms = sqrt(power / Float(end - start))
            result.append(rms.isFinite ? min(1, sqrt(max(0, rms - 0.003) * 7.5)) : 0)
        }
        return result
    }
}

/// Own all computation and disk access away from the tap's time-sensitive callback.
private final class TapWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.duologue.speech", qos: .userInitiated)
    private let meterQueue = DispatchQueue(label: "com.duologue.input", qos: .userInteractive)
    private let pulse: @MainActor ([Float]) -> Void
    private let capacity = DispatchSemaphore(value: 36)
    private let decoder: SignalDecoder
    private var failed = false
    private var closed = false
    private let report: @MainActor (CaptionUpdate) -> Void
    private let interrupt: @MainActor (String) -> Void
    init(_ decoder: SignalDecoder, pulse: @escaping @MainActor ([Float]) -> Void, report: @escaping @MainActor (CaptionUpdate) -> Void,
         interrupt: @escaping @MainActor (String) -> Void) {
        self.decoder = decoder
        self.pulse = pulse
        self.report = report
        self.interrupt = interrupt
    }
    private func fail(_ message: String) {
        guard !failed && !closed else { return }
        failed = true
        DispatchQueue.main.async { [interrupt] in interrupt(message) }
    }
    func enqueue(_ input: AVAudioPCMBuffer) {
        guard input.frameLength > 0 else { return }
        guard capacity.wait(timeout: .now()) == .success else {
            queue.async { self.fail("转写处理未能跟上收音，已暂停。请点恢复。") }
            return
        }
        guard let copy = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength) else {
            capacity.signal()
            queue.async { self.fail(CaptureIssue.audio.localizedDescription) }
            return
        }
        copy.frameLength = input.frameLength
        let from = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in 0..<min(from.count, to.count) {
            guard let src = from[i].mData, let dst = to[i].mData else { continue }
            memcpy(dst, src, Int(min(from[i].mDataByteSize, to[i].mDataByteSize)))
        }
        meterQueue.async { [pulse] in
            let levels = MicrophoneEnvelope.read(copy)
            DispatchQueue.main.async { pulse(levels) }
        }
        queue.async {
            defer { self.capacity.signal() }
            guard !self.closed && !self.failed else { return }
            do {
                if let result = try self.decoder.decode(copy, beforeChange: { event in
                    DispatchQueue.main.async { [report=self.report] in report(event) }
                }) {
                    DispatchQueue.main.async { [report=self.report] in report(result) }
                }
            } catch { self.fail(error.localizedDescription) }
        }
    }
    func close() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.closed = true
                let update = self.decoder.finish()
                DispatchQueue.main.async { [report=self.report] in
                    report(update)
                    continuation.resume()
                }
            }
        }
    }
}

@MainActor final class LiveAudio {
    private var engine: AVAudioEngine?
    private var worker: TapWorker?
    private var tapInstalled = false
    private var cached: BilingualRecognizer?
    static func requestPermission() async -> Bool {
        #if os(iOS)
        return await AVAudioApplication.requestRecordPermission()
        #else
        return await AVCaptureDevice.requestAccess(for: .audio)
        #endif
    }

    func start(writer: PCMRecording?, offset: Double, speakerInput: SpeakerInput? = nil,
               pulse: @escaping @MainActor ([Float]) -> Void,
               report: @escaping @MainActor (CaptionUpdate) -> Void,
               interrupt: @escaping @MainActor (String) -> Void) async throws {
        let terms = UserDefaults.standard.stringArray(forKey: HotwordTokens.defaultsKey) ?? []
        let recognizer = try await Task.detached(priority: .userInitiated) { [cached] in
            if let cached {
                try cached.updateHotwords(terms)
                return cached
            }
            return try BilingualRecognizer(hotwords: terms)
        }.value
        try Task.checkCancellation()
        cached = recognizer
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [])
        // Recording normally silences system feedback. A device that cannot
        // enable haptics must still be able to record and show captions.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(HapticPreference.enabled)
        try session.setActive(true)
        #endif
        let engine = AVAudioEngine()
        self.engine = engine
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0 && format.sampleRate > 0 else { throw CaptureIssue.audio }
        let decoder = try SignalDecoder(format: format, asr: recognizer, writer: writer, offset: offset, speakerInput: speakerInput)
        let worker = TapWorker(decoder, pulse: pulse, report: report, interrupt: interrupt)
        self.worker = worker
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
            worker.enqueue(buffer)
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
    }

    func stop() async {
        let existed = engine != nil
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine = nil
        #if os(iOS)
        if existed { try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation]) }
        #endif
        if let worker { await worker.close() }
        worker = nil
    }
    func unload() { if engine == nil { cached = nil } }
}
