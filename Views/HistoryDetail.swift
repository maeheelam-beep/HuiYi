import SwiftUI
import AVFoundation
import Combine

struct HistoryDetail: View {
    @ObservedObject var store: ArchiveStore
    let id: UUID
    let initialLine: UUID?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reduceWave") private var reduced = false
    @Namespace private var indicator
    @AppStorage("captionScale") private var scale = 1.0
    @StateObject private var audio = HistoryAudio()
    @State private var tab: Tab = .all
    @State private var focus: UUID?
    @State private var selected: UUID?
    @State private var zoomedReply: TranscriptLine?
    @State private var started = false
    @State private var deletion: Removal?
    @State private var meeting = false
    @State private var showingSelection = false
    @State private var showingSettings = false
    @State private var configured = false

    private enum Tab: CaseIterable {
        case all, marked, summary

        var identifier: String {
            switch self {
            case .all: "detail.all"
            case .marked: "detail.marked"
            case .summary: "detail.ai"
            }
        }

        func title(marks: Int) -> String {
            switch self {
            case .all: "逐句"
            case .marked: marks == 0 ? "标记" : "标记 \(marks)"
            case .summary: "AI 复盘"
            }
        }
    }

    private enum Removal: String, Identifiable {
        case audio = "仅删除录音", review = "仅删除日常复盘", meeting = "仅删除会议纪要", record = "删除整段记录"
        var id: String { rawValue }
    }

    private var record: Conversation? { store.items.first { $0.id == id } }

    var body: some View {
        Group {
            if let item = record {
                content(item)
                    .sheet(isPresented: $showingSelection) {
                        HistorySummarySelection(store: store, item: item, meeting: meeting)
                    }
            } else {
                ContentUnavailableView {
                    Label("找不到这条对话", systemImage: "text.bubble")
                } actions: {
                    Button("返回对话记录") { dismiss() }
                }
            }
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { _ in
            audio.pause()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { event in
            let reason = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { audio.pause() }
        }
        #endif
        .onChange(of: phase) { _, phase in
            if phase != .active { audio.stop() }
        }
        .onDisappear { audio.stop() }
        .accessibilityAction(.escape) { dismiss() }
        .fullScreenCover(item: $zoomedReply) { line in
            ReplyZoom(text: line.text)
        }
        .sheet(isPresented: $showingSettings, onDismiss: { configured = DeepSeek.hasKey() }) { SettingsView(openDeepSeek: true) }
        .alert("确认删除？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { action in
            Button(action.rawValue, role: .destructive) { remove(action) }
            Button("取消", role: .cancel) {}
        } message: { action in
            switch action {
            case .audio: Text("仅删除录音，字幕、标记和 AI 复盘仍会保留。")
            case .review: Text("删除日常复盘和其中的待办，保留会议纪要、录音、字幕和标记。")
            case .meeting: Text("删除会议纪要和其中的待办，保留日常复盘、录音、字幕和标记。")
            case .record: Text("本次录音、文字和 AI 复盘会一起删除，无法恢复。")
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { audio.failure != nil }, set: { if !$0 { audio.failure = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(verbatim: audio.failure ?? "")
        }
    }

    private func remove(_ action: Removal) {
        audio.stop()
        do {
            switch action {
            case .review:
                try store.removeReview(id)
                meeting = record?.meeting != nil
            case .meeting:
                try store.removeMeeting(id)
                meeting = false
            case .audio: try store.removeAudio(id)
            case .record: try store.delete(id); dismiss()
            }
        } catch {
            audio.failure = "删除失败，请检查本机存储后重试。"
        }
    }

    private func header(_ item: Conversation, hasAudio: Bool) -> some View {
        // Ordinary recordings already show their opening sentence in full below.
        let first = item.lines.first { $0.kind != .gap }?.text.replacingOccurrences(of: "\n", with: " ")
        let title = first.map({ String($0.prefix(24)) }) == item.title || item.title.isEmpty ? "对话复盘" : item.title
        return HistoryHeader {
            HistoryBack(label: "返回对话记录") { dismiss() }
                .accessibilityIdentifier("detail.back")
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.78)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Text(HistoryLabels.date(item.created))
                    Text(item.created, style: .time)
                    if !hasAudio {
                        Text("·  仅文字  \(DialogueClock.label(item.duration))")
                    }
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Color(white: 0.37))
                .lineLimit(1).minimumScaleFactor(0.74)
                .accessibilityElement(children: .combine)
            }
            .padding(.leading, 3)
            Spacer(minLength: 4)
            menu(item)
        }
    }

    private func menu(_ item: Conversation) -> some View {
        Menu {
            if item.meeting != nil {
                Button("仅删除会议纪要", systemImage: "doc.text", role: .destructive) {
                    deletion = .meeting
                }.accessibilityIdentifier("meeting.delete")
            }
            if !item.summary.isEmpty {
                Button("仅删除日常复盘", systemImage: "sparkles", role: .destructive) {
                    deletion = .review
                }.accessibilityIdentifier("review.delete")
            }
            if item.audioFilename != nil {
                Button("仅删除录音", systemImage: "waveform.slash", role: .destructive) {
                    audio.stop()
                    deletion = .audio
                }
            }
            Button("删除整段记录", systemImage: "trash", role: .destructive) {
                audio.stop()
                deletion = .record
            }
        } label: {
            HistoryMoreIcon()
        }
        .menuStyle(.button).buttonStyle(.plain)
        .accessibilityLabel("管理这条记录")
        .accessibilityIdentifier("detail.menu")
    }

    private func tabs(marks: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { page in
                let active = tab == page
                Button { tab = page } label: {
                    Text(page.title(marks: marks))
                        .font(.body.weight(active ? .semibold : .regular))
                        .foregroundStyle(Color(white: active ? 0.04 : 0.37))
                        .lineLimit(1).minimumScaleFactor(0.76)
                        .frame(minHeight: 46)
                        .overlay(alignment: .bottom) {
                            if active {
                                Capsule().frame(height: 2.5)
                                    .matchedGeometryEffect(id: "tab", in: indicator)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(page.identifier)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .animation(reduceMotion || reduced ? nil : .easeOut(duration: 0.16), value: tab)
        .background(alignment: .bottom) { Divider() }
    }

    private func content(_ item: Conversation) -> some View {
        let marked = item.lines.filter(\.isMarked)
        let url = store.audioURL(for: item)
        return VStack(spacing: 0) {
            header(item, hasAudio: url != nil)
            tabs(marks: marked.count)
            transcript(item, marked: marked)
            if let url, tab != .summary {
                HistoryPlaybackBar(audio: audio, url: url, length: item.duration) { time in
                    audio.seek(to: time)
                    follow(item, at: time)
                }
            }
        }
        .background(.white)
    }

    private func transcript(_ item: Conversation, marked: [TranscriptLine]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    if tab == .summary {
                        HistorySummaryView(item: item, meeting: $meeting, configured: configured, jump: { source in
                            audio.pause()
                            select(source)
                            tab = .all
                        }, request: {
                            if DeepSeek.hasKey() {
                                showingSelection = true
                            } else {
                                showingSettings = true
                            }
                        }, toggle: { pointID in
                            do {
                                if meeting { try store.toggleMeetingAction(item.id, pointID: pointID) }
                                else { try store.toggleReviewAction(item.id, pointID: pointID) }
                            }
                            catch { audio.failure = "无法保存待办状态，请重试。" }
                        })
                        .id("review.start")
                        .padding(.horizontal, 22)
                    } else {
                        let shown = tab == .marked ? marked : item.lines
                        if shown.isEmpty {
                            VStack(spacing: 8) {
                                Text(tab == .marked ? "还没有标记" : "这段录音没有字幕")
                                    .font(.headline)
                                if tab == .marked {
                                    Text("在「逐句」里点书签，就能把原句留在这里。")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 24).padding(.top, 64)
                        }
                        ForEach(shown) { line in
                            HistoryCue(line: line, selected: line.id == selected, scale: scale) {
                                if tab == .marked { tab = .all }
                                select(line)
                            } zoom: {
                                audio.pause()
                                zoomedReply = line
                            } mark: {
                                do {
                                    try store.toggleMark(id, lineID: line.id)
                                    CueFeedback.marked()
                                }
                                catch { audio.failure = "无法保存标记，请重试。" }
                            } assign: { who in
                                do { try store.setSpeaker(id, lineID: line.id, speaker: who) }
                                catch { audio.failure = "无法保存说话人，请重试。" }
                            }
                            .id(line.id)
                        }
                    }
                }
                .padding(.top, 8).padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Hiding the system navigation bar also removes its edge gesture.
            // Keep this inside the transcript so scrubbing never dismisses it.
            .simultaneousGesture(DragGesture(minimumDistance: 22).onEnded { drag in
                let delta = drag.translation
                guard drag.startLocation.x <= 22, delta.width > 76,
                      delta.width > 2 * abs(delta.height) else { return }
                dismiss()
            })
            .id(tab)
            .task {
                guard !started else { return }
                started = true
                meeting = item.prefersMeeting
                if let initialLine, let line = item.lines.first(where: { $0.id == initialLine }) {
                    select(line)
                }
            }
            .onChange(of: tab, initial: true) { _, value in
                audio.pause()
                if value == .all { focus = selected }
                if value == .summary {
                    configured = DeepSeek.hasKey()
                }
            }
            .onChange(of: meeting) { _, _ in
                if tab == .summary { proxy.scrollTo("review.start", anchor: .top) }
            }
            .onChange(of: item.meeting?.created) { _, _ in
                if tab == .summary { proxy.scrollTo("review.start", anchor: .top) }
            }
            .onChange(of: item.reviewCreated) { _, _ in
                if tab == .summary { proxy.scrollTo("review.start", anchor: .top) }
            }
            .onChange(of: audio.position) { _, time in
                if audio.isPlaying { follow(item, at: time) }
            }
            .task(id: focus) {
                guard let target = focus, tab == .all else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion || reduced ? nil : .easeOut(duration: 0.18)) {
                    proxy.scrollTo(target, anchor: .center)
                }
                focus = nil
            }
        }
    }

    private func select(_ line: TranscriptLine) {
        audio.seek(to: line.time)
        selected = line.id
        focus = line.id
    }

    private func follow(_ item: Conversation, at time: TimeInterval) {
        let next = item.lines.last { $0.time <= time && $0.kind != .gap }?.id
        guard selected != next else { return }
        selected = next
        if tab == .all { focus = next }
    }
}

private struct HistoryCue: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @AppStorage("reduceWave") private var reduced = false
    @AppStorage(CaptionLayout.setting) private var smartBreaks = true
    let line: TranscriptLine
    let selected: Bool
    let scale: Double
    let pick: () -> Void
    let zoom: () -> Void
    let mark: () -> Void
    let assign: (Int?) -> Void
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 19
    private var reply: Bool { line.kind == .reply }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if reply { Spacer(minLength: 0) }
                if line.kind == .speech && line.groupMode == true {
                    SpeakerLabel(line: line, assign: assign, inline: true)
                }
                Text(DialogueClock.label(line.time))
                    .font(.footnote.monospacedDigit().weight(selected ? .semibold : .regular))
                    .foregroundStyle(Color(white: selected ? 0 : 0.38))
                if !reply { Spacer(minLength: 0) }
                if line.kind != .gap {
                    Button(action: mark) {
                        Image(systemName: line.isMarked ? "bookmark.fill" : "bookmark")
                            .contentTransition(.opacity)
                            .animation(systemReduced || reduced ? nil : .easeOut(duration: 0.12), value: line.isMarked)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(Color(white: line.isMarked ? 0.04 : 0.49))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CuePressStyle())
                    .accessibilityIdentifier("detail.mark")
                    .accessibilityLabel(line.isMarked ? "取消标记" : "标记这句")
                    .accessibilityValue(DialogueClock.label(line.time))
                }
            }
            .padding(.trailing, -14)
            if reply {
                // Resolve both taps together. A double tap must not seek the
                // recording or leave the marked-only tab on its first touch.
                ReplyBubble(line: line, fontSize: size * scale, showsBookmark: false)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
                        switch result {
                        case .first: zoom()
                        case .second: pick()
                        }
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("detail.line")
                    .accessibilityLabel(Text(HistoryLabels.line(line) + "，") + Text(verbatim: line.text))
                    .accessibilityHint("定位到这句，也可选择放大回复")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityAction { pick() }
                    .accessibilityAction(named: Text("放大回复"), zoom)
                    .contextMenu {
                        Button("放大回复", systemImage: "arrow.up.left.and.arrow.down.right", action: zoom)
                        Button(line.isMarked ? "取消标记" : "标记这句",
                               systemImage: line.isMarked ? "bookmark.slash" : "bookmark", action: mark)
                    }
                    .padding(.leading, 20)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Button(action: pick) {
                    Text(verbatim: CaptionLayout.format(line.text, enabled: smartBreaks && line.kind == .speech))
                        .font(line.kind == .gap ? .callout : .system(size: size * scale))
                        .foregroundStyle(line.kind == .gap ? Color.secondary : Color.primary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 1)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail.line")
                .accessibilityLabel(Text(HistoryLabels.line(line) + "，") + Text(verbatim: line.text))
                .accessibilityHint("定位到这句，不会自动播放")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, reply ? 7 : 0)
        .background(selected ? Color(white: 0.965) : .clear)
        .overlay(alignment: .leading) {
            if selected {
                Capsule().frame(width: 3).padding(.vertical, 6).padding(.leading, 6)
            }
        }
    }
}
