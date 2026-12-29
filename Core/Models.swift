import Foundation

enum LineKind: String, Codable, Sendable { case speech, reply, gap }

struct TranscriptLine: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var kind: LineKind
    var text: String
    var time: TimeInterval
    var isMarked: Bool = false
    // Optional fields decode older archives with no speaker metadata.
    var speaker: Int? = nil
    var speakerEdited: Bool? = nil
    var groupMode: Bool? = nil
    var turns: [SpeakerTurn]? = nil
}

enum ReviewKind: String, Codable, CaseIterable, Sendable {
    case overview, speaker, fact, agreement, action, question
}

/// Display order for daily facts. Stored values are independent of UI labels.
enum ReviewField: String, Codable, Equatable, Sendable, CaseIterable {
    case event, time, place, people, medicine, dose, frequency, duration, followUp
    case amount, cost, fee, rate, deadline, materials, condition, caution, status, note
}

extension TranscriptLine {
    /// Only used for opted-in previews and local labels.
    var reviewRole: String {
        switch kind {
        case .reply: return "我"
        case .speech: return groupMode == true ? speakerTitle : "对方"
        case .gap: return ""
        }
    }
}

struct SummaryItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var text: String
    var sources: [UUID]
    // Nil is a legacy flat summary, which stays readable without a new request.
    var kind: ReviewKind? = nil
    var completed: Bool? = nil
    // Only structured daily facts have these. Older summaries decode unchanged.
    var field: ReviewField? = nil
    var group: Int? = nil
}

enum MeetingKind: String, Codable, CaseIterable, Sendable {
    case overview, topic, decision, change, action, personal, question, speaker, disagreement
}

struct MeetingPoint: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var kind: MeetingKind
    var text: String
    var sources: [UUID]
    var title: String? = nil
    var owner: String? = nil
    var deadline: String? = nil
    var completed: Bool? = nil
}

struct MeetingReport: Codable, Equatable, Sendable {
    var points: [MeetingPoint]
    var sourceIDs: [UUID]
    var includedRoles: Bool
    var labelsChanged: Bool = false
    var created: Date = Date()
}

struct Conversation: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String
    var created: Date
    var duration: TimeInterval
    var lines: [TranscriptLine]
    var audioFilename: String?
    var summary: [SummaryItem] = []
    var reviewSourceIDs: [UUID]? = nil
    var reviewIncludedRoles: Bool? = nil
    var reviewLabelsChanged: Bool? = nil
    var reviewCreated: Date? = nil
    // A meeting can coexist with a daily review or an older flat summary.
    var meeting: MeetingReport? = nil
}

enum DialogueClock {
    static func label(_ time: TimeInterval) -> String {
        let t = time.isFinite ? Int(max(0, min(time, 999_999_999))) : 0
        if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) }
        return String(format: "%02d:%02d", t / 60, t % 60)
    }
}

/// All app-triggered vibration, including feedback while capturing audio.
enum HapticPreference {
    static let key = "cueHaptics"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}
