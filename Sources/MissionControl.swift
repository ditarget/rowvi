import AppKit
import ApplicationServices
import CoreGraphics

struct LayoutFailure: LocalizedError {
    private let message: @Sendable () -> String

    init(_ message: @autoclosure @escaping @Sendable () -> String) {
        self.message = message
    }

    var errorDescription: String? { message() }
}

struct ManagedSpace {
    let id: UInt64
    let isDesktop: Bool
    let owner: pid_t?
}

@MainActor
struct MissionControl {
    let displayID = CGMainDisplayID()
    private let removeDesktopAction = "AXRemoveDesktop"

    var displayUUID: String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    func snapshot() throws -> (display: String, spaces: [ManagedSpace], active: UInt64?) {
        let displays = WLCopyDisplays() ?? []
        let target = displays.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(displayUUID ?? "") == .orderedSame }
            ?? displays.first { ($0["Display Identifier"] as? String) == "Main" }
            ?? (displays.count == 1 ? displays.first : nil)
        guard let target, let identifier = target["Display Identifier"] as? String,
              let entries = target["Spaces"] as? [[String: Any]], !entries.isEmpty else {
            throw LayoutFailure(localized("macOS did not return the primary display's Spaces."))
        }
        let spaces: [ManagedSpace] = entries.compactMap { entry in
            guard let id = spaceID(entry), let type = entry["type"] as? NSNumber else { return nil }
            return ManagedSpace(id: id, isDesktop: type.intValue == 0, owner: (entry["pid"] as? NSNumber)?.int32Value)
        }
        guard spaces.count == entries.count else { throw LayoutFailure(localized("The format of Mission Control Spaces changed.")) }
        return (identifier, spaces, (target["Current Space"] as? [String: Any]).flatMap(spaceID))
    }

    private func spaceID(_ entry: [String: Any]) -> UInt64? {
        (entry["id64"] as? NSNumber)?.uint64Value
            ?? (entry["ManagedSpaceID"] as? NSNumber)?.uint64Value
            ?? (entry["ManagedSpaceID"] as? String).flatMap(UInt64.init)
    }

    private func displayControls() -> AXUIElement? {
        let processes = ["com.apple.WindowManager", "com.apple.dock"]
        let bounds = CGDisplayBounds(displayID)
        for bundle in processes {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.processIdentifier else { continue }
            let application = AXUIElementCreateApplication(pid)
            let root = application.children
            let candidates = root + root.filter { $0.identifier == "mc" || $0.identifier == "mc.displays" }.flatMap(\.children)
            for display in candidates where display.identifier == "mc.display" {
                guard let frame = display.frame, abs(frame.minX - bounds.minX) < 3, abs(frame.minY - bounds.minY) < 3 else { continue }
                if let controls = display.children.first(where: { $0.identifier == "mc.spaces" }) { return controls }
            }
        }
        return nil
    }

    private func open() async throws -> AXUIElement {
        if let controls = displayControls() { return controls }
        if !WLToggleMissionControl() {
            let url = URL(filePath: "/System/Applications/Mission Control.app", directoryHint: .isDirectory)
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
        if let controls = try await wait(attempts: 24, for: displayControls) { return controls }
        close()
        throw LayoutFailure(localized("Could not open Mission Control."))
    }

    private func close() {
        guard displayControls() != nil else { return }
        if WLToggleMissionControl() { return }
        CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false)?.post(tap: .cghidEventTap)
    }

    func createDesktop() async throws -> UInt64 {
        let previous = Set(try snapshot().spaces.map(\.id))
        let controls = try await open()
        var needsClose = true
        defer { if needsClose { close() } }
        guard let add = controls.children.first(where: { $0.identifier == "mc.spaces.add" })
                ?? controls.children.flatMap(\.children).first(where: { $0.identifier == "mc.spaces.add" }),
              add.press() else { throw LayoutFailure(localized("Mission Control did not allow Rowvi to create a desktop.")) }
        if let desktop = try await wait(attempts: 24, for: {
            try snapshot().spaces.first { $0.isDesktop && !previous.contains($0.id) }
        }) {
            close()
            needsClose = false
            try await Task.sleep(for: .milliseconds(350))
            return desktop.id
        }
        throw LayoutFailure(localized("The new desktop did not appear in Mission Control."))
    }

    func removeDesktop(_ id: UInt64, keeping retained: Set<UInt64>, fallback: UInt64) async throws {
        let current = try snapshot()
        guard current.spaces.contains(where: { $0.id == id }) else { return }
        guard !retained.contains(id), current.spaces.contains(where: { $0.id == id && $0.isDesktop }),
              current.spaces.contains(where: { $0.id == fallback && $0.isDesktop }),
              retained.isSubset(of: Set(current.spaces.map(\.id))) else {
            throw LayoutFailure(localized("The desktop list changed during cleanup."))
        }
        if current.active == id {
            try await switchToDesktop(fallback)
            try await Task.sleep(for: .milliseconds(350))
        }
        try await performDesktopRemoval(id, keeping: retained, fallback: fallback)
        try await Task.sleep(for: .milliseconds(350))
    }

    func prepareDesktopRemoval(_ ids: Set<UInt64>, fallback: UInt64) async throws {
        let current = try snapshot()
        guard let active = current.active, !ids.contains(fallback),
              ids.union([fallback]).isSubset(of: Set(current.spaces.filter(\.isDesktop).map(\.id))) else {
            throw LayoutFailure(localized("The desktop list changed before cleanup."))
        }
        if ids.contains(active) {
            try await switchToDesktop(fallback)
            try await Task.sleep(for: .milliseconds(350))
        }
        try await verifyDesktopRemovalActions(ids)
        try await Task.sleep(for: .milliseconds(350))
    }

    private func verifyDesktopRemovalActions(_ ids: Set<UInt64>) async throws {
        defer { close() }
        let buttons = try await spaceButtons()
        for id in ids {
            var actions: CFArray?
            guard let button = buttons[id],
                  AXUIElementCopyActionNames(button, &actions) == .success,
                  (actions as? [String])?.contains(removeDesktopAction) == true else {
                throw LayoutFailure(localized("Mission Control did not provide an action to remove the desktop."))
            }
        }
    }

    private func switchToDesktop(_ id: UInt64) async throws {
        defer { close() }
        let button = try await spaceButton(id)
        guard button.press(), try await wait(attempts: 18, for: {
            try snapshot().active == id ? true : nil
        }) != nil else {
            throw LayoutFailure(localized("Could not switch to the desktop that will remain after cleanup."))
        }
    }

    private func performDesktopRemoval(_ id: UInt64, keeping retained: Set<UInt64>, fallback: UInt64) async throws {
        defer { close() }
        let button = try await spaceButton(id)
        let live = try snapshot()
        guard live.active != id, live.spaces.contains(where: { $0.id == fallback && $0.isDesktop }),
              retained.isSubset(of: Set(live.spaces.map(\.id))) else {
            throw LayoutFailure(localized("The desktop list changed before removal."))
        }
        let result = AXUIElementPerformAction(button, removeDesktopAction as CFString)
        guard result == .success || result == .cannotComplete else {
            throw LayoutFailure(localized("Mission Control did not allow Rowvi to remove the desktop."))
        }
        guard try await wait(attempts: 18, for: {
            try snapshot().spaces.contains(where: { $0.id == id }) ? nil : true
        }) != nil else {
            throw LayoutFailure(localized("Mission Control did not confirm the desktop was removed."))
        }
    }

    private func spaceButton(_ id: UInt64) async throws -> AXUIElement {
        guard let button = try await spaceButtons()[id] else {
            throw LayoutFailure(localized("Could not find the desktop in Mission Control."))
        }
        return button
    }

    private func spaceButtons() async throws -> [UInt64: AXUIElement] {
        _ = try await open()
        if let buttons = try await wait(attempts: 12, for: { () throws -> [UInt64: AXUIElement]? in
            let ids = try snapshot().spaces.map(\.id)
            guard let buttons = displayControls()?.children.first(where: { $0.identifier == "mc.spaces.list" })?.children,
                  buttons.count == ids.count, Set(ids).count == ids.count,
                  ids == (try snapshot().spaces.map(\.id)) else { return nil }
            return Dictionary(uniqueKeysWithValues: zip(ids, buttons))
        }) { return buttons }
        throw LayoutFailure(localized("Could not match desktops to their Mission Control thumbnails."))
    }

    func reorder(_ ids: [UInt64]) async throws {
        for (target, id) in ids.enumerated() {
            let current = try snapshot()
            guard current.spaces.indices.contains(target) else { throw LayoutFailure(localized("Mission Control has fewer Spaces than required.")) }
            if current.spaces[target].id == id { continue }
            if WLMoveSpace(id, current.display, UInt64(target)),
               try await wait(attempts: 6, for: { try atIndex(id, target) ? true : nil }) != nil { continue }
            try await dragSpace(id, to: target)
        }
        guard Array(try snapshot().spaces.prefix(ids.count).map(\.id)) == ids else {
            throw LayoutFailure(localized("Mission Control did not confirm the order of Spaces."))
        }
    }

    private func atIndex(_ id: UInt64, _ index: Int) throws -> Bool {
        let spaces = try snapshot().spaces
        return spaces.indices.contains(index) && spaces[index].id == id
    }

    private func dragSpace(_ id: UInt64, to index: Int) async throws {
        do {
            var previousCursor: CGPoint?
            defer {
                close()
                if let previousCursor { CGWarpMouseCursorPosition(previousCursor) }
            }
            _ = try await open()
            let ids = try snapshot().spaces.map(\.id)
            guard ids.indices.contains(index), let source = ids.firstIndex(of: id) else {
                throw LayoutFailure(localized("A Space disappeared while applying the layout."))
            }
            if source == index { return }

            let positioning = SpaceDrag(bounds: CGDisplayBounds(displayID), ids: ids, source: source, target: index)
            let start = ContinuousClock.now
            guard let placement = try await positioning.prepare(move: { point in
                guard let cursor = CGEvent(source: nil)?.location else { throw dragFailure(index) }
                previousCursor = cursor
                try mouseEvent(.mouseMoved, at: point, to: index).post(tap: .cghidEventTap)
            }, sample: dragSample, now: { start.duration(to: .now) }, sleep: { try await Task.sleep(for: $0) }) else {
                throw LayoutFailure(localized("Could not read the positions of Mission Control thumbnails."))
            }
            try await drag(from: placement.start, to: placement.end, toIndex: index) {
                positioning.isCurrent(placement, sample: try dragSample())
            }
            guard try await wait(attempts: 18, for: { try atIndex(id, index) ? true : nil }) != nil else {
                throw dragFailure(index)
            }
        }
        try await Task.sleep(for: .milliseconds(350))
    }

    private func dragSample() throws -> SpaceDrag.Sample? {
        let ids = try snapshot().spaces.map(\.id)
        guard let list = displayControls()?.children.first(where: { $0.identifier == "mc.spaces.list" }),
              let panel = list.frame else { return nil }
        let row = list.children
        guard row.count == ids.count else { return nil }
        let frames = row.compactMap(\.frame)
        guard frames.count == ids.count, try snapshot().spaces.map(\.id) == ids else { return nil }
        return SpaceDrag.Sample(ids: ids, panel: panel, frames: frames)
    }

    private func dragFailure(_ index: Int) -> LayoutFailure {
        LayoutFailure(AppLanguage.load().text("This version of macOS did not confirm that the Space moved to position %ld.", index + 1))
    }

    private func mouseEvent(_ type: CGEventType, at point: CGPoint, to index: Int) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
            throw dragFailure(index)
        }
        return event
    }

    private func drag(from start: CGPoint, to end: CGPoint, toIndex index: Int, validate: () throws -> Bool) async throws {
        try mouseEvent(.mouseMoved, at: start, to: index).post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(200))
        let mouseUp = try mouseEvent(.leftMouseUp, at: start, to: index)
        guard try validate() else {
            throw LayoutFailure(localized("Could not match desktops to their Mission Control thumbnails."))
        }
        try Task.checkCancellation()
        try mouseEvent(.leftMouseDown, at: start, to: index).post(tap: .cghidEventTap)
        defer {
            let release = (try? mouseEvent(.leftMouseUp, at: mouseUp.location, to: index)) ?? mouseUp
            release.post(tap: .cghidEventTap)
        }
        for step in 1...18 {
            try await Task.sleep(for: .milliseconds(35))
            let fraction = CGFloat(step) / 18
            let cursor = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            try mouseEvent(.leftMouseDragged, at: cursor, to: index).post(tap: .cghidEventTap)
            mouseUp.location = cursor
        }
        try await Task.sleep(for: .milliseconds(150))
    }
}

@MainActor
func wait<T>(attempts: Int, for probe: () throws -> T?) async throws -> T? {
    for _ in 0..<attempts {
        if let result = try probe() { return result }
        try await Task.sleep(for: .milliseconds(200))
    }
    return nil
}
