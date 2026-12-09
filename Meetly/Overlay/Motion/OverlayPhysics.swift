import AppKit
import SwiftUI

/// Shared motion math for the floating overlay: flings and content springs.
enum OverlayPhysics {
    /// How far a flick carries before friction stops it (UIScrollView's projection).
    static func project(_ velocity: CGFloat, decelerationRate: CGFloat = 0.99) -> CGFloat {
        (velocity / 1000) * decelerationRate / (1 - decelerationRate)
    }

    static func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    enum Springs {
        static let content = Animation.spring(response: 0.38, dampingFraction: 0.86)

        static let windowFling = Spring(response: 0.55, dampingRatio: 0.78)
    }
}

/// Pointer velocity from the most recent samples, in points per second (AppKit screen coordinates).
struct VelocityTracker {
    private var samples: [(time: TimeInterval, point: CGPoint)] = []
    private let sampleWindow: TimeInterval = 0.08

    mutating func reset() {
        samples.removeAll()
    }

    mutating func add(_ point: CGPoint, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        samples.append((time, point))
        samples.removeAll { time - $0.time > 0.2 }
    }

    /// Zero if the pointer has been still for longer than the sample window.
    func velocity(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CGVector {
        let recent = samples.filter { now - $0.time <= sampleWindow }
        guard let first = recent.first, let last = recent.last else { return .zero }
        let elapsed = last.time - first.time
        guard elapsed > 0.008 else { return .zero }
        return CGVector(
            dx: (last.point.x - first.point.x) / elapsed,
            dy: (last.point.y - first.point.y) / elapsed
        )
    }
}

extension CGVector {
    var magnitude: CGFloat {
        hypot(dx, dy)
    }
}
