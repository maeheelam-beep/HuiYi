import Foundation

/// Audio time is measured in samples, so an interruption never moves later captions
/// away from their matching position in the saved recording.
struct Timeline {
    private(set) var lines = [TranscriptLine]()
    private(set) var partialID: UUID?
    private(set) var recordStart: TimeInterval?
    private var boundary: Int = 0

    mutating func beginRecording(at seconds: TimeInterval) {
        finishPartial()
        recordStart = seconds
        boundary = lines.count
    }

    mutating func recognize(_ string: String, since time: TimeInterval, final: Bool) {
        let result = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.isEmpty {
            if let id = partialID, let index = lines.lastIndex(where: { $0.id == id }) {
                lines[index].text = result
            } else {
                let value = TranscriptLine(kind: .speech, text: result, time: max(0, time))
                lines.append(value)
                partialID = value.id
            }
        }
        if final { finishPartial() }
    }

    mutating func finishPartial() { partialID = nil }

    @discardableResult
    mutating func reply(_ draft: String, at time: TimeInterval) -> String? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        lines.append(TranscriptLine(kind: .reply, text: text, time: time))
        return text
    }

    mutating func gap(_ reason: String, at time: TimeInterval) {
        finishPartial()
        guard lines.last?.kind != .gap else { return }
        lines.append(TranscriptLine(kind: .gap, text: reason, time: time))
    }

    mutating func mark(_ id: UUID) {
        if let i = lines.lastIndex(where: { $0.id == id && $0.kind != .gap }) {
            lines[i].isMarked.toggle()
        } else if let i = lines.lastIndex(where: { $0.turns?.contains { $0.id == id } == true }),
                  let t = lines[i].turns?.firstIndex(where: { $0.id == id }) {
            lines[i].turns?[t].marked.toggle()
        }
    }

    mutating func correctSpeaker(_ id: UUID, to speaker: Int?) {
        guard speaker.map(SpeakerMode.names.indices.contains) ?? true else { return }
        if let i = lines.lastIndex(where: { $0.id == id && $0.kind == .speech && $0.groupMode == true }) {
            lines[i].speaker = speaker
            lines[i].speakerEdited = true
        } else if let i = lines.lastIndex(where: { $0.turns?.contains { $0.id == id } == true }),
                  let t = lines[i].turns?.firstIndex(where: { $0.id == id }) {
            lines[i].turns?[t].speaker = speaker
            lines[i].turns?[t].edited = true
        }
    }

    func speakerUpdate(id: UUID, ranges: [SpeakerRange]) -> (Int, TranscriptLine)? {
        guard let i = lines.lastIndex(where: { $0.id == id && $0.kind == .speech }), !ranges.isEmpty else { return nil }
        var line = lines[i]
        line.groupMode = true
        if line.speakerEdited != true { line.speaker = ranges.first?.channel }
        let previous = line.turns ?? []
        var updated: [SpeakerTurn] = []
        for part in ranges.dropFirst() where part.at > 0 && part.at < line.text.count {
            let relative = max(0, part.time - line.time)
            var turn = previous.first(where: { $0.index == part.at })
                ?? SpeakerTurn(index: part.at, offset: relative, speaker: part.channel)
            if !turn.edited { turn.speaker = part.channel }
            updated.append(turn)
        }
        for prior in previous where (prior.edited || prior.marked) && prior.index < line.text.count &&
            !updated.contains(where: { $0.index == prior.index }) {
            updated.append(prior)
        }
        line.turns = updated.isEmpty ? nil : updated.sorted { $0.index < $1.index }
        return lines[i] == line ? nil : (i, line)
    }

    mutating func applySpeakerUpdate(_ update: (Int, TranscriptLine)) {
        guard lines.indices.contains(update.0), lines[update.0].id == update.1.id else { return }
        lines[update.0] = update.1
    }

    func archive(created: Date, duration: TimeInterval) -> Conversation? {
        guard let start = recordStart else { return nil }
        let end = max(0, duration - start)
        let captured = lines.dropFirst(boundary).flatMap(\.speechRows).sorted { $0.time < $1.time }.map { line -> TranscriptLine in
            var copy = line
            copy.time = min(end, max(0, line.time - start))
            return copy
        }
        let first = captured.first(where: { $0.kind != .gap })?.text ?? "对话录音"
        let title = first.replacingOccurrences(of: "\n", with: " ").prefix(24)
        return Conversation(title: String(title), created: created, duration: end, lines: captured, audioFilename: nil)
    }
}
