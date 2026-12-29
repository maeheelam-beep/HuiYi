import Foundation

@main enum SpeakerTurnCheck {
    @MainActor static func main() throws {
        let legacy = Data("""
        {"id":"196B8379-0AE6-4074-836C-A5258661B493","kind":"speech","text":"旧记录","time":3,"isMarked":false}
        """.utf8)
        let line = try JSONDecoder().decode(TranscriptLine.self, from: legacy)
        precondition(line.groupMode == nil && line.speaker == nil && line.speechRows.count == 1)
        let text = "上午去吗？可以。"
        let points = SpeechAlignment(start_time: 0,
             tokens: [" 上"," 午"," 去"," 吗"," ？"," 可"," 以"," 。"],
             timestamps: [0.2,0.7,1.2,1.9,2.1,2.3,2.9,3.2]).points(for: text, offset: 6)
        precondition(points.count == 6 && points[4].index == 5 && points[4].phraseStart)
        let malformed = SpeechAlignment(start_time: 1, tokens: [" A"], timestamps: [0])
        precondition(malformed.points(for: "B", offset: 0).isEmpty)
        var stream = Timeline()
        stream.beginRecording(at: 5)
        stream.recognize(text, since: 6, final: false)
        let id = stream.lines[0].id
        let ranges = [SpeakerRange(at: 0, time: 6, channel: 0),SpeakerRange(at: 5, time: 8, channel: 1)]
        stream.applySpeakerUpdate(stream.speakerUpdate(id: id, ranges: ranges)!)
        var rows = stream.lines[0].speechRows
        precondition(rows.count == 2 && rows.map(\.text).joined() == text)
        stream.correctSpeaker(rows[1].id, to: 2)
        stream.mark(rows[1].id)
        stream.correctSpeaker(rows[0].id, to: nil)
        stream.recognize(text+"一起走。", since: 6, final: true)
        if let new = stream.speakerUpdate(id: id, ranges: ranges) { stream.applySpeakerUpdate(new) }
        rows = stream.lines[0].speechRows
        precondition(rows[0].speaker == nil && rows[0].speakerEdited == true)
        precondition(rows[1].speaker == 2 && rows[1].isMarked)
        stream.reply("收到", at: 10)
        let sent = stream.lines.last!.id
        stream.correctSpeaker(sent, to: 1)
        precondition(stream.lines.last?.speaker == nil)
        let data = stream.archive(created: Date(), duration: 12)!
        precondition(data.lines.count == 3 && data.lines.map(\.time) == [1,3,5])
        precondition(data.lines.map(\.kind) == [.speech,.speech,.reply])
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("speaker-test-"+UUID().uuidString)
        defer { try? fm.removeItem(at: folder) }
        let store = ArchiveStore(directory: folder)
        try store.save(data, recording: nil)
        try store.setSpeaker(data.id, lineID: rows[1].id, speaker: 1)
        let read = ArchiveStore(directory: folder)
        precondition(read.items.first?.lines[1].speaker == 1 && read.items.first?.lines[1].isMarked == true)
        precondition(read.items.first?.lines[0].speaker == nil && read.items.first?.lines[2].speaker == nil)
        let scores = [[Float](repeating: 0.25,count: 10)]
        var tracker = SpeakerTracker()
        tracker.start(at: 6)
        tracker.observe(id: id, lineTime: 6, until: 10, points: points, final:true)
        var a = scores[0], b = scores[0]
        a[3] = 0.74
        b[6] = 0.74
        tracker.append(Array(repeating: a, count: 20) + Array(repeating: b, count: 20))
        let split = tracker.resolve()
        precondition(split.count == 1 && split[0].1.map(\.channel) == [0,1] && split[0].1.last?.at == 5)
        print("PASS: legacy data, timed turns, manual correction, reply isolation, marks and archived offsets")
    }
}
