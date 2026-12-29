import SwiftUI

/// The recognizer reads the current list only when a stream starts. Quick
/// replies share a defaults key with the composer so edits take effect at once.
@MainActor final class PersonalText: ObservableObject {
    enum Kind { case hotwords, replies }
    @Published private(set) var words = UserDefaults.standard.stringArray(forKey: HotwordTokens.defaultsKey) ?? []
    @Published private(set) var replies = QuickReplies.decode(UserDefaults.standard.data(forKey: QuickReplies.listKey) ?? QuickReplies.initial)

    func replace(_ items: [String], in kind: Kind) {
        switch kind {
        case .hotwords:
            words = items
            UserDefaults.standard.set(items, forKey: HotwordTokens.defaultsKey)
        case .replies:
            replies = items
            UserDefaults.standard.set(QuickReplies.encoded(items), forKey: QuickReplies.listKey)
        }
    }
}

struct PersonalTextList: View {
    let kind: PersonalText.Kind
    @ObservedObject var book: PersonalText
    let revealEditor: () -> Void
    @AppStorage(QuickReplies.instantKey) private var instant = false
    @State private var text = ""
    @State private var editing: Int?
    @State private var pending: String?
    @State private var confirmingReset = false
    @FocusState private var focused: Bool

    private var isWord: Bool { kind == .hotwords }
    private var items: [String] { isWord ? book.words : book.replies }
    private var maxLength: Int { isWord ? HotwordTokens.maxLength : QuickReplies.maxLength }
    private var limit: Int { isWord ? HotwordTokens.maxCount : QuickReplies.limit }
    private var cleaned: String { QuickReplies.clean(text) }
    private var prompt: String { isWord ? "例如  Alex" : "输入常用的回复" }
    private var error: String? {
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxLength { return "最多输入 \(maxLength) 个字符。" }
        if editing == nil && items.count >= limit { return "已达 \(limit) 条上限，移除一条后可以继续添加。" }
        if isWord && !HotwordTokens.supports(cleaned) {
            return "当前模型不支持这个写法。请用常用汉字、英文字母和空格，数字可写成汉字。"
        }
        if items.indices.contains(where: { $0 != editing && items[$0] == cleaned }) { return "已在列表中。" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isWord {
                Text("添加常用人名、地名或英文单词，让离线识别更容易选对词。下次开始或暂停后恢复收音时生效。")
                    .font(.callout).lineSpacing(4).foregroundStyle(Color(white: 0.32))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                PreferenceSwitch(symbol: "arrow.up.right", title: "点按直接展示",
                                 detail: instant ? "只展示所选短语，原草稿会保留。" : "点短语填入草稿，长按可直接展示。",
                                 identifier: "replies.instant", isOn: $instant)
            }

            HStack(alignment: .bottom, spacing: 9) {
                TextField(prompt, text: $text, prompt: Text(prompt)
                    .foregroundStyle(Color(white: 0.43)), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...3)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .focused($focused)
                    .padding(.horizontal, 13).padding(.vertical, 2)
                    .background(Color(white: 0.956), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.black.opacity(focused ? 0.53 : 0.085), lineWidth: 1))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel(isWord ? "输入热词" : "输入快捷回复")
                    .accessibilityIdentifier("personal.entry")
                Button(action: commit) {
                    Text(editing == nil ? "添加" : "保存").font(.body.weight(.semibold))
                        .foregroundStyle(canSave ? Color.white : Color(white: 0.39))
                        .padding(.horizontal, 17)
                        .frame(minHeight: 50)
                        .background(canSave ? Color(white: 0.06) : Color(white: 0.92),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .fixedSize(horizontal: true, vertical: false)
                .buttonStyle(CuePressStyle()).disabled(!canSave)
                .accessibilityIdentifier("personal.save")
            }
            .padding(.top, 18)
            .id("personalEditor")

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(error ?? (isWord ? "一次添加一个词，最多 \(maxLength) 个字符。" : "在输入框左边点「＋」使用。"))
                    .font(.footnote).foregroundStyle(Color(white: error == nil ? 0.36 : 0.1))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if editing != nil {
                    Button("取消", action: resetEntry)
                        .font(.callout.weight(.medium)).frame(minWidth: 44, minHeight: 44)
                }
            }.padding(.top, editing == nil ? 9 : 1)
            HStack {
                Text(isWord ? "我的热词" : "我的回复").font(.headline)
                Spacer()
                Text("\(items.count) / \(limit)").font(.footnote.monospacedDigit())
                    .foregroundStyle(Color(white: 0.39))
            }
            .padding(.top, 24).padding(.bottom, 11)
            Divider()
            if items.isEmpty {
                Text(isWord ? "还没有热词。可以先添加一个常被识别错的名字。" : "还没有快捷回复。添加一句试试。")
                    .font(.callout).foregroundStyle(Color(white: 0.39)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 22)
            }
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                row(item, index: index)
                Divider()
            }
            if !isWord && items != QuickReplies.defaults {
                Button("恢复默认回复") { confirmingReset = true }
                    .font(.callout.weight(.medium))
                    .frame(minHeight: 48)
                    .buttonStyle(CuePressStyle())
                    .padding(.top, 10)
            }
        }
        .alert("移除这条内容？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                if let i = items.firstIndex(of: item) {
                    if editing == i { resetEntry() }
                    else if let e = editing, e > i { editing = e - 1 }
                    book.replace(items.filter { $0 != item }, in: kind)
                }
            }
        } message: { item in Text(verbatim: item) }
        .alert("恢复默认回复？", isPresented: $confirmingReset) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) {
                resetEntry()
                book.replace(QuickReplies.defaults, in: kind)
            }
        } message: { Text("现有列表将替换为最初的三条快捷回复。") }
    }

    private var canSave: Bool { !cleaned.isEmpty && error == nil }

    private func commit() {
        guard canSave else { return }
        var updated = items
        if let i = editing, updated.indices.contains(i) { updated[i] = cleaned }
        else { updated.insert(cleaned, at: 0) }
        book.replace(updated, in: kind)
        resetEntry()
    }

    private func resetEntry() {
        editing = nil
        text = ""
        focused = false
    }

    private func startEditing(_ item: String) {
        guard let index = items.firstIndex(of: item) else { return }
        editing = index
        text = item
        revealEditor()
        focused = true
    }

    private func move(_ item: String, to index: Int) {
        var next = items
        guard let old = next.firstIndex(of: item), next.indices.contains(index) else { return }
        let selected = editing.flatMap { next.indices.contains($0) ? next[$0] : nil }
        next.insert(next.remove(at: old), at: index)
        editing = selected.flatMap { next.firstIndex(of: $0) }
        book.replace(next, in: kind)
    }

    private func row(_ item: String, index: Int) -> some View {
        HStack(spacing: 12) {
            Button { startEditing(item) } label: {
                Text(verbatim: item).font(.body.weight(editing == index ? .semibold : .regular))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading).padding(.vertical, 13)
                    .frame(maxWidth: .infinity, minHeight: 57, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CuePressStyle())
            .accessibilityHint("编辑")
            Menu {
                Button { startEditing(item) } label: { Label("编辑", systemImage: "pencil") }
                if !isWord {
                    if index > 0 {
                        Button { move(item, to: 0) } label: { Label("置顶", systemImage: "arrow.up.to.line") }
                        if index > 1 { Button { move(item, to: index-1) } label: { Label("上移", systemImage: "arrow.up") } }
                    }
                    if index+1 < items.count {
                        Button { move(item, to: index+1) } label: { Label("下移", systemImage: "arrow.down") }
                    }
                }
                Button(role: .destructive) { pending = item } label: { Label("移除", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").font(.body.bold())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain)
            .accessibilityLabel(Text("更多操作，") + Text(verbatim: item))
            .accessibilityIdentifier("personal.more.\(index)")
        }
    }
}

struct QuickReplyStrip: View {
    let edit: () -> Void
    let insert: (String) -> Void
    let show: (String) -> Void
    @AppStorage(QuickReplies.listKey) private var encoded = QuickReplies.initial
    @AppStorage(QuickReplies.instantKey) private var instant = false

    var body: some View {
        let replies = QuickReplies.decode(encoded)
        HStack(spacing: 4) {
            if replies.isEmpty {
                Button(action: edit) {
                    Label("添加快捷回复", systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("quick.edit")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(Array(replies.enumerated()), id: \.element) { index, phrase in
                            Button { if instant { show(phrase) } else { insert(phrase) } } label: {
                                HStack(spacing: 5) {
                                    if instant { Image(systemName: "arrow.up.right").font(.caption2).accessibilityHidden(true) }
                                    Text(verbatim: phrase).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 13).padding(.vertical, 6)
                                .frame(minHeight: 38)
                                .background(Color(white: 0.943), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityHint(instant ? "只展示这条回复，保留原草稿" : "添加到草稿")
                            .accessibilityIdentifier("quick.item.\(index)")
                            .contextMenu {
                                Button { show(phrase) } label: { Label("直接展示", systemImage: "arrow.up.right") }
                                Button { insert(phrase) } label: { Label("填入草稿", systemImage: "pencil") }
                            } preview: {
                                Text(verbatim: phrase).font(.title3).frame(maxWidth: 260).padding()
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                Button(action: edit) {
                    Image(systemName: "slider.horizontal.3").font(.body)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("管理快捷回复").accessibilityIdentifier("quick.edit")
            }
        }
    }
}
