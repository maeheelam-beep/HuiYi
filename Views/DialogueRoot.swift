import SwiftUI
#if os(iOS)
import UIKit
#endif

struct DialogueRoot: View {
    @ObservedObject var session: DialogueSession
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(SpeakerMode.key) private var multiEnabled = false
    @FocusState private var typing: Bool
    @AppStorage("tableMode") private var tableMode = false
    @State private var toolsOpen = false
    @State private var focusAfterTable = false
    @State private var panel: Panel?
    @State private var askToRecord = false
    @State private var askToErase = false
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @AppStorage("reduceWave") private var reduced = false
    @State private var showHistory = false
    @Environment(\.scenePhase) private var scene

    enum Panel: Identifiable {
        case settings, replies, suggestion(String), catchUp
        var id: String {
            switch self {
            case .settings: return "settings"
            case .replies: return "replies"
            case .suggestion: return "suggestion"
            case .catchUp: return "catchUp"
            }
        }
    }

    var body: some View {
        Group {
            switch session.presentation {
            case .hand, .protected, .invitation: HandView(session: session)
            case .facing:
                AcrossTableView(session: session, finish: finish) {
                    focusAfterTable = true
                    session.returnToConversation()
                }
            case .normal: conversation
            }
        }
        .background(.white)
        .foregroundStyle(Color.black)
        #if os(iOS)
        .statusBarHidden(session.presentation != .normal)
        #endif
        .onChange(of: multiEnabled, initial: true) { _, enabled in
            if session.multiSpeaker != enabled { session.setMultiSpeaker(enabled) }
        }
        .onChange(of: session.presentation) { old, new in
            if old == .facing {
                if new == .normal && focusAfterTable { typing = true }
                focusAfterTable = false
            }
        }
        .onChange(of: scene) { _, value in
            if value == .background { typing = false; panel = nil; toolsOpen = false }
        }
        .sheet(item: $panel) { panel in
            Group {
                switch panel {
                case .settings: SettingsView()
                case .replies: SettingsView(openReplies: true)
                case .suggestion(let text): ReplySuggestionsView(text: text, draft: $session.draft)
                case .catchUp:
                    CatchUpSheet(session: session)
                        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.fraction(0.85), .large])
                        .presentationDragIndicator(.visible)
                }
            }.preferredColorScheme(.light)
        }
        .sheet(isPresented: $showHistory) { HistoryView(store: session.archive).preferredColorScheme(.light) }
        .sheet(isPresented: $session.showEnd) {
            EndConversation(session: session)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.light)
        }
        .alert("开始录音并转写？", isPresented: $askToRecord) {
            Button("取消", role: .cancel) {}
            Button("已征得同意，开始") { session.begin(record: true) }
        } message: {
            Text("请先告诉对方并征得同意。只记录从现在起的声音、字幕和你展示的回复。切换应用或锁屏仍会录音，结束时可以选择不保留。")
        }
        .alert("结束并清空本次对话？", isPresented: $askToErase) {
            Button("保留对话", role: .cancel) {}
            Button("结束并清空", role: .destructive) { session.discard() }
        } message: {
            Text("已停止收音。清空后，本次字幕、回复和草稿将被删除，已保存的记录不受影响。")
        }
        .alert("会意", isPresented: Binding(get: { session.message != nil && session.presentation == .normal },
                                           set: { if !$0 { session.message = nil } })) {
            Button("好", role: .cancel) { session.message = nil }
        } message: { Text(session.message ?? "") }
        .onChange(of: session.phase) { _, next in CueFeedback.capture(next) }
    }

    private var conversation: some View {
        GeometryReader { space in
            let compact = space.size.height < 545 || typing
            VStack(spacing: 0) {
                topBar(compact: compact)
                if session.phase == .paused || session.phase == .interrupted {
                    interruption
                }
                if session.onAir && session.multiSpeaker && session.speakerIssue {
                    Label("说话人区分暂不可用，仍可转写。", systemImage: "person.2")
                        .font(.footnote.weight(.medium)).padding(.horizontal, 20).padding(.vertical, 3)
                }
                CaptionFeed(session: session, compact: compact) {
                    typing = false
                    toolsOpen = false
                }
                    .frame(maxHeight: .infinity)
                    .layoutPriority(0)
                if session.phase == .idle {
                    HStack(spacing: 12) {
                        PillAction(label: "只转写", symbol: "waveform") { session.begin() }
                        PillAction(label: "录音并转写", symbol: "record.circle", dark: true) { askToRecord = true }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, compact ? 4 : 9)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer(compact: typing)
        }
    }

    private func topBar(compact: Bool) -> some View {
        let hasConversation = session.phase != .idle || !session.timeline.lines.isEmpty
        return HStack(spacing: 2) {
            if hasConversation {
                conversationMenu(hasConversation: true)
                    .frame(width: 70, alignment: .leading)
            } else {
                ConversationHistoryButton(store: session.archive, open: history)
            }
            Spacer(minLength: 0)
            Group {
                if session.phase == .idle {
                    ConversationModePicker(multi: session.multiSpeaker, choose: chooseMode)
                } else {
                    captureStatus
                }
            }
            .transition(.opacity)
            .animation(systemReduced || reduced ? nil : .easeOut(duration: 0.13), value: session.phase == .idle)
            Spacer(minLength: 0)
            if hasConversation {
                FinishButton(recording: session.recording, busy: session.busy, action: finish)
            } else {
                conversationMenu(hasConversation: false)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, compact ? 1 : 6)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func chooseMode(_ enabled: Bool) {
        guard !session.busy, enabled != session.multiSpeaker else { return }
        session.setMultiSpeaker(enabled)
    }

    private var captureStatus: some View {
        Button {
            if session.onAir { session.pause() }
            else { session.begin() }
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: session.multiSpeaker ? 6 : 9) {
                    if session.multiSpeaker && !session.speakerIssue {
                        Image(systemName: "person.2.fill").font(.system(size: 14))
                            .accessibilityLabel("实时多人已开启")
                    }
                    if session.onAir {
                        InputWave(meter: session.meter, active: session.readyForSpeech, quiet: session.isQuiet)
                            .scaleEffect(x: session.multiSpeaker ? 0.74 : 1, y: 1)
                            .frame(width: session.multiSpeaker ? 60 : 80)
                    }
                    Text(session.transcriptionStatus)
                        .font(.subheadline.weight(.semibold)).minimumScaleFactor(0.8).lineLimit(1)
                    if !session.busy {
                        Image(systemName: session.onAir ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(white: 0.32))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                if session.recording {
                    HStack(spacing: 5) {
                        Image(systemName: "record.circle")
                        Text(session.onAir ? "录音中" : "录音已暂停")
                        AudioClock(meter: session.meter, offset: session.timeline.recordStart ?? 0)
                    }.font(.footnote.weight(.medium)).foregroundStyle(Color(white: 0.27))
                }
            }
            .frame(minHeight: 46).contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityValue(session.recording ? "正在保留录音" : "不保存原声")
        .accessibilityHint(session.onAir ? "暂停收音" : "继续收音")
        .accessibilityIdentifier("capture.status")
        .disabled(session.busy)
    }

    private func history() {
        toolsOpen = false
        typing = false
        session.pause(addGap: true) { showHistory = true }
    }

    private func conversationMenu(hasConversation: Bool) -> some View {
        Menu {
            if session.phase != .idle {
                Button(action: catchUp) {
                    Label("补看刚才", systemImage: "text.magnifyingglass")
                }
                .accessibilityIdentifier("catchup.open")
                Button { chooseMode(!session.multiSpeaker) } label: {
                    Label(session.multiSpeaker ? "关闭实时多人" : "开启实时多人", systemImage: "person.2")
                }
                .accessibilityIdentifier("multi.toggle")
                Divider()
            }
            if hasConversation {
                Button(action: history) {
                    Label("对话记录", systemImage: "clock.arrow.circlepath")
                }
                Divider()
            }
            if session.canInvite {
                Button { typing = false; session.invite() } label: {
                    Label(session.phase == .idle ? "开启字幕并出示说话提示" : "出示说话提示", systemImage: "person.wave.2")
                }
            }
            if session.phase != .idle && !session.recording {
                Button { askToRecord = true } label: { Label("录音并转写", systemImage: "record.circle") }
            }
            if session.onAir {
                Button { session.pause() } label: { Label("暂停收音", systemImage: "pause") }
            }
            if hasConversation {
                Button { finish() } label: {
                    Label(session.recording ? "结束并保存…" : "结束对话", systemImage: "stop.circle")
                }
            }
            Divider()
            Button { suggest() } label: { Label("帮我回复", systemImage: "sparkles") }
            Button { typing = false; panel = .settings } label: { Label("设置", systemImage: "slider.horizontal.3") }
        } label: {
            Image(systemName: "ellipsis").font(.title3.weight(.bold))
                .frame(width: 46, height: 46).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain)
        .frame(width: 46).accessibilityLabel("更多选项")
        .disabled(session.busy)
    }

    private var interruption: some View {
        HStack(spacing: 8) {
            Image(systemName: session.notice == nil ? "pause.fill" : "exclamationmark.triangle")
            Text(session.notice ?? "已暂停收音，草稿已保留。")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            #if os(iOS)
            if session.needsPermission {
                Button("去设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }.buttonStyle(CuePressStyle()).frame(minWidth: 48, minHeight: 44)
            }
            #endif
            Button("恢复") { session.begin() }.frame(minWidth: 44, minHeight: 44).buttonStyle(CuePressStyle()).bold()
        }.foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(.black, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
    }

    private func composer(compact: Bool) -> some View {
        ReplyComposer(session: session, editor: session.editor, compact: compact,
                      typing: $typing, tableMode: $tableMode, toolsOpen: $toolsOpen, suggest: suggest, catchUp: catchUp,
                      editReplies: { typing = false; toolsOpen = false; panel = .replies })
    }

    private func catchUp() {
        guard !session.busy, session.phase != .idle else { return }
        typing = false
        toolsOpen = false
        panel = .catchUp
    }

    private func suggest() {
        guard let line = session.timeline.lines.last(where: { $0.kind == .speech }) else {
            session.message = "出现第一句现场字幕后，就可以请求回复建议。"
            return
        }
        typing = false
        panel = .suggestion(line.text)
    }

    private func finish() {
        guard !session.busy, !session.showEnd, !askToErase else { return }
        toolsOpen = false
        typing = false
        if session.presentation == .facing { session.returnToConversation() }
        if session.recording {
            session.requestEnd()
        } else {
            // The final buffer may still produce a caption. Check only after draining it.
            session.pause {
                let hasWords = session.timeline.lines.contains { $0.kind != .gap }
                if hasWords || !session.draft.isEmpty { askToErase = true }
                else { session.discard() }
            }
        }
    }
}

/// Observe the pending files directly. Opening history does not acknowledge
/// them, and the current live recording is not a recovery candidate.
private struct ConversationHistoryButton: View {
    @ObservedObject var store: ArchiveStore
    let open: () -> Void

    var body: some View {
        let count = store.recoveries.count
        Button(action: open) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 20, weight: .regular))
                .frame(width: 24, height: 24)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Circle()
                            .fill(.black)
                            .frame(width: 8, height: 8)
                            .background(Circle().fill(.white).padding(-1.75))
                            .offset(x: 2, y: -2)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: 46, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityLabel("对话记录")
        .accessibilityValue(count > 0 ? "有 \(count) 段录音未保存" : "")
        .accessibilityIdentifier("history.open")
    }
}

/// The selection changes diarization only. Capture is always a separate action.
private struct ConversationModePicker: View {
    let multi: Bool
    let choose: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.layoutDirection) private var direction
    @AppStorage("reduceWave") private var reduced = false
    @GestureState private var displacement: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var preferredWidth: CGFloat = 166

    var body: some View {
        GeometryReader { geometry in
            let cell = max(0, geometry.size.width / 2)
            let origin = multi ? cell : CGFloat.zero
            let x = min(cell, max(0, origin + displacement))
            HStack(spacing: 0) {
                option("日常", isMultiple: false)
                option("多人", isMultiple: true)
            }
            .foregroundStyle(Color(white: 0.28))
            .overlay {
                // Reveal the light lettering through the moving thumb. Both
                // labels stay legible even halfway through a swipe.
                HStack(spacing: 0) {
                    label("日常")
                    label("多人")
                }
                .foregroundStyle(.white)
                .background(Color(white: 0.065))
                .mask(alignment: .leading) {
                    Capsule().frame(width: cell, height: 35)
                        .offset(x: direction == .rightToLeft ? -x : x)
                }
                .animation(systemReduced || reduced || displacement != 0 ? nil :
                            .spring(duration: 0.21, bounce: 0), value: x)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .background {
                Capsule().fill(Color(white: 0.936))
                    .frame(height: 41)
                    .padding(.horizontal, -3)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .local)
                    .updating($displacement) { value, position, transaction in
                        let delta = value.translation
                        guard !systemReduced, !reduced, abs(delta.width) > abs(delta.height) else { return }
                        transaction.animation = nil
                        position = direction == .rightToLeft ? -delta.width : delta.width
                    }
                    .onEnded { value in
                        let delta = value.translation
                        // A short deliberate flick can commit. A drag that has
                        // already turned back should settle on the current choice.
                        let projected = value.predictedEndTranslation.width
                        guard abs(delta.width) > 1.2 * abs(delta.height),
                              projected * delta.width > 0,
                              abs(delta.width) >= cell * 0.30 || abs(projected) > cell * 0.55 else { return }
                        choose(direction == .rightToLeft ? delta.width < 0 : delta.width > 0)
                    }
            )
        }
        .frame(maxWidth: min(202, preferredWidth))
        .frame(height: 46)
        .padding(.horizontal, 3)
        .accessibilityElement(children: .contain)
    }

    private func label(_ name: String) -> some View {
        Text(name)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
    }

    private func option(_ name: String, isMultiple: Bool) -> some View {
        Button { choose(isMultiple) } label: { label(name) }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(name))
            .accessibilityHint(isMultiple ? "尝试区分说话人，切换时不收音" : "常规字幕，切换时不收音")
            .accessibilityAddTraits(multi == isMultiple ? .isSelected : [])
            .accessibilityIdentifier(isMultiple ? "mode.multi" : "mode.daily")
    }
}

private struct ReplyComposer: View {
    @ObservedObject var session: DialogueSession
    @ObservedObject var editor: ReplyDraft
    let compact: Bool
    @FocusState.Binding var typing: Bool
    @Binding var tableMode: Bool
    @Binding var toolsOpen: Bool
    let suggest: () -> Void
    let catchUp: () -> Void
    let editReplies: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reduceWave") private var reduced = false

    private var animates: Bool { !reduced && !reduceMotion }

    // The system handles all keyboard/candidate heights. The editor and the
    // display action share this one row, never the keyboard accessory toolbar.
    var body: some View {
        let hasText = !editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let invitation = !typing && !hasText && session.canInvite &&
            (session.phase != .idle || !session.timeline.lines.isEmpty)
        return VStack(spacing: 0) {
            if toolsOpen {
                replyTools
                    .transition(animates ? .opacity.combined(with: .offset(y: 4)) : .identity)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { toolsOpen.toggle() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .rotationEffect(.degrees(toolsOpen ? 45 : 0))
                        .foregroundStyle(toolsOpen ? Color.white : Color.black)
                        .frame(width: 34, height: 34)
                        .background(toolsOpen ? Color.black : Color(white: 0.935), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle()).accessibilityLabel(toolsOpen ? "收起回复工具" : "常用语、展示方式和 AI 回复")
                TextField("在这里打字…", text: $editor.text,
                          prompt: Text("在这里打字…").foregroundStyle(Color(white: 0.40)), axis: .vertical)
                    .lineLimit(1...(compact ? 2 : 4))
                    .font(.system(.body, design: .default).weight(.regular))
                    .textFieldStyle(.plain)
                    .focused($typing)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { typing = true; toolsOpen = false }
                    .accessibilityLabel("打字回复")
                    .accessibilityIdentifier("reply.editor")
                Button {
                    if invitation {
                        toolsOpen = false
                        session.invite()
                    } else {
                        guard hasText else { return }
                        toolsOpen = false
                        session.show(tableMode ? .facing : .hand)
                        typing = false
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(invitation ? "出示提示" : (tableMode ? "桌面展示" : "展示"))
                            .font(.body.weight(.semibold))
                        if !invitation && !tableMode {
                            Image(systemName: "arrow.up.right").font(.system(size: 14, weight: .semibold))
                        }
                    }
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(hasText ? Color.white : Color(white: invitation ? 0.12 : 0.41))
                    .padding(.horizontal, invitation || tableMode ? 14 : 17)
                    .frame(minHeight: 44)
                    .background(hasText ? Color(white: 0.065) : Color(white: 0.94), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(CuePressStyle())
                .disabled(!invitation && !hasText)
                .accessibilityIdentifier("reply.display")
                .accessibilityLabel(invitation ? "给对方看提示" : tableMode ? "展示，桌面对坐" : "展示，手持大字")
            }
            .padding(.vertical, compact ? 8 : 11)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .animation(animates ? .spring(duration: 0.18, bounce: 0) : nil, value: toolsOpen)
        .overlay(alignment: .top) {
            Rectangle().fill(Color(white: 0.87)).frame(height: 0.65)
        }
        .padding(.horizontal, 17)
        .background(Color.white)
        .onChange(of: editor.text) { _, _ in
            if toolsOpen { toolsOpen = false }
        }
        .onDisappear { toolsOpen = false }
    }

    private var replyTools: some View {
        VStack(spacing: 1) {
            QuickReplyStrip(edit: editReplies, insert: { phrase in
                editor.text += (editor.text.isEmpty || editor.text.last?.isWhitespace == true ? "" : " ") + phrase
                toolsOpen = false
            }, show: { phrase in
                toolsOpen = false
                session.show(tableMode ? .facing : .hand, quickReply: phrase)
                typing = false
            })
            HStack(spacing: 4) {
                Button {
                    tableMode.toggle()
                    toolsOpen = false
                } label: {
                    Label(tableMode ? "切到手持" : "切到桌面", systemImage: tableMode ? "iphone" : "rectangle.split.1x2")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                Spacer(minLength: 4)
                if session.phase != .idle {
                    Button(action: catchUp) {
                        Text("补看刚才").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("catchup.open")
                    .disabled(session.busy)
                    Spacer(minLength: 4)
                }
                Button {
                    toolsOpen = false
                    suggest()
                } label: {
                    Label("帮我回复", systemImage: "sparkles").frame(minHeight: 44).contentShape(Rectangle())
                }
                if typing {
                    Spacer(minLength: 4)
                    Button { toolsOpen = false; typing = false } label: {
                        Image(systemName: "keyboard.chevron.compact.down").font(.title3)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("收起键盘")
                }
            }
            .padding(.horizontal, 6)
            .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .buttonStyle(CuePressStyle())
        .padding(.top, 8)
    }
}

struct EndConversation: View {
    @ObservedObject var session: DialogueSession
    @State private var keepSound = true
    @State private var confirmDiscard = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text("保存这次对话").font(.title2.bold())
                    Spacer()
                    RoundAction(label: "返回暂停中的对话", symbol: "xmark", size: 16) { dismiss() }
                }
                HStack {
                    Text("已停止收音")
                    AudioClock(meter: session.meter, offset: session.timeline.recordStart ?? 0)
                }.foregroundStyle(.secondary)
                option("录音和文字", "保留原声、字幕和展示过的回复。", true)
                    .disabled(!session.canSaveSound)
                Divider()
                option("仅文字", "丢弃原声，保留字幕和展示过的回复。", false)
                Text("仅存本机。未展示的草稿不会保存。").font(.footnote).foregroundStyle(.secondary)
                PillAction(label: "保存到记录", symbol: "lock.fill", dark: true) {
                    session.save(sound: keepSound && session.canSaveSound)
                }
                Button("不保留") { confirmDiscard = true }
                    .frame(maxWidth: .infinity, minHeight: 44).buttonStyle(CuePressStyle())
            }.padding(22)
        }
        .onAppear { keepSound = session.canSaveSound }
        .confirmationDialog("丢弃本次录音、字幕和草稿？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("确认丢弃", role: .destructive) { session.discard() }
            Button("返回", role: .cancel) {}
        }
    }

    private func option(_ title: String, _ detail: String, _ sound: Bool) -> some View {
        Button { keepSound = sound } label: {
            HStack(spacing: 14) {
                Image(systemName: sound ? "record.circle" : "doc.text").font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if keepSound == sound { Image(systemName: "checkmark").bold() }
            }.frame(minHeight: 52).contentShape(Rectangle())
        }.buttonStyle(CuePressStyle()).accessibilityAddTraits(keepSound == sound ? .isSelected : [])
    }
}

/// Freeze the audio clock and committed captions together. A delayed speaker
/// split can cross the lower boundary even when its parent utterance is older.
struct CatchUpWindow {
    let end: TimeInterval
    let lines: [TranscriptLine]

    init(timeline: Timeline, at time: TimeInterval) {
        end = time
        let oldest = max(0, time - 300)
        lines = timeline.lines.lazy
            .filter { $0.kind != .gap && $0.id != timeline.partialID &&
                      ($0.time >= oldest || $0.turns?.isEmpty == false) }
            .flatMap(\.speechRows)
            .filter { $0.time >= oldest && $0.time <= time &&
                      !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.time < $1.time }
    }

    func recent(minutes: Int) -> [TranscriptLine] {
        let start = max(0, end - TimeInterval(minutes * 60))
        return lines.filter { $0.time >= start }
    }
}

/// This sheet never pauses capture. Only its live strip observes new captions.
/// Refreshing the snapshot, changing the interval or enabling labels can't send.
private struct CatchUpSheet: View {
    let session: DialogueSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var window: CatchUpWindow?
    @State private var initialSpeech: TranscriptLine?
    @State private var minutes = 3
    @State private var labels = false
    @State private var showRaw = false
    @State private var configured = false
    @State private var settings = false
    @State private var task: Task<Void, Never>?
    @State private var result: [MeetingPoint] = []
    @State private var failure: String?
    @AppStorage("captionScale") private var scale = 1.0
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 17

    private var lines: [TranscriptLine] { window?.recent(minutes: minutes) ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            HistoryHeader {
                HistoryBack(label: "返回对话") { stop(); dismiss() }
                    .accessibilityIdentifier("catchup.back")
                VStack(alignment: .leading, spacing: 3) {
                    Text("补看刚才").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if let end = window?.end {
                        let start = max(0, end - TimeInterval(minutes * 60))
                        Text("\(DialogueClock.label(start)) – \(DialogueClock.label(end)) · \(lines.count) 句")
                            .font(.footnote.monospacedDigit()).foregroundStyle(Color(white: 0.36))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .padding(.leading, 3)
                Spacer(minLength: 4)
                if task == nil {
                    Button(action: refresh) {
                        Label("更新", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44).padding(.horizontal, 9).contentShape(Rectangle())
                    }
                    .buttonStyle(CuePressStyle())
                    .accessibilityLabel("更新到当前时间")
                    .accessibilityHint("重新预览最近的字幕，不会自动发送")
                    .accessibilityIdentifier("catchup.refresh")
                }
            }
            let previewing = task == nil && result.isEmpty
            CatchUpLiveStrip(session: session, previewing: previewing, initial: initialSpeech)
            if previewing {
                preview
            } else {
                if task != nil {
                    VStack(spacing: 12) {
                        GenerationStatus(title: "正在整理刚才的讨论")
                        Text("停止等待不会撤回已发送的请求。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("停止等待") { stop() }
                            .font(.headline).frame(minWidth: 88, minHeight: 44)
                            .accessibilityIdentifier("catchup.cancel")
                    }
                    .padding(.horizontal, 22)
                    .frame(maxHeight: .infinity)
                } else {
                    results
                }
            }
        }
        .tint(.black)
        .background(.white)
        .onAppear {
            if window == nil { refresh() }
            configured = DeepSeek.hasKey()
        }
        .sheet(isPresented: $settings, onDismiss: { configured = DeepSeek.hasKey() }) {
            SettingsView(openDeepSeek: true)
        }
        .onDisappear { stop() }
        .onChange(of: scene) { _, phase in
            if phase == .background { stop() }
        }
        .accessibilityAction(.escape) { stop(); dismiss() }
    }

    private var preview: some View {
        let selected = lines
        let raw = try? DeepSeek.reviewPayload(for: selected, includeSpeakers: labels)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach([1, 3, 5], id: \.self) { span in
                    Button {
                        minutes = span
                        failure = nil
                        showRaw = false
                    } label: {
                        Text("\(span) 分钟")
                            .font(.body.weight(minutes == span ? .semibold : .regular))
                            .foregroundStyle(Color(white: minutes == span ? 0.04 : 0.37))
                            .frame(minHeight: 44)
                            .overlay(alignment: .bottom) {
                                if minutes == span { Capsule().frame(height: 2.5) }
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(minutes == span ? .isSelected : [])
                    .accessibilityIdentifier("catchup.minutes.\(span)")
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if selected.isEmpty {
                        Text("这段时间还没有完整的句子。")
                            .font(.headline).padding(.top, 30)
                        Text("可以换个时间范围，或等对方说完后点「更新」。")
                            .font(.body).foregroundStyle(.secondary).padding(.top, 8)
                    } else {
                        PreferenceSwitch(symbol: "person.2", title: "附上说话人标签",
                                         detail: labels ? "会发送「我」「对方」或 A、B 等标签，请先核对。" : "开启后可单独整理与你有关的内容。",
                                         identifier: "catchup.labels", isOn: $labels)
                            .padding(.vertical, 6)
                        Divider()
                        ForEach(Array(selected.enumerated()), id: \.element.id) { index, line in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(String(format: "%02d", index + 1)).font(.footnote.monospacedDigit())
                                    .frame(minWidth: 21, alignment: .trailing).foregroundStyle(Color(white: 0.38))
                                VStack(alignment: .leading, spacing: 3) {
                                    if labels {
                                        Text(line.reviewRole).font(.footnote.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(verbatim: line.text).font(.system(size: size * scale))
                                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("catchup.line")
                            Divider()
                        }
                        if let raw {
                            DisclosureGroup("查看发送的原文数据", isExpanded: $showRaw) {
                                Text(verbatim: raw).font(.footnote.monospaced())
                                    .textSelection(.enabled).padding(.vertical, 8)
                            }
                            .font(.subheadline).padding(.vertical, 16)
                            .accessibilityIdentifier("catchup.raw")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
            }
            .id(minutes)
            .onChange(of: labels) { _, _ in failure = nil }
            if !selected.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    if let failure {
                        Text(verbatim: failure).font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("catchup.error")
                    }
                    if raw == nil {
                        Text("这段内容太长，暂时无法发送。请改选更短的时间。")
                    } else if configured {
                        Text("仅发送预览的 \(selected.count) 句和编号\(labels ? "、标签" : "")，可能计费。录音、草稿和新字幕留在本机。")
                            .font(.footnote).foregroundStyle(Color(white: 0.34))
                        PillAction(label: "确认发送给 DeepSeek", symbol: "arrow.up", dark: true) {
                            send(selected, includeSpeakers: labels)
                        }
                        .accessibilityIdentifier("catchup.send")
                    } else {
                        Text("可以在本机看原句。使用 AI 前需设置个人密钥，设置后仍需确认发送。")
                            .font(.footnote).foregroundStyle(Color(white: 0.34))
                        PillAction(label: "设置 DeepSeek", symbol: "key", dark: true) { settings = true }
                            .accessibilityIdentifier("catchup.settings")
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .padding(.horizontal, 22).padding(.vertical, 10)
            }
        }
    }

    private var results: some View {
        let sources = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) })
        let groups: [(MeetingKind, String)] = [
            (.overview, "刚才的重点"), (.personal, "与我有关"), (.change, "有变化"),
            (.decision, "已确定"), (.action, "待办"), (.question, "待确认"),
            (.disagreement, "分歧"), (.topic, "讨论内容"), (.speaker, "各方发言")
        ]
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.0) { kind, title in
                    let points = result.filter { $0.kind == kind }
                    if !points.isEmpty {
                        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                            .padding(.top, 18)
                        ForEach(points) { point in
                            Text(verbatim: point.text)
                                .font(.system(size: size * scale))
                                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 9)
                                .accessibilityIdentifier("catchup.point")
                            let rows = point.sources.compactMap { sources[$0] }
                            DisclosureGroup {
                                ForEach(rows) { line in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text(DialogueClock.label(line.time)).monospacedDigit()
                                            Text(line.reviewRole)
                                        }
                                        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                                        Text(verbatim: line.text).font(.system(size: size * scale))
                                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.bottom, 12)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if let first = rows.first { Text(DialogueClock.label(first.time)).monospacedDigit() }
                                    Text("查看原句 · \(rows.count)")
                                }
                                .font(.footnote.weight(.medium)).foregroundStyle(Color(white: 0.33))
                                .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("catchup.source")
                        }
                        Divider()
                    }
                }
                Text("AI 可能有误，请核对原句。关闭后本次补看结果不保留。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 18)
            }
            .padding(.horizontal, 22)
        }
    }

    private func refresh() {
        guard task == nil else { return }
        initialSpeech = session.timeline.lines.last { $0.kind == .speech }
        window = CatchUpWindow(timeline: session.timeline, at: session.meter.duration)
        result = []
        failure = nil
        showRaw = false
    }

    private func send(_ approved: [TranscriptLine], includeSpeakers: Bool) {
        guard task == nil, scene == .active else { return }
        failure = nil
        task = Task { @MainActor in
            do {
                let points = try await DeepSeek.catchUp(for: approved, includeSpeakers: includeSpeakers)
                try Task.checkCancellation()
                guard !points.isEmpty else { throw DeepSeekFailure.malformed }
                result = points
                if scene == .active { CueFeedback.reviewFinished() }
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? DeepSeekFailure)?.errorDescription ?? "未能完成补看，请稍后重试。"
            }
            task = nil
        }
    }

    private func stop() {
        guard let pending = task else { return }
        pending.cancel()
        task = nil
        failure = "已停止等待。先前的请求可能已经送达，不会自动重发。"
    }
}

/// While reviewing the frozen selection, incoming words remain visible without
/// being added to the approved request. Avoid duplicating an unchanged caption.
private struct CatchUpLiveStrip: View {
    @ObservedObject var session: DialogueSession
    let previewing: Bool
    let initial: TranscriptLine?

    var body: some View {
        let latest = session.timeline.lines.last { $0.kind == .speech }
        let changed = latest?.id != initial?.id || latest?.text != initial?.text
        if !previewing || changed || !session.onAir {
            VStack(alignment: .leading, spacing: 5) {
                Text(session.onAir ? (session.recording ? "现场字幕 · 录音中" : "现场字幕 · 转写中") : session.status)
                    .font(.footnote.weight(.medium)).foregroundStyle(Color(white: 0.36))
                if let latest, !previewing || changed {
                    Text(verbatim: latest.text)
                        .font(.body.weight(.medium))
                        .lineLimit(2).truncationMode(.head)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22).padding(.vertical, 9)
            .background(Color(white: 0.956))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("catchup.live")
        }
    }
}
