import Foundation
import Accelerate
import CoreML

/// One instance per uninterrupted 16 kHz mono stream. The owner serializes all
/// calls off the audio tap. Output frame i covers [i/10, (i+1)/10) seconds.
/// Speaker slots are local to this instance; no identity vectors are saved.
final class StreamingDiarizer {
    enum Failure: LocalizedError {
        case missingModel, unsupportedModel, invalidOutput, closed

        var errorDescription: String? {
            switch self {
            case .missingModel: return "未找到多人模型。"
            case .unsupportedModel: return "多人模型与当前设备或格式不兼容。"
            case .invalidOutput: return "暂时无法区分说话人。"
            case .closed: return "本次说话人分析已结束。"
            }
        }
    }

    private static let delay = 9
    private static let stateShapes: [String: [Int]] = [
        "enc_kv": [4, 1, 4, 64, 64], "enc_scale": [4, 1],
        "enc_conv_cache": [4, 1, 16, 256], "cnn_window": [1, 256, 18],
        "dec_kv": [2, 12, 4, 64, 64], "dec_scale": [2, 1]
    ]

    private let model: MLModel
    private let frontend: MelFrontend
    private let features: MLMultiArray
    private let mask: MLMultiArray
    private var inputs: [String: MLFeatureValue] = [:]
    private var steps = 0
    private var received = 0
    private var finished = false

    init(modelURL: URL? = nil) throws {
        guard let url = modelURL
                ?? Bundle.main.url(forResource: "MeetingDIH2", withExtension: "mlmodelc")
                ?? Bundle.main.url(forResource: "MeetingDIH2", withExtension: "mlmodelc", subdirectory: "Models")
        else { throw Failure.missingModel }

        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: url, configuration: config)
        let source = model.modelDescription.inputDescriptionsByName
        let output = model.modelDescription.outputDescriptionsByName
        func matches(_ desc: MLFeatureDescription?, _ shape: [Int]) -> Bool {
            guard let c = desc?.multiArrayConstraint else { return false }
            return c.dataType == .float32 && c.shape.map(\.intValue) == shape
        }
        guard source.count == Self.stateShapes.count + 2,
              matches(source["features"], [1, 15, 23]),
              matches(source["valid_mask"], [1]),
              matches(output["probs"], [1, 1, 10])
        else { throw Failure.unsupportedModel }

        features = try MLMultiArray(shape: [1, 15, 23], dataType: .float32)
        mask = try MLMultiArray(shape: [1], dataType: .float32)
        frontend = try MelFrontend()
        inputs["features"] = MLFeatureValue(multiArray: features)
        inputs["valid_mask"] = MLFeatureValue(multiArray: mask)
        for (key, shape) in Self.stateShapes {
            guard matches(source[key], shape), matches(output[key + "_new"], shape) else {
                throw Failure.unsupportedModel
            }
            let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
            array.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
                buffer.initialize(repeating: 0)
            }
            inputs[key] = MLFeatureValue(multiArray: array)
        }
    }

    /// Consume arbitrary packet sizes without retaining a recording. Never
    /// insert silence at packet boundaries; defer the centered FIR lookahead.
    func accept(_ pcm16k: [Float]) throws -> [[Float]] {
        guard !finished else { throw Failure.closed }
        var rows = [[Float]]()
        var pos = 0
        while pos < pcm16k.count {
            let end = min(pcm16k.count, pos + frontend.samplesNeeded)
            frontend.append(pcm16k[pos..<end])
            received += end - pos
            pos = end
            if frontend.samplesNeeded == 0 {
                if let row = try predict() { rows.append(row) }
            }
        }
        return rows
    }

    /// Flush right context and the nine delayed decisions without extending
    /// the user's sample clock. A repeated finish never duplicates results.
    func finish() throws -> [[Float]] {
        guard !finished else { return [] }
        finished = true
        guard received > 0 else { return [] }
        let target = (received + 1599) / 1600 + Self.delay
        frontend.padFIR()
        var rows = [[Float]]()
        while steps < target {
            if let row = try predict() { rows.append(row) }
        }
        return rows
    }

    private func predict() throws -> [Float]? {
        try autoreleasepool {
            frontend.advance()
            try features.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
                guard buffer.count == 345, strides.count == 3, strides[1] == 23, strides[2] == 1,
                      frontend.context.count == buffer.count else { throw Failure.unsupportedModel }
                _ = buffer.update(from: frontend.context)
            }
            let valid = steps >= Self.delay
            mask[0] = valid ? 1 : 0
            let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
            for (key, shape) in Self.stateShapes {
                guard let next = output.featureValue(for: key + "_new"),
                      let state = next.multiArrayValue, state.dataType == .float32,
                      state.shape.map(\.intValue) == shape else { throw Failure.invalidOutput }
                inputs[key] = next
            }
            steps += 1
            guard valid else { return nil }
            guard let probs = output.featureValue(for: "probs")?.multiArrayValue,
                  probs.count == 10, probs.dataType == .float32 else { throw Failure.invalidOutput }
            let row = (0..<10).map { probs[$0].floatValue }
            guard row.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { throw Failure.invalidOutput }
            return row
        }
    }
}

/// Front end for the optimized 100 ms DIHARD II Core ML export.
/// One step uses 15 neighboring, cumulatively centered log-mel frames.
/// The first step has seven frames of zero left context. Further steps
/// reuse the last five frames and add ten new ones.
private final class MelFrontend {
    private static let fftLog2: vDSP_Length = 8
    private static let taps: [Double] = (-63...63).map { i in
        let x = Double(i) * Double.pi
        let kernel = i == 0 ? 0.477 : sin(0.477 * x) / x
        return kernel * (0.5 + 0.5 * cos(x / 63))
    }
    private static let hann = (0..<200).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / 200) }
    private static let weights: [Double] = {
        // Slaney triangular bands, area normalized, 0 to 4 kHz.
        let step = log(6.4) / 27.0
        let maxMel = 15 + log(4.0) / step
        let hz = (0...24).map { index -> Double in
            let m = maxMel * Double(index) / 24
            return m <= 15 ? m * 1000 / 15 : 1000 * exp((m - 15) * step)
        }
        var result = [Double]()
        for b in 0..<23 {
            let low = hz[b], mid = hz[b + 1], high = hz[b + 2]
            for i in 0...128 {
                let f = Double(i) * 8000 / 256
                let rise = (f - low) / (mid - low), fall = (high - f) / (high - mid)
                result.append(max(0, min(rise, fall)) * 2 / (high - low))
            }
        }
        return result
    }()

    private let fft: FFTSetupD
    private var raw = [Double](repeating: 0, count: 63)
    private var audio = [Double](repeating: 0, count: 100)
    private var real = [Double](repeating: 0, count: 256)
    private var imag = [Double](repeating: 0, count: 256)
    private var power = [Double](repeating: 0, count: 129)
    private var mel = [Double](repeating: 0, count: 23)
    private var sum = [Double](repeating: 0, count: 23)
    private var frameCount = 0
    private(set) var context = [Float](repeating: 0, count: 7 * 23)

    init() throws {
        guard let setup = vDSP_create_fftsetupD(Self.fftLog2, FFTRadix(kFFTRadix2)) else {
            throw StreamingDiarizer.Failure.unsupportedModel
        }
        fft = setup
        raw.reserveCapacity(1725)
        audio.reserveCapacity(920)
        context.reserveCapacity(15 * 23)
    }
    deinit { vDSP_destroy_fftsetupD(fft) }

    private var stepSamples: Int { frameCount == 0 ? 660 : 800 }
    var samplesNeeded: Int { (stepSamples - 1) * 2 + Self.taps.count - raw.count }

    func append(_ samples: ArraySlice<Float>) {
        for x in samples { raw.append(x.isFinite ? min(1, max(-1, Double(x))) : 0) }
    }

    func padFIR() {
        raw.append(contentsOf: repeatElement(0.0, count: 63))
    }

    func advance() {
        let wanted = stepSamples
        let available = min(wanted, max(0, (raw.count - 125) / 2))
        raw.withUnsafeBufferPointer { samples in
            guard let x = samples.baseAddress else { return }
            for j in 0..<available {
                var sample = 0.0
                vDSP_dotprD(x + (2 * j), 1, Self.taps, 1, &sample, 127)
                audio.append(sample)
            }
        }
        raw.removeFirst(2 * available)
        // Padding is on the 8 kHz side after the last real downsampled frame.
        if available < wanted { audio.append(contentsOf: repeatElement(0.0, count: wanted - available)) }

        let count = frameCount == 0 ? 8 : 10
        if frameCount > 0 { context.removeFirst(10 * 23) }
        for i in 0..<count { emitMelFrame(offset: 80 * i) }
        audio.removeFirst(80 * count)
    }

    private func emitMelFrame(offset: Int) {
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                audio.withUnsafeBufferPointer { pcm in
                    guard let x = pcm.baseAddress, let r = re.baseAddress, let i = im.baseAddress else { return }
                    vDSP_vmulD(x + offset, 1, Self.hann, 1, r, 1, 200)
                    vDSP_vclrD(r + 200, 1, 56)
                    vDSP_vclrD(i, 1, 256)
                    var split = DSPDoubleSplitComplex(realp: r, imagp: i)
                    vDSP_fft_zipD(fft, &split, 1, Self.fftLog2, FFTDirection(FFT_FORWARD))
                    vDSP_zvmagsD(&split, 1, &power, 1, 129)
                }
            }
        }
        vDSP_mmulD(Self.weights, 1, power, 1, &mel, 1, 23, 1, 129)
        frameCount += 1
        for i in 0..<23 {
            let value = log10(max(1e-10, mel[i]))
            sum[i] += value
            context.append(Float(value - sum[i] / Double(frameCount)))
        }
    }
}
