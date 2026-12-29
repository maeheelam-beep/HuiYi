import SwiftUI
import Combine
#if os(iOS)
import UIKit
import AVFAudio
#endif

/// The approved wordmark includes its lettering. No external font is required.
struct CueWordmark: View {
    @ScaledMetric(relativeTo: .largeTitle) private var width: CGFloat = 132

    var body: some View {
        Image("CueWordmark")
            .resizable().scaledToFit()
            .frame(width: min(width, 210))
            .accessibilityLabel("会意")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("brand.wordmark")
    }
}

/// Feedback accompanies a visible change, never a request or each ASR update.
@MainActor enum CueFeedback {
    #if os(iOS)
    private static var secondPulse: Task<Void, Never>?
    private static var available: Bool {
        HapticPreference.enabled && UIApplication.shared.applicationState == .active
    }
    #endif

    static func preferenceChanged(_ enabled: Bool) {
        #if os(iOS)
        if !enabled { secondPulse?.cancel() }
        let session = AVAudioSession.sharedInstance()
        if session.category == .record {
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(enabled)
        }
        #endif
    }

    static func capture(_ next: DialogueSession.Phase) {
        #if os(iOS)
        secondPulse?.cancel()
        secondPulse = nil
        guard available else { return }
        switch next {
        case .active:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .paused:
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case .interrupted:
            let impact = UIImpactFeedbackGenerator(style: .medium)
            impact.impactOccurred()
            impact.prepare()
            secondPulse = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(165)) } catch { return }
                guard !Task.isCancelled, available else { return }
                impact.impactOccurred()
            }
        case .idle, .preparing, .stopping:
            break
        }
        #endif
    }

    static func marked() {
        #if os(iOS)
        guard available else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    static func reviewFinished() {
        #if os(iOS)
        guard available else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

/// Give feedback on touch-down. The action uses the normal Button release so
/// dragging off a control still cancels it. No timer gates the next action.
struct CuePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reduceWave") private var reduced = false
    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        let animate = !reduceMotion && !reduced
        configuration.label
            .scaleEffect(down && animate ? 0.975 : 1)
            .opacity(down ? 0.78 : 1)
            .animation(!animate || down ? nil : .spring(duration: 0.20, bounce: 0), value: down)
    }
}

/// The destination view is visible from its first frame. Only its own text
/// moves, without measuring or covering the editor or the conversation.
struct CueArrival: ViewModifier {
    var enabled = true
    var reply = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reduceWave") private var reduced = false
    @State private var settled = false
    func body(content: Content) -> some View {
        let start = enabled && !settled && !reduceMotion && !reduced
        content
            .scaleEffect(start ? (reply ? 0.975 : 0.95) : 1, anchor: reply ? .bottomTrailing : .center)
            .offset(y: start ? 5 : 0)
            .onAppear {
                if start {
                    withAnimation(.spring(duration: 0.20, bounce: 0)) { settled = true }
                } else { settled = true }
            }
    }
}

private struct WaveStroke: Shape {
    var height: CGFloat
    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }
    func path(in rect: CGRect) -> Path {
        let box = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        return Path(roundedRect: box, cornerRadius: min(height, rect.width) / 2)
    }
}


struct RoundAction: View {
    let label: String
    let symbol: String
    var filled = false
    var size: CGFloat = 20
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(filled ? .white : .black)
                .frame(width: 46, height: 46)
                .background(filled ? Color.black : Color(white: 0.95), in: Circle())
                .contentShape(Circle())
        }
        .accessibilityLabel(label)
        .buttonStyle(CuePressStyle())
    }
}

struct PillAction: View {
    let label: String
    let symbol: String
    var dark: Bool = false
    let perform: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: perform) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.body.weight(.medium))
                Text(label).font(.body.weight(.semibold)).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 5).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(dark ? .white : .black)
            .background(dark ? Color.black : Color(white: 0.935), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }.buttonStyle(CuePressStyle())
    }
}

struct AudioClock: View {
    let meter: MeterData
    @State private var clock: String?
    let offset: TimeInterval
    var body: some View {
        Text(clock ?? DialogueClock.label(meter.duration - offset))
            .font(.subheadline.weight(.medium)).monospacedDigit().fixedSize()
            .onReceive(meter.times.map { DialogueClock.label($0 - offset) }.removeDuplicates()) { value in
                if clock != value { clock = value }
            }
    }
}

/// The same 19 recent input samples drive the header in every conversation mode.
/// Only the waiting quotation marks breathe. No clock or random oscillator feeds this meter.
struct InputWave: View {
    @ObservedObject var meter: MeterData
    let active: Bool
    let quiet: Bool
    @AppStorage("reduceWave") private var freeze = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let samples = Array(meter.samples.suffix(19))
        let peak = samples.suffix(3).max() ?? 0
        let moving = active && !quiet && peak > 0.13
        Group {
            if !active {
                Color.clear
            } else if !moving {
                Capsule().frame(width: 76, height: 1.75).opacity(0.65)
            } else if reduced || freeze {
                // Quantized loudness instead of moving bars when motion is reduced.
                let units = min(4, max(1, Int((peak * 5).rounded(.up))))
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule().frame(width: 16, height: 4).opacity(i < units ? 1 : 0.2)
                    }
                }
                .transaction { $0.disablesAnimations = true }
            } else {
                HStack(spacing: 1.5) {
                    ForEach(0..<19, id: \.self) { column in
                        let index = column - (19 - samples.count)
                        let value = index >= 0 ? samples[index] : 0
                        let height = max(2.7, min(29, 2.7 + (CGFloat(value) - 0.11) * 44))
                        WaveStroke(height: height)
                            .frame(width: 2.75, height: 29)
                            .animation(.linear(duration: 0.085), value: height)
                    }
                }
            }
        }
        .frame(width: 80, height: 32)
        .accessibilityHidden(true)
    }
}

/// Kept for compact layouts that still use the older strip API.
struct LevelStrip: View {
    @ObservedObject var meter: MeterData
    let active: Bool
    var body: some View {
        InputWave(meter: meter, active: active, quiet: (meter.samples.suffix(3).max() ?? 0) <= 0.13)
    }
}

/// A single page, in the same 33 × 56 grid as the app icon.
private struct QuoteMark: Shape {
    func path(in rect: CGRect) -> Path {
        var page = Path()
        page.move(to: CGPoint(x: 33, y: 0))
        page.addCurve(to: CGPoint(x: 0, y: 34),
                      control1: CGPoint(x: 15, y: 0), control2: CGPoint(x: 0, y: 14))
        page.addLine(to: CGPoint(x: 0, y: 44))
        page.addQuadCurve(to: CGPoint(x: 33, y: 56), control: CGPoint(x: 17, y: 44))
        page.addLine(to: CGPoint(x: 33, y: 29))
        page.addQuadCurve(to: CGPoint(x: 13, y: 22), control: CGPoint(x: 24, y: 23))
        page.addQuadCurve(to: CGPoint(x: 33, y: 7), control: CGPoint(x: 20, y: 11))
        page.closeSubpath()
        return page.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 33, y: rect.height / 56))
    }
}

struct QuoteGlyph: View {
    var level: CGFloat = 0
    var phase: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            QuoteMark()
                .frame(width: 33, height: 56)
                .rotationEffect(.degrees(Double(-4 * level)))
                .offset(y: -2 * phase - 9 * level)
            QuoteMark()
                .frame(width: 33, height: 56)
                .rotationEffect(.degrees(Double(6 * level)))
                .offset(y: 2 * phase + 6 * level)
        }
        .frame(width: 80, height: 72, alignment: .leading)
        .accessibilityHidden(true)
    }
}

private struct QuoteResponse: View {
    @ObservedObject var meter: MeterData
    let quiet: Bool
    let completed: Bool
    @AppStorage("reduceWave") private var freeze = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let allow = !freeze && !reduced && phase == .active
        let level = allow && !quiet ? min(1, CGFloat(meter.samples.last ?? 0) * 1.55) : 0
        let breathing = allow && quiet && !completed
        ZStack(alignment: .leading) {
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !breathing)) { context in
                let angle = context.date.timeIntervalSinceReferenceDate * 2.25
                QuoteGlyph(level: level, phase: breathing ? CGFloat(sin(angle)) : 0)
                    .animation(allow ? .easeOut(duration: 0.11) : nil, value: level)
            }
            .opacity(completed ? 0 : 1)
            if completed {
                Image(systemName: "checkmark")
                    .font(.system(size: 53, weight: .semibold))
                    .transition(allow ? .opacity.combined(with: .scale(scale: 0.85)) : .identity)
            }
        }
        .frame(width: 80, height: 72, alignment: .leading)
        .animation(allow ? .easeOut(duration: 0.18) : nil, value: completed)
        .accessibilityHidden(true)
    }
}

struct RecordingFlag: View {
    @ObservedObject var session: DialogueSession
    var body: some View {
        if session.recording {
            HStack(spacing: 7) {
                Image(systemName: "record.circle")
                Text(session.status)
                AudioClock(meter: session.meter, offset: session.timeline.recordStart ?? 0)
            }.font(.subheadline.weight(.medium)).foregroundStyle(.white).padding(.top, 8)
        }
    }
}

struct DisplayText: View {
    let text: String
    let size: CGFloat
    var leading = false
    var preview = false
    @AppStorage("captionScale") var scale: Double = 1
    @ScaledMetric(relativeTo: .largeTitle) private var multiplier: CGFloat = 1

    @ViewBuilder private var message: some View {
        if preview {
            Text(verbatim: text).accessibilityIdentifier("reply.zoom.text")
        } else {
            Text(verbatim: text)
        }
    }

    var body: some View {
        GeometryReader { space in
            ScrollView {
                message
                    .font(.system(size: size * scale * multiplier, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(leading ? .leading : .center)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(CueArrival())
                    .padding(.horizontal, leading ? 28 : 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: leading ? .leading : .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// An already displayed reply is read-only. No editor, recording or timeline
/// mutation is needed to show it again, even from an archived conversation.
struct ReplyZoom: View {
    let text: String
    var session: DialogueSession? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var hidden = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let session { RecordingFlag(session: session) }
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.medium))
                        .frame(width: 48, height: 48).contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityLabel("关闭大字")
                .accessibilityIdentifier("reply.zoom.close")
            }
            .padding(.leading, 22).padding(.trailing, 10)
            VStack(spacing: 0) {
                if hidden || phase != .active {
                    Spacer()
                    Text("内容已隐藏").font(.title2.bold())
                    Spacer()
                } else {
                    DisplayText(text: text, size: 54, leading: text.count > 12, preview: true)
                }
                Text("双击返回")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(white: 0.74))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(TapGesture(count: 2).onEnded { dismiss() })
        }
        .foregroundStyle(.white)
        .background(Color(white: 0.063).ignoresSafeArea())
        .statusBarHidden(true)
        .accessibilityAction(.escape) { dismiss() }
        .onChange(of: phase) { _, state in
            if state == .background { hidden = true }
        }
    }
}

/// The cue never enters the transcript or any AI request.
struct SpeakCue: View {
    var compact = false
    var body: some View {
        Text("请对着手机说话")
            .font(compact ? .callout.weight(.medium) : .title3.weight(.medium))
            .foregroundStyle(Color(white: 0.91))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct InvitationText: View {
    @ObservedObject var session: DialogueSession
    @ScaledMetric(relativeTo: .largeTitle) private var headline: CGFloat = 55
    @ScaledMetric(relativeTo: .title2) private var subhead: CGFloat = 22
    @AppStorage("captionScale") private var scale: Double = 1
    private var confirmed: Bool {
        session.readyForSpeech && session.isQuiet && session.didTranscribe
    }

    var body: some View {
        GeometryReader { area in
            let margin: CGFloat = area.size.width < 350 ? 22 : 32
            let available = max(1, area.size.width - 2 * margin)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    if session.readyForSpeech && !session.isQuiet {
                        InputWave(meter: session.meter, active: true, quiet: false)
                    } else {
                        Circle().frame(width: 8, height: 8).accessibilityHidden(true)
                    }
                    Text(session.transcriptionStatus).font(.body.weight(.medium))
                }
                .foregroundStyle(Color(white: 0.84))
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .padding(.top, session.recording ? 0 : 16)
                GeometryReader { space in
                    ScrollView {
                        content(width: available)
                            .frame(maxWidth: .infinity, minHeight: max(0, space.size.height - 44), alignment: .leading)
                            .padding(.vertical, 12)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .padding(.horizontal, margin)
        }
    }

    @ViewBuilder private func content(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if session.readyForSpeech {
                QuoteResponse(meter: session.meter, quiet: session.isQuiet, completed: confirmed)
                    .padding(.bottom, 24)
                Text("""
                    请对着手机
                    说话。
                    """)
                    .font(.system(size: min(headline * scale, width / 5.05), weight: .bold))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("请对着手机说话")
                Text("我看字幕，打字回复您。")
                    .font(.system(size: subhead, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color(white: 0.93))
                    .padding(.top, 23)
                Text("Please speak into this phone.\nI’ll read the captions and type back.")
                    .font(.body)
                    .lineSpacing(4)
                    .foregroundStyle(Color(white: 0.74))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 30)
            } else {
                QuoteGlyph().opacity(0.4)
                Text(session.phase == .stopping ? "正在暂停…" :
                     (session.busy || session.onAir ? "请稍等，正在准备字幕…" : "请稍等，字幕已暂停。"))
                    .font(.title.bold()).padding(.top, 22)
                if !session.busy && !session.onAir {
                    Text(session.needsPermission ? "双击返回，允许麦克风访问后再开始。" : "双击返回对话后可恢复收音。")
                        .font(.body).padding(.top, 18)
                }
            }
        }
        .multilineTextAlignment(.leading)
    }
}

struct HandView: View {
    @ObservedObject var session: DialogueSession
    var body: some View {
        VStack(spacing: 0) {
            RecordingFlag(session: session)
            if session.presentation == .protected {
                Spacer()
                Image(systemName: "lock.fill").font(.largeTitle)
                Text("内容已隐藏").font(.title2.bold()).padding(.top, 10)
                Spacer()
            } else if session.presentation == .invitation {
                InvitationText(session: session).modifier(CueArrival())
            } else {
                DisplayText(text: session.displayed, size: 54, leading: session.displayed.count > 12)
                if session.readyForSpeech {
                    SpeakCue().padding(.bottom, 13)
                }
            }
            Text("双击返回")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(white: 0.74))
                .frame(maxWidth: .infinity, minHeight: 48)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("返回对话")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { session.returnToConversation() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color(white: 0.063).ignoresSafeArea())
        .contentShape(Rectangle())
        .highPriorityGesture(TapGesture(count: 2).onEnded { session.returnToConversation() },
                             including: .all)
        .accessibilityAction(.escape) { session.returnToConversation() }
    }
}

/// The square always means stop. Its target stays separate from pause/resume.
struct FinishButton: View {
    let recording: Bool
    let busy: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text("结束").font(.system(size: 15, weight: .semibold)).fixedSize()
            }
            .foregroundStyle(Color(white: 0.09))
            .frame(width: 70, height: 35)
            .background(Color(white: 0.93), in: Capsule())
            .frame(width: 70, height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityIdentifier("endConversation")
        .accessibilityLabel(recording ? "结束录音" : "结束对话")
        .accessibilityHint(recording ? "停止收音并选择保存方式" : "停止收音，清空已有内容前会再次确认")
        .disabled(busy)
        .opacity(busy ? 0.48 : 1)
    }
}

struct AcrossTableView: View {
    @AppStorage(CaptionLayout.setting) private var smartBreaks = true
    @ObservedObject var session: DialogueSession
    let finish: () -> Void
    let continueTyping: () -> Void
    @AppStorage("captionScale") var scale: Double = 1
    @ScaledMetric(relativeTo: .title) private var typeSize: CGFloat = 27
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                VStack(spacing: 4) {
                    RecordingFlag(session: session)
                    DisplayText(text: session.displayed, size: 44)
                    if session.readyForSpeech {
                        SpeakCue(compact: true).padding(.bottom, 12)
                    }
                }
                .frame(height: geo.size.height * 0.45)
                .rotationEffect(.degrees(180))
                .background(Color(white: 0.055).ignoresSafeArea(edges: .top))
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if session.readyForSpeech {
                            InputWave(meter: session.meter, active: session.onAir, quiet: session.isQuiet)
                        } else if !session.onAir {
                            Image(systemName: "pause.fill").accessibilityHidden(true)
                        }
                        Text(session.transcriptionStatus)
                        Spacer(minLength: 4)
                        if session.recording {
                            AudioClock(meter: session.meter, offset: session.timeline.recordStart ?? 0)
                        }
                    }.font(.subheadline.weight(.medium))
                    if let note = session.notice {
                        Text(note).font(.callout.bold())
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            let last = session.timeline.lines.last(where: { $0.kind == .speech })?.speechRows.last
                            VStack(alignment: .leading, spacing: 10) {
                                if let line = last {
                                    HStack(spacing: 8) {
                                        if line.groupMode == true {
                                            SpeakerLabel(line: line) { session.correctSpeaker(line.id, to: $0) }
                                        }
                                        CaptionHeader(line: line, action: { if session.mark(line.id) { CueFeedback.marked() } })
                                    }
                                    Text(verbatim: CaptionLayout.format(line.text, enabled: smartBreaks))
                                        .font(.system(size: typeSize * scale, weight: .semibold))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                } else { Text(session.readyForSpeech ? "等待对方说话" : "收音尚未开启").foregroundStyle(.secondary).font(.title3) }
                                Color.clear.frame(height: 1).id("latest")
                            }.onChange(of: last?.text) { _, _ in proxy.scrollTo("latest", anchor: .bottom) }
                        }
                    }
                    HStack(spacing: 12) {
                        if session.phase != .idle {
                            RoundAction(label: session.onAir ? "暂停" : "继续", symbol: session.onAir ? "pause.fill" : "play.fill", size: 16) {
                                if session.onAir { session.pause() } else { session.begin() }
                            }.disabled(session.busy)
                        }
                        PillAction(label: "继续打字", symbol: "keyboard", perform: continueTyping)
                        FinishButton(recording: session.recording, busy: session.busy, action: finish)
                    }
                }.padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6)
            }
        }
    }
}
