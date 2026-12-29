import Foundation

/// PCM/WAV, mono 16 kHz, 16 bit. The capture queue owns this writer.
/// Each pause leaves a complete, independently playable file.
final class PCMRecording {
    let url: URL
    private var file: FileHandle?
    private(set) var frames = 0
    private var nextSync = 80000
    init(url: URL) throws {
        self.url = url
        #if os(iOS)
        // The open capture handle must stay writable if the phone locks.
        // ArchiveStore restores complete protection when committing the WAV.
        try Self.header(0).write(to: url, options: [.withoutOverwriting,.completeFileProtectionUnlessOpen])
        #else
        try Self.header(0).write(to: url, options: .withoutOverwriting)
        #endif
        file = try FileHandle(forWritingTo: url)
        try file?.seekToEnd()
    }
    func append(_ samples: [Float]) throws {
        guard let file, frames + samples.count < (Int(UInt32.max) - 44) / 2 else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let pcm: [Int16] = samples.map { s in
            let value = s.isFinite ? min(1, max(-1, s)) : 0
            return Int16(value * 32767).littleEndian
        }
        try pcm.withUnsafeBytes { bytes in try file.write(contentsOf: Data(bytes)) }
        frames += pcm.count
        if frames >= nextSync { try checkpoint(); nextSync = frames + 80000 }
    }
    func checkpoint() throws {
        guard let file else { return }
        try file.seek(toOffset: 0)
        try file.write(contentsOf: Self.header(UInt32(frames * 2)))
        try file.seek(toOffset: UInt64(44 + frames * 2))
    }
    func close() throws {
        guard let file else { return }
        try checkpoint()
        try file.synchronize()
        try file.close()
        self.file = nil
    }
    deinit { try? close() }

    /// Recover only this app's fixed PCM format. The two length fields can be
    /// stale after a kill, so derive them from complete samples on disk.
    static func sampleCount(at url: URL, repairing: Bool = false) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let length = (attributes[.size] as? NSNumber)?.int64Value,
              length >= 44, length - 44 <= Int64(UInt32.max) - 36 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try repairing ? FileHandle(forUpdating: url) : FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let frames = Int((length - 44) / 2)
        let expected = header(UInt32(frames * 2))
        guard let bytes = try file.read(upToCount: 44), bytes.count == 44,
              length > 44 || bytes == expected,
              bytes[0..<4] == expected[0..<4], bytes[8..<40] == expected[8..<40] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if repairing, frames > 0 {
            if length % 2 != 0 { try file.truncate(atOffset: UInt64(44 + 2 * frames)) }
            if bytes != expected {
                try file.seek(toOffset: 0)
                try file.write(contentsOf: expected)
            }
            try file.synchronize()
        }
        return frames
    }

    private static func header(_ size: UInt32) -> Data {
        var data = Data("RIFF".utf8)
        func put<T: FixedWidthInteger>(_ n: T) {
            var v = n.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        put(size+36)
        data.append(Data("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(16000)); put(UInt32(32000)); put(UInt16(2)); put(UInt16(16))
        data.append(Data("data".utf8)); put(size)
        return data
    }
}
