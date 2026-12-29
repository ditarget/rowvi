import Foundation

@MainActor
struct SpaceDrag {
    struct Sample {
        let ids: [UInt64]
        let panel: CGRect
        let frames: [CGRect]

        var normalizedFrames: [CGRect]? {
            guard frames.count == ids.count, Self.isValid(panel), frames.allSatisfy(Self.isValid) else { return nil }
            if frames.allSatisfy({ panel.contains($0) }) {
                return Self.isOrdered(frames) ? frames : nil
            }

            guard let first = frames.first, let last = frames.last,
                  abs((first.minX + last.minX) / 2 - panel.midX) <= 2,
                  frames.allSatisfy({ $0.maxY > panel.maxY + 1 && abs($0.minY - first.minY) <= 2 }) else { return nil }
            let corrected = frames.map { $0.offsetBy(dx: -$0.width / 2, dy: -$0.height / 2) }
            guard corrected.allSatisfy({ panel.contains($0) }), Self.isOrdered(corrected) else { return nil }
            return corrected
        }

        private static func isOrdered(_ frames: [CGRect]) -> Bool {
            zip(frames, frames.dropFirst()).allSatisfy { left, right in
                left.midX < right.midX && left.maxX <= right.minX + 1
            }
        }

        private static func isValid(_ frame: CGRect) -> Bool {
            frame.origin.x.isFinite && frame.origin.y.isFinite
                && frame.size.width.isFinite && frame.size.height.isFinite
                && frame.size.width > 0 && frame.size.height > 0
        }
    }

    struct Placement {
        fileprivate let origin: CGRect
        fileprivate let destination: CGRect
        fileprivate let direction: CGFloat

        var start: CGPoint { CGPoint(x: origin.midX, y: origin.midY) }
        var end: CGPoint {
            CGPoint(x: destination.midX + direction * destination.width / 4, y: destination.midY)
        }
    }

    let bounds: CGRect
    let ids: [UInt64]
    let source: Int
    let target: Int

    func prepare(move: (CGPoint) throws -> Void, sample: () throws -> Sample?, now: () -> Duration,
                 sleep: (Duration) async throws -> Void) async throws -> Placement? {
        try await sleep(.milliseconds(650))
        try move(CGPoint(x: bounds.midX, y: bounds.minY + 1))
        let hoverStarted = now()
        var stable: (placement: Placement, since: Duration)?
        while now() - hoverStarted < .seconds(2) {
            if let placement = placement(from: try sample()) {
                let measured = now()
                if let stable, matches(stable.placement, placement) {
                    if measured - hoverStarted >= .milliseconds(700), measured - stable.since >= .milliseconds(160) {
                        return placement
                    }
                } else {
                    stable = (placement, measured)
                }
            } else {
                stable = nil
            }
            try await sleep(.milliseconds(80))
        }
        return nil
    }

    func isCurrent(_ placement: Placement, sample: Sample?) -> Bool {
        guard let latest = self.placement(from: sample) else { return false }
        return matches(placement, latest) && latest.origin.contains(placement.start)
            && latest.destination.contains(placement.end)
    }

    private func placement(from sample: Sample?) -> Placement? {
        guard let sample, sample.ids == ids, let frames = sample.normalizedFrames else { return nil }
        let origin = frames[source]
        let destination = frames[target]
        guard bounds.contains(origin), bounds.contains(destination) else { return nil }
        let direction: CGFloat = source > target ? -1 : 1
        guard direction * (destination.midX - origin.midX) > 0 else { return nil }
        return Placement(origin: origin, destination: destination, direction: direction)
    }

    private func matches(_ first: Placement, _ second: Placement) -> Bool {
        func near(_ first: CGRect, _ second: CGRect) -> Bool {
            abs(first.minX - second.minX) <= 1 && abs(first.maxX - second.maxX) <= 1
                && abs(first.minY - second.minY) <= 1 && abs(first.maxY - second.maxY) <= 1
        }
        return near(first.origin, second.origin) && near(first.destination, second.destination)
    }
}
