import SwiftUI

private extension ReviewKind {
    var title: String {
        switch self {
        case .overview: return "一句话总结"
        case .speaker: return "各方发言"
        case .fact: return "重要细节"
        case .agreement: return "双方约定"
        case .action: return "待办"
        case .question: return "待确认"
        }
    }
}

private extension MeetingKind {
    var sectionName: String {
        switch self {
        case .overview: return "会议概览"
        case .topic: return "议题回顾"
        case .decision: return "最终决策"
        case .change: return "会议变更"
        case .personal: return "与我有关"
        case .action: return "待办"
        case .speaker: return "各方观点"
        case .disagreement: return "分歧"
        case .question: return "待确认"
        }
    }
}

/// The AI supplies source IDs. Resolve times and speakers from the local conversation.
struct HistorySummaryView: View {
    let item: Conversation
    @Binding var meeting: Bool
    let configured: Bool
    let jump: (TranscriptLine) -> Void
    let request: () -> Void
    let toggle: (UUID) -> Void
    @AppStorage("captionScale") private var scale = 1.0
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 18
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @AppStorage("reduceWave") private var reduced = false
    @Namespace private var modeIndicator
    @State private var expandedSummary = false
    @State private var openTopics: Set<UUID> = []
    @State private var openReferences: Set<UUID> = []

    private var hasText: Bool {
        item.lines.contains { $0.kind != .gap && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var primaryTitle: String {
        if !configured { return "设置 DeepSeek" }
        if meeting { return item.meeting == nil ? "选择会议内容" : "重新选择会议内容" }
        return item.summary.isEmpty ? "选择复盘内容" : "重新选择内容"
    }

    private var hasResult: Bool {
        meeting ? item.meeting != nil : !item.summary.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 0) {
                mode("日常复盘", minutes: false)
                mode("会议纪要", minutes: true)
            }
            .background(Color(white: 0.95), in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: dynamicType.isAccessibilitySize ? .infinity : 248)
            .frame(maxWidth: .infinity)
            .animation(systemReduced || reduced ? nil : .easeOut(duration: 0.16), value: meeting)
            if !hasText && !hasResult {
                Label("没有可复盘的文字", systemImage: "text.alignleft").font(.headline)
                Text("这条记录没有字幕或展示过的回复。录音不会发给 DeepSeek。")
                    .font(.body).foregroundStyle(.secondary)
            } else {
                if meeting, let report = item.meeting {
                    minutes(report)
                } else if !hasResult {
                    introduction
                } else {
                    results
                }
                if hasText {
                    if !meeting && hasResult {
                        Button(action: request) {
                            Label(primaryTitle, systemImage: configured ? "arrow.clockwise" : "key")
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(CuePressStyle())
                        .accessibilityIdentifier("review.request")
                    } else {
                        Button(action: request) {
                            HistoryActionLabel(title: primaryTitle, symbol: configured ? "sparkles" : "key", filled: true)
                        }
                        .buttonStyle(CuePressStyle())
                        .accessibilityIdentifier("review.request")
                        Text(configured
                             ? "先预览再发送。录音和未展示的草稿留在本机。"
                             : "需要个人 API 密钥。设置后仍须选择并确认发送，不会自动请求。")
                            .font(.footnote).foregroundStyle(Color(white: 0.37))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .onChange(of: item.reviewCreated) { _, _ in expandedSummary = false }
        .onChange(of: item.meeting?.created) { _, _ in
            openTopics.removeAll()
            openReferences.removeAll()
        }
    }

    private func mode(_ name: String, minutes: Bool) -> some View {
        let active = meeting == minutes
        return Button { meeting = minutes } label: {
            Text(name)
                .font(.subheadline.weight(active ? .semibold : .regular))
                .lineLimit(1).minimumScaleFactor(0.76)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(Color(white: active ? 0.05 : 0.34))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 9)
                            .fill(.white)
                            .shadow(color: .black.opacity(0.09), radius: 1.4, y: 1)
                            .padding(3)
                            .matchedGeometryEffect(id: "reviewMode", in: modeIndicator)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(minutes ? "review.meeting" : "review.daily")
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(meeting ? "这次会议定了什么？" : "这次聊定了什么？")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(meeting
                 ? "按议题回看讨论，核对最终决策、变更和待办。点「原句」或时间回到对应字幕。"
                 : "选几句或整段对话。时间、地点、办事材料和注意事项会分行显示，点「原句」就能核对。")
                .font(.body).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            Text(meeting
                 ? "长会议会分段整理。日常复盘和会议纪要分别保存。"
                 : "需要按人整理时，可在下一步附上说话人标签。")
                .font(.subheadline).foregroundStyle(Color(white: 0.35))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var results: some View {
        let sourceMap = Dictionary(item.lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let daily = DailyReview(item.summary)
        let legacy = daily.remaining.filter { $0.kind == nil }
        let sections: [ReviewKind] = [.action, .agreement, .fact, .question, .speaker]
        return VStack(alignment: .leading, spacing: 14) {
            if item.reviewLabelsChanged == true {
                Label("发言标签已改过。下方复盘基于更正前的标签，请回原句核对或重新生成。", systemImage: "exclamationmark.circle")
                    .font(.subheadline.weight(.medium)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("review.changed")
            }
            if !daily.groups.isEmpty {
                ForEach(Array(daily.groups.enumerated()), id: \.element.id) { index, subject in
                    dailySubject(subject, number: index + 1, total: daily.groups.count, map: sourceMap)
                    Divider()
                }
            } else if let point = daily.overview {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(ReviewKind.overview.title).accessibilityAddTraits(.isHeader)
                            .font(.subheadline.weight(.medium))
                        Spacer(minLength: 4)
                        if let count = item.reviewSourceIDs?.count {
                            Text("已保存 · \(count) 句").font(.footnote)
                                .accessibilityIdentifier("review.saved")
                        }
                    }
                    .foregroundStyle(Color(white: 0.29))
                    Text(verbatim: point.text)
                        .font(.system(size: size * 1.17 * scale, weight: .semibold))
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("review.overview")
                    references(point.sources, in: sourceMap)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if !legacy.isEmpty {
                Text("原有摘要").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(legacy) { point in
                    detail(point, in: sourceMap)
                }
            }
            ForEach(sections, id: \.self) { kind in
                let rows = daily.remaining.filter { $0.kind == kind }
                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Text(kind.title)
                                .font(.headline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 3)
                            if kind == .action {
                                let completed = rows.filter { $0.completed == true }.count
                                Text("\(completed) / \(rows.count) 完成")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(Color(white: 0.35))
                            }
                        }
                        ForEach(rows) { row in detail(row, in: sourceMap) }
                    }
                    Divider()
                }
            }
            if !daily.groups.isEmpty, let overview = daily.overview {
                DisclosureGroup(isExpanded: $expandedSummary) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: overview.text)
                            .font(.system(size: size * scale)).lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        let visibleIDs = Set(daily.groups.flatMap(\.sources))
                        let extra = overview.sources.filter { !visibleIDs.contains($0) }
                        if !extra.isEmpty { references(extra, in: sourceMap) }
                    }
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack(spacing: 8) {
                        Text(daily.isLegacyLayout ? "原摘要" : "完整摘要")
                        Spacer(minLength: 6)
                        if let count = item.reviewSourceIDs?.count { Text("已保存 · \(count) 句") }
                    }
                    .font(.subheadline).foregroundStyle(Color(white: 0.32))
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("daily.summary")
            }
            Text(daily.verificationNote)
                .font(.footnote).foregroundStyle(Color(white: 0.36))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func dailySubject(_ subject: DailyReview.Subject, number: Int, total: Int,
                              map: [UUID: TranscriptLine]) -> some View {
        let lines = subject.sources.compactMap { map[$0] }.sorted { $0.time < $1.time }
        let stacked = dynamicType.isAccessibilitySize || size * scale > 24
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
        return VStack(alignment: .leading, spacing: 0) {
            if total > 1 {
                Text("事项 \(number)")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 6)
            }
            ForEach(subject.rows) { row in
                layout {
                    Text(row.field.label)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(white: 0.35))
                        .frame(width: stacked ? nil : 66, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: row.displayValue)
                        .font(.system(size: size * scale, weight: .medium))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 9)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(row.field.label + "，") + Text(verbatim: row.value))
                .accessibilityIdentifier("daily.field." + row.field.rawValue)
            }
            if let first = lines.first {
                if lines.count == 1 {
                    Button { jump(first) } label: {
                        Label("原句  \(DialogueClock.label(first.time))", systemImage: "arrow.up.left")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(CuePressStyle())
                    .accessibilityLabel(Text("回到原句 \(DialogueClock.label(first.time))，") + Text(verbatim: first.text))
                    .accessibilityIdentifier("daily.sources")
                } else {
                    Menu {
                        ForEach(lines) { line in
                            Button { jump(line) } label: {
                                Text(verbatim: DialogueClock.label(line.time) + "  " + line.text)
                            }
                            .accessibilityIdentifier("review.source")
                        }
                    } label: {
                        Label("原句 · \(lines.count) 处", systemImage: "chevron.down")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .accessibilityIdentifier("daily.sources")
                }
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func minutes(_ report: MeetingReport) -> some View {
        let lines = Dictionary(item.lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = Dictionary(grouping: report.points, by: \.kind)
        let sections: [MeetingKind] = [.overview, .topic, .personal, .action, .decision, .change,
                                       .disagreement, .question, .speaker]
        return LazyVStack(alignment: .leading, spacing: 12) {
            if report.labelsChanged {
                Label("说话人标签已更正。纪要仍沿用原标签，请核对发言和任务归属。", systemImage: "exclamationmark.circle")
                    .font(.subheadline.weight(.medium)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("meeting.changed")
            }
            ForEach(sections, id: \.self) { kind in
                if let rows = groups[kind], !rows.isEmpty {
                    let heading = dynamicType.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                    heading {
                        Text(kind.sectionName)
                            .font(.system(size: size, weight: .bold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityAddTraits(.isHeader)
                        Group {
                            if kind == .overview {
                                Text("已保存 · \(report.sourceIDs.count) 句")
                                    .accessibilityIdentifier("meeting.saved")
                            } else if kind == .action {
                                Text("\(rows.filter { $0.completed == true }.count) / \(rows.count) 完成")
                            }
                        }
                        .font(.footnote.monospacedDigit()).foregroundStyle(Color(white: 0.35))
                    }
                    if kind == .topic {
                        let ordered = rows.sorted { firstTime($0, in: lines) < firstTime($1, in: lines) }
                        VStack(spacing: 3) {
                            ForEach(Array(ordered.enumerated()), id: \.element.id) { index, row in
                                topic(row, number: index + 1, in: lines)
                            }
                        }
                    } else {
                        ForEach(rows) { row in
                            meetingRow(row, report: report, in: lines)
                        }
                    }
                    Divider()
                }
            }
            Text("AI 可能遗漏或误解讨论。点「原句」或时间核对任务归属、数字和决定。")
                .font(.footnote).foregroundStyle(Color(white: 0.36))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func firstTime(_ point: MeetingPoint, in lines: [UUID: TranscriptLine]) -> TimeInterval {
        point.sources.compactMap { lines[$0]?.time }.min() ?? .infinity
    }

    private func topic(_ point: MeetingPoint, number: Int, in lines: [UUID: TranscriptLine]) -> some View {
        let open = openTopics.contains(point.id)
        let times = point.sources.compactMap { lines[$0]?.time }.sorted()
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(systemReduced || reduced ? nil : .easeOut(duration: 0.15)) {
                    if !openTopics.insert(point.id).inserted { openTopics.remove(point.id) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 11) {
                    Text(String(format: "%02d", number)).font(.footnote.monospacedDigit())
                        .foregroundStyle(Color(white: 0.38)).fixedSize()
                    let stackTime = dynamicType.isAccessibilitySize || size * scale > 23 || (times.last ?? 0) >= 3600
                    let layout = stackTime
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 9))
                    layout {
                        Text(verbatim: point.title ?? "议题 \(number)")
                            .font(.system(size: size * scale))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let first = times.first, let last = times.last {
                            let start = DialogueClock.label(first)
                            let end = DialogueClock.label(last)
                            Text(start == end ? start : "\(start)–\(end)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Color(white: 0.37))
                                .fixedSize(horizontal: !stackTime, vertical: true)
                                .accessibilityLabel(start == end ? "引用时间 \(start)" : "引用时间 \(start) 到 \(end)")
                        }
                    }
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.medium)).foregroundStyle(Color(white: 0.35))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(CuePressStyle())
            .accessibilityValue(open ? "已展开" : "已收起")
            .accessibilityHint(open ? "收起这项讨论" : "查看讨论过程和引用的原句")
            .accessibilityIdentifier("meeting.topic")
            if open {
                Text(verbatim: point.text).font(.system(size: size * scale))
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).accessibilityIdentifier("meeting.discussion")
                references(point.sources, in: lines, group: point.id)
            }
        }
    }

    private func meetingRow(_ point: MeetingPoint, report: MeetingReport,
                            in lines: [UUID: TranscriptLine]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if point.kind == .speaker {
                let names = Set(point.sources.compactMap { lines[$0]?.reviewRole })
                let name = names.count == 1 ? names.first : nil
                Text(report.labelsChanged ? "请核对发言人" : name ?? "发言人待确认")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(white: 0.32))
            }
            if point.kind == .action {
                action(point.id, point.text, done: point.completed == true)
                let owner = report.labelsChanged ? "待核对" : (point.owner ?? "待确认")
                Text(verbatim: "负责人 \(owner)   ·   截止 \(point.deadline ?? "待确认")")
                    .font(.subheadline).foregroundStyle(Color(white: 0.34))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 31)
            } else if point.kind == .overview {
                overview(point, in: lines)
            } else {
                Text(verbatim: point.text).font(.system(size: size * scale))
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if point.kind != .overview {
                references(point.sources, in: lines, group: point.id)
                    .padding(.leading, point.kind == .action ? 31 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func overview(_ point: MeetingPoint, in lines: [UUID: TranscriptLine]) -> some View {
        let sources = point.sources.compactMap { lines[$0] }.sorted { $0.time < $1.time }
        let layout = dynamicType.isAccessibilitySize || size * scale > 23
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            Text(verbatim: point.text)
                .font(.system(size: size * scale))
                .lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled).accessibilityIdentifier("meeting.overview")
                .frame(maxWidth: .infinity, alignment: .leading)
            if sources.count == 1, let line = sources.first {
                Button { jump(line) } label: {
                    sourceLabel(multiple: false)
                }
                .buttonStyle(CuePressStyle())
                .accessibilityLabel(Text("回到原句 \(DialogueClock.label(line.time))，") + Text(verbatim: line.text))
                .accessibilityIdentifier("review.source")
            } else if !sources.isEmpty {
                Menu {
                    ForEach(sources) { line in
                        Button { jump(line) } label: {
                            Text(verbatim: DialogueClock.label(line.time) + "  " + line.text)
                        }
                        .accessibilityIdentifier("review.source")
                    }
                } label: {
                    sourceLabel(multiple: true)
                }
                .menuStyle(.button).buttonStyle(.plain)
                .accessibilityLabel("查看引用的原句")
                .accessibilityValue("共 \(sources.count) 句")
                .accessibilityIdentifier("meeting.sources")
            }
        }
    }

    private func sourceLabel(multiple: Bool) -> some View {
        HStack(spacing: 3) {
            Text("原句").font(.footnote)
            Image(systemName: multiple ? "chevron.down" : "arrow.up.left").font(.caption2)
        }
        .fixedSize()
        .foregroundStyle(Color(white: 0.34))
        .padding(.top, 4)
        .frame(minWidth: 44, minHeight: 44, alignment: .top)
        .contentShape(Rectangle())
    }

    private func action(_ id: UUID, _ text: String, done: Bool) -> some View {
        Button { toggle(id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.title3).accessibilityHidden(true)
                Text(verbatim: text)
                    .font(.system(size: size * scale))
                    .multilineTextAlignment(.leading)
                    .strikethrough(done)
                    .foregroundStyle(Color(white: done ? 0.37 : 0.05))
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityValue(done ? "已完成" : "待完成")
        .accessibilityHint("切换本机待办状态")
        .accessibilityIdentifier(meeting ? "meeting.action" : "review.action")
    }

    private func detail(_ point: SummaryItem, in map: [UUID: TranscriptLine]) -> some View {
        let done = point.completed == true
        return VStack(alignment: .leading, spacing: 0) {
            if point.kind == .speaker {
                let labels = Set(point.sources.compactMap { map[$0]?.reviewRole })
                let name = labels.count == 1 ? (labels.first ?? "对方") : "标签有变更"
                Text(item.reviewLabelsChanged == true ? "请核对发言人" : name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(white: 0.32))
            }
            if point.kind == .action {
                action(point.id, point.text, done: done)
            } else {
                Text(verbatim: point.text)
                    .font(.system(size: size * scale))
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            references(point.sources, in: map)
                .padding(.leading, point.kind == .action ? 31 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func references(_ ids: [UUID], in map: [UUID: TranscriptLine], group: UUID? = nil) -> some View {
        let sources = ids.compactMap { map[$0] }.sorted { $0.time < $1.time }
        // A merged paragraph can cite many more lines than fit on one screen.
        let collapsed = group.map { !openReferences.contains($0) && sources.count > 3 } ?? false
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicType.isAccessibilitySize ? 182 : 94),
                                              spacing: 5, alignment: .leading)], alignment: .leading, spacing: 1) {
            ForEach(sources.prefix(collapsed ? 2 : sources.count)) { line in
                Button { jump(line) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left").font(.caption2.weight(.medium))
                        Text(DialogueClock.label(line.time))
                            .font(.footnote.monospacedDigit().weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(Color(white: 0.25))
                    .frame(minWidth: 64, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityLabel(Text("回到原句 \(DialogueClock.label(line.time))，\(line.reviewRole)，") + Text(verbatim: line.text))
                .accessibilityIdentifier("review.source")
            }
            if let group, sources.count > 3 {
                Button {
                    if !openReferences.insert(group).inserted { openReferences.remove(group) }
                } label: {
                    Text(collapsed ? "更多 \(sources.count - 2)" : "收起")
                        .font(.footnote.weight(.medium))
                        .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityLabel(collapsed ? "展开其余 \(sources.count - 2) 处引用" : "收起引用")
                .accessibilityIdentifier("meeting.moreSources")
            }
        }
    }
}

/// Immutable approval context. Only these rows, in this order, may be sent.
private struct ReviewPreview: Sendable {
    let lines: [TranscriptLine]
    let includeSpeakers: Bool
    let meeting: Bool
    let payloads: [String]
    var needsMerge: Bool { payloads.count > 1 }
    let needsPrivacyReminder: Bool
    var requests: Int { payloads.count + (needsMerge ? 1 : 0) }

    // Preparing the local JSON for a long recording should not block the sheet.
    static func prepare(lines: [TranscriptLine], includeSpeakers: Bool, meeting: Bool) async throws -> Self {
        try Task.checkCancellation()
        let data = try meeting
            ? DeepSeek.meetingPayloads(for: lines, includeSpeakers: includeSpeakers)
            : [DeepSeek.reviewPayload(for: lines, includeSpeakers: includeSpeakers)]
        return ReviewPreview(lines: lines, includeSpeakers: includeSpeakers, meeting: meeting, payloads: data, needsPrivacyReminder: DailyReview.shouldRemind(lines))
    }
}

struct HistorySummarySelection: View {
    @ObservedObject var store: ArchiveStore
    let item: Conversation
    let meeting: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var selection: Set<UUID> = []
    @State private var includeSpeakers = false
    @State private var preview: ReviewPreview?
    @State private var task: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var rawIndex: Int?
    @State private var progress = ""
    @State private var completedRequests = 0
    @State private var saved = false
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 17
    @AppStorage("captionScale") private var scale = 1.0

    private var choices: [TranscriptLine] {
        item.lines.filter { $0.kind != .gap && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    if task != nil { stop() }
                    else { dismiss() }
                } label: {
                    Text(task == nil ? "取消" : (preview == nil ? "停止预览" : "停止等待"))
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("review.cancel")
                Spacer(minLength: 4)
                if preview != nil && task == nil {
                    Button("重选") {
                        preview = nil
                        errorMessage = nil
                        rawIndex = nil
                    }
                    .accessibilityIdentifier("review.reselect")
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                }
            }
            .font(.body.weight(.medium))
            .padding(.top, 13)
            Text(preview == nil ? (meeting ? "选择会议内容" : "选择复盘内容") :
                    (task == nil ? "确认发送内容" : (meeting ? "正在生成会议纪要" : "正在生成日常复盘")))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .padding(.vertical, 9)
            if let preview {
                previewPage(preview)
            } else {
                selectionPage.disabled(task != nil)
            }
            Divider()
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.callout.weight(.medium)).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                    .accessibilityIdentifier("review.error")
            }
            controls.padding(.vertical, 12)
        }
        .padding(.horizontal, 21)
        .presentationDragIndicator(.visible)
        .background(.white)
        .buttonStyle(CuePressStyle())
        .interactiveDismissDisabled(task != nil)
        .onDisappear { task?.cancel() }
        .onChange(of: selection) { _, _ in errorMessage = nil }
        .onChange(of: includeSpeakers) { _, _ in errorMessage = nil }
        .onChange(of: phase) { _, state in
            if state == .background { stop() }
        }
        .accessibilityAction(.escape) {
            if task != nil { stop() }
            else { dismiss() }
        }
    }

    private var selectionPage: some View {
        let candidates = choices
        let marks = Set(candidates.filter(\.isMarked).map(\.id))
        let all = !candidates.isEmpty && selection.count == candidates.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("已选 \(selection.count) / \(candidates.count) 句")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Color(white: 0.32))
                Spacer(minLength: 0)
                Button("仅标记") { selection = marks }
                    .frame(minHeight: 44)
                    .disabled(marks.isEmpty).opacity(marks.isEmpty ? 0.42 : 1)
                    .accessibilityIdentifier("review.markedOnly")
                Button(all ? "清空" : "全选") {
                    selection = all ? [] : Set(candidates.map(\.id))
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("review.selectAll")
            }
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    PreferenceSwitch(symbol: "person.2", title: "附上说话人标签",
                                     detail: includeSpeakers ? "会附上「我」「对方」或 A、B 等标签。请先核对。"
                                        : (meeting ? "默认只发原句和编号。开启后才能区分「我」和各方观点。" : "默认只发原句和编号。打开后可按人整理。"),
                                     identifier: "review.includeSpeakers", isOn: $includeSpeakers)
                        .padding(.vertical, 9)
                    Divider()
                    ForEach(candidates) { line in
                        Button {
                            if !selection.insert(line.id).inserted { selection.remove(line.id) }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: selection.contains(line.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).foregroundStyle(Color(white: selection.contains(line.id) ? 0.05 : 0.55))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Text(DialogueClock.label(line.time)).monospacedDigit()
                                        Text(line.reviewRole)
                                        if line.isMarked {
                                            Image(systemName: "bookmark.fill").accessibilityLabel("已标记")
                                        }
                                    }
                                    .font(.footnote.weight(.medium)).foregroundStyle(Color(white: 0.38))
                                    Text(verbatim: line.text)
                                        .font(.system(size: size * scale)).lineSpacing(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .multilineTextAlignment(.leading)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection.contains(line.id) ? .isSelected : [])
                        .accessibilityIdentifier("review.choice")
                        Divider()
                    }
                    Text(meeting ? "长会议最多分成 12 段整理。预览时可以查看请求次数。"
                         : "日常复盘每次最多选 \(DeepSeek.reviewMaxLines) 句，合计 \(DeepSeek.reviewMaxCharacters) 字。")
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
                }
            }
        }
    }

    private func sendingPlan(_ draft: ReviewPreview) -> some View {
        let labels = draft.includeSpeakers ? "文字、编号和说话人标签" : "文字和编号"
        let replaces = draft.meeting ? item.meeting != nil : !item.summary.isEmpty
        return VStack(alignment: .leading, spacing: 7) {
            if draft.meeting {
                Text("会议纪要 · \(draft.payloads.count) 段 · 共 \(draft.requests) 次请求")
                    .font(.headline).accessibilityIdentifier("review.plan")
            }
            Text("将向 DeepSeek 发送所选 \(draft.lines.count) 句的" + labels + "。调用可能产生 API 费用。")
                .font(.subheadline.weight(.medium))
            if draft.needsPrivacyReminder {
                Label("发送前请排除密码、验证码、完整卡号和病历号等隐私信息。可以点「重选」。", systemImage: "hand.raised")
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("review.privacy")
            }
            if draft.needsMerge {
                Text(draft.includeSpeakers
                     ? "确认后逐段发送，各段从 1 编号。最后一次发送各段要点、编号和对应的说话人标签，合并纪要。"
                     : "确认后逐段发送，各段从 1 编号。最后一次发送各段要点和编号，合并纪要。")
            }
            Text("不会附加录音、时间戳、书签、未展示的草稿或其他对话。")
            if replaces {
                Text(draft.meeting ? "成功后仅替换这份会议纪要。内容、来源、负责人和期限都相同的待办保留勾选状态。"
                     : "成功后仅替换日常复盘。相同内容和来源的待办保留勾选状态。")
                    .font(.footnote.weight(.medium))
            }
        }
        .font(.footnote).foregroundStyle(Color(white: 0.24))
        .fixedSize(horizontal: false, vertical: true)
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
    }

    private func payload(_ draft: ReviewPreview, at index: Int) -> some View {
        let isOpen = rawIndex == index
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                rawIndex = isOpen ? nil : index
            } label: {
                HStack {
                    Text(draft.needsMerge ? "查看第 \(index + 1) 段原文数据" : "查看发送的原文数据")
                        .font(.subheadline)
                    Spacer(minLength: 6)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.footnote)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("review.raw")
            .accessibilityValue(isOpen ? "已展开" : "已收起")
            if isOpen {
                Text(verbatim: draft.payloads[index])
                    .font(.footnote.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.vertical, 9)
            }
        }
    }

    private func previewPage(_ draft: ReviewPreview) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                sendingPlan(draft)
                Divider()
                ForEach(draft.payloads.indices, id: \.self) { index in
                    payload(draft, at: index)
                    Divider()
                }
                // The payload controls above use integer IDs. Give each sentence
                // its stable transcript ID so the lazy stack cannot conflate them.
                ForEach(Array(draft.lines.enumerated()), id: \.element.id) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if !draft.needsMerge {
                            Text("\(index + 1)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            if draft.includeSpeakers {
                                Text(line.reviewRole).font(.footnote.weight(.semibold)).foregroundStyle(Color(white: 0.34))
                            }
                            Text(verbatim: line.text)
                                .font(.system(size: size * scale)).fixedSize(horizontal: false, vertical: true)
                                .lineSpacing(3)
                        }
                    }
                    .padding(.vertical, 12)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if saved {
            Label(meeting ? "会议纪要已保存" : "日常复盘已保存", systemImage: "checkmark")
                .font(.headline).frame(minHeight: 52)
        } else if task != nil {
            VStack(alignment: .leading, spacing: 5) {
                if let draft = preview, draft.needsMerge {
                    // Only count complete responses. Never estimate progress
                    // by elapsed time while a remote request is still running.
                    ProgressView(value: Double(completedRequests), total: Double(draft.requests))
                        .tint(.black)
                        .accessibilityLabel("已完成的请求")
                        .accessibilityValue("\(completedRequests) / \(draft.requests)")
                        .accessibilityIdentifier("review.completedRequests")
                }
                GenerationStatus(title: progress)
                    .accessibilityIdentifier("review.progress")
                if preview != nil {
                    Text("点左上角可停止等待。已发送的请求可能计费。")
                        .font(.footnote).foregroundStyle(Color(white: 0.34))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if let preview {
            Button { send(preview) } label: {
                HistoryActionLabel(title: "确认发送给 DeepSeek", symbol: "arrow.up.circle", filled: true)
            }
            .accessibilityIdentifier("review.send")
        } else {
            Button { preparePreview() } label: {
                HistoryActionLabel(title: "预览所选文字", symbol: "doc.text.magnifyingglass", filled: true)
            }
            .disabled(selection.isEmpty).opacity(selection.isEmpty ? 0.42 : 1)
            .accessibilityIdentifier("review.preview")
        }
    }

    // Return to the same frozen preview. A retry always requires a new tap.
    private func stop() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        if let preview {
            errorMessage = preview.needsMerge
                ? "已停止。先前请求可能计费。重新发送会从第一段开始。"
                : "已停止等待。之前的请求可能已送达，不会自动重发。"
        } else {
            errorMessage = "已取消预览，尚未发送。"
        }
    }

    private func preparePreview() {
        let selected = choices.filter { selection.contains($0.id) }
        guard task == nil, !selected.isEmpty else { return }
        let roles = includeSpeakers
        errorMessage = nil
        progress = "正在准备本机预览…"
        task = Task { @MainActor in
            do {
                let frozen = try await ReviewPreview.prepare(lines: selected, includeSpeakers: roles, meeting: meeting)
                try Task.checkCancellation()
                preview = frozen
                task = nil
            } catch {
                guard !Task.isCancelled else { return }
                task = nil
                errorMessage = meeting
                    ? "所选内容过长，最多分为 12 段。请减少选择后再预览，尚未发送。"
                    : "日常复盘最多选 \(DeepSeek.reviewMaxLines) 句、\(DeepSeek.reviewMaxCharacters) 字。可减少选择或改用会议纪要。"
            }
        }
    }

    private func send(_ draft: ReviewPreview) {
        guard task == nil, !saved, phase == .active, !draft.lines.isEmpty else { return }
        errorMessage = nil
        completedRequests = 0
        progress = draft.meeting ? "正在整理会议…" : "正在整理对话…"
        task = Task { @MainActor in
            do {
                try Task.checkCancellation()
                if draft.meeting {
                    let result = try await DeepSeek.minutes(for: draft.lines, includeSpeakers: draft.includeSpeakers) { current, total in
                        guard !Task.isCancelled else { return }
                        let merging = draft.needsMerge && current == total
                        completedRequests = current - 1
                        if draft.needsMerge {
                            progress = merging ? "正在合并纪要 · \(current) / \(total)" : "正在整理第 \(current) 段 · \(current) / \(total)"
                        }
                    }
                    try Task.checkCancellation()
                    try store.saveMeeting(result, for: item.id, selected: draft.lines, includeSpeakers: draft.includeSpeakers)
                } else {
                    let result = try await DeepSeek.review(for: draft.lines, includeSpeakers: draft.includeSpeakers)
                    try Task.checkCancellation()
                    try store.saveReview(result, for: item.id, selected: draft.lines, includeSpeakers: draft.includeSpeakers)
                }
                saved = true
                task = nil
                CueFeedback.reviewFinished()
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                task = nil
                let reason = error is DeepSeekFailure || error is ArchiveIssue
                    ? error.localizedDescription : "保存失败，原始记录和上次复盘已保留。"
                errorMessage = draft.needsMerge ? reason + " 已发送的请求可能计费，重试会从第一段开始。" : reason
            }
        }
    }
}
