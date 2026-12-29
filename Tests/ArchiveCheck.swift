import Foundation

/// Standalone regression test for Core/*.swift plus Audio/PCMRecording.swift.
/// Uses synthetic samples and an isolated, disposable archive. No microphone or network.
@main @MainActor
struct ArchiveCheck {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func check(_ expression: @autoclosure () throws -> Bool,
                              _ message: String, line: Int = #line) throws {
        guard try expression() else { throw Failure("ArchiveCheck:\(line) \(message)") }
    }

    private static func timeline() throws -> Conversation {
        let date = Date(timeIntervalSinceReferenceDate: 750_000_000)
        var t = Timeline()
        t.recognize("not recorded", since: 0, final: false)
        t.reply("earlier reply", at: 1)
        try check(t.archive(created: date, duration: 2) == nil, "Transcription alone created an archive")
        t.beginRecording(at: 10)
        try check(t.partialID == nil, "Recording must start a fresh recognition segment")

        t.recognize("  下午  ", since: 10.25, final: false)
        guard let speechID = t.partialID else { throw Failure("Missing partial speech") }
        t.mark(speechID)
        // Draft stays in the editor. Only the user's confirmed display action calls reply().
        var draft = "UNSHOWN DRAFT"
        let initialCount = t.lines.count
        t.recognize("下午 3 点", since: 10.5, final: false)
        try check(t.lines.count == initialCount && draft == "UNSHOWN DRAFT", "Partial line duplication")
        try check(t.reply(" \n ", at: 10.5) == nil, "Empty reply was accepted")
        draft = "  可以，前台见。  "
        try check(t.reply(draft, at: 11) == "可以，前台见。", "Displayed reply was not normalized")
        draft = "UNSHOWN DRAFT"
        t.recognize("下午 3 点半在 lobby 见。", since: 11.25, final: true)
        try check(t.partialID == nil, "Final result remained partial")
        t.gap("来电中断", at: 12)
        t.gap("重复提示", at: 12)
        guard let gapID = t.lines.last?.id else { throw Failure("Missing gap") }
        t.mark(gapID)
        t.recognize("See you then!", since: 12.5, final: false)
        t.recognize("", since: 13, final: true)
        try check(t.partialID == nil, "Empty final result did not commit the last partial")
        guard let value = t.archive(created: date, duration: 16) else { throw Failure("Missing archive") }
        try check(value.title == "下午 3 点半在 lobby 见。", "Wrong archive title")
        try check(value.duration == 6, "Pre-recording audio counted toward duration")
        try check(value.lines.map(\.kind) == [.speech, .reply, .gap, .speech], "Timeline order or recording boundary")
        try check(value.lines.map(\.time) == [0.25, 1, 2, 2.5], "Incorrect local media offsets")
        try check(value.lines[0].id == speechID && value.lines[0].isMarked, "Partial mark or identity was lost")
        try check(value.lines[0].text == value.title && value.lines[1].text == "可以，前台见。", "Reply overwritten by ASR")
        try check(value.lines[2].id == gapID && !value.lines[2].isMarked, "Gap was duplicated or marked")
        try check(value.lines[3].text == "See you then!", "Last partial was erased")
        let encoded = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try check(!encoded.contains(draft) && !encoded.contains("earlier reply") && !encoded.contains("not recorded"),
                  "Draft or pre-recording content found in archive")
        try check(DialogueClock.label(3_601) == "1:00:01" && DialogueClock.label(.nan) == "00:00", "Clock labels")
        return value
    }

    private static func inspectWave(_ url: URL, frames: Int) throws {
        let data = try Data(contentsOf: url)
        func marker(_ start: Int) -> String {
            String(decoding: data[start..<(start + 4)], as: UTF8.self)
        }
        func number(_ start: Int, _ width: Int) -> Int {
            (0..<width).reduce(0) { $0 | (Int(data[start + $1]) << ($1 * 8)) }
        }
        try check(data.count == 44 + 2 * frames, "WAV length")
        try check(marker(0) == "RIFF" && marker(8) == "WAVE" && marker(12) == "fmt " && marker(36) == "data",
                  "WAV chunk identifiers")
        try check(number(4, 4) == data.count - 8 && number(40, 4) == 2 * frames, "WAV chunk sizes")
        try check(number(16, 4) == 16 && number(20, 2) == 1 && number(22, 2) == 1, "Expected mono PCM")
        try check(number(24, 4) == 16_000 && number(28, 4) == 32_000, "Sample or byte rate")
        try check(number(32, 2) == 2 && number(34, 2) == 16, "Block alignment or bit depth")
        if frames >= 7 {
            let sample = (0..<7).map { Int16(bitPattern: UInt16(number(44 + $0 * 2, 2))) }
            try check(sample == [0, 16383, -16383, 32767, -32767, 0, 0], "PCM clipping or non-finite conversion")
        }
    }

    private static func makeWave(_ store: ArchiveStore) throws -> URL {
        let url = try store.stagingURL()
        let writer = try PCMRecording(url: url)
        try inspectWave(url, frames: 0)
        try writer.append([0, 0.5, -0.5, 2, -2, .nan, .infinity])
        try writer.checkpoint()
        try inspectWave(url, frames: 7)
        try writer.append(Array(repeating: 0, count: 80_000 - 7))
        try inspectWave(url, frames: 80_000)
        try writer.append(Array(repeating: 0, count: 16_000))
        try writer.close()
        try writer.close()
        try inspectWave(url, frames: 96_000)
        return url
    }

    private static func testArchive(in folder: URL) throws {
        let fm = FileManager.default
        let value = try timeline()
        var textOnly = value
        textOnly.id = UUID()
        textOnly.created = value.created.addingTimeInterval(-60)
        textOnly.audioFilename = "ignored.wav"
        let first = ArchiveStore(directory: folder)
        try check(first.problem == nil && first.items.isEmpty, "Failed to open empty archive")
        let empty = try PCMRecording(url: first.stagingURL())
        try empty.close()
        do {
            try first.save(value, recording: empty.url)
            throw Failure("Empty recording accepted")
        } catch ArchiveIssue.invalidAudio {}
        try check(first.items.isEmpty, "Invalid capture left a record")
        try first.save(textOnly, recording: nil)
        try check(first.items.first?.audioFilename == nil, "Stale audio reference in text-only archive")
        let source = try makeWave(first)
        try first.save(value, recording: source)
        try check(!fm.fileExists(atPath: source.path), "Staging file not consumed")

        let reopened = ArchiveStore(directory: folder)
        try check(reopened.problem == nil && reopened.items.map(\.id) == [value.id, textOnly.id], "Reload or sorting")
        try check(!fm.fileExists(atPath: empty.url.path), "Abandoned capture not cleared at startup")
        let row = reopened.items[0]
        guard let wav = reopened.audioURL(for: row) else { throw Failure("Saved WAV not found") }
        try inspectWave(wav, frames: 96_000)
        try check(reopened.audioURL(for: reopened.items[1]) == nil, "Text-only record gained a recording")
        try check(row.lines == value.lines, "Stored lines changed on reload")
        try reopened.toggleMark(row.id, lineID: row.lines[1].id)
        let valid = [SummaryItem(text: "已约见面", sources: [row.lines[0].id, row.lines[1].id])]
        try reopened.setSummary(valid, for: row.id)
        let badIDs: [[UUID]] = [[], [row.lines[2].id], [row.lines[0].id, UUID()]]
        for ids in badIDs {
            do {
                try reopened.setSummary([SummaryItem(text: "无效来源", sources: ids)], for: row.id)
                throw Failure("Invalid summary source accepted")
            } catch ArchiveIssue.invalidSource {}
        }
        let updated = ArchiveStore(directory: folder)
        try check(updated.items[0].summary == valid, "Bad summary overwrote valid sources")
        try check(updated.items[0].lines[1].isMarked, "Mark not persisted")
        try updated.removeAudio(row.id)
        try check(!fm.fileExists(atPath: wav.path), "Audio-only delete left a recording")
        let cleaned = ArchiveStore(directory: folder)
        try check(cleaned.items[0].audioFilename == nil && cleaned.items[0].summary == valid,
                  "Audio deletion lost metadata or retained a reference")
        try check(cleaned.items[0].lines.map(\.text) == row.lines.map(\.text), "Audio deletion lost transcript")
        var extra = value
        extra.id = UUID()
        try cleaned.save(extra, recording: makeWave(cleaned))
        try cleaned.delete(extra.id)
        try cleaned.delete(row.id)
        try cleaned.delete(textOnly.id)
        try check(ArchiveStore(directory: folder).items.isEmpty, "Deleted record reappeared on restart")
        try check(try fm.contentsOfDirectory(atPath: folder.path).isEmpty, "Orphaned audio or manifest")
    }

    private static func testReview(in folder: URL) throws {
        let fm = FileManager.default
        let store = ArchiveStore(directory: folder)
        let a = TranscriptLine(kind: .speech, text: "明天十点见。", time: 0, speaker: 0, groupMode: true)
        let b = TranscriptLine(kind: .reply, text: "好，我带合同。", time: 1)
        let gap = TranscriptLine(kind: .gap, text: "收音中断", time: 2)
        let c = TranscriptLine(kind: .speech, text: "需要签字吗？", time: 3, speaker: 1, groupMode: true)
        let extra = TranscriptLine(kind: .speech, text: "谢谢。", time: 4, speaker: 0, groupMode: true)
        let privateLine = TranscriptLine(kind: .speech, text: "仅留本机", time: 5, speaker: 2, groupMode: true)
        let blank = TranscriptLine(kind: .speech, text: "  ", time: 5.5)
        let approved = [a, b, c, extra]
        let record = Conversation(title: "会面安排", created: Date(), duration: 6,
                                  lines: [a, b, gap, c, extra, privateLine, blank], audioFilename: nil)
        let id = record.id
        try store.save(record, recording: makeWave(store))
        let wav = folder.appendingPathComponent(id.uuidString + ".wav")
        let manifest = folder.appendingPathComponent(id.uuidString + ".json")
        let legacy = SummaryItem(text: "约好见面", sources: [a.id, b.id])
        try store.setSummary([legacy], for: id)
        let oldJSON = try String(contentsOf: manifest, encoding: .utf8)
        try check(!oldJSON.contains("reviewSourceIDs") && !oldJSON.contains("completed"), "Legacy JSON contains new keys")
        let reader = ArchiveStore(directory: folder)
        try check(reader.items[0].summary == [legacy] && reader.items[0].summary[0].kind == nil &&
                  reader.items[0].reviewCreated == nil, "Old summary did not reopen")

        let overview = SummaryItem(text: "双方明天见面。", sources: [a.id, b.id], kind: .overview)
        let speaker = SummaryItem(text: "提议明天见面", sources: [a.id], kind: .speaker)
        let action = SummaryItem(text: "带合同", sources: [a.id, b.id], kind: .action, completed: true)
        let points = [overview, speaker, action,
                      SummaryItem(text: "十点", sources: [a.id], kind: .fact),
                      SummaryItem(text: "已约好见面", sources: [a.id, b.id], kind: .agreement),
                      SummaryItem(text: "是否签字", sources: [c.id], kind: .question)]
        try reader.toggleMark(id, lineID: a.id)
        try reader.saveReview(points, for: id, selected: approved, includeSpeakers: true)
        let fresh = reader.items[0]
        try check(fresh.reviewSourceIDs == approved.map(\.id) && fresh.reviewIncludedRoles == true &&
                  fresh.reviewLabelsChanged == false && fresh.reviewCreated != nil, "Lost review metadata")
        try check(fresh.lines[0].isMarked && fresh.summary[2].completed == false, "Lost newer mark or accepted remote tick")
        try reader.toggleReviewAction(id, pointID: action.id)
        let edited = reader.items[0]
        try check(ArchiveStore(directory: folder).items.first == edited && edited.summary[2].completed == true,
                  "Checked action did not persist")

        func reject(_ result: [SummaryItem], _ selection: [TranscriptLine], roles: Bool = true) throws {
            let before = reader.items[0]
            do {
                try reader.saveReview(result, for: id, selected: selection, includeSpeakers: roles)
                throw Failure("Invalid source selection accepted")
            } catch ArchiveIssue.invalidSource {}
            try check(reader.items[0] == before && ArchiveStore(directory: folder).items.first == before,
                      "Failure changed existing review")
        }
        try reject([legacy], approved)
        try reject([overview, legacy], approved)
        try reject([action], approved)
        try reject([overview, SummaryItem(text: "重复", sources: [a.id], kind: .overview)], approved)
        try reject([overview, action, action], approved)
        try reject([overview, speaker], approved, roles: false)
        try reject([overview, SummaryItem(text: "混淆", sources: [a.id, c.id], kind: .speaker)], approved)
        try reject([overview, SummaryItem(text: "代做", sources: [c.id], kind: .action)], approved)
        for ids in [[], [privateLine.id], [gap.id], [blank.id], [b.id, b.id], [UUID()]] {
            try reject([overview, SummaryItem(text: "引用", sources: ids, kind: .fact)], approved)
        }
        var changed = a
        changed.text = "已变更"
        for lines in [[], [a, b, gap], [a, b, blank], [a, b, b], [b, a], [changed, b]] {
            try reject([overview], lines)
        }
        do {
            try reader.toggleReviewAction(id, pointID: overview.id)
            throw Failure("Overview treated as a task")
        } catch ArchiveIssue.invalidSource {}

        // Simulate a disk write failure without touching any file outside this test.
        let blocked = folder.appendingPathComponent("stored.json")
        try fm.moveItem(at: manifest, to: blocked)
        try fm.createDirectory(at: manifest, withIntermediateDirectories: false)
        do {
            try reader.saveReview([overview], for: id, selected: approved, includeSpeakers: false)
            throw Failure("Replacing a directory should not succeed")
        } catch is CocoaError {}
        try fm.removeItem(at: manifest)
        try fm.moveItem(at: blocked, to: manifest)
        try check(reader.items[0] == edited && ArchiveStore(directory: folder).items.first == edited,
                  "Disk failure changed committed review")

        try reader.setSpeaker(id, lineID: a.id, speaker: 0)
        try reader.setSpeaker(id, lineID: privateLine.id, speaker: 1)
        try check(reader.items[0].reviewLabelsChanged == false, "Spurious attribution warning")
        try reader.setSpeaker(id, lineID: extra.id, speaker: 1)
        try check(ArchiveStore(directory: folder).items[0].reviewLabelsChanged == true, "Lost role-change warning")
        try reject(points, approved)

        let same = SummaryItem(text: action.text, sources: [b.id, a.id], kind: .action)
        let newTask = SummaryItem(text: action.text, sources: [b.id], kind: .action)
        let rephrased = SummaryItem(text: "确认合同", sources: action.sources, kind: .action)
        try reader.saveReview([overview, same, newTask, rephrased], for: id,
                              selected: approved, includeSpeakers: false)
        let result = reader.items[0]
        try check(result.summary.map(\.completed) == [nil, true, false, false] &&
                  result.reviewLabelsChanged == false, "Incorrect state after regeneration")
        try reader.setSpeaker(id, lineID: a.id, speaker: 1)
        try check(reader.items[0].reviewLabelsChanged == false, "Label-free review marked stale")
        try reader.toggleReviewAction(id, pointID: same.id)
        try check(reader.items[0].summary[1].completed == false, "Cannot undo completion")
        let lines = reader.items[0].lines
        try reader.removeReview(id)
        let cleaned = ArchiveStore(directory: folder)
        let remaining = cleaned.items[0]
        try check(remaining.summary.isEmpty && remaining.reviewCreated == nil && remaining.reviewSourceIDs == nil &&
                  remaining.reviewIncludedRoles == nil && remaining.reviewLabelsChanged == nil,
                  "Clearing the review left metadata")
        try check(remaining.lines == lines && cleaned.audioURL(for: remaining) == wav, "Review removal modified source")
        try inspectWave(wav, frames: 96_000)
        try cleaned.delete(id)
    }

    private static func testMeeting(in folder: URL) throws {
        let fm = FileManager.default
        let a = TranscriptLine(kind: .speech, text: "周三看设计稿。", time: 1, speaker: 0, groupMode: true)
        let b = TranscriptLine(kind: .reply, text: "我周三带设计稿。", time: 3)
        let c = TranscriptLine(kind: .speech, text: "我周二发样品。", time: 4, speaker: 1, groupMode: true)
        let gap = TranscriptLine(kind: .gap, text: "暂停", time: 4.5)
        let extra = TranscriptLine(kind: .speech, text: "未选择", time: 5, speaker: 2, groupMode: true)
        let approved = [a, b, c]
        let record = Conversation(title: "设计评审", created: Date(), duration: 6,
                                  lines: approved + [gap, extra], audioFilename: nil)
        let id = record.id
        let seed = ArchiveStore(directory: folder)
        try seed.save(record, recording: makeWave(seed))
        let daily = [SummaryItem(text: "周三评审", sources: [a.id], kind: .overview)]
        try seed.saveReview(daily, for: id, selected: [a], includeSpeakers: true)
        let manifest = folder.appendingPathComponent(id.uuidString + ".json")
        let previous = try String(contentsOf: manifest, encoding: .utf8)
        let store = ArchiveStore(directory: folder)
        try check(!previous.contains("\"meeting\"") && store.items.first?.meeting == nil &&
                  store.items.first?.summary == daily, "Pre-meeting review incompatible")
        let overview = MeetingPoint(kind: .overview, text: "周三评审。", sources: [a.id], completed: true)
        let topic = MeetingPoint(kind: .topic, text: "带设计稿。", sources: [a.id, b.id], title: "设计")
        let base = [overview, topic]
        let me = MeetingPoint(kind: .action, text: "带设计稿", sources: [a.id, b.id],
                              owner: "我", deadline: "周三", completed: true)
        let them = MeetingPoint(kind: .action, text: "发样品", sources: [c.id], owner: "说话人 B", deadline: "周二")
        let speaker = MeetingPoint(kind: .speaker, text: "负责样品。", sources: [c.id])
        let personal = MeetingPoint(kind: .personal, text: "我带设计稿。", sources: [b.id])
        let points = base + [me, them, speaker, personal,
                             MeetingPoint(kind: .overview, text: "周二发样品。", sources: [c.id])]
        try store.toggleMark(id, lineID: c.id)
        try store.saveMeeting(points, for: id, selected: approved, includeSpeakers: true)
        let first = store.items[0]
        try check(first.lines[2].isMarked && first.summary == daily &&
                  first.meeting?.sourceIDs == approved.map(\.id) && first.meeting?.includedRoles == true &&
                  first.meeting?.points.map(\.completed) == [nil, nil, false, false, nil, nil, nil],
                  "Minutes lost local state or accepted server-provided ticks")
        try store.toggleMeetingAction(id, pointID: me.id)
        let checked = store.items[0]
        try check(checked.meeting?.points[2].completed == true &&
                  ArchiveStore(directory: folder).items.first == checked, "Meeting task did not reopen")

        func reject(_ points: [MeetingPoint], lines: [TranscriptLine]? = nil, roles: Bool = true) throws {
            let before = store.items[0]
            do {
                try store.saveMeeting(points, for: id, selected: lines ?? approved,
                                      includeSpeakers: roles)
                throw Failure("Invalid meeting accepted")
            } catch ArchiveIssue.invalidSource {}
            try check(store.items[0] == before && ArchiveStore(directory: folder).items.first == before,
                      "Invalid meeting altered the archive")
        }
        try reject([overview])
        try reject([topic])
        try reject(base + [topic])
        try reject(base + [speaker], roles: false)
        try reject(base + [personal], roles: false)
        try reject(base + [me], roles: false)
        try reject(base + [them], roles: false)
        try reject(base + [MeetingPoint(kind: .speaker, text: "混淆", sources: [a.id, c.id])])
        try reject(base + [MeetingPoint(kind: .action, text: "发样品", sources: [c.id], owner: "我")])
        try reject(base + [MeetingPoint(kind: .action, text: "发样品", sources: [c.id], owner: "说话人 A")])
        try reject(base + [MeetingPoint(kind: .decision, text: " ", sources: [a.id])])
        for invalid in [[], [a.id, a.id], [UUID()], [extra.id], [gap.id]] {
            try reject(base + [MeetingPoint(kind: .question, text: "核对", sources: invalid)])
        }
        var altered = a
        altered.text = "已改期"
        for invalid in [[], [b, a], [a, b, a], [a, b, gap], [altered, b]] {
            try reject(base, lines: invalid)
        }
        do {
            try store.toggleMeetingAction(id, pointID: topic.id)
            throw Failure("Topic was checked as a task")
        } catch ArchiveIssue.invalidSource {}

        // A failure during final commit must leave the existing report intact.
        let blocked = folder.appendingPathComponent("backup.tmp")
        try fm.moveItem(at: manifest, to: blocked)
        try fm.createDirectory(at: manifest, withIntermediateDirectories: false)
        do {
            try store.saveMeeting(base, for: id, selected: approved, includeSpeakers: true)
            throw Failure("Unexpectedly replaced a folder with a meeting")
        } catch is CocoaError {}
        try fm.removeItem(at: manifest)
        try fm.moveItem(at: blocked, to: manifest)
        try check(store.items.first == checked && ArchiveStore(directory: folder).items.first == checked,
                  "Disk failure replaced committed meeting")

        let same = MeetingPoint(kind: .action, text: me.text, sources: [b.id, a.id], owner: "我", deadline: "周三")
        let different = [MeetingPoint(kind: .action, text: me.text, sources: [b.id], owner: "我", deadline: "周三"),
                         MeetingPoint(kind: .action, text: me.text, sources: me.sources, owner: "我"),
                         MeetingPoint(kind: .action, text: me.text, sources: me.sources, deadline: "周三")]
        try store.saveMeeting(base + [same] + different, for: id, selected: approved, includeSpeakers: true)
        try check(store.items[0].meeting?.points.map(\.completed) == [nil, nil, true, false, false, false],
                  "Only unchanged assignments should retain completion")
        try store.toggleMeetingAction(id, pointID: same.id)
        try check(store.items[0].meeting?.points[2].completed == false, "Meeting action cannot be unchecked")
        try store.setSpeaker(id, lineID: a.id, speaker: 0)
        try store.setSpeaker(id, lineID: extra.id, speaker: 1)
        try check(store.items[0].meeting?.labelsChanged == false, "False label warning")
        try store.setSpeaker(id, lineID: c.id, speaker: 0)
        let stale = ArchiveStore(directory: folder).items[0]
        try check(stale.meeting?.labelsChanged == true && stale.reviewLabelsChanged == false,
                  "Meeting and daily warnings not scoped to approved labels")
        try reject(points)
        try store.saveMeeting(base, for: id, selected: approved, includeSpeakers: false)
        try store.setSpeaker(id, lineID: a.id, speaker: 1)
        let fresh = store.items[0]
        try check(fresh.meeting?.labelsChanged == false && fresh.reviewLabelsChanged == true,
                  "Unlabelled meeting marked stale")
        try store.removeMeeting(id)
        let preserved = ArchiveStore(directory: folder).items[0]
        try check(preserved.meeting == nil && preserved.summary == daily && preserved.lines == fresh.lines &&
                  store.audioURL(for: preserved) != nil, "Meeting deletion damaged daily review or sources")
        try store.saveMeeting(base, for: id, selected: approved, includeSpeakers: false)
        let report = store.items[0].meeting
        try store.removeReview(id)
        let independent = ArchiveStore(directory: folder).items[0]
        try check(independent.meeting == report && independent.summary.isEmpty,
                  "Deleting a daily review damaged the meeting")
        try store.delete(id)

        // The daily 600-line limit must not be applied to a combined meeting.
        let lines = (0..<1201).map { TranscriptLine(kind: .speech, text: "片段 \($0)", time: Double($0)) }
        let long = Conversation(title: "分段评审", created: Date(), duration: 1201, lines: lines, audioFilename: nil)
        try store.save(long, recording: nil)
        let merged = [MeetingPoint(kind: .overview, text: "跨段综述", sources: [lines[0].id, lines[1200].id]),
                      MeetingPoint(kind: .topic, text: "跨段讨论", sources: [lines[599].id, lines[601].id])]
        try store.saveMeeting(merged, for: long.id, selected: lines, includeSpeakers: false)
        let combined = ArchiveStore(directory: folder).items.first?.meeting
        try check(combined?.sourceIDs == lines.map(\.id) && combined?.points == merged,
                  "Long meeting lost references between chunks")
        try store.delete(long.id)
    }

    private static func stagedTimeline() -> Timeline {
        var t = Timeline()
        t.recognize("BEFORE", since: 1, final: true)
        t.reply("BEFORE", at: 3)
        t.beginRecording(at: 10)
        t.recognize("前台", since: 11, final: false)
        t.mark(t.partialID!)
        t.reply("可以。", at: 12)
        return t
    }

    private static func testRecovery(in folder: URL) throws {
        let fm = FileManager.default
        let when = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let store = ArchiveStore(directory: folder)
        let recording = try makeWave(store)
        let snapshot = recording.deletingPathExtension().appendingPathExtension("snapshot")
        var t = Timeline()
        t.recognize("BEFORE", since: 0, final: true)
        store.checkpoint(timeline: t, created: when, duration: 1, recording: recording)
        store.flushCheckpoints()
        try check(!fm.fileExists(atPath: snapshot.path), "Only-transcribe session persisted")
        t = stagedTimeline()
        store.checkpoint(timeline: t, created: when, duration: 13, recording: recording)
        t.recognize("前台见。", since: 11, final: false)
        store.checkpoint(timeline: t, created: when, duration: 15, recording: recording)
        store.flushCheckpoints()
        try check(!(try String(contentsOf: snapshot, encoding: .utf8)).contains("BEFORE"), "Pre-recording text leaked")

        // Model a process killed between periodic header writes, then midway
        // through a two-byte PCM frame. Discovery must not modify the file.
        let h = try FileHandle(forWritingTo: recording)
        try h.seek(toOffset: 4); try h.write(contentsOf: Data(repeating: 0, count: 4))
        try h.seek(toOffset: 40); try h.write(contentsOf: Data(repeating: 0, count: 4))
        try h.seekToEnd(); try h.write(contentsOf: Data([0xff])); try h.close()
        let before = try Data(contentsOf: recording)
        let reopened = ArchiveStore(directory: folder)
        try check(reopened.items.isEmpty && reopened.recoveries.count == 1, "Missing or automatically saved partial recording")
        let item = reopened.recoveries[0]
        try check(item.hasAudio && item.created == when && item.duration == 6 && item.lineCount == 2,
                  "Recovery did not use actual length and latest snapshot")
        try check(try Data(contentsOf: recording) == before, "Discovery modified the WAV")
        let final = folder.appendingPathComponent(item.id.uuidString + ".wav")
        // Simulate a crash after creating the final hard link but before writing the manifest.
        try fm.linkItem(at: recording, to: final)
        let row = try reopened.recover(item.id, keepAudio: true)
        try check(row.id == item.id && row.duration == 6 && row.lines.map(\.text) == ["前台见。", "可以。"],
                  "Stale snapshot, unconfirmed draft or pre-recording leak")
        try check(row.lines[0].isMarked && row.lines.map(\.time) == [1, 2], "Lost marker or relative offsets")
        try inspectWave(final, frames: 96_000)
        try check(!fm.fileExists(atPath: recording.path) && !fm.fileExists(atPath: snapshot.path), "Recovery staging survived")
        do {
            try reopened.recover(item.id, keepAudio: true)
            throw Failure("Duplicate recovery succeeded")
        } catch ArchiveIssue.missing {}
        // Model a kill after a successful commit but before removal of the temporary names.
        try fm.linkItem(at: final, to: recording)
        try JSONEncoder().encode(row).write(to: snapshot)
        let completed = ArchiveStore(directory: folder)
        try check(completed.items.count == 1 && completed.recoveries.isEmpty, "Committed data prompted twice")
        try inspectWave(final, frames: 96_000)
        try completed.delete(item.id)

        let legacy = try makeWave(store)
        let audioOnly = ArchiveStore(directory: folder)
        try check(audioOnly.recoveries.count == 1 && audioOnly.recoveries[0].lineCount == 0, "Legacy WAV not offered")
        let audioID = audioOnly.recoveries[0].id
        do {
            try audioOnly.recover(audioID, keepAudio: false)
            throw Failure("Empty recovery deleted the only original")
        } catch ArchiveIssue.invalidAudio {}
        let blocker = folder.appendingPathComponent(audioID.uuidString + ".wav")
        try Data("unrelated".utf8).write(to: blocker)
        do {
            try audioOnly.recover(audioID, keepAudio: true)
            throw Failure("Overwrote conflicting target")
        } catch let e as CocoaError where e.code == .fileWriteFileExists {}
        try check(fm.fileExists(atPath: legacy.path) && audioOnly.recoveries.count == 1, "Failed save discarded capture")
        try check(try Data(contentsOf: blocker) == Data("unrelated".utf8), "Unrelated file changed")
        try fm.removeItem(at: blocker)
        let audio = try audioOnly.recover(audioID, keepAudio: true)
        try check(audio.lines.isEmpty && audioOnly.audioURL(for: audio) != nil, "Audio-only invented captions")
        try audioOnly.delete(audioID)

        // A normal text-only save or an explicit discard cannot be undone by
        // delayed writes. A valid text snapshot can survive loss of its audio.
        for mode in ["text", "discard", "drop", "missing", "tombstone"] {
            let path = try makeWave(store)
            store.checkpoint(timeline: t, created: when, duration: 16, recording: path)
            if mode == "text" {
                try store.saveRecording(t.archive(created: when, duration: 16)!, recording: path, keepAudio: false)
                try store.discardRecording(path)
                let reader = ArchiveStore(directory: folder)
                try check(reader.items.count == 1 && reader.items[0].audioFilename == nil, "Text only retained audio")
                try reader.delete(reader.items[0].id)
            } else if mode == "discard" {
                try store.discardRecording(path)
                store.flushCheckpoints()
            } else {
                store.flushCheckpoints()
                if mode == "missing" { try fm.removeItem(at: path) }
                let reader = ArchiveStore(directory: folder)
                try check(reader.recoveries.count == 1, "Missing staged entry")
                let id = reader.recoveries[0].id
                if mode == "drop" {
                    try reader.discardRecovery(id)
                } else if mode == "missing" {
                    try check(!reader.recoveries[0].hasAudio, "Missing file advertised as playable")
                    let recovered = try reader.recover(id, keepAudio: false)
                    try check(recovered.audioFilename == nil && recovered.lines.count == 2, "Could not salvage text")
                    try reader.delete(id)
                } else {
                    try Data(id.uuidString.utf8).write(to: path.deletingPathExtension().appendingPathExtension("discard"))
                }
            }
            let after = ArchiveStore(directory: folder)
            try check(after.recoveries.isEmpty && after.items.isEmpty, "Finished capture reappeared: " + mode)
            try check(try fm.contentsOfDirectory(atPath: folder.path).isEmpty, "Orphaned metadata: " + mode)
        }

        let bad = try store.stagingURL()
        let bytes = Data(repeating: 1, count: 100)
        try bytes.write(to: bad)
        let unrelated = folder.appendingPathComponent("unsaved-unknown.wav")
        try bytes.write(to: unrelated)
        let symbolic = try store.stagingURL()
        try fm.createSymbolicLink(at: symbolic, withDestinationURL: unrelated)
        let broken = ArchiveStore(directory: folder)
        try check(broken.recoveries.isEmpty && broken.problem != nil, "Corrupt WAV offered")
        try check(try Data(contentsOf: bad) == bytes && Data(contentsOf: unrelated) == bytes, "Damaged foreign content")
    }

    private static func testDailyPresentation(in base: URL) throws {
        let folder = base.appendingPathComponent("daily-fields")
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = TranscriptLine(kind: .speech, text: "周五下午四点在星河广场见面，好吗？", time: 0)
        let b = TranscriptLine(kind: .speech, text: "明早去北门取票。", time: 20)
        let store = ArchiveStore(directory: folder)
        let conversation = Conversation(title: "安排", created: Date(), duration: 24,
                                        lines: [a, b], audioFilename: nil)
        try store.save(conversation, recording: nil)
        let lead = SummaryItem(text: "提议周五下午四点在星河广场见面，尚未确认。", sources: [a.id], kind: .overview)
        let old = [
            lead,
            SummaryItem(text: "见面时间建议为周五下午四点。", sources: [a.id], kind: .fact),
            SummaryItem(text: "见面地点建议为星河广场。", sources: [a.id], kind: .fact),
            SummaryItem(text: "周五下午四点、星河广场的见面是否确定？", sources: [a.id], kind: .question)
        ]
        let before = DailyReview(old)
        try check(before.groups.count == 1 && before.groups[0].sources == [a.id] && before.remaining.isEmpty,
                  "Consolidate repeated legacy facts and question")
        try check(before.groups[0].rows.map(\.value) == ["周五下午四点","星河广场","见面","待确认"],
                  "Legacy event lost its status or changed")
        var different = old
        different[2].sources = [b.id]
        try check(DailyReview(different).groups.isEmpty, "Mixed unrelated legacy events")
        different = old
        different[0].text = "原定周五下午四点在星河广场见面，现已取消。"
        try check(DailyReview(different).groups.isEmpty, "Lost legacy cancellation")
        let more = SummaryItem(text: "是否需要带证件？", sources: [a.id], kind: .question)
        try check(DailyReview(old + [more]).remaining == [more], "Unrelated question discarded")
        try check(DailyReview([lead]).groups.isEmpty, "No fields should be invented for prose")
        let rows = [
            lead,
            SummaryItem(text: "星河广场", sources: [a.id], kind: .fact, field: .place, group: 1),
            SummaryItem(text: "周五下午四点", sources: [a.id], kind: .fact, field: .time, group: 1),
            SummaryItem(text: "待确认", sources: [a.id], kind: .fact, field: .status, group: 1),
            SummaryItem(text: "明早", sources: [b.id], kind: .fact, field: .time, group: 2),
            SummaryItem(text: "北门", sources: [b.id], kind: .fact, field: .place, group: 2),
            SummaryItem(text: "取票", sources: [b.id], kind: .fact, field: .event, group: 2),
            more
        ]
        try store.saveReview(rows, for: conversation.id, selected: [a,b], includeSpeakers: false)
        let reopened = ArchiveStore(directory: folder).items.first?.summary
        try check(reopened == rows, "Daily summary did not reopen")
        let organized = DailyReview(reopened ?? [])
        try check(organized.groups.map(\.sources) == [[a.id],[b.id]] && organized.remaining == [more],
                  "Lost a separate plan or question")
        try check(organized.groups[0].rows.map(\.field) == [.time,.place,.status], "Wrong daily field order")
        var invalid = rows
        invalid[1].group = -1
        do {
            try store.saveReview(invalid, for: conversation.id, selected: [a,b], includeSpeakers: false)
            throw Failure("Negative group accepted")
        } catch ArchiveIssue.invalidSource {}
        try check(store.items.first?.summary == rows, "Invalid fields should not replace saved results")
        let privateLine = TranscriptLine(kind:.speech,text:"需要核对银行卡号。",time:5)
        try check(DailyReview.shouldRemind([privateLine]) && !DailyReview.shouldRemind([a]),
                  "Privacy reminder did not follow selection")
        print("PASS: daily summary field order, legacy, duplicate references, questions, grouping, recovery and privacy reminder.")
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchiveCheck-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try testArchive(in: root)
        try testReview(in: root)
        try testDailyPresentation(in: root)
        print("Review checks passed (legacy, opt-in, citations, correction, task state, rollback, review-only deletion).")
        try testMeeting(in: root)
        print("Meeting checks passed (compatibility, opt-in, citations, corrections, tasks, rollback, independent deletion).")
        try testRecovery(in: root)
        print("Archive checks passed (boundaries, marks, partial WAV repair, text and audio recovery, interrupted save/discard, invalid files, deletion).")
    }
}
