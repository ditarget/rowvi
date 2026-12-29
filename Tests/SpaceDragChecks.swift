import Foundation

@MainActor
enum SpaceDragChecks {
    private struct CheckFailure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func run() async throws {
        try await normalizesCenteredAXOrigins()
        try await keepsTopLeftAXOrigins()
        try await rejectsClippedAndAmbiguousRows()
        try await rejectsOverlappingAndUnorderedFrames()
        try await dropsRightOfTheDestinationCenterWhenMovingRight()
        try await waitsForExpansionWithImmediateAXFrames()
        try await waitsForStableFrames()
        try await rejectsInvalidFrames()
        try await rejectsChangedOrderBeforePress()
        print("Space drag checks passed (9)")
    }

    private static let measuredPanel = CGRect(x: 0, y: 0, width: 1470, height: 164)
    private static let measuredFrames = [394.0, 564.5, 735, 905.5, 1076].map { x in
        CGRect(x: x, y: 95.5, width: 168.389, height: 129)
    }
    private static let inBoundsFrames = measuredFrames.map { CGRect(x: $0.minX, y: 30, width: 168.389, height: 129) }

    private static func normalizesCenteredAXOrigins() async throws {
        let simulation = measuredSimulation()
        let placement = try await simulation.prepare {
            SpaceDrag.Sample(ids: [1, 2, 3, 4, 5], panel: measuredPanel, frames: measuredFrames)
        }
        try check(placement?.start == CGPoint(x: 1076, y: 95.5), "Center-based AX origins must be used as thumbnail centers")
        try check(placement.map { abs($0.end.x - 351.90275) < 0.001 && $0.end.y == 95.5 } == true,
                  "The drop point must be inside the corrected first thumbnail")
    }

    private static func keepsTopLeftAXOrigins() async throws {
        let simulation = measuredSimulation()
        let placement = try await simulation.prepare {
            SpaceDrag.Sample(ids: [1, 2, 3, 4, 5], panel: measuredPanel, frames: inBoundsFrames)
        }
        try check(placement.map { abs($0.start.x - 1160.1945) < 0.001 && $0.start.y == 94.5 } == true,
                  "In-bounds top-left AX origins must keep their original frames")
    }

    private static func rejectsClippedAndAmbiguousRows() async throws {
        var clipped = inBoundsFrames
        clipped[1].origin.y = 42
        let offCenter = measuredFrames.map { $0.offsetBy(dx: 32, dy: 0) }
        let stillClippedAfterCorrection = measuredFrames.map { $0.offsetBy(dx: 0, dy: 5) }
        for frames in [clipped, offCenter, stillClippedAfterCorrection] {
            let simulation = measuredSimulation()
            let placement = try await simulation.prepare {
                SpaceDrag.Sample(ids: [1, 2, 3, 4, 5], panel: measuredPanel, frames: frames)
            }
            try check(placement == nil, "Clipped or ambiguous AX thumbnail rows must not be dragged")
        }
    }

    private static func rejectsOverlappingAndUnorderedFrames() async throws {
        var identical = inBoundsFrames
        identical[3] = identical[4]
        var swapped = inBoundsFrames
        swapped.swapAt(3, 4)
        var accepted: [String] = []
        for (name, frames) in [("identical", identical), ("swapped", swapped)] {
            let simulation = measuredSimulation()
            let placement = try await simulation.prepare {
                SpaceDrag.Sample(ids: [1, 2, 3, 4, 5], panel: measuredPanel, frames: frames)
            }
            if placement != nil { accepted.append(name) }
        }
        try check(accepted.isEmpty, "Drag must reject malformed in-bounds rows, but accepted: \(accepted.joined(separator: ", "))")
    }

    private static func dropsRightOfTheDestinationCenterWhenMovingRight() async throws {
        let simulation = measuredSimulation(source: 0, target: 4)
        var frames = inBoundsFrames
        frames[1].origin.x = frames[0].maxX - 0.5
        let placement = try await simulation.prepare {
            SpaceDrag.Sample(ids: [1, 2, 3, 4, 5], panel: measuredPanel, frames: frames)
        }
        try check(placement.map { abs($0.start.x - 478.1945) < 0.001 && $0.start.y == 94.5 } == true,
                  "Moving right must begin at the source thumbnail center")
        try check(placement.map { abs($0.end.x - 1202.29175) < 0.001 && $0.end.y == 94.5 } == true,
                  "Moving right must drop on the right side of the destination thumbnail")
    }

    private static func measuredSimulation(source: Int = 4, target: Int = 0) -> Simulation {
        Simulation(drag: SpaceDrag(bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                   ids: [1, 2, 3, 4, 5], source: source, target: target))
    }

    private static func waitsForExpansionWithImmediateAXFrames() async throws {
        let simulation = Simulation()
        let placement = try await simulation.prepare { simulation.sample() }
        guard let hoverTime = simulation.hoverTime else {
            throw CheckFailure(reason: "Preparing the drag must hover over the display's top edge")
        }
        try check(simulation.hoverPoint == CGPoint(x: -600, y: -159), "Hover must target the selected display")
        try check(hoverTime >= .milliseconds(564), "Hover must wait for Mission Control to open")
        try check(simulation.firstRead.map { $0 >= hoverTime } == true, "Thumbnail positions must be read after hover")
        try check(simulation.time - hoverTime >= .milliseconds(608), "Immediate AX frames do not prove the expansion animation finished")
        try check(placement?.start == CGPoint(x: -530, y: -111), "Drag must begin at the source thumbnail center")
        try check(placement?.end == CGPoint(x: -875, y: -111), "Drag to the first position must end on the left side of its thumbnail")
    }

    private static func waitsForStableFrames() async throws {
        let simulation = Simulation()
        let placement = try await simulation.prepare {
            guard simulation.hoverElapsed >= .milliseconds(820) else {
                return simulation.sample(sourceOffset: CGFloat(simulation.reads * 4))
            }
            return simulation.sample(sourceOffset: 52)
        }
        try check(placement?.start == CGPoint(x: -478, y: -111), "Drag must use frames that stopped moving")
        try check(simulation.hoverElapsed >= .milliseconds(980), "Drag must wait for consecutive stable frames")
    }

    private static func rejectsInvalidFrames() async throws {
        let simulation = Simulation()
        let placement = try await simulation.prepare { simulation.sample(sourceWidth: 0) }
        try check(placement == nil, "A thumbnail with an empty frame must not be dragged")
    }

    private static func rejectsChangedOrderBeforePress() async throws {
        let simulation = Simulation()
        guard let placement = try await simulation.prepare(sample: { simulation.sample() }) else {
            throw CheckFailure(reason: "Expected drag placement before order change")
        }
        try check(!simulation.drag.isCurrent(placement, sample: simulation.sample(ids: [2, 3, 1])),
                  "Reordered Space IDs must invalidate the drag even when AX frames still match")
        try check(!simulation.drag.isCurrent(placement, sample: simulation.sample(sourceOffset: 12)),
                  "A moved AX thumbnail must invalidate the drag before pressing")
    }

    private static func check(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw CheckFailure(reason: reason) }
    }

    @MainActor
    private final class Simulation {
        let drag: SpaceDrag
        var time = Duration.zero
        var hoverTime: Duration?
        var hoverPoint: CGPoint?
        var reads = 0
        var firstRead: Duration?
        var hoverElapsed: Duration { hoverTime.map { time - $0 } ?? .zero }

        init(drag: SpaceDrag = SpaceDrag(bounds: CGRect(x: -1000, y: -160, width: 800, height: 600),
                                        ids: [1, 2, 3], source: 2, target: 0)) {
            self.drag = drag
        }

        func prepare(sample: () -> SpaceDrag.Sample) async throws -> SpaceDrag.Placement? {
            try await drag.prepare(move: { point in
                hoverTime = time
                hoverPoint = point
            }, sample: sample, now: { time }, sleep: { duration in time += duration })
        }

        func sample(ids: [UInt64] = [1, 2, 3], sourceOffset: CGFloat = 0, sourceWidth: CGFloat = 100) -> SpaceDrag.Sample {
            reads += 1
            if firstRead == nil { firstRead = time }
            return SpaceDrag.Sample(ids: ids, panel: CGRect(x: -1000, y: -160, width: 800, height: 164), frames: [
                CGRect(x: -900, y: -141, width: 100, height: 60),
                CGRect(x: -740, y: -141, width: 100, height: 60),
                CGRect(x: -580 + sourceOffset, y: -141, width: sourceWidth, height: 60)
            ])
        }
    }
}
