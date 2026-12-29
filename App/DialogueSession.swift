import Foundation
import Combine
import AVFoundation

@MainActor final class MeterData: ObservableObject {
    @Published var samples: [Float] = Array(repeating: 0, count: 36)
    // Audio time is sample-accurate. Clock updates never invalidate the input meter.
    let times = CurrentValueSubject<TimeInterval, Never>(0)
    var duration: TimeInterval {
        get { times.value }
        set { times.send(newValue) }
    }
    func push(_ values: [Float]) {
        guard !values.isEmpty else { return }
        samples = Array((samples + values).suffix(36))
    }
    func resetSignal() { samples = Array(repeating: 0, count: 36) }
    func clear() {
        resetSignal()
        duration = 0
    }
}

/// Keystrokes stay local to the editor, leaving the live transcript and meter alone.
@MainActor final class ReplyDraft: ObservableObject {
    @Published var text = ""
}

@MainActor final class DialogueSession: ObservableObject {
    enum Phase: Equatable { case idle, preparing, active, stopping, paused, interrupted }
    enum Presentation { case normal, hand, invitation, protected, facing }
    @Published private(set) var multiSpeaker = UserDefaults.standard.bool(forKey: SpeakerMode.key)
    @Published private(set) var speakerIssue = false
    private var tracker = SpeakerTracker()
    private lazy var speakerInput = SpeakerInput { [weak self] signal in
        self?.speakerSignal(signal)
    }

    func setMultiSpeaker(_ value: Bool) {
        guard value != multiSpeaker || speakerIssue else { return }
        multiSpeaker = value
        speakerIssue = false
        UserDefaults.standard.set(value, forKey: SpeakerMode.key)
        tracker = SpeakerTracker()
        if !value || onAir || phase == .preparing { speakerInput.setEnabled(value) }
    }

    private func speakerSignal(_ signal: SpeakerSignal) {
        guard multiSpeaker else { return }
        switch signal {
        case .start(let start): tracker.start(at: start)
        case .frames(let frames):
            tracker.append(frames)
            resolveSpeakers()
        case .failed:
            speakerIssue = true
            tracker = SpeakerTracker()
        }
    }

    private func resolveSpeakers() {
        for (id, ranges) in tracker.resolve() {
            if let update = timeline.speakerUpdate(id: id, ranges: ranges) {
                timeline.applySpeakerUpdate(update)
                snapshot()
            }
        }
    }

    func correctSpeaker(_ id: UUID, to speaker: Int?) {
        timeline.correctSpeaker(id, to: speaker)
        snapshot()
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var timeline = Timeline()
    @Published private(set) var recording = false
    @Published private(set) var notice: String?
    @Published private(set) var isQuiet = true
    @Published private(set) var hasAudioInput = false
    var readyForSpeech: Bool { onAir && hasAudioInput }
    var canInvite: Bool { phase == .idle || onAir }
    @Published private(set) var needsPermission = false
    let editor = ReplyDraft()
    var draft: String {
        get { editor.text }
        set { editor.text = newValue }
    }
    @Published var presentation: Presentation = .normal
    @Published private(set) var displayed = ""
    @Published var message: String?
    @Published var showEnd = false
    @Published var returnAnchor: UUID?
    // The transcript only appends rows, but an in-flight sentence can change
    // in place. Remember just that sentence and the boundary, never a copy of
    // the entire conversation or its audio.
    private struct ReadingBoundary {
        let count: Int
        let partial: (id: UUID, text: String)?

        init(_ timeline: Timeline) {
            count = timeline.lines.count
            partial = timeline.partialID.flatMap { id in
                timeline.lines.last(where: { $0.id == id }).map { ($0.id, $0.text) }
            }
        }

        func firstMissed(in timeline: Timeline) -> UUID? {
            if let partial, let line = timeline.lines.last(where: { $0.id == partial.id }),
               line.text != partial.text { return line.id }
            return timeline.lines.dropFirst(count).first(where: { $0.kind == .speech })?.id
        }
    }
    private var readingBoundary: ReadingBoundary?
    private var returnedAt: ContinuousClock.Instant?
    func justReturned(_ id: UUID) -> Bool {
        guard lastReplyID == id, let returnedAt else { return false }
        return returnedAt.duration(to: .now) < .milliseconds(350)
    }
    @Published private(set) var didTranscribe = false
    @Published private(set) var awaitingWords = false
    @Published private(set) var lastReplyID: UUID?
    private var lastAudible: TimeInterval = -100
    private var lastWords: TimeInterval = -100
    private var heardSince: TimeInterval?
    private var lastComplete: TimeInterval = -100
    private var runID = UUID()
    private func resetFeedback() {
        runID = UUID()
        lastAudible = -100
        lastWords = -100
        heardSince = nil
        lastComplete = -100
        isQuiet = true
        didTranscribe = false
        awaitingWords = false
        meter.resetSignal()
    }
    var transcriptionStatus: String {
        if phase == .idle { return "准备对话" }
        guard onAir else { return status }
        guard hasAudioInput else { return "准备收音" }
        if didTranscribe && isQuiet { return "已转成文字" }
        if awaitingWords { return "正在识别" }
        if !isQuiet { return timeline.partialID == nil ? "检测到声音" : "正在转写" }
        return timeline.partialID != nil ? "正在转写" : "等待说话"
    }
    private func measure(_ levels: [Float], token: UUID) {
        guard token == runID, onAir, !backgrounded, !levels.isEmpty else { return }
        if !hasAudioInput { hasAudioInput = true }
        meter.push(levels)
        let now = ProcessInfo.processInfo.systemUptime
        if (levels.max() ?? 0) > 0.15 {
            lastAudible = now
            if heardSince == nil { heardSince = now }
            if didTranscribe { didTranscribe = false }
        }
        let quiet = now - lastAudible > 0.32
        if isQuiet != quiet { isQuiet = quiet }
        if now - lastAudible > 1.6 { heardSince = nil }
        let pending = heardSince.map { now - max($0, lastWords) >= 2.8 } ?? false
        if awaitingWords != pending { awaitingWords = pending }
        if didTranscribe && now - lastComplete > 0.95 { didTranscribe = false }
    }
    private var started = Date()
    private var writer: PCMRecording?
    private var sessionTask: Task<Void,Never>?
    private var lastCapture = Date()
    private var watchdog: Task<Void,Never>?
    @Published private(set) var backgrounded = false
    let meter = MeterData()
    let archive: ArchiveStore
    private let audio = LiveAudio()

    init(archive: ArchiveStore) { self.archive = archive }

    var busy: Bool { phase == .preparing || phase == .stopping }
    var canSaveSound: Bool { (writer?.frames ?? 0) > 0 }
    var onAir: Bool { phase == .active }
    var status: String {
        switch phase {
        case .idle: return "准备对话"
        case .preparing: return "准备麦克风"
        case .stopping: return "正在暂停"
        case .paused: return recording ? "录音已暂停" : "转写已暂停"
        case .interrupted: return "转写中断"
        case .active: return recording ? "录音中" : (isQuiet ? "等待说话" : "正在转写")
        }
    }

    func begin(record: Bool = false) {
        guard !busy && !backgrounded && !(onAir && (!record || recording)) else { return }
        let wasActive = onAir
        phase = .preparing
        resetFeedback()
        hasAudioInput = false
        notice = nil
        watchdog?.cancel()
        sessionTask = Task { [self] in
            if wasActive {
                await audio.stop()
                await speakerInput.pause()
                timeline.finishPartial()
            }
            do {
                guard await LiveAudio.requestPermission() else { needsPermission = true; throw CaptureIssue.denied }
                needsPermission = false
                try Task.checkCancellation()
                guard !backgrounded else { throw CancellationError() }
                if record && !recording {
                    writer = try PCMRecording(url: archive.stagingURL())
                    recording = true
                    timeline.beginRecording(at: meter.duration)
                    started = Date()
                    snapshot()
                }
                let originalOffset = meter.duration
                let token = runID
                speakerIssue = false
                speakerInput.setEnabled(multiSpeaker)
                try await audio.start(writer: writer, offset: originalOffset, speakerInput: speakerInput, pulse: { [weak self] levels in
                    self?.measure(levels, token: token)
                }, report: { [weak self] event in
                    self?.receive(event)
                }, interrupt: { [weak self] reason in
                    self?.pause(reason: reason)
                })
                try Task.checkCancellation()
                phase = .active
                isQuiet = true
                lastCapture = Date()
                startWatchdog()
            } catch {
                await audio.stop()
                await speakerInput.pause()
                phase = .interrupted
                notice = error is CancellationError ? "已停止收音，点恢复继续。" : error.localizedDescription
            }
            sessionTask = nil
        }
    }

    private func receive(_ event: CaptionUpdate) {
        lastCapture = Date()
        if onAir && !hasAudioInput { hasAudioInput = true }
        meter.duration = event.time
        if !event.text.isEmpty || event.final {
            if let id = timeline.partialID, !event.final, timeline.lines.last(where: { $0.id == id })?.text == event.text { return }
            let prior = timeline.partialID
            let hadPartial = prior != nil
            timeline.recognize(event.text, since: event.start, final: event.final)
            if multiSpeaker && !speakerIssue, !event.beforeModeSwitch, !event.text.isEmpty,
               let id = prior ?? timeline.lines.last?.id,
               let line = timeline.lines.last(where: { $0.id == id && $0.kind == .speech }) {
                if line.groupMode != true,
                   let update = timeline.speakerUpdate(id: id, ranges: [SpeakerRange(at: 0, time: line.time, channel: nil)]) {
                    timeline.applySpeakerUpdate(update)
                }
                tracker.observe(id: id, lineTime: line.time, until: event.time, points: event.points, final: event.final)
                resolveSpeakers()
            }
            snapshot()
            if onAir {
                lastWords = ProcessInfo.processInfo.systemUptime
                if awaitingWords { awaitingWords = false }
                if event.final && (hadPartial || !event.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    lastComplete = lastWords
                    didTranscribe = true
                    heardSince = nil
                } else if didTranscribe {
                    didTranscribe = false
                }
            }
        }
        if let warning = event.warning { message = warning }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, onAir else { return }
                if Date().timeIntervalSince(lastCapture) > 5 {
                    pause(reason: "没有收到麦克风数据，请检查设备后恢复。")
                    return
                }
            }
        }
    }

    /// Stop the audio unit first and drain queued samples before any file operation.
    func pause(reason: String? = nil, addGap: Bool = false, then action: (@MainActor () -> Void)? = nil) {
        if phase == .preparing {
            sessionTask?.cancel()
            return
        }
        guard !busy else { return }
        guard onAir else { action?(); return }
        phase = .stopping
        resetFeedback()
        watchdog?.cancel()
        Task {
            await audio.stop()
            await speakerInput.pause()
            timeline.finishPartial()
            if addGap || action == nil || reason != nil {
                timeline.gap(reason == nil ? "已暂停收音" : "收音中断", at: meter.duration)
            }
            snapshot()
            if recording { archive.flushCheckpoints() }
            phase = reason == nil ? .paused : .interrupted
            notice = reason
            if !backgrounded { action?() }
        }
    }

    func setBackground(_ background: Bool) {
        guard backgrounded != background else { return }
        backgrounded = background
        if background {
            if presentation == .normal {
                if onAir { readingBoundary = ReadingBoundary(timeline) }
            } else {
                // Keep the earlier boundary from the full-screen display.
                presentation = .protected
            }
            // Only carry an already active audio session into the background.
            // Permission prompts and model loading must not start a new tap there.
            if phase == .preparing { sessionTask?.cancel() }
            if recording { archive.flushCheckpoints() }
        } else {
            if presentation == .normal { restoreReadingPosition() }
            // Refresh the recovery snapshot after unlocking, including a quiet tail.
            snapshot()
        }
    }

    private func restoreReadingPosition() {
        if returnAnchor == nil, let first = readingBoundary?.firstMissed(in: timeline) {
            returnAnchor = first
        }
        readingBoundary = nil
    }

    private func snapshot() {
        guard recording, let writer else { return }
        archive.checkpoint(timeline: timeline, created: started, duration: meter.duration, recording: writer.url)
    }

    @discardableResult
    func mark(_ id: UUID) -> Bool {
        guard timeline.lines.last(where: {
            $0.kind != .gap && ($0.id == id || $0.turns?.contains(where: { $0.id == id }) == true)
        }) != nil else { return false }
        timeline.mark(id)
        snapshot()
        return true
    }

    /// A cue for the other person is separate from the typed reply and the transcript.
    /// This action never starts or resumes a recording.
    func invite() {
        guard canInvite, !backgrounded, presentation == .normal else { return }
        readingBoundary = ReadingBoundary(timeline)
        if phase == .idle { begin() }
        presentation = .invitation
    }

    func show(_ style: Presentation, quickReply: String? = nil) {
        guard presentation == .normal, !backgrounded, style == .hand || style == .facing,
              let text = timeline.reply(quickReply ?? draft, at: meter.duration) else { return }
        lastReplyID = timeline.lines.last?.id
        displayed = text
        if quickReply == nil { draft = "" }
        snapshot()
        readingBoundary = ReadingBoundary(timeline)
        presentation = style
    }
    func returnToConversation() {
        guard presentation != .normal else { return }
        returnedAt = presentation == .hand || presentation == .facing ? .now : nil
        restoreReadingPosition()
        displayed = ""
        presentation = .normal
    }

    func requestEnd() {
        guard !busy else { return }
        pause { [weak self] in self?.showEnd = true }
    }

    func save(sound: Bool) {
        guard !busy, !onAir, let recordingFile = writer,
              let entry = timeline.archive(created: started, duration: meter.duration) else { return }
        do {
            if sound {
                guard canSaveSound else { throw ArchiveIssue.invalidAudio }
                try recordingFile.checkpoint()
            }
            try archive.saveRecording(entry, recording: recordingFile.url, keepAudio: sound)
            try? recordingFile.close()
            resetConversation()
        } catch {
            showEnd = false
            message = "保存失败，当前对话仍保留。可尝试仅保存文字。\n" + error.localizedDescription
        }
    }

    func discard() {
        guard !onAir && !busy else { return }
        if let writer {
            do {
                try archive.discardRecording(writer.url)
            } catch {
                showEnd = false
                message = "未能丢弃本次录音，已保留对话。请重试。"
                return
            }
            try? writer.close()
        }
        resetConversation()
    }

    private func resetConversation() {
        showEnd = false
        recording = false
        writer = nil
        meter.clear()
        hasAudioInput = false
        resetFeedback()
        lastReplyID = nil
        timeline = Timeline()
        draft = ""
        displayed = ""
        notice = nil
        returnAnchor = nil
        readingBoundary = nil
        phase = .idle
        speakerInput.setEnabled(false)
        speakerIssue = false
        tracker = SpeakerTracker()
        audio.unload()
    }
}
