import SwiftUI

struct SettingsView: View {
    var openDeepSeek = false
    @AppStorage(SpeakerMode.key) private var multi = false
    var openReplies = false
    @StateObject private var book = PersonalText()
    @AppStorage(CaptionLayout.setting) private var smartBreaks = true
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    private enum Page: String, Hashable {
        case key = "DeepSeek", privacy = "录音与隐私", about = "关于会意"
        case words = "个人热词", replies = "快捷回复"
    }
    @State private var path: [Page] = []
    @State private var hasKey = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("captionScale") private var captionScale: Double = 1.0
    @AppStorage("reduceWave") private var reduceWave = false

    @AppStorage(HapticPreference.key) private var haptics = true

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if openDeepSeek { detail(.key) }
                else if openReplies { detail(.replies) }
                else { home }
            }
            .navigationDestination(for: Page.self) { detail($0) }
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.light)
        .tint(.black)
        .onAppear { hasKey = DeepSeek.hasKey() }
    }

    private var home: some View {
        VStack(spacing: 0) {
            HStack {
                Text("设置")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Text("完成")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Color(white: 0.065), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityIdentifier("settings.done")
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .padding(.horizontal, 22)
            .padding(.top, 22).padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ConversationSample(scale: captionScale)
                    SizeSelector(value: $captionScale, reduced: reduceWave)
                        .padding(.top, 16)
                    PreferenceSwitch(symbol: "person.2", title: "实时多人 · 实验",
                                     detail: "与首页「多人」同步。字幕先出现，再尝试标出说话人。轻点标签可更正。",
                                     identifier: "settings.multispeaker", isOn: $multi)
                        .padding(.vertical, 12)
                    Divider().padding(.leading, 40)
                    PreferenceSwitch(symbol: "text.alignleft", title: "智能断句",
                                     detail: "按标点和语意分段，保留原文。",
                                     identifier: "settings.breaks", isOn: $smartBreaks)
                    Divider().padding(.leading, 40)
                    PreferenceSwitch(symbol: "waveform", title: "减少动态效果",
                                     detail: systemReduced ? "系统已减少动画，仍显示音量。" : "保留音量变化，减少动画。",
                                     identifier: "settings.reduceMotion", isOn: $reduceWave)
                    Divider().padding(.leading, 40)
                    PreferenceSwitch(symbol: "hand.tap", title: "触感反馈",
                                     detail: "收音、标记和复盘完成时轻震，意外中断时连震两下。",
                                     identifier: "settings.haptics", isOn: $haptics)
                        .onChange(of: haptics) { _, enabled in CueFeedback.preferenceChanged(enabled) }
                    Divider()
                    link(.words, icon: "text.book.closed", title: "个人热词",
                         value: book.words.isEmpty ? "添加" : "\(book.words.count) 个", id: "hotwords")
                    Divider().padding(.leading, 40)
                    link(.replies, icon: "text.bubble", title: "快捷回复",
                         value: "\(book.replies.count) 条", id: "replies")
                    Divider()
                    link(.key, icon: "sparkles", title: "DeepSeek",
                         value: hasKey ? "已存密钥" : "未设置", id: "deepseek")
                    Divider().padding(.leading, 40)
                    link(.privacy, icon: "lock", title: "录音与隐私", id: "privacy")
                    Divider().padding(.leading, 40)
                    link(.about, icon: "info.circle", title: "关于会意", value: appVersion, id: "about")
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(.white)
    }

    private func link(_ page: Page, icon: String, title: String, value: String? = nil, id: String) -> some View {
        Button { path.append(page) } label: {
            HStack(spacing: 12) {
                SettingsIcon(symbol: icon)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(title).font(.body.weight(.medium)).fixedSize()
                        Spacer(minLength: 0)
                        if let value { Text(value).font(.subheadline).foregroundStyle(Color(white: 0.36)).fixedSize() }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.body.weight(.medium))
                        if let value { Text(value).font(.subheadline).foregroundStyle(Color(white: 0.36)) }
                    }.fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(white: 0.49)).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 12)
            .frame(minHeight: 65)
            .contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value ?? ""))
        .accessibilityIdentifier("settings." + id)
    }

    private func detail(_ page: Page) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    if path.isEmpty { dismiss() } else { path.removeLast() }
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityLabel((openDeepSeek || openReplies) ? "关闭" : "返回设置")
                .accessibilityIdentifier("settings.back")
                Text(page.rawValue)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
            .padding(.horizontal, 11).padding(.top, 15).padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        switch page {
                        case .words: PersonalTextList(kind: .hotwords, book: book) { proxy.scrollTo("personalEditor", anchor: .top) }
                        case .replies: PersonalTextList(kind: .replies, book: book) { proxy.scrollTo("personalEditor", anchor: .top) }
                        case .key: PersonalKeyEditor(hasKey: $hasKey)
                        case .privacy: PrivacyGuide()
                        case .about: AboutCue(version: appVersion)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(.white)
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityAction(.escape) {
            if path.isEmpty { dismiss() } else { path.removeLast() }
        }
    }
}

private struct SettingsIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .regular))
            .frame(width: 28)
            .accessibilityHidden(true)
    }
}

/// This sample never reads the conversation. It shares the real reply shape,
/// type metrics and user scale so that changes match the full-width live view.
private struct ConversationSample: View {
    let scale: Double
    @ScaledMetric(relativeTo: .title) private var latestSize: CGFloat = 31
    @ScaledMetric(relativeTo: .title2) private var oldSize: CGFloat = 22
    private static let answer = TranscriptLine(kind: .reply, text: "好，前台见。", time: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "mic").font(.system(size: 12, weight: .medium))
                Text("对方")
                Spacer()
                Text("对话预览")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color(white: 0.37))
            // Keep all three controls in the same place while the user compares sizes.
            ZStack(alignment: .leading) {
                exchange(1.32).hidden().accessibilityHidden(true)
                exchange(scale)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 17)
        .background(Color(white: 0.977), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.black.opacity(0.065), lineWidth: 0.75))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("对话预览。对方说，下午三点半，在一楼见吧。我的回复，好，前台见。")
    }

    private func exchange(_ scale: Double) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("""
                下午 3 点半，
                在一楼见吧。
                """)
                .font(.system(size: latestSize * 0.94 * scale, weight: .semibold))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ReplyBubble(line: Self.answer, fontSize: oldSize * 0.90 * scale)
                .padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct SizeSelector: View {
    @Binding var value: Double
    let reduced: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.dynamicTypeSize) private var size
    @Namespace private var selection

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        VStack(alignment: .leading, spacing: 10) {
            Text("对话字号").font(.body.weight(.semibold)).accessibilityAddTraits(.isHeader)
            layout {
                choice("标准", scale: 1, font: .subheadline, id: "standard")
                choice("大", scale: 1.16, font: .body, id: "large")
                choice("更大", scale: 1.32, font: .title3, id: "larger")
            }
            .padding(4)
            .background(Color(white: 0.94), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .animation(systemReduced || reduced ? nil : .snappy(duration: 0.16, extraBounce: 0), value: value)
        }
    }
    private func choice(_ label: String, scale: Double, font: Font, id: String) -> some View {
        let chosen = value == scale
        return Button {
            if !chosen { value = scale }
        } label: {
            Text(label)
                .font(font.weight(chosen ? .semibold : .medium))
                .foregroundStyle(chosen ? .white : .black)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    if chosen {
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(Color(white: 0.07)).matchedGeometryEffect(id: "size", in: selection)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityLabel("对话字号，" + label)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("settings.size." + id)
    }
}

struct PreferenceSwitch: View {
    let symbol: String
    let title: String
    let detail: String
    let identifier: String
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("reduceWave") private var appReduced = false

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(symbol: symbol)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.medium))
                    Text(detail)
                        .font(.footnote).foregroundStyle(Color(white: 0.38))
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Capsule()
                    .fill(isOn ? Color(white: 0.07) : Color(white: 0.82))
                    .overlay(Capsule().strokeBorder(Color.black.opacity(contrast == .increased ? 0.62 : 0.09)))
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle().fill(.white).padding(3)
                    }
                    .frame(width: 48, height: 29)
                    .animation(systemReduced || appReduced ? nil : .spring(duration: 0.18, bounce: 0), value: isOn)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .accessibilityHint(Text(detail))
        .accessibilityIdentifier(identifier)
    }
}

/// The text stays visible even when the user disables animation.
struct GenerationStatus: View {
    let title: String
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.scenePhase) private var phase
    @AppStorage("reduceWave") private var appReduced = false

    var body: some View {
        HStack(spacing: 12) {
            if systemReduced || appReduced || phase != .active {
                star
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                    let progress = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2) / 3.2
                    star.rotationEffect(.degrees(progress * 360))
                }
            }
            Text(title)
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, minHeight: 52)
    }

    private var star: some View {
        Image(systemName: "sparkles")
            .font(.title3)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }
}

private struct InfoNote: View {
    let icon: String
    let title: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            SettingsIcon(symbol: icon).padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.body.weight(.semibold))
                Text(text)
                    .font(.callout).lineSpacing(4)
                    .foregroundStyle(Color(white: 0.32))
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PrivacyGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            InfoNote(icon: "waveform", title: "只转写",
                     text: "语音在这部 iPhone 上转成文字。只转写时不保存原声，结束并清空后无法找回临时字幕。")
            Divider()
            InfoNote(icon: "iphone", title: "切换应用和锁屏",
                     text: "转写开始后，切换应用或锁屏仍会收音。已开启的录音也会继续。要停止，请点暂停或结束。多任务预览可能显示字幕、草稿和记录。")
            Divider()
            InfoNote(icon: "person.2", title: "实时多人 · 实验",
                     text: "说话人字母只在本次分析中使用，重新开启后会重新分配。不会保存声纹。快速插话、抢话和噪声可能让标签出错，请轻点标签更正。")
            Divider()
            InfoNote(icon: "record.circle", title: "录音并转写",
                     text: "先告知对方并征得同意。点「结束」后，可以保留录音和文字、仅保留文字，或全部丢弃。未展示的草稿不会存入记录。")
            Divider()
            InfoNote(icon: "arrow.counterclockwise", title: "异常退出后",
                     text: "录音时，会在本机临时保存已写入的声音和文字。重新打开后可恢复或丢弃，末尾可能不完整。只转写和未展示的草稿不会进入恢复文件。")
            Divider()
            InfoNote(icon: "iphone", title: "本机记录",
                     text: "记录仅存本机，不包含在 iCloud 云备份中。你可以在对话记录里单独删除录音。卸载会意也会删除本机记录。")
            Divider()
            InfoNote(icon: "sparkles", title: "发送给 DeepSeek 的内容",
                     text: "复盘或补看只在你确认后发送预览的文字和句子编号，说话人标签可选。长会议会分段发送，再提交各段生成的要点进行合并。原声和未展示的草稿不会上传。")
        }
    }
}

private struct AboutCue: View {
    let version: String
    var body: some View {
        VStack(spacing: 0) {
            QuoteGlyph()
                .foregroundStyle(.white)
                .scaleEffect(0.61)
                .frame(width: 84, height: 84)
                .background(Color(white: 0.06), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                .padding(.top, 22)
            Text("会意").font(.title.bold()).padding(.top, 15)
            Text("看懂彼此。").font(.body).foregroundStyle(Color(white: 0.36)).padding(.top, 4)
            Text("版本 " + version).font(.footnote).foregroundStyle(Color(white: 0.36)).padding(.top, 12)
            Divider().padding(.vertical, 29)
            InfoNote(icon: "waveform", title: "离线识别",
                     text: "日常和多人都支持普通话与英语混说，无需切换语言。转写模型随 App 安装，离线即可使用。")
            InfoNote(icon: "cpu", title: "X-ASR · 960 ms",
                     text: "960 毫秒是模型每次处理的音频长度。实际出字时间会随说话节奏和设备状态变化。")
                .padding(.top, 24)
            InfoNote(icon: "person.2", title: "LS-EEND · DIHARD II",
                     text: "实时多人默认关闭。开启后使用本机 Core ML 分析，可能增加耗电。声学模型约 44.6 MB。")
                .padding(.top, 24)
        }
    }
}

private struct PersonalKeyEditor: View {
    @Binding var hasKey: Bool
    @Environment(\.scenePhase) private var phase
    @State private var entry = ""
    @State private var notice: String?
    @State private var deleteWarning = false
    @FocusState private var entering: Bool

    private var canSave: Bool {
        phase == .active && !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: hasKey ? "checkmark.circle.fill" : "key")
                    .accessibilityHidden(true)
                Text(hasKey ? "已存入本机钥匙串" : "未设置密钥")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Text(hasKey ? "已有密钥不会显示。保存新密钥后才会替换。" : "设置后可以获取回复建议和 AI 复盘。离线转写和录音无需设置。")
                .font(.callout).lineSpacing(4).foregroundStyle(Color(white: 0.33))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 7).padding(.bottom, 26)
            Text(hasKey ? "新的 API Key" : "个人 API Key").font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                Image(systemName: "lock").font(.body).foregroundStyle(Color(white: 0.36)).accessibilityHidden(true)
                let placeholder = hasKey ? "输入新密钥" : "输入或粘贴密钥"
                SecureField(placeholder, text: $entry,
                            prompt: Text(placeholder).foregroundStyle(Color(white: 0.42)))
                    .focused($entering)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.asciiCapable)
                    #endif
                    .submitLabel(.done)
                    .onSubmit { entering = false }
                    .frame(minHeight: 50)
                    .opacity(phase == .active ? 1 : 0)
                    .accessibilityIdentifier("settings.key.entry")
                    .privacySensitive()
                if !entry.isEmpty {
                    Button { entry = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color(white: 0.36))
                            .frame(width: 44, height: 44)
                    }.buttonStyle(CuePressStyle()).accessibilityLabel("清空输入")
                }
            }
            .padding(.leading, 14).padding(.trailing, 5)
            .background(Color(white: 0.965), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.black.opacity(entering ? 0.7 : 0.13), lineWidth: 1))
            .padding(.top, 9)
            .onChange(of: entry) { _, next in if !next.isEmpty { notice = nil } }

            Button(action: save) {
                Text(hasKey ? "替换密钥" : "保存到本机")
                    .font(.headline)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(canSave ? Color.white : Color(white: 0.42))
                    .background(canSave ? Color(white: 0.065) : Color(white: 0.92),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(CuePressStyle())
            .disabled(!canSave)
            .accessibilityIdentifier("settings.key.save")
            .padding(.top, 12)
            Text(notice ?? "保存时只检查格式，不联网验证。密钥不会随记录备份。")
                .font(.footnote.weight(notice == nil ? .regular : .medium))
                .lineSpacing(3)
                .foregroundStyle(Color(white: notice == nil ? 0.35 : 0.08))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 11)
            if hasKey {
                Button {
                    entering = false
                    deleteWarning = true
                } label: {
                    Label("移除本机密钥", systemImage: "trash")
                        .font(.callout.weight(.medium))
                        .frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityIdentifier("settings.key.delete")
                .padding(.top, 8)
                .alert("从本机移除密钥？", isPresented: $deleteWarning) {
                    Button("取消", role: .cancel) {}
                    Button("移除密钥", role: .destructive) { remove() }
                } message: {
                    Text("不会注销平台上的密钥，也不会删除记录或影响离线转写。")
                }
            }
            Divider().padding(.vertical, 23)
            InfoNote(icon: "hand.raised", title: "确认发送后才联网",
                     text: "回复建议、复盘和补看会使用个人密钥。复盘与补看只发确认过的原句、编号和可选标签。长会议合并会再发送分段要点。每次请求可能产生 API 费用。")
        }
        .onChange(of: phase) { _, next in
            if next == .background { entry = ""; entering = false }
        }
        .onDisappear { entry = ""; entering = false }
    }

    private func save() {
        guard phase == .active else { return }
        entering = false
        do {
            try DeepSeek.setKey(entry)
            entry = ""
            hasKey = true
            notice = "已保存。首次调用时才会向平台验证。"
        } catch { notice = error.localizedDescription }
    }

    private func remove() {
        guard phase == .active else { return }
        do {
            try DeepSeek.clearKey()
            entry = ""
            hasKey = false
            notice = "本机密钥已移除。"
        } catch { notice = error.localizedDescription }
    }
}

/// A frozen copy of the caption prevents a live update from changing what a tap transmits.
struct ReplySuggestionsView: View {
    let text: String
    @Binding var draft: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @AppStorage("reduceWave") private var appReduced = false
    @AppStorage("captionScale") private var captionScale: Double = 1.0
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 19
    @State private var source: String?
    @State private var hasKey = false
    @State private var settingsOpen = false
    @State private var task: Task<Void, Never>?
    @State private var suggestions: [String] = []
    @State private var revealed = false
    @State private var pending: String?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let pending {
                        Text("当前草稿").font(.headline)
                        quote(draft)
                        Text("选中的建议").font(.headline)
                        quote(pending)
                        Button {
                            let separator = draft.isEmpty || draft.last?.isWhitespace == true ? "" : " "
                            apply(draft + separator + pending)
                        } label: {
                            HistoryActionLabel(title: "接在草稿后面", symbol: "plus", filled: true)
                        }
                        Button { apply(pending) } label: {
                            HistoryActionLabel(title: "替换草稿", symbol: "arrow.triangle.2.circlepath")
                        }
                        Button("保留草稿，重新选") { self.pending = nil }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else if !suggestions.isEmpty {
                        choices
                    } else if let source, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        preview(source)
                    } else {
                        Text("还没有可用字幕。等对方说完一句后再试。")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .buttonStyle(.plain)
                .padding(20)
            }
            .id(pending != nil ? 2 : suggestions.isEmpty ? 0 : 1)
            .navigationTitle(pending != nil ? "怎么放进草稿？" : suggestions.isEmpty ? "帮我回复" : "回复建议")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(task == nil ? "关闭" : "停止等待") {
                        task?.cancel()
                        dismiss()
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
            }
            .sheet(isPresented: $settingsOpen, onDismiss: { hasKey = DeepSeek.hasKey() }) {
                SettingsView(openDeepSeek: true)
            }
        }
        .tint(.primary)
        .onAppear {
            if source == nil { source = text }
            hasKey = DeepSeek.hasKey()
        }
        .onDisappear { task?.cancel() }
        .onChange(of: phase) { _, next in
            if next == .background, task != nil {
                task?.cancel()
                task = nil
                failure = "已停止等待。请求可能已送达，不会自动重发。"
            }
        }
    }

    private func quote(_ value: String) -> some View {
        Text(verbatim: value)
            .font(.system(size: size * captionScale, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
            .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 17))
    }

    @ViewBuilder private func preview(_ value: String) -> some View {
        Text("准备发送的原句").font(.headline)
        quote(value)
        Text("只有上面这句会发送给 DeepSeek，可能产生 API 费用。不会发送你的草稿、原声或其他对话。")
            .foregroundStyle(.secondary).font(.callout)
        if let failure {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.medium))
        }
        if task != nil {
            GenerationStatus(title: "正在生成回复建议…")
        } else {
            if hasKey {
                Button { send(value) } label: {
                    HistoryActionLabel(title: "确认发送给 DeepSeek", symbol: "sparkles", filled: true)
                }
            }
            if !hasKey || failure != nil {
                Button { settingsOpen = true } label: {
                    HistoryActionLabel(title: "设置 DeepSeek", symbol: "key", filled: !hasKey)
                }
            }
        }
    }

    @ViewBuilder private var choices: some View {
        Text("点选后可以继续编辑。只有你点展示按钮，对方才会看到回复。")
            .foregroundStyle(.secondary).font(.callout)
        ForEach(Array(suggestions.enumerated()), id: \.offset) { index, item in
            Button {
                if draft.isEmpty { apply(item) }
                else { pending = item }
            } label: {
                HStack(spacing: 12) {
                    Text(verbatim: item)
                        .font(.system(size: size * captionScale, weight: .medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "pencil").accessibilityHidden(true)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .opacity(systemReduced || appReduced || revealed ? 1 : 0)
            .animation(systemReduced || appReduced ? nil : .easeOut(duration: 0.20).delay(Double(index) * 0.075),
                       value: revealed)
            Divider()
        }
        .onAppear { revealed = true }
    }

    private func apply(_ text: String) {
        draft = text
        dismiss()
    }

    private func send(_ value: String) {
        guard phase == .active, hasKey, task == nil else { return }
        failure = nil
        task = Task { @MainActor in
            do {
                try Task.checkCancellation()
                let result = try await DeepSeek.suggestions(for: value)
                try Task.checkCancellation()
                suggestions = result
                task = nil
            } catch {
                guard !Task.isCancelled else { return }
                task = nil
                failure = error is DeepSeekFailure ? error.localizedDescription : "请求未成功，请稍后重试。"
            }
        }
    }
}
