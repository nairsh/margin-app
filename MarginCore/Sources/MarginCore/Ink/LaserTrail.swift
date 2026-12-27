import CoreGraphics
import Foundation

/// Presentation-mode laser pointer: a trail that fades out. Never saved. The App keeps the samples, redraws each
/// frame with the alphas from `visible`, and drops samples that are no longer returned.
public enum LaserTrail {
    /// Seconds a point stays visible.
    public static let defaultFade: TimeInterval = 0.7

    public struct Sample: Equatable, Sendable {
        public var point: CGPoint
        /// Seconds, on any clock the caller uses consistently.
        public var time: TimeInterval

        public init(point: CGPoint, time: TimeInterval) {
            self.point = point
            self.time = time
        }
    }

    /// Samples still visible at `now`, in input order, with alpha from 1 (just drawn) down towards 0.
    /// A sample from the future (clock jitter) counts as just drawn; a non-finite time is never visible.
    public static func visible(_ samples: [Sample], at now: TimeInterval, fade: TimeInterval = defaultFade) -> [(point: CGPoint, alpha: Double)] {
        guard fade > 0 else { return [] }
        return samples.compactMap { s in
            let alpha = 1 - (now - s.time) / fade
            return alpha > 0 ? (s.point, min(1, alpha)) : nil   // NaN fails `> 0`
        }
    }
}
