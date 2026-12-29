import Foundation

enum SpeakerSignal: Sendable {
    case start(Double)
    case frames([[Float]])
    case failed
}

/// One independent serial lane, never waiting on either the audio tap or ASR.
/// Only the conversion queue supplies audio. The main actor switches generations.
final class SpeakerInput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.duologue.diarization", qos: .userInitiated)
    private let lock = NSLock()
    private var generation: UUID?
    private var queuedSamples = 0
    private let output: @MainActor (SpeakerSignal) -> Void
    // Accessed exclusively on queue.
    private var model: StreamingDiarizer?
    private var total = 0
    private var realFrames = 0
    private var skip = 0

    init(output: @escaping @MainActor (SpeakerSignal) -> Void) { self.output = output }

    var enabled: Bool { lock.withLock { generation != nil } }

    func setEnabled(_ wanted: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard wanted != (generation != nil) else { return }
        generation = wanted ? UUID() : nil
        queuedSamples = 0
        queue.async {
            self.model = nil
            self.total = 0
            self.realFrames = 0
            self.skip = 0
        }
    }

    private func send(_ signal: SpeakerSignal, id: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lock.withLock({ self.generation == id }) else { return }
            if case .failed = signal { self.setEnabled(false) }
            self.output(signal)
        }
    }

    func accept(_ samples: [Float], at time: Double) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let id = generation else { return }
        // Bound temporary audio even on an overloaded device. Never let a
        // discontinuity quietly reassign the wrong labels to later captions.
        guard queuedSamples + samples.count <= 64000 else {
            send(.failed, id: id)
            return
        }
        queuedSamples += samples.count
        queue.async {
            guard self.lock.withLock({ self.generation == id }) else { return }
            defer { self.lock.withLock { if self.generation == id { self.queuedSamples -= samples.count } } }
            do {
                if self.total == 0 { self.send(.start(time), id: id) }
                if self.model == nil { self.model = try StreamingDiarizer() }
                guard let model = self.model else { return }
                self.total += samples.count
                let frames = try model.accept(samples)
                self.publish(frames, id: id)
            } catch { self.send(.failed, id: id) }
        }
    }

    private func publish(_ frames: [[Float]], id: UUID) {
        let ignored = min(skip, frames.count)
        skip -= ignored
        let real = Array(frames.dropFirst(ignored))
        if !real.isEmpty {
            realFrames += real.count
            send(.frames(real), id: id)
        }
    }

    /// Give the right context silence when the microphone pauses. Keep the
    /// in-memory speaker slots for resume. Padding never enters ASR or the WAV.
    func pause() async {
        guard let id = lock.withLock({ generation }) else { return }
        await withCheckedContinuation { continuation in
            let completion = Completion(continuation)
            queue.async {
                defer { DispatchQueue.main.async { completion.resume() } }
                guard self.lock.withLock({ self.generation == id }), self.total > 0, let model = self.model else { return }
                let target = (self.total + 1599) / 1600
                let pad = target * 1600 - self.total + 16000
                do {
                    let frames = try model.accept([Float](repeating: 0, count: pad))
                    let dropped = min(self.skip, frames.count)
                    self.skip -= dropped
                    let remaining = max(0, target - self.realFrames)
                    let tail = Array(frames.dropFirst(dropped).prefix(remaining))
                    if !tail.isEmpty { self.send(.frames(tail), id: id) }
                    self.skip += 10 - max(0, frames.count - dropped - tail.count)
                    self.total = 0
                    self.realFrames = 0
                } catch { self.send(.failed, id: id) }
            }
            // An unusually slow model must not hold up the save dialogue.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { completion.resume() }
        }
    }

    private final class Completion: @unchecked Sendable {
        private var once: CheckedContinuation<Void, Never>?
        init(_ once: CheckedContinuation<Void, Never>) { self.once = once }
        @MainActor func resume() { once?.resume(); once = nil }
    }
}
