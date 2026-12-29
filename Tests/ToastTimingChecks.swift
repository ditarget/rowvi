import Foundation

@MainActor
enum ToastTimingChecks {
    private struct CheckFailure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func run() async throws {
        let checks: [() async throws -> Void] = [
            waitsForQuietAfterSwitching,
            waitsForQuietWhenSwitchingContinues,
            keepsManualConfirmationImmediate,
            maintainsModeSpecificVisibility,
            cancelsPendingConfirmation
        ]
        var failures: [String] = []
        for check in checks {
            do { try await check() }
            catch { failures.append(error.localizedDescription) }
        }
        guard failures.isEmpty else { throw CheckFailure(reason: failures.joined(separator: "\n")) }
        print("Toast timing checks passed (\(checks.count))")
    }

    private static func waitsForQuietAfterSwitching() async throws {
        let simulation = Simulation(mode: .launch, switches: [.milliseconds(600), .milliseconds(1300)])
        try await simulation.wait()
        try check(simulation.elapsed == .milliseconds(2300), "Launch confirmation must wait for one second after the last Space switch")
    }

    private static func waitsForQuietWhenSwitchingContinues() async throws {
        let simulation = Simulation(mode: .launch, switches: [600, 1300, 1900, 2500, 2900, 3650].map { .milliseconds($0) })
        try await simulation.wait()
        try check(simulation.elapsed == .milliseconds(4650),
                  "Repeated Space switches must postpone launch confirmation until a full second of quiet")
    }

    private static func keepsManualConfirmationImmediate() async throws {
        let simulation = Simulation(mode: .manual, switches: [])
        try await simulation.wait()
        try check(simulation.elapsed == .zero, "Manual confirmation must show without waiting for Spaces")
    }

    private static func maintainsModeSpecificVisibility() throws {
        try check(ToastTiming(mode: .launch).visibility == .seconds(5), "Launch confirmation must stay visible for five seconds")
        try check(ToastTiming(mode: .manual).visibility == .seconds(2), "Manual confirmation must stay visible for two seconds")
    }

    private static func cancelsPendingConfirmation() async throws {
        let simulation = Simulation(mode: .launch, switches: [])
        let waiting = Task { @MainActor in
            try await simulation.timing.waitForPresentation(now: { simulation.elapsed }) { duration in
                withUnsafeCurrentTask { $0?.cancel() }
                simulation.elapsed += duration
            }
        }
        do {
            try await waiting.value
            throw CheckFailure(reason: "A canceled launch confirmation must not become ready to show")
        } catch is CancellationError {}
    }

    private static func check(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw CheckFailure(reason: reason) }
    }

    @MainActor
    private final class Simulation {
        let timing: ToastTiming
        var elapsed = Duration.zero
        private var switches: [Duration]

        init(mode: ToastTiming.Mode, switches: [Duration]) {
            timing = ToastTiming(mode: mode)
            self.switches = switches
        }

        func wait() async throws {
            try await timing.waitForPresentation(now: { elapsed }) { duration in
                elapsed += duration
                while let next = switches.first, next <= elapsed {
                    timing.spaceDidChange(at: switches.removeFirst())
                }
            }
        }
    }
}
