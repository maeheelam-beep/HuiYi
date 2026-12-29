import SwiftUI

extension Conversation {
    // Keep the preview, pending count and initial review mode in sync.
    var prefersMeeting: Bool {
        guard let meeting else { return false }
        return summary.isEmpty || meeting.created >= (reviewCreated ?? .distantPast)
    }
}

enum HistoryLabels {
    static func date(_ value: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(value) { return "今天" }
        if calendar.isDateInYesterday(value) { return "昨天" }
        return value.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day())
    }

    static func line(_ value: TranscriptLine) -> String {
        switch value.kind {
        case .speech: return value.groupMode == true ? value.speakerTitle : "现场转写"
        case .reply: return "我展示的回复"
        case .gap: return "中断"
        }
    }
}

struct HistoryActionLabel: View {
    let title: String
    let symbol: String
    var filled = false

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(filled ? Color.white : Color.primary)
            .background(filled ? Color.black : Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(.gray.opacity(filled ? 0.42 : 0)))
            .contentShape(Rectangle())
    }
}

/// Keep the back target and title aligned across both levels of the sheet.
struct HistoryHeader<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .frame(minHeight: 48)
            .padding(.leading, 8).padding(.trailing, 12)
            .padding(.top, 16).padding(.bottom, 8)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

struct HistoryBack: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left").font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 46).contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityLabel(label)
    }
}

struct HistoryMoreIcon: View {
    var body: some View {
        Image(systemName: "ellipsis").font(.system(size: 21, weight: .bold))
            .frame(width: 44, height: 46).contentShape(Rectangle())
    }
}

struct HistoryView: View {
    @ObservedObject var store: ArchiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var showingSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reduceWave") private var reduced = false
    @State private var query = ""
    @State private var searchOpen = false
    @State private var filter: Filter = .all
    @FocusState private var searching: Bool

    private enum Filter: String, CaseIterable {
        case all = "全部记录", audio = "有录音", marked = "有标记"
    }

    private struct Destination: Hashable {
        var id: UUID
        var lineID: UUID?
    }

    private struct Row: Identifiable {
        let item: Conversation
        let match: TranscriptLine?
        var id: UUID { item.id }
    }

    private struct Day: Identifiable {
        let id: Date
        var rows: [Row]
    }

    private var results: [Day] {
        let token = searchToken
        var days: [Day] = []
        let calendar = Calendar.current
        for item in store.items.sorted(by: { $0.created > $1.created }) {
            if filter == .audio && store.audioURL(for: item) == nil { continue }
            if filter == .marked && !item.lines.contains(where: \.isMarked) { continue }
            let match = token.isEmpty ? nil : item.lines.first { $0.text.localizedStandardContains(token) }
            guard token.isEmpty || match != nil || item.title.localizedStandardContains(token) else { continue }
            let day = calendar.startOfDay(for: item.created)
            if days.last?.id != day { days.append(Day(id: day, rows: [])) }
            days[days.count - 1].rows.append(Row(item: item, match: match))
        }
        return days
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if !store.recoveries.isEmpty && !searchOpen {
                    RecoveryNotice(store: store)
                        .padding(.horizontal, 22)
                }
                if let issue = store.problem {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .font(.callout.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22).padding(.vertical, 10)
                }
                let days = results
                if days.isEmpty {
                    empty
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(days) { day in
                                Text(HistoryLabels.date(day.id))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color(white: 0.4))
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.top, day.id == days.first?.id ? 14 : 26)
                                    .padding(.bottom, 2)
                                ForEach(day.rows) { row in
                                    if day.rows.first?.id != row.id { Divider().opacity(0.68) }
                                    NavigationLink(value: Destination(id: row.id, lineID: row.match?.id)) {
                                        HistoryListRow(item: row.item, match: row.match,
                                                       audioAvailable: store.audioURL(for: row.item) != nil,
                                                       token: searchToken)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("history.row")
                                }
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.bottom, 28)
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .scrollBounceBehavior(.basedOnSize)
                    .id(ListState(token: searchToken, filter: filter))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(.white)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Destination.self) { route in
                HistoryDetail(store: store, id: route.id, initialLine: route.lineID)
            }
            .sheet(isPresented: $showingSettings) { SettingsView() }
        }
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.light)
        .tint(.black)
    }

    private struct ListState: Hashable {
        let token: String
        let filter: Filter
    }

    private var searchToken: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var header: some View {
        HistoryHeader {
            if searchOpen {
                search
            } else {
                HistoryBack(label: "回到对话") { dismiss() }
                    .accessibilityIdentifier("history.close")
                if filter == .all {
                    Text("对话记录")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .padding(.leading, 3)
                } else {
                    Button { filter = .all } label: {
                        HStack(spacing: 6) {
                            Text(filter.rawValue).font(.headline)
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline).foregroundStyle(Color(white: 0.46))
                        }
                        .padding(.horizontal, 4).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(CuePressStyle())
                    .accessibilityLabel("清除筛选，" + filter.rawValue)
                    .accessibilityIdentifier("history.reset")
                }
                Spacer(minLength: 3)
                if !store.items.isEmpty {
                    Button {
                        searchOpen = true
                        searching = true
                    } label: {
                        Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium))
                            .frame(width: 44, height: 46).contentShape(Rectangle())
                    }
                    .buttonStyle(CuePressStyle())
                    .accessibilityLabel("搜索对话")
                    .accessibilityIdentifier("history.search")
                }
                menu
            }
        }
        .animation(reduceMotion || reduced ? nil : .easeOut(duration: 0.14), value: searchOpen)
    }

    private var menu: some View {
        Menu {
            if !store.items.isEmpty {
                Section("筛选") {
                    ForEach(Filter.allCases, id: \.self) { choice in
                        Button {
                            filter = choice
                        } label: {
                            if choice == filter {
                                Label(choice.rawValue, systemImage: "checkmark")
                            } else {
                                Text(choice.rawValue)
                            }
                        }
                    }
                }
            }
            Button { showingSettings = true } label: {
                Label("设置", systemImage: "slider.horizontal.3")
            }
        } label: {
            HistoryMoreIcon()
        }
        .menuStyle(.button).buttonStyle(.plain)
        .accessibilityLabel("筛选和设置")
        .accessibilityIdentifier("history.menu")
    }

    private var search: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color(white: 0.36))
                TextField(filter == .all ? "搜索对话内容" : "搜索" + filter.rawValue + "的对话", text: $query)
                    .textFieldStyle(.plain).submitLabel(.search)
                    .autocorrectionDisabled()
                    .focused($searching)
                    .onSubmit { searching = false }
                    .accessibilityIdentifier("history.field")
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }
            .padding(.leading, 13).padding(.trailing, 2)
            .frame(minHeight: 44)
            .background(Color(white: 0.95), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            Button("取消") {
                searching = false
                query = ""
                searchOpen = false
            }
            .font(.body.weight(.medium))
            .frame(minWidth: 44, minHeight: 44)
            .fixedSize(horizontal: true, vertical: false)
            .buttonStyle(CuePressStyle())
            .accessibilityIdentifier("history.cancel")
        }
        .padding(.leading, 11).padding(.trailing, 5)
    }

    @ViewBuilder private var empty: some View {
        let noHistory = store.items.isEmpty
        if noHistory && !store.recoveries.isEmpty {
            Spacer(minLength: 0)
        } else {
            VStack(spacing: 9) {
                if noHistory {
                    QuoteGlyph()
                        .scaleEffect(0.58)
                        .foregroundStyle(Color(white: 0.74))
                        .accessibilityHidden(true)
                }
                Text(noHistory ? "还没有记录" : "没有匹配的记录")
                    .font(.title3.weight(.semibold))
                Text(noHistory ? "保存过的对话会显示在这里。" :
                        filter == .all ? "试试其他关键词。" : "可以换个关键词，或清除筛选。")
                    .font(.callout)
                    .foregroundStyle(Color(white: 0.37))
                if filter != .all {
                    Button("查看全部记录") {
                        filter = .all
                        searchOpen = false
                        searching = false
                        query = ""
                    }
                    .font(.callout.bold()).frame(minHeight: 44)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 22)
            .padding(.bottom, searchOpen ? 0 : 68)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct HistoryListRow: View {
    let item: Conversation
    let match: TranscriptLine?
    let audioAvailable: Bool
    let token: String
    @Environment(\.dynamicTypeSize) private var textSize

    // An ordinary record uses its first line as its title. Only show a second
    // excerpt when it contributes a different search match or a saved review.
    private var snippet: Text? {
        if !token.isEmpty {
            guard !item.title.localizedStandardContains(token), let match,
                  let range = match.text.localizedStandardRange(of: token) else { return nil }
            let prefix = match.text[..<range.lowerBound]
            let suffix = match.text[range.upperBound...]
            let begin = (prefix.count > 7 ? "…" : "") + String(prefix.suffix(7))
            return Text(verbatim: begin)
                + Text(verbatim: String(match.text[range])).bold().foregroundColor(.black)
                + Text(verbatim: String(suffix.prefix(90)))
        }
        let text = item.prefersMeeting
            ? item.meeting?.points.first(where: { $0.kind == .overview })?.text
            : item.summary.first(where: { $0.kind == .overview })?.text
        guard let text, text != item.title else { return nil }
        return Text(Image(systemName: item.prefersMeeting ? "doc.text" : "sparkles"))
            + Text(verbatim: "  " + text)
    }

    var body: some View {
        let marked = item.lines.filter(\.isMarked).count
        let pending = item.prefersMeeting
            ? (item.meeting?.points.filter { $0.kind == .action && $0.completed != true }.count ?? 0)
            : item.summary.filter { $0.kind == .action && $0.completed != true }.count
        let titleLayout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return VStack(alignment: .leading, spacing: 6) {
            titleLayout {
                Text(verbatim: item.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(item.created, style: .time)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Color(white: 0.38))
                    .fixedSize()
            }
            if let snippet {
                snippet.font(.subheadline)
                    .foregroundStyle(Color(white: 0.34))
                    .lineLimit(textSize.isAccessibilitySize ? nil : token.isEmpty ? 1 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                Label(DialogueClock.label(item.duration), systemImage: audioAvailable ? "waveform" : "doc.plaintext")
                    .monospacedDigit()
                    .accessibilityLabel((audioAvailable ? "有录音，时长 " : "仅文字，时长 ") + DialogueClock.label(item.duration))
                if marked > 0 {
                    Label(String(marked), systemImage: "bookmark.fill")
                        .accessibilityLabel("\(marked) 条标记")
                }
                if pending > 0 {
                    Label("待办 \(pending)", systemImage: "checklist")
                }
            }
            .font(.footnote)
            .foregroundStyle(Color(white: 0.37))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
