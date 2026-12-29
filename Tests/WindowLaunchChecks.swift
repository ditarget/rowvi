import Foundation

enum WindowLaunchChecks {
    private struct Failure: LocalizedError {
        let message: String

        var errorDescription: String? { message }
    }

    static func run() async throws {
        let suite = "Rowvi.WindowLaunchChecks." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw Failure(message: "Cannot open window launch test defaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        try require(!WindowLaunch.startsInMenuBar(in: defaults), "A new installation must open the layout at launch")

        defaults.set(false, forKey: "showsDockIcon")
        try require(!WindowLaunch.startsInMenuBar(in: defaults), "Hiding the Dock icon must leave launch behavior unchanged")

        defaults.set(true, forKey: WindowLaunch.key)
        try require(WindowLaunch.startsInMenuBar(in: defaults), "Enabling menu bar startup must suppress the layout")

        defaults.set(true, forKey: "showsDockIcon")
        try require(WindowLaunch.startsInMenuBar(in: defaults), "Showing the Dock icon must leave menu bar startup enabled")
        try require(WindowLaunch.shouldOpenOnReopen(hasVisibleWindows: false, in: defaults), "A subsequent Dock reopen must open the layout")
        try require(!WindowLaunch.shouldOpenOnReopen(hasVisibleWindows: true, in: defaults), "Reopening with a visible window must preserve AppKit's default handling")

        defaults.set(false, forKey: WindowLaunch.key)
        try require(!WindowLaunch.startsInMenuBar(in: defaults), "Disabling menu bar startup must restore the default launch behavior")
        try require(!WindowLaunch.shouldOpenOnReopen(hasVisibleWindows: false, in: defaults), "Default startup must preserve AppKit's default reopen handling")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message: message) }
    }
}
