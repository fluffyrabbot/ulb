import Foundation
import Testing

/// What the application shows comes to the front: no window or alert is summoned with
/// the bare `activate()`, which the system refuses while another application is in
/// front (see `NSApplication.activateRegardless()`).
@Suite struct WindowActivationTests {
    /// The repository's directory, two above this file's.
    private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func nothingIsSummonedWithTheActivationTheSystemMayRefuse() throws {
        var sources: [URL] = []
        for directory in ["Sources/LikeButtonMacOS", "Application"] {
            let contents = try FileManager.default.contentsOfDirectory(
                at: repository.appending(path: directory), includingPropertiesForKeys: nil
            )
            sources += contents.filter { $0.pathExtension == "swift" }
        }
        #expect(sources.count > 10)
        let refusable = try Regex(#"(NSApplication\.shared|NSApp)\.activate\(\)|NSRunningApplication\.current\.activate"#)
        for source in sources {
            let text = try String(contentsOf: source, encoding: .utf8)
            #expect(!text.contains(refusable), "\(source.lastPathComponent) activates in a way the system may refuse")
        }
    }
}
