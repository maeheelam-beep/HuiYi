import Foundation

extension ReviewField {
    var label: String {
        switch self {
        case .time: "时间"
        case .place: "地点"
        case .event: "事件"
        case .people: "人员"
        case .medicine: "药名"
        case .dose: "用量"
        case .frequency: "频次"
        case .duration: "时长"
        case .followUp: "复诊"
        case .amount: "金额"
        case .cost: "费用"
        case .fee: "手续费"
        case .rate: "利率"
        case .deadline: "期限"
        case .materials: "材料"
        case .condition: "条件"
        case .caution: "注意"
        case .status: "状态"
        case .note: "备注"
        }
    }
}

/// Presentation only. Never rewrite a stored summary, a source ID or a transcript.
struct DailyReview {
    struct Entry: Identifiable {
        let field: ReviewField
        let value: String
        var id: String { field.rawValue + "|" + value }
        var displayValue: String {
            // The field label already says 手续费. Keep the original wording
            // intact for VoiceOver, references, conditions, and all amounts.
            if field == .fee && value == "免收手续费" { return "免收" }
            return value
        }
    }

    struct Subject: Identifiable {
        let id: Int
        var rows: [Entry] = []
        var sources: [UUID] = []

        mutating func add(_ field: ReviewField, _ value: String, sources ids: [UUID]) {
            let row = Entry(field: field, value: value)
            if !rows.contains(where: { $0.id == row.id }) { rows.append(row) }
            for id in ids where !sources.contains(id) { sources.append(id) }
        }

        mutating func arrange() {
            let fields = Set(rows.map(\.field))
            let first: [ReviewField]
            if fields.contains(.medicine) {
                first = [.medicine, .dose, .frequency, .duration, .time, .condition, .caution, .followUp]
            } else if fields.contains(.followUp) {
                rows.removeAll { $0.field == .event && $0.value == "复诊" }
                first = [.followUp, .time, .place, .event, .materials, .condition, .caution]
            } else if !fields.isDisjoint(with: [.amount, .rate, .fee, .materials, .deadline]) {
                first = [.event, .time, .place, .amount, .condition, .rate, .fee, .cost, .deadline, .materials]
            } else {
                first = [.time, .place, .event, .people, .followUp]
            }
            let order = first + ReviewField.allCases.filter { !first.contains($0) && $0 != .status } + [.status]
            let grouped = Dictionary(grouping: rows, by: \.field)
            rows = order.flatMap { grouped[$0] ?? [] }
        }
    }

    let groups: [Subject]
    let remaining: [SummaryItem]
    let overview: SummaryItem?
    let isLegacyLayout: Bool

    init(_ summary: [SummaryItem]) {
        let lead = summary.first { $0.kind == .overview }
        overview = lead
        var subjects = [Int: Subject]()
        var used = Set<UUID>()
        for point in summary where point.kind == .fact {
            guard let field = point.field else { continue }
            let group = point.group ?? 1
            subjects[group, default: Subject(id: group)].add(field, point.text, sources: point.sources)
            used.insert(point.id)
        }

        if subjects.isEmpty, let lead, let compact = Self.oldArrangement(summary, overview: lead) {
            subjects[1] = compact.subject
            used = compact.used
            isLegacyLayout = true
        } else {
            isLegacyLayout = false
        }
        let ordered = subjects.keys.sorted().compactMap { subjects[$0] }
        groups = ordered.map { value in
            var subject = value
            subject.arrange()
            return subject
        }
        // Omit verbatim repetitions of an extracted fact, never a different
        // decision or a pending task. Keep the complete overview accessible.
        remaining = summary.filter { point in
            guard point.kind != .overview, !used.contains(point.id) else { return false }
            guard point.kind == .fact || point.kind == .agreement else { return true }
            return !ordered.contains { group in
                Set(point.sources).isSubset(of: Set(group.sources)) && group.rows.contains { $0.value == point.text }
            }
        }
    }

    /// A narrow adapter for older “见面时间建议为…” summaries. If there is
    /// more than one event, conflicting wording or no clear boundary, keep
    /// the original prose instead of attributing details to the wrong event.
    private static func oldArrangement(_ summary: [SummaryItem], overview: SummaryItem)
        -> (subject: Subject, used: Set<UUID>)? {
        let facts = summary.filter { $0.kind == .fact }
        guard facts.count == 2, let first = facts.first, !first.sources.isEmpty,
              Set(first.sources) == Set(facts[1].sources) else { return nil }
        let pattern = #"^(见面|碰面|聚餐|吃饭|会面|集合|开会|活动|预约|会议|出发|就诊|复诊)?(时间|地点)(建议为|暂定为|定为|为|是|[：:])\s*([^。！？；\n]+)[。]?$"#
        guard let matcher = try? NSRegularExpression(pattern: pattern) else { return nil }
        var fields = [ReviewField: String]()
        var event = ""
        var tentative = false
        for fact in facts {
            let value = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parts = matcher.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
            func part(_ i: Int) -> String {
                guard let span = Range(parts.range(at: i), in: value) else { return "" }
                return String(value[span]).trimmingCharacters(in: .whitespaces)
            }
            let name = part(1)
            if !name.isEmpty {
                guard event.isEmpty || event == name else { return nil }
                event = name
            }
            let field: ReviewField = part(2) == "地点" ? .place : .time
            let text = part(4)
            guard fields[field] == nil, !text.isEmpty, overview.text.contains(text) else { return nil }
            fields[field] = text
            tentative = tentative || ["建议为","暂定为"].contains(part(3))
        }
        guard let time = fields[.time], let place = fields[.place], !event.isEmpty, overview.text.contains(event),
              !["取消","改为","不再","改到","变更","作废","延期","或者","另约"].contains(where: overview.text.contains)
        else { return nil }
        let pending = ["待确认","未确认","未确定","未敲定","待定","提议","建议","暂定"].contains(where: overview.text.contains)
        guard !tentative || pending else { return nil }
        var subject = Subject(id: 1)
        let ids = first.sources + overview.sources
        subject.add(.time, time, sources: ids)
        subject.add(.place, place, sources: ids)
        subject.add(.event, event, sources: ids)
        var used = Set(facts.map(\.id))
        if pending {
            subject.add(.status, "待确认", sources: ids)
            // Collapse only a restatement of the same confirmation question.
            for q in summary where q.kind == .question && Set(q.sources).isSubset(of: Set(ids)) {
                let content = [time, place, event, "是否确定", "是否确认", "是否已确定", "是否已确认", "的"]
                    .reduce(q.text) { $0.replacingOccurrences(of: $1, with: "") }
                    .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
                if content.isEmpty && q.text.contains(event) && q.text.contains("是否") { used.insert(q.id) }
            }
        }
        return (subject, used)
    }
}

extension DailyReview {
    /// No information leaves the device during this check. The selection
    /// remains the sole source of the preview and approved payload.
    static func shouldRemind(_ lines: [TranscriptLine]) -> Bool {
        let words = ["病历", "病史", "医生", "复查", "复诊", "用药", "医院", "药物", "处方", "身份证", "密码",
                     "验证码", "银行", "账号", "账户", "卡号", "转账", "贷款", "银行卡", "医保", "住院",
                     "bank", "pin code", "passcode", "password", "verification code", "prescription", "medical"]
        return lines.contains { line in
            let text = line.text.lowercased()
            return words.contains(where: { text.contains($0) }) || text.lazy.filter(\.isNumber).prefix(12).count == 12
        }
    }

    var verificationNote: String {
        let fields = Set(groups.flatMap { $0.rows.map(\.field) })
        if !fields.isDisjoint(with: [.medicine, .dose, .frequency, .followUp]) {
            return "AI 整理，请对照原句核对医嘱，有疑问请向医生确认。"
        }
        if !fields.isDisjoint(with: [.amount, .fee, .rate]) {
            return "AI 整理，请对照原句核对金额、费用和适用条件。"
        }
        return "AI 整理，重要信息请核对原句。"
    }
}
