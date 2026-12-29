import Foundation

/// Maps a caption's audio interval to one LS-EEND channel for the current run.
/// A frame is 100 ms of audio, *after* the model's look-ahead has been removed.
/// A nil result means the UI should keep its generic speaker label.
struct SpeakerAttribution: Sendable {
    private static let capacity = 750   // 75 seconds, independent of session length
    private static let channelCount = 10
    private let origin: TimeInterval
    private var count = 0
    private var ring = [Frame](repeating: .silence, count: capacity)

    init(start: TimeInterval) {
        origin = start
    }

    /// Exclusive end of the available evidence on the audio sample clock.
    var through: TimeInterval { origin + Double(count) / 10 }

    mutating func append(_ frames: [[Float]]) {
        for scores in frames {
            // Even a malformed observation advances the clock. Dropping one
            // would shift every later speaker relative to the transcript.
            ring[count % Self.capacity] = Frame(scores)
            count += 1
        }
    }

    /// Evaluate the half-open interval [from, to) using frame centres only.
    /// Reject partial coverage: never borrow a previous turn's prediction.
    func speaker(from: TimeInterval, to: TimeInterval) -> Int? {
        let epsilon = 0.000001
        let oldest = max(0, count - Self.capacity)
        guard from.isFinite, to.isFinite, origin.isFinite,
              from >= origin + Double(oldest) / 10 - epsilon,
              to <= through + epsilon, to - from >= 0.8 - epsilon else { return nil }
        func index(_ time: TimeInterval) -> Int {
            Int(ceil((time - origin) * 10 - 0.5 - epsilon))
        }
        let lo = index(from), hi = index(to)
        guard lo >= oldest, hi <= count, hi - lo >= 8 else { return nil }

        var votes = [Int](repeating: 0, count: Self.channelCount)
        var longest = votes
        var active = 0, simultaneous = 0, run = 0
        var previous = Frame.silence
        for n in lo..<hi {
            let frame = ring[n % Self.capacity]
            run = frame == previous ? run + 1 : 1
            previous = frame
            if frame != .silence { active += 1 }
            switch frame {
            case .single(let channel):
                votes[channel] += 1
                longest[channel] = max(longest[channel], run)
            case .overlap:
                simultaneous += 1
                if run >= 3 { return nil }
            case .invalid:
                return nil
            case .silence, .uncertain:
                break
            }
        }

        // Allow endpoint silence and isolated uncertain frames, but require
        // sustained, mostly unambiguous speech and no distinct second turn.
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }),
              votes[best] >= 8, longest[best] >= 5,
              votes[best] * 5 >= active * 4, votes[best] * 3 >= hi - lo,
              simultaneous * 8 <= active,
              !longest.indices.contains(where: { $0 != best && longest[$0] >= 3 })
        else { return nil }
        return best
    }

    /// Independent activity scores, not a softmax. Two high channels are
    /// evidence of overlapping speech. No vectors or audio are retained.
    private enum Frame: Equatable, Sendable {
        case silence, uncertain, overlap, invalid, single(Int)

        init(_ scores: [Float]) {
            guard scores.count == SpeakerAttribution.channelCount else {
                self = .invalid
                return
            }
            var first: Float = 0, runnerUp: Float = 0, channel = 0
            for (i, score) in scores.enumerated() {
                guard score.isFinite, (0...1).contains(score) else {
                    self = .invalid
                    return
                }
                if score > first {
                    runnerUp = first
                    first = score
                    channel = i
                } else {
                    runnerUp = max(runnerUp, score)
                }
            }
            if first < 0.38 { self = .silence }
            else if runnerUp >= 0.50 { self = .overlap }
            else if first >= 0.60 && runnerUp < 0.40 && first - runnerUp >= 0.30 {
                self = .single(channel)
            } else {
                self = .uncertain
            }
        }
    }
}
