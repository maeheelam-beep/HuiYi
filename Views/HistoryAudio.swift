import SwiftUI
import AVFoundation

/// Nothing plays while reading, selecting a sentence, or moving the playhead.
/// The audio session is active only while the user explicitly requests playback.
@MainActor
final class HistoryAudio: ObservableObject {
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: TimeInterval = 0
    @Published var failure: String?

    private var player: AVAudioPlayer?
    private var updates: Task<Void, Never>?
    private var ownsSession = false

    func seek(to value: TimeInterval) {
        pause()
        position = value.isFinite ? max(0, value) : 0
        if duration > 0 { position = min(position, duration) }
        player?.currentTime = position
    }

    func pause() {
        updates?.cancel()
        updates = nil
        if let player, player.isPlaying {
            player.pause()
            position = player.currentTime
        }
        isPlaying = false
        #if os(iOS)
        if ownsSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsSession = false
        }
        #endif
    }

    func stop() {
        pause()
        player?.stop()
        player = nil
    }

    func toggle(_ url: URL) {
        if isPlaying { pause(); return }
        do {
            let sound = try player ?? AVAudioPlayer(contentsOf: url)
            guard sound.duration.isFinite, sound.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            duration = sound.duration
            if position >= duration { position = 0 }
            sound.currentTime = position
            player = sound
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            ownsSession = true
            #endif
            guard sound.play() else { throw CocoaError(.fileReadUnknown) }
            isPlaying = true
            updates = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(200)) }
                    catch { return }
                    guard let self, let source = self.player, !Task.isCancelled else { return }
                    if !source.isPlaying {
                        if self.position + 0.35 >= self.duration { self.position = self.duration }
                        self.pause()
                        return
                    }
                    self.position = source.currentTime
                }
            }
        } catch {
            stop()
            failure = "录音无法播放，仍可查看本次对话的文字。"
        }
    }
}

struct HistoryPlaybackBar: View {
    @ObservedObject var audio: HistoryAudio
    let url: URL
    let length: TimeInterval
    let jump: (TimeInterval) -> Void
    @State private var samples: [CGFloat] = []
    @State private var dragged: Double?
    private var duration: Double { max(0.001, audio.duration > 0 ? audio.duration : length) }
    private var position: Double { min(dragged ?? audio.position, duration) }

    var body: some View {
        HStack(spacing: 12) {
            Button { audio.toggle(url) } label: {
                Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: audio.isPlaying ? 0 : 1)
                    .frame(width: 44, height: 44)
                    .background(.black, in: Circle())
            }
            .buttonStyle(CuePressStyle())
            .accessibilityIdentifier("detail.play")
            .accessibilityLabel(audio.isPlaying ? "暂停播放" : "播放录音")
            Text(DialogueClock.label(position))
                .fixedSize().accessibilityHidden(true)
            waveform
            Text(DialogueClock.label(duration))
                .foregroundStyle(Color(white: 0.37))
                .fixedSize().accessibilityHidden(true)
        }
        .font(.footnote.monospacedDigit())
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, 22).padding(.vertical, 12)
        .background(alignment: .top) { Divider() }
        .task(id: url) {
            let values = await Self.readPeaks(at: url)
            if !Task.isCancelled { samples = values }
        }
    }

    private var waveform: some View {
        GeometryReader { proxy in
            let progress = position / duration
            Canvas { context, size in
                let width = size.width
                let y = size.height / 2
                let x = width * progress
                if samples.isEmpty || !samples.contains(where: { $0 > 0 }) {
                    context.fill(Path(CGRect(x: 0, y: y-1.5, width: width, height: 3)), with: .color(.gray.opacity(0.4)))
                    context.fill(Path(CGRect(x: 0, y: y-1.5, width: x, height: 3)), with: .color(.primary))
                } else {
                    let step = width / CGFloat(samples.count)
                    for (i, level) in samples.enumerated() {
                        let offset = (CGFloat(i) + 0.5) * step
                        let height = max(2, 25 * level)
                        let bar = CGRect(x: offset - step * 0.29, y: y-height/2, width: step * 0.58, height: height)
                        context.fill(Path(roundedRect: bar, cornerRadius: 1.3),
                                     with: .color(offset <= x ? .primary : .gray.opacity(0.5)))
                    }
                }
                context.fill(Path(CGRect(x: min(max(x, 1), width-1)-1, y: 7, width: 2, height: size.height-14)),
                             with: .color(.primary))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if dragged == nil { audio.pause() }
                    dragged = duration * min(1, max(0, g.location.x / max(1, proxy.size.width)))
                }
                .onEnded { _ in
                    if let dragged { jump(dragged) }
                    dragged = nil
                })
        }
        .frame(height: 44)
        .accessibilityElement()
        .accessibilityLabel("录音进度")
        .accessibilityValue("\(DialogueClock.label(position))，共 \(DialogueClock.label(duration))")
        .accessibilityAdjustableAction { change in
            switch change {
            case .increment: jump(min(duration, position + 5))
            case .decrement: jump(max(0, position - 5))
            @unknown default: break
            }
        }
    }

    /// Read short windows at regular intervals, avoiding full decode on long recordings.
    private nonisolated static func readPeaks(at url: URL) async -> [CGFloat] {
        do {
            let file = try AVAudioFile(forReading: url)
            let count = 48
            guard file.length > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048)
            else { return [] }
            var levels: [Float] = []
            for i in 0..<count {
                try Task.checkCancellation()
                file.framePosition = file.length * Int64(i) / Int64(count)
                let remaining = file.length - file.framePosition
                guard remaining > 0 else { break }
                try file.read(into: buffer, frameCount: AVAudioFrameCount(min(2048, remaining)))
                guard let data = buffer.floatChannelData?[0] else { return [] }
                let floats = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
                let peak = floats.reduce(Float(0)) { max($0, abs($1)) }
                levels.append(peak.isFinite ? peak : 0)
            }
            let top = max(0.001, levels.max() ?? 0)
            return levels.map { CGFloat(sqrt($0 / top)) }
        } catch { return [] }
    }
}
