import Foundation

enum SpeakerMode {
    static let key = "cue.multiSpeaker.v1"
    static let names = Array("ABCDEFGHIJ").map(String.init)
    static func title(_ label: Int?) -> String {
        guard let label, names.indices.contains(label) else { return "对方" }
        return "说话人 " + names[label]
    }
}

/// Character positions in the original ASR string, and sample-clock seconds.
/// No text is reconstructed from the recognizer's subword vocabulary.
struct SpeechPoint: Sendable, Equatable {
    let index: Int
    let time: TimeInterval
    let phraseStart: Bool
}

struct SpeechAlignment: Decodable {
    let start_time: Double
    let tokens: [String]
    let timestamps: [Double]

    func points(for text: String, offset: Double) -> [SpeechPoint] {
        guard tokens.count == timestamps.count, start_time.isFinite, start_time >= 0 else { return [] }
        let characters = Array(text)
        var result = [SpeechPoint]()
        var cursor = 0
        var followsMark = true
        let separators = Set("，。？！；,;!?、：:.")
        for (token, stamp) in zip(tokens, timestamps) {
            guard stamp.isFinite, stamp >= 0 else { return [] }
            let spelling = token.filter { !$0.isWhitespace && $0 != "▁" }
            if spelling.isEmpty { continue }
            while cursor < characters.count && characters[cursor].isWhitespace { cursor += 1 }
            let index = cursor
            for ch in spelling {
                while cursor < characters.count && characters[cursor].isWhitespace { cursor += 1 }
                guard cursor < characters.count && characters[cursor] == ch else { return [] }
                cursor += 1
            }
            if let first = spelling.first, first.isPunctuation {
                if separators.contains(first) { followsMark = true }
                continue
            }
            let isWordPart = index > 0 && characters[index].isASCII && characters[index-1].isASCII &&
                (characters[index].isLetter || characters[index].isNumber) &&
                (characters[index-1].isLetter || characters[index-1].isNumber || "'-".contains(characters[index-1]))
            let numberPart = index > 1 && characters[index].isNumber && ".,:".contains(characters[index-1]) &&
                characters[index-2].isNumber
            if !isWordPart && !numberPart {
                let time = offset + start_time + max(0, stamp - 0.17)
                if let prior = result.last, prior.time > time { return [] }
                result.append(SpeechPoint(index: index, time: time, phraseStart: followsMark))
            }
            followsMark = false
        }
        return result
    }
}

/// Only split positions and anonymous labels are retained. Times are relative
/// to the parent line. Marks and manual labels survive subsequent ASR updates.
struct SpeakerTurn: Codable, Equatable, Sendable {
    var id = UUID()
    var index: Int
    var offset: Double
    var speaker: Int?
    var edited = false
    var marked = false
}

extension TranscriptLine {
    var speakerTitle: String { SpeakerMode.title(speaker) }
    var speechRows: [TranscriptLine] {
        guard kind == .speech, let turns, !turns.isEmpty else { return [self] }
        let chars = Array(text)
        var line = self
        line.turns = nil
        var cursor = 0
        var rows: [TranscriptLine] = []
        for turn in turns where turn.index > cursor && turn.index < chars.count {
            line.text = String(chars[cursor..<turn.index]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.text.isEmpty { rows.append(line) }
            cursor = turn.index
            line = TranscriptLine(id: turn.id, kind: .speech, text: "", time: time + turn.offset,
                                  isMarked: turn.marked, speaker: turn.speaker, speakerEdited: turn.edited, groupMode: true)
        }
        line.text = String(chars[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.text.isEmpty { rows.append(line) }
        return rows
    }
}

struct SpeakerRange: Sendable, Equatable {
    let at: Int
    let time: Double
    var channel: Int?
}

/// Each recognition result can cover many turns. Locate persistent changes on
/// the acoustic clock first, then snap to a word start, favouring punctuation.
enum TurnPartition {
    static func parts(points: [SpeechPoint], from start: Double, to end: Double,
                      evidence: SpeakerAttribution) -> [SpeakerRange] {
        let upper = min(end, evidence.through)
        guard upper - start >= 0.8 else { return [SpeakerRange(at: 0, time: start, channel: nil)] }
        var cuts: [(index: Int, time: Double)] = [(0, start)]
        if points.count > 1, upper - start >= 1.6 {
            var previous: (channel: Int, center: Double)?
            var cursor = start
            while cursor + 0.9 <= upper + 0.000001 {
                defer { cursor += 0.1 }
                guard let id = evidence.speaker(from: cursor, to: min(upper, cursor + 0.9)) else { continue }
                let center = cursor + 0.45
                if let prior = previous, prior.channel != id, let last = cuts.last {
                    let change = (center + prior.center) * 0.5
                    var chosen: SpeechPoint?
                    var cost = Double.infinity
                    for point in points where point.index > last.index && point.time >= last.time + 0.70 &&
                        point.time <= upper - 0.55 && abs(point.time - change) < 0.68 {
                        // Word emissions lag the acoustic edge. A small forward
                        // bias keeps the previous speaker's last word attached.
                        let diff = abs(point.time - change - 0.25) - (point.phraseStart ? 0.40 : 0)
                        if diff < cost { chosen = point; cost = diff }
                    }
                    if let point = chosen {
                        let before = points.last { $0.index < point.index }?.time ?? change
                        let mid = (before + point.time) * 0.5
                        let cutTime = min(change + 0.3, max(change - 0.2, mid))
                        cuts.append((point.index, cutTime))
                    }
                }
                previous = (id, center)
            }
        }
        return cuts.enumerated().map { i, cut in
            let right = i + 1 < cuts.count ? cuts[i+1].time : upper
            let channel = evidence.speaker(from: cut.time, to: right)
            return SpeakerRange(at: cut.index, time: cut.time, channel: channel)
        }
    }
}

/// ASR and diarization callbacks can arrive in either order. Keep the active
/// line and a bounded tail until the model has covered each final interval.
struct SpeakerTracker {
    private struct Pending {
        let id: UUID
        var start: Double
        var end: Double
        var points: [SpeechPoint]
        var final: Bool
        var evaluated = -Double.infinity
    }
    private var origin = 0.0
    private var evidence = SpeakerAttribution(start: 0)
    private var pending = [Pending]()
    private var slots = [Int:Int]()

    mutating func start(at time: Double) {
        origin = time
        evidence = SpeakerAttribution(start: time)
        pending.removeAll(keepingCapacity: true)
    }

    mutating func observe(id: UUID, lineTime: Double, until: Double, points: [SpeechPoint], final: Bool) {
        let from = points.first?.time ?? lineTime
        guard from >= origin - 0.25 else { return }
        let lower = min(until, max(origin, from))
        let end = min(until, (points.last?.time ?? until) + 0.40)
        let item = Pending(id: id, start: lower, end: max(lower,end), points: points, final: final)
        if let i = pending.lastIndex(where: { $0.id == id }) { pending[i] = item }
        else { pending.append(item) }
        if pending.count > 24 { pending.removeFirst(pending.count - 24) }
    }

    mutating func append(_ frames: [[Float]]) { evidence.append(frames) }

    mutating func resolve() -> [(UUID, [SpeakerRange])] {
        var result: [(UUID,[SpeakerRange])] = []
        for i in pending.indices {
            let line = pending[i]
            let through = min(line.end, evidence.through)
            guard through - line.start >= 0.8,
                  through - line.evaluated >= 0.28 || through >= line.end && through > line.evaluated else { continue }
            pending[i].evaluated = through
            var ranges = TurnPartition.parts(points: line.points, from: line.start, to: line.end, evidence: evidence)
            for n in ranges.indices {
                if let channel = ranges[n].channel {
                    if slots[channel] == nil { slots[channel] = slots.count }
                    ranges[n].channel = slots[channel]
                }
            }
            result.append((line.id, ranges))
        }
        pending.removeAll { ($0.final && $0.end <= evidence.through) || $0.end < evidence.through - 70 }
        return result
    }
}
