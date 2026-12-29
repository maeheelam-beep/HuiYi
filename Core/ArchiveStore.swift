import Foundation
import Combine

enum ArchiveIssue: LocalizedError {
    case missing, invalidSource, invalidAudio
    var errorDescription: String? {
        switch self {
        case .missing: return "这段记录已不在本机。"
        case .invalidSource: return "无法核对复盘内容和原句，已保留原有记录。"
        case .invalidAudio: return "没有可用录音，请只保留文字。"
        }
    }
}

struct PendingRecording: Identifiable, Equatable {
    let id: UUID
    let created: Date
    let duration: TimeInterval
    let lineCount: Int
    let hasAudio: Bool
}

@MainActor final class ArchiveStore: ObservableObject {
    @Published private(set) var items: [Conversation] = []
    @Published private(set) var recoveries: [PendingRecording] = []
    @Published var problem: String?
    private struct Checkpoint: Sendable {
        let id: UUID
        let timeline: Timeline
        let created: Date
        let duration: TimeInterval
    }
    private let io = DispatchQueue(label: "com.duologue.checkpoint", qos: .utility)
    private var waiting: Checkpoint?
    private var delayed: Task<Void, Never>?
    private var lastSubmitted = -Double.infinity
    private let root: URL
    private let fm = FileManager.default

    init(directory: URL? = nil) {
        root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Conversations", isDirectory: true)
        do {
            try prepare()
            let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "json" {
                guard let c = try? JSONDecoder().decode(Conversation.self, from: Data(contentsOf: file)),
                      file.lastPathComponent == c.id.uuidString + ".json" else {
                    problem = "有一份记录暂时无法读取，原文件仍在本机。"
                    continue
                }
                items.append(c)
            }
            items.sort { $0.created > $1.created }
            loadPending(files)
        } catch { problem = "本机记录暂时无法读取。请检查可用空间并重新打开。" }
    }

    private func prepare() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        var folder = root
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
        #endif
    }

    func stagingURL() throws -> URL {
        try prepare()
        return root.appendingPathComponent("unsaved-" + UUID().uuidString + ".wav")
    }

    // Only UUID-based capture names created by stagingURL() are eligible.
    private func pendingURL(_ id: UUID, _ ext: String) -> URL {
        root.appendingPathComponent("unsaved-" + id.uuidString + "." + ext)
    }

    private func pendingID(_ file: URL) -> UUID? {
        let ext = file.pathExtension
        guard ["wav", "snapshot", "discard"].contains(ext) else { return nil }
        let name = file.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("unsaved-"), let id = UUID(uuidString: String(name.dropFirst(8))),
              file.isFileURL else { return nil }
        let expected = pendingURL(id, ext)
        if file.path != expected.path {
            // Directory enumeration may resolve /var to /private/var. Compare
            // only canonical parents, never dereference a staged file itself.
            guard file.lastPathComponent == expected.lastPathComponent,
                  file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
                  root.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        }
        return id
    }

    private func recordingID(_ file: URL) throws -> UUID {
        guard file.pathExtension == "wav", let id = pendingID(file) else { throw ArchiveIssue.invalidAudio }
        return id
    }

    // Retain only the latest pending edit. Snapshot serialization, including
    // filtering pre-recording lines and calculating offsets, runs off the UI.
    func checkpoint(timeline: Timeline, created: Date, duration: TimeInterval, recording: URL) {
        guard timeline.recordStart != nil, let id = try? recordingID(recording) else { return }
        if let waiting, waiting.id != id { submitCheckpoint() }
        waiting = Checkpoint(id: id, timeline: timeline, created: created, duration: duration)
        let delay = 1.0 - (ProcessInfo.processInfo.systemUptime - lastSubmitted)
        if delay <= 0 {
            submitCheckpoint()
        } else if delayed == nil {
            delayed = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.submitCheckpoint()
            }
        }
    }

    private func submitCheckpoint() {
        delayed?.cancel()
        delayed = nil
        guard let snapshot = waiting else { return }
        waiting = nil
        lastSubmitted = ProcessInfo.processInfo.systemUptime
        let url = pendingURL(snapshot.id, "snapshot")
        let wav = pendingURL(snapshot.id, "wav")
        io.async { [weak self] in
            guard FileManager.default.fileExists(atPath: wav.path),
                  var value = snapshot.timeline.archive(created: snapshot.created, duration: snapshot.duration),
                  value.lines.contains(where: { $0.kind != .gap }) else { return }
            value.id = snapshot.id
            do {
                try Self.writeData(JSONEncoder().encode(value), to: url)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.problem = "临时字幕未能写入，异常退出时可能只能找回部分内容。"
                }
            }
        }
    }

    func flushCheckpoints() {
        submitCheckpoint()
        io.sync {}
    }

    private func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw ArchiveIssue.invalidAudio }
            return attrs
        } catch let e as CocoaError where e.code == .fileNoSuchFile || e.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func readSnapshot(_ id: UUID) throws -> Conversation? {
        let url = pendingURL(id, "snapshot")
        guard try attributes(url) != nil else { return nil }
        let data = try Data(contentsOf: url)
        guard let c = try? JSONDecoder().decode(Conversation.self, from: data),
              c.id == id, c.audioFilename == nil, c.duration >= 0, c.duration.isFinite,
              c.created.timeIntervalSinceReferenceDate.isFinite,
              Set(c.lines.map(\.id)).count == c.lines.count else {
            problem = "有一份临时字幕无法读取，已保留原文件。"
            return nil
        }
        return c
    }

    // A file may be protected when iOS is locked. Never use a read error as
    // evidence that the capture is empty, complete or deliberately discarded.
    private func loadPending(_ files: [URL]) {
        for id in Set(files.compactMap(pendingID)) {
            do {
                if let committed = items.first(where: { $0.id == id }) {
                    // A process kill between manifest commit and cleanup leaves
                    // the same recording under two names. The manifest wins.
                    if committed.audioFilename != nil {
                        guard let url = audioURL(for: committed), try attributes(url) != nil else {
                            throw ArchiveIssue.invalidAudio
                        }
                    }
                    try cleanup(id)
                    continue
                }
                let intent = pendingURL(id, "discard")
                if try attributes(intent) != nil,
                   try Data(contentsOf: intent) == Data(id.uuidString.utf8) {
                    try cleanup(id)
                    continue
                }
                let wav = pendingURL(id, "wav")
                let audio = try attributes(wav)
                let value = try readSnapshot(id)
                var frames = 0
                if let audio {
                    do {
                        frames = try PCMRecording.sampleCount(at: wav)
                        if frames == 0, (audio[.size] as? NSNumber)?.intValue == 44,
                           try attributes(pendingURL(id, "snapshot")) == nil {
                            // A verified empty header, never an unreadable WAV.
                            try fm.removeItem(at: wav)
                            continue
                        }
                    } catch let error as CocoaError where error.code == .fileReadCorruptFile {
                        problem = "有一份临时录音格式异常，已保留原文件。"
                    }
                }
                let count = value?.lines.filter { $0.kind != .gap }.count ?? 0
                guard frames > 0 || count > 0 else { continue }
                let started = value?.created ?? (audio?[.creationDate] as? Date) ?? .distantPast
                let seconds = frames > 0 ? Double(frames) / 16_000 : (value?.duration ?? 0)
                recoveries.append(PendingRecording(id: id, created: started, duration: seconds,
                                                   lineCount: count, hasAudio: frames > 0))
            } catch {
                problem = "有一段未完成的录音暂时无法打开，已保留原文件。解锁后请重试。"
            }
        }
        recoveries.sort { $0.created > $1.created }
    }

    /// The stable ID commits both the WAV and transcript once, even if the
    /// app exits just after committing the manifest or selecting text only.
    func saveRecording(_ value: Conversation, recording: URL, keepAudio: Bool) throws {
        let id = try recordingID(recording)
        flushCheckpoints()
        var row = value
        row.id = id
        try save(row, recording: keepAudio ? recording : nil)
        do { try cleanup(id) }
        catch { problem = "对话已保存，残留的临时文件将在下次启动时清理。" }
    }

    @discardableResult
    func recover(_ id: UUID, keepAudio: Bool) throws -> Conversation {
        guard let pending = recoveries.first(where: { $0.id == id }) else { throw ArchiveIssue.missing }
        let wav = pendingURL(id, "wav")
        let snapshot = try readSnapshot(id)
        guard pending.lineCount == 0 || snapshot != nil else { throw ArchiveIssue.missing }
        guard keepAudio || pending.lineCount > 0 else { throw ArchiveIssue.invalidAudio }
        var row = snapshot ?? Conversation(id: id, title: "恢复的录音", created: pending.created,
                                           duration: pending.duration, lines: [], audioFilename: nil)
        if keepAudio {
            guard pending.hasAudio else { throw ArchiveIssue.invalidAudio }
            let frames = try PCMRecording.sampleCount(at: wav, repairing: true)
            guard frames > 0 else { throw ArchiveIssue.invalidAudio }
            row.duration = Double(frames) / 16_000
        }
        for i in row.lines.indices { row.lines[i].time = min(row.duration, max(0, row.lines[i].time)) }
        row.clearReview()
        try saveRecording(row, recording: wav, keepAudio: keepAudio)
        recoveries.removeAll { $0.id == id }
        return items.first { $0.id == id } ?? row
    }

    func discardRecovery(_ id: UUID) throws {
        guard recoveries.contains(where: { $0.id == id }) else { throw ArchiveIssue.missing }
        try discardRecording(pendingURL(id, "wav"))
        recoveries.removeAll { $0.id == id }
    }

    func discardRecording(_ recording: URL) throws {
        let id = try recordingID(recording)
        if waiting?.id == id {
            delayed?.cancel()
            delayed = nil
            waiting = nil
        }
        io.sync {}
        let hasWAV = try attributes(recording) != nil
        let hasText = try attributes(pendingURL(id, "snapshot")) != nil
        if hasWAV && hasText && !items.contains(where: { $0.id == id }) {
            // Two files cannot be unlinked atomically. Persist the user's
            // explicit discard before the first unlink and remove intent last.
            try Self.writeData(Data(id.uuidString.utf8), to: pendingURL(id, "discard"))
        }
        try cleanup(id)
    }

    private func cleanup(_ id: UUID) throws {
        let wav = pendingURL(id, "wav")
        let final = root.appendingPathComponent(id.uuidString + ".wav")
        // An interrupted hard link is safe to remove only when it names the
        // same inode as staging and is not referenced by a saved conversation.
        if !items.contains(where: { $0.id == id && $0.audioFilename != nil }),
           let source = try attributes(wav), let target = try attributes(final),
           sameFile(source, target) { try fm.removeItem(at: final) }
        for ext in ["wav", "snapshot", "discard"] {
            let url = pendingURL(id, ext)
            if try attributes(url) != nil { try fm.removeItem(at: url) }
        }
    }

    private func sameFile(_ a: [FileAttributeKey: Any], _ b: [FileAttributeKey: Any]) -> Bool {
        guard let dev = a[.systemNumber] as? NSNumber, let ino = a[.systemFileNumber] as? NSNumber else { return false }
        return dev == b[.systemNumber] as? NSNumber && ino == b[.systemFileNumber] as? NSNumber
    }

    func audioURL(for item: Conversation) -> URL? {
        guard let name = item.audioFilename, name == item.id.uuidString + ".wav" else { return nil }
        let url = root.appendingPathComponent(name)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    private func manifest(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".json") }

    private func write(_ conversation: Conversation) throws {
        try Self.writeData(JSONEncoder().encode(conversation), to: manifest(conversation.id))
    }

    private nonisolated static func writeData(_ data: Data, to url: URL) throws {
        #if os(iOS)
        // A recovery checkpoint may be created while locked. Only its writer
        // can use the open file. Saved transcripts retain complete protection.
        let protection: Data.WritingOptions = url.pathExtension == "snapshot"
            ? .completeFileProtectionUnlessOpen : .completeFileProtection
        try data.write(to: url, options: [.atomic, protection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    func save(_ value: Conversation, recording: URL?) throws {
        try prepare()
        guard !fm.fileExists(atPath: manifest(value.id).path) else { throw CocoaError(.fileWriteFileExists) }
        var row = value
        row.audioFilename = nil
        var target: URL?
        if let file = recording {
            guard (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 44 else {
                throw ArchiveIssue.invalidAudio
            }
            let name = row.id.uuidString + ".wav"
            let out = root.appendingPathComponent(name)
            // Staging is on the same volume. Linking avoids copying a long recording
            // or losing the original if there is not enough space for the manifest.
            if let targetAttributes = try attributes(out) {
                guard file.path != out.path, pendingID(file) == row.id,
                      let source = try attributes(file), sameFile(source, targetAttributes) else {
                    throw CocoaError(.fileWriteFileExists)
                }
            } else {
                try fm.linkItem(at: file, to: out)
                target = out
            }
            row.audioFilename = name
        }
        do {
            #if os(iOS)
            if let name = row.audioFilename {
                try fm.setAttributes([.protectionKey: FileProtectionType.complete],
                                     ofItemAtPath: root.appendingPathComponent(name).path)
            }
            #endif
            try write(row)
        } catch {
            if let target { try? fm.removeItem(at: target) }
            #if os(iOS)
            if let recording {
                // Manifest failure leaves the live writer available to resume.
                try? fm.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: recording.path)
            }
            #endif
            throw error
        }
        if let recording { try? fm.removeItem(at: recording) }
        let position = items.firstIndex(where: { $0.created <= row.created }) ?? items.endIndex
        items.insert(row, at: position)
    }

    private func index(_ id: UUID) throws -> Int {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw ArchiveIssue.missing }
        return index
    }

    func setSpeaker(_ conversationID: UUID, lineID: UUID, speaker: Int?) throws {
        let i = try index(conversationID)
        var c = items[i]
        guard speaker.map(SpeakerMode.names.indices.contains) ?? true,
              let n = c.lines.firstIndex(where: { $0.id == lineID && $0.kind == .speech && $0.groupMode == true })
        else { throw ArchiveIssue.missing }
        if c.lines[n].speaker != speaker {
            if c.reviewIncludedRoles == true, c.reviewSourceIDs?.contains(lineID) == true {
                c.reviewLabelsChanged = true
            }
            if c.meeting?.includedRoles == true, c.meeting?.sourceIDs.contains(lineID) == true {
                c.meeting?.labelsChanged = true
            }
        }
        c.lines[n].speaker = speaker
        c.lines[n].speakerEdited = true
        try write(c)
        items[i] = c
    }

    func toggleMark(_ conversationID: UUID, lineID: UUID) throws {
        let i = try index(conversationID)
        var c = items[i]
        guard let n = c.lines.firstIndex(where: { $0.id == lineID && $0.kind != .gap }) else { throw ArchiveIssue.missing }
        c.lines[n].isMarked.toggle()
        try write(c)
        items[i] = c
    }

    func removeAudio(_ id: UUID) throws {
        let i = try index(id)
        var c = items[i]
        let oldURL = audioURL(for: c)
        c.audioFilename = nil
        try write(c)
        do { if let oldURL { try fm.removeItem(at: oldURL) } }
        catch { try? write(items[i]); throw error }
        items[i] = c
    }

    func delete(_ id: UUID) throws {
        let i = try index(id)
        if let url = audioURL(for: items[i]) { try fm.removeItem(at: url) }
        try fm.removeItem(at: manifest(id))
        items.remove(at: i)
    }

    /// Keep the original flat-summary format separate from structured reviews.
    func setSummary(_ summary: [SummaryItem], for id: UUID) throws {
        let i = try index(id)
        var c = items[i]
        let valid = Set(c.lines.filter { $0.kind != .gap }.map(\.id))
        guard summary.allSatisfy({ $0.kind == nil && $0.completed == nil &&
            !$0.sources.isEmpty && valid.isSuperset(of: $0.sources) })
        else { throw ArchiveIssue.invalidSource }
        c.clearReview()
        c.summary = summary
        try write(c)
        items[i] = c
    }

    func saveReview(_ summary: [SummaryItem], for id: UUID, selected: [TranscriptLine],
                    includeSpeakers: Bool) throws {
        let i = try index(id)
        var c = items[i]
        let roles = try c.approvedRoles(for: selected, includeSpeakers: includeSpeakers)
        guard summary.filter({ $0.kind == .overview }).count == 1,
              Set(summary.map(\.id)).count == summary.count else { throw ArchiveIssue.invalidSource }

        let replies = Set(selected.filter { $0.kind == .reply }.map(\.id))
        let completed = c.summary.filter { $0.kind == .action && $0.completed == true }
        c.summary = try summary.map { point in
            let sources = Set(point.sources)
            guard let kind = point.kind, !point.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !sources.isEmpty, sources.count == point.sources.count, sources.allSatisfy({ roles[$0] != nil })
            else { throw ArchiveIssue.invalidSource }
            if point.field != nil || point.group != nil {
                guard kind == .fact, point.field != nil, (point.group ?? 1) > 0 else {
                    throw ArchiveIssue.invalidSource
                }
            }
            if kind == .speaker {
                guard includeSpeakers, Set(sources.compactMap { roles[$0] }).count == 1
                else { throw ArchiveIssue.invalidSource }
            }
            if kind == .action && includeSpeakers && sources.isDisjoint(with: replies) {
                throw ArchiveIssue.invalidSource
            }
            // The server never sets completion state. Only carry it forward
            // for the same action supported by exactly the same source lines.
            var row = point
            row.completed = kind == .action ? completed.contains {
                $0.text == row.text && Set($0.sources) == sources
            } : nil
            return row
        }
        c.reviewSourceIDs = selected.map(\.id)
        c.reviewIncludedRoles = includeSpeakers
        c.reviewLabelsChanged = false
        c.reviewCreated = Date()
        try write(c)
        items[i] = c
    }

    func toggleReviewAction(_ id: UUID, pointID: UUID) throws {
        let i = try index(id)
        var c = items[i]
        guard let n = c.summary.firstIndex(where: { $0.id == pointID && $0.kind == .action })
        else { throw ArchiveIssue.invalidSource }
        c.summary[n].completed = c.summary[n].completed != true
        try write(c)
        items[i] = c
    }

    func removeReview(_ id: UUID) throws {
        let i = try index(id)
        var c = items[i]
        c.clearReview()
        try write(c)
        items[i] = c
    }

    /// Commit only the complete, merged report. A partial result must never
    /// overwrite the previous minutes, the daily review, or later bookmarks.
    func saveMeeting(_ points: [MeetingPoint], for id: UUID, selected: [TranscriptLine],
                     includeSpeakers: Bool) throws {
        let i = try index(id)
        var c = items[i]
        let roles = try c.approvedRoles(for: selected, includeSpeakers: includeSpeakers)
        guard points.contains(where: { $0.kind == .overview }),
              points.contains(where: { $0.kind == .topic }),
              Set(points.map(\.id)).count == points.count else { throw ArchiveIssue.invalidSource }

        let completed = c.meeting?.points.filter { $0.kind == .action && $0.completed == true } ?? []
        let replies = Set(selected.filter { $0.kind == .reply }.map(\.id))
        let validated = try points.map { point in
            let sources = Set(point.sources)
            guard !point.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !sources.isEmpty, sources.count == point.sources.count,
                  sources.allSatisfy({ roles[$0] != nil }) else { throw ArchiveIssue.invalidSource }
            if point.kind == .speaker {
                guard includeSpeakers, Set(sources.compactMap { roles[$0] }).count == 1
                else { throw ArchiveIssue.invalidSource }
            }
            if point.kind == .personal && !includeSpeakers { throw ArchiveIssue.invalidSource }
            if point.kind == .action, let owner = point.owner?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if owner == "我" {
                    guard includeSpeakers, !sources.isDisjoint(with: replies) else { throw ArchiveIssue.invalidSource }
                } else if owner.hasPrefix("说话人 ") {
                    guard includeSpeakers, sources.contains(where: { roles[$0] == owner })
                    else { throw ArchiveIssue.invalidSource }
                }
            }
            var row = point
            row.completed = point.kind == .action ? completed.contains {
                $0.text == point.text && $0.owner == point.owner && $0.deadline == point.deadline &&
                    Set($0.sources) == sources
            } : nil
            return row
        }
        c.meeting = MeetingReport(points: validated, sourceIDs: selected.map(\.id), includedRoles: includeSpeakers)
        try write(c)
        items[i] = c
    }

    func toggleMeetingAction(_ id: UUID, pointID: UUID) throws {
        let i = try index(id)
        var c = items[i]
        guard var report = c.meeting,
              let n = report.points.firstIndex(where: { $0.id == pointID && $0.kind == .action })
        else { throw ArchiveIssue.invalidSource }
        report.points[n].completed = report.points[n].completed != true
        c.meeting = report
        try write(c)
        items[i] = c
    }

    func removeMeeting(_ id: UUID) throws {
        let i = try index(id)
        var c = items[i]
        c.meeting = nil
        try write(c)
        items[i] = c
    }
}

private extension Conversation {
    /// Both review modes require the same approved text in the same order.
    /// Bookmarks aren't sent, and speaker changes only matter when opted in.
    func approvedRoles(for selected: [TranscriptLine], includeSpeakers: Bool) throws -> [UUID: String] {
        let ids = Set(selected.map(\.id))
        guard !selected.isEmpty, ids.count == selected.count else { throw ArchiveIssue.invalidSource }
        let current = lines.filter { ids.contains($0.id) }
        guard current.count == selected.count else { throw ArchiveIssue.invalidSource }
        var roles: [UUID: String] = [:]
        for (saved, approved) in zip(current, selected) {
            guard saved.id == approved.id, saved.kind == approved.kind, saved.kind != .gap,
                  saved.text == approved.text, !saved.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !includeSpeakers || saved.reviewRole == approved.reviewRole else { throw ArchiveIssue.invalidSource }
            roles[saved.id] = saved.reviewRole
        }
        return roles
    }

    mutating func clearReview() {
        summary = []
        reviewSourceIDs = nil
        reviewIncludedRoles = nil
        reviewLabelsChanged = nil
        reviewCreated = nil
    }
}
