import Foundation

@main enum SpeakerAttributionCheck {
    static func main() {
        func frames(_ n: Int, _ speakers: [Int], level: Float = 0.73) -> [[Float]] {
            var frame = [Float](repeating: 0.27, count: 10)
            for i in speakers { frame[i] = level }
            return Array(repeating: frame, count: n)
        }
        func verify(_ frames: [[Float]], _ expected: Int?, line: UInt = #line) {
            var analyzer = SpeakerAttribution(start: 43.27)
            analyzer.append(frames)
            precondition(analyzer.speaker(from: 43.27, to: analyzer.through) == expected,
                         "Unexpected speaker at line \(line)")
        }
        verify([], nil)
        verify(frames(12, []), nil)
        verify(frames(5, [0]), nil)
        verify(frames(8, [0]), 0)
        verify(frames(10, [9]), 9)
        verify(frames(10, [1], level: 0.55), nil)
        verify(frames(10, [0, 1]), nil)
        verify(frames(10, [3], level: 0.67) + frames(1, [1]), 3)
        verify(frames(6, [1]) + frames(6, [4]), nil)
        verify(frames(30, [1]) + frames(4, [5]), nil)
        verify(frames(30, [1]) + frames(4, [1, 2]), nil)
        verify(frames(10, [0]) + frames(11, []), 0)
        verify(frames(8, [2]) + frames(25, []), nil)
        verify((0..<24).map { frames(1, $0 % 3 == 0 ? [] : [7])[0] }, nil)
        verify(frames(13, [6]) + [[]], nil)
        verify(frames(13, [6]) + frames(1, [6], level: .nan), nil)
        verify(frames(13, [6]) + frames(1, [6], level: -1), nil)

        var analyzer = SpeakerAttribution(start: 7.025)
        analyzer.append(frames(10, [4]))
        precondition(analyzer.speaker(from: 7, to: 8) == nil)
        precondition(analyzer.speaker(from: 7.025, to: 8.125) == nil)
        precondition(analyzer.speaker(from: 7.025, to: 8.025) == 4)
        analyzer.append([[]])
        analyzer.append(frames(10, [6]))
        precondition(abs(analyzer.through - 9.125) < 0.000001)
        precondition(analyzer.speaker(from: 8.125, to: 9.125) == 6)
        precondition(analyzer.speaker(from: .nan, to: 9) == nil)
        precondition(analyzer.speaker(from: 8, to: .infinity) == nil)
        precondition(analyzer.speaker(from: 9, to: 8) == nil)

        // Time must not drift across long runs or a ring-buffer wrap.
        for _ in 0..<500 { analyzer.append(frames(73, [8])) }
        precondition(abs(analyzer.through - 3659.125) < 0.000001)
        precondition(analyzer.speaker(from: 7.025, to: 8.025) == nil)
        precondition(analyzer.speaker(from: analyzer.through - 75, to: analyzer.through) == 8)
        precondition(analyzer.speaker(from: analyzer.through - 75.1, to: analyzer.through) == nil)
        print("Speaker attribution checks passed: clock, overlap, low confidence, invalid frames, 75 s window.")
    }
}
