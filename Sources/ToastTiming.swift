@MainActor
final class ToastTiming {
    enum Mode {
        case launch
        case manual
    }

    let mode: Mode
    private var lastSpaceChange = Duration.zero

    init(mode: Mode) {
        self.mode = mode
    }

    var visibility: Duration {
        mode == .launch ? .seconds(5) : .seconds(2)
    }

    func spaceDidChange(at elapsed: Duration) {
        lastSpaceChange = elapsed
    }

    func waitForPresentation(now: () -> Duration, sleep: (Duration) async throws -> Void) async throws {
        try Task.checkCancellation()
        guard mode == .launch else { return }
        while true {
            let readyAt = lastSpaceChange + .seconds(1)
            let remaining = readyAt - now()
            guard remaining > .zero else { return }
            try await sleep(remaining)
            try Task.checkCancellation()
        }
    }
}
