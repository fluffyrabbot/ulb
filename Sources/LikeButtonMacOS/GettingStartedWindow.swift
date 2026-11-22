import AppKit
import LikeButtonCore
import SwiftUI

/// The window shown at the first launch, and again from the menu: the choosing of the
/// button's reactions, what the button does, the connection to the browser, what is
/// recorded there, and where the items are kept.
final class GettingStartedWindow: NSWindow {
    /// - Parameter chooseReactions: opens the choosing of the button's reactions.
    init(
        catalog: ReactionCatalog,
        chooseReactions: @escaping () -> Void,
        connection: BrowserConnection,
        recording: RecordingController,
        storeLocation: StoreLocationController
    ) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: GettingStartedView.width, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = "Getting Started"
        isReleasedWhenClosed = false
        let view = GettingStartedView(
            catalog: catalog, chooseReactions: chooseReactions, connection: connection, recording: recording,
            storeLocation: storeLocation
        ) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        contentViewController = hosting
        center()
    }
}

struct GettingStartedView: View {
    static let width: CGFloat = 520

    let catalog: ReactionCatalog
    let chooseReactions: () -> Void
    @Bindable var connection: BrowserConnection
    @Bindable var recording: RecordingController
    let storeLocation: StoreLocationController
    let done: () -> Void

    /// What the window says the application is for, under its name.
    static let summary = "Everything you like, kept as ordinary files you own."
    /// What the window says of the button's reactions, under the button as it is.
    static let reactionsText = "The button has these now. How many ways you have to say yes, and whether you have one to say no, is yours to choose: take a set made beforehand, or pick each of up to \(Reaction.maximumCount) from \(ReactionRegistry.entries.count) reactions."

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Universal Like Button").font(.title2.weight(.semibold))
                    Text(Self.summary).foregroundStyle(.secondary)
                }
            }
            Step(number: 1, title: "Choose your reactions") {
                ButtonPreview(catalog: catalog)
                Text(Self.reactionsText)
                    .foregroundStyle(.secondary)
                Button("Choose Reactions…") { chooseReactions() }
            }
            Step(number: 2, title: "Drag anything onto the button") {
                Text("Drop an image, a file, a link or text on a reaction to save it there. Click a reaction to open the history; drag the button to move it.")
                    .foregroundStyle(.secondary)
            }
            Step(number: 3, title: "Connect your browser") {
                if let registration = connection.registration {
                    RegistrationLabel(registration: registration)
                    if !registration.isRegistered {
                        Button("Register with Browsers") { connection.registerWithBrowsers() }
                    }
                }
                ExtensionInstallationView(connection: connection)
            }
            Step(number: 4, title: "Choose what is recorded") {
                Text(BrowserSettingsView.noticeText)
                    .foregroundStyle(.secondary)
                Toggle(BrowserSettingsView.recordingTitle, isOn: $recording.isRecording)
            }
            Step(number: 5, title: "Find your items") {
                Text("They are kept in \(storeLocation.displayedPath), one folder to each reaction.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Show in Finder") { storeLocation.showInFinder() }
                    Button("Change…") { storeLocation.chooseFolder() }
                        .disabled(storeLocation.isMoving)
                }
            }
            HStack {
                Spacer()
                Button("Done") {
                    // Leaving the switch on, having read what it does, answers the notice.
                    if recording.showsNotice { recording.keepRecording() }
                    done()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A numbered step of the Getting Started window.
private struct Step<Content: View>: View {
    let number: Int
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
