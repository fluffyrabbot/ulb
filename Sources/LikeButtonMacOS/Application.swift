import AppKit
import LikeButtonCore

/// Starts the menu bar application and does not return.
@MainActor
public func runApplication() -> Never {
    let application = NSApplication.shared
    let controller = ApplicationController()
    application.delegate = controller
    application.setActivationPolicy(.accessory)
    application.run()
    exit(0)
}

@MainActor
final class ApplicationController: NSObject, NSApplicationDelegate {
    private var panel: ReactionPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let panel = ReactionPanel(reactions: Reaction.standard)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}
