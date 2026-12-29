import AppKit
import SwiftUI

@MainActor
final class ProfileToast: NSPanel {
    private var presentation: Task<Void, Never>?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func dismiss() {
        presentation?.cancel()
        presentation = nil
        orderOut(nil)
    }

    func show(profile name: String, mode: ToastTiming.Mode) {
        dismiss()
        presentation = Task { [weak self] in
            guard let self else { return }
            let timing = ToastTiming(mode: mode)
            do {
                if mode == .launch { try await waitForSpaces(timing) }
                try Task.checkCancellation()
                guard present(profile: name, mode: mode) else { return }
                try await Task.sleep(for: timing.visibility)
                try Task.checkCancellation()
                orderOut(nil)
            } catch {}
        }
    }

    private func waitForSpaces(_ timing: ToastTiming) async throws {
        let start = ContinuousClock.now
        let center = NSWorkspace.shared.notificationCenter
        let observer = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                timing.spaceDidChange(at: start.duration(to: .now))
            }
        }
        defer { center.removeObserver(observer) }
        try await timing.waitForPresentation(now: { start.duration(to: .now) }) {
            try await Task.sleep(for: $0)
        }
    }

    private func present(profile name: String, mode: ToastTiming.Mode) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            return false
        }

        let bounds = screen.visibleFrame
        let message = mode == .launch ? localized("All apps are in place") : AppLanguage.load().text("Applied profile “%@”", name)
        let icon = mode == .launch ? "checkmark" : "checkmark.circle.fill"
        let content = NSHostingView(rootView:
            Label(message, systemImage: icon)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(2)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: min(460, bounds.width - 32))
                .fixedSize()
                .background(.regularMaterial, in: .capsule)
        )
        contentView = content
        let size = content.fittingSize
        setFrame(CGRect(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 16,
                        width: size.width, height: size.height), display: true)
        orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])

        return true
    }
}
