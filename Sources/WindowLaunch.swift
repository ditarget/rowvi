import Foundation

enum WindowLaunch {
    static let key = "startsInMenuBar"
    static let defaultStartsInMenuBar = false

    static func startsInMenuBar(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultStartsInMenuBar
    }

    static func shouldOpenOnReopen(hasVisibleWindows: Bool, in defaults: UserDefaults = .standard) -> Bool {
        !hasVisibleWindows && startsInMenuBar(in: defaults)
    }
}
