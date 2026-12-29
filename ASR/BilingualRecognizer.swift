import Foundation
#if HAS_SHERPA
import SherpaOnnxC
#elseif os(iOS)
#error("Open Duologue.xcodeproj with both bundled XCFrameworks and the HAS_SHERPA build setting.")
#endif

/// X-ASR uses a word-boundary mark before each Han character and English
/// word. Only IDs in the bundled vocabulary can reach the native hotword
/// parser. In particular, a user cannot inject its separators or weights.
enum HotwordTokens {
    static let defaultsKey = "cue.hotwords.v1"
    static let maxCount = 64
    static let maxLength = 32

    private static let packaged = Vocabulary(
        url: Bundle.main.url(forResource: "tokens", withExtension: "txt")
            ?? Bundle.main.url(forResource: "tokens", withExtension: "txt", subdirectory: "Models")
    )

    static func supports(_ phrase: String) -> Bool {
        packaged?.encode(phrase) != nil
    }

    struct Vocabulary {
        private let pieces: Set<String>
        private let longest: Int

        init?(url: URL?) {
            guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let pieces = Set(text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                guard let end = line.firstIndex(of: " "), end > line.startIndex else { return nil }
                return String(line[..<end])
            })
            guard pieces.contains("▁"), let size = pieces.map(\.count).max() else { return nil }
            self.pieces = pieces
            self.longest = size
        }

        func encode(_ phrase: String) -> String? {
            guard !phrase.isEmpty, phrase.utf8.count <= maxLength * 4, phrase.count <= maxLength else { return nil }
            var marked = ""
            var inEnglish = false
            for scalar in phrase.unicodeScalars {
                switch scalar.value {
                case 65...90, 97...122:
                    if !inEnglish { marked.append("▁") }
                    marked.unicodeScalars.append(scalar)
                    inEnglish = true
                case 0x3400...0x9FFF:
                    marked.append("▁")
                    marked.unicodeScalars.append(scalar)
                    inEnglish = false
                case 32:
                    inEnglish = false
                default:
                    return nil
                }
            }
            guard !marked.isEmpty else { return nil }

            // Prefer complete English pieces, then shorter subwords. Never
            // bias a fragment of a phrase containing an unsupported symbol.
            var remaining = marked[...]
            var tokens: [String] = []
            while !remaining.isEmpty {
                var piece = remaining.prefix(longest)
                while !piece.isEmpty && !pieces.contains(String(piece)) { piece = piece.dropLast() }
                guard !piece.isEmpty else { return nil }
                tokens.append(String(piece))
                remaining = remaining[piece.endIndex...]
            }
            return tokens.joined(separator: " ")
        }

        func list(_ phrases: [String]) -> String? {
            var seen = Set<String>()
            let entries = phrases.prefix(maxCount).compactMap { phrase -> String? in
                guard let entry = encode(phrase), seen.insert(entry).inserted else { return nil }
                return entry
            }
            return entries.isEmpty ? nil : entries.joined(separator: "/")
        }
    }
}

/// X-ASR 960 ms, 16 kHz mono Float32. Submit frames in capture order.
/// Each partial replaces the last partial. A final result closes its segment.
/// The C handles are private and all mutable access is serialized by gate.
final class BilingualRecognizer: @unchecked Sendable {
    // Only read on SignalDecoder's serial ASR queue, after accept/finish.
    private(set) var timing: SpeechAlignment?

    enum StartupError: LocalizedError {
        case missingRuntime, missingModel, invalidModel
        var errorDescription: String? {
            switch self {
            case .missingRuntime: return "当前版本没有包含离线双语引擎。"
            case .missingModel: return "缺少完整的离线中英模型。"
            case .invalidModel: return "离线双语引擎启动失败。"
            }
        }
    }

    #if HAS_SHERPA && canImport(SherpaOnnxC)
    private let gate = NSLock()
    private let engine: OpaquePointer
    // Two 960 ms chunks cover both a partial chunk and the encoder's right
    // context. Feed zeros directly to inference, never to the recording or
    // sample clock. No waiting or additional microphone input is required.
    private static let endPadding = [Float](repeating: 0, count: 2 * 15_360)
    private let vocabulary: HotwordTokens.Vocabulary?
    private var terms: String?
    private var stream: OpaquePointer
    private var partial = ""
    private var hasAudio = false

    init(modelDirectory: URL? = nil, hotwords: [String] = []) throws {
        let names = ["encoder.int8.onnx", "decoder.onnx", "joiner.int8.onnx", "tokens.txt"]
        let files: [URL] = try names.map { name in
            let location = modelDirectory?.appendingPathComponent(name)
                ?? Bundle.main.url(forResource: name, withExtension: nil)
                ?? Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Models")
            guard let location = location,
                  FileManager.default.isReadableFile(atPath: location.path),
                  let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0 else { throw StartupError.missingModel }
            return location
        }
        var config = SherpaOnnxOnlineRecognizerConfig()
        config.feat_config.sample_rate = 16_000
        config.feat_config.feature_dim = 80
        config.model_config.num_threads = 2
        config.enable_endpoint = 1
        config.max_active_paths = 4
        config.rule1_min_trailing_silence = 2.4
        config.rule2_min_trailing_silence = 0.95
        config.rule3_min_utterance_length = 16.0

        // The C API consumes all config strings synchronously during creation.
        let recognizer = files[0].path.withCString { encoder in
            files[1].path.withCString { decoder in
                files[2].path.withCString { joiner in
                    files[3].path.withCString { tokens in
                        "cpu".withCString { provider in
                            "modified_beam_search".withCString { method in
                                config.model_config.transducer.encoder = encoder
                                config.model_config.transducer.decoder = decoder
                                config.model_config.transducer.joiner = joiner
                                config.model_config.tokens = tokens
                                config.model_config.provider = provider
                                config.decoding_method = method
                                return SherpaOnnxCreateOnlineRecognizer(&config)
                            }
                        }
                    }
                }
            }
        }
        guard let recognizer = recognizer else { throw StartupError.invalidModel }
        let vocabulary = HotwordTokens.Vocabulary(url: files[3])
        let terms = vocabulary?.list(hotwords)
        guard let firstStream = Self.newStream(recognizer, terms: terms) else {
            SherpaOnnxDestroyOnlineRecognizer(recognizer)
            throw StartupError.invalidModel
        }
        self.vocabulary = vocabulary
        self.terms = terms
        engine = recognizer
        stream = firstStream
    }

    /// Replace only the stream on a settings change. The expensive encoder
    /// remains loaded. This is called after the previous audio queue drained.
    func updateHotwords(_ hotwords: [String]) throws {
        gate.lock()
        defer { gate.unlock() }
        let nextTerms = vocabulary?.list(hotwords)
        guard nextTerms != terms else { return }
        guard !hasAudio, let next = Self.newStream(engine, terms: nextTerms) else {
            throw StartupError.invalidModel
        }
        SherpaOnnxDestroyOnlineStream(stream)
        stream = next
        terms = nextTerms
        partial = ""
    }

    private static func newStream(_ engine: OpaquePointer, terms: String?) -> OpaquePointer? {
        if let terms, let weighted = terms.withCString({ SherpaOnnxCreateOnlineStreamWithHotwords(engine, $0) }) {
            return weighted
        }
        return SherpaOnnxCreateOnlineStream(engine)
    }

    deinit {
        SherpaOnnxDestroyOnlineStream(stream)
        SherpaOnnxDestroyOnlineRecognizer(engine)
    }

    private func feed(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
            SherpaOnnxOnlineStreamAcceptWaveform(stream, 16_000, base, Int32(buffer.count))
        }
    }

    private func decode(timed: Bool) {
        var changed = false
        while SherpaOnnxIsOnlineStreamReady(engine, stream) != 0 {
            SherpaOnnxDecodeOnlineStream(engine, stream)
            changed = true
        }
        guard changed, let result = SherpaOnnxGetOnlineStreamResult(engine, stream) else { return }
        defer { SherpaOnnxDestroyOnlineRecognizerResult(result) }
        if timed, let json = result.pointee.json {
            let raw = Data(bytes: json, count: strlen(json))
            timing = try? JSONDecoder().decode(SpeechAlignment.self, from: raw)
        } else { timing = nil }
        if let text = result.pointee.text {
            partial = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func accept(_ samples: [Float], timed: Bool = false) -> (text: String, final: Bool) {
        gate.lock()
        defer { gate.unlock() }
        guard !samples.isEmpty else { return (partial, false) }
        hasAudio = true
        feed(samples)
        decode(timed: timed)
        guard SherpaOnnxOnlineStreamIsEndpoint(engine, stream) != 0 else { return (partial, false) }
        let sentence = partial
        SherpaOnnxOnlineStreamReset(engine, stream)
        partial = ""
        hasAudio = false
        return (sentence, !sentence.isEmpty)
    }

    /// Flush the right context. A fresh stream also permits a later resume.
    func finish(timed: Bool = false) -> String {
        gate.lock()
        defer { gate.unlock() }
        // Even at an exact endpoint, the native segment clock must be
        // rebased before pausing or switching speaker mode.
        if hasAudio {
            feed(Self.endPadding)
            SherpaOnnxOnlineStreamInputFinished(stream)
            decode(timed: timed)
        } else {
            timing = nil
        }
        let sentence = partial
        if let next = Self.newStream(engine, terms: terms) {
            SherpaOnnxDestroyOnlineStream(stream)
            stream = next
        } else {
            // If the runtime has exhausted memory, still deliver the words
            // already decoded from the final buffer.
            SherpaOnnxOnlineStreamReset(engine, stream)
        }
        partial = ""
        hasAudio = false
        return sentence
    }
    #else
    init(modelDirectory: URL? = nil, hotwords: [String] = []) throws { throw StartupError.missingRuntime }
    func updateHotwords(_ hotwords: [String]) throws { throw StartupError.missingRuntime }
    func accept(_ samples: [Float], timed: Bool = false) -> (text: String, final: Bool) { ("", false) }
    func finish(timed: Bool = false) -> String { "" }
    #endif
}
