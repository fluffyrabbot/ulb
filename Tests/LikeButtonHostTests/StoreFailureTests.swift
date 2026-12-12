import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonHost

/// When the store cannot take what the browser sends, the person is told what to do
/// about it when there is something to do, and that it failed when there is not.
@Suite struct StoreFailureTests {
    @Test(arguments: [
        (POSIXError(.EACCES) as any Error, BrowserRequestError.storeNotPermitted),
        (POSIXError(.EPERM), .storeNotPermitted),
        (CocoaError(.fileWriteNoPermission), .storeNotPermitted),
        (POSIXError(.ENOSPC), .storeFull),
        (CocoaError(.fileWriteOutOfSpace), .storeFull),
        (POSIXError(.EROFS), .storeReadOnly),
        (CocoaError(.fileWriteVolumeReadOnly), .storeReadOnly),
        (NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                 userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue))]),
         .storeFull),
        (LocalFileReadError.timedOut, .storeNotAnswering),
        (StoreError.beingMoved, .storeBeingMoved),
        (StoreError.notDownloaded(URL(filePath: "/Store/Liked on X/.reaction.json")),
         .storeRefused("“Liked on X” is still downloading from the cloud. Try again in a moment.")),
        (CocoaError(.fileWriteUnknown), .storeFailed),
        (POSIXError(.EIO), .storeFailed),
    ])
    func aFailureSaysWhatThePersonCanDo(error: any Error, expected: BrowserRequestError) {
        #expect(BrowserRequestError.storing(error) == expected)
    }

    @Test func eachCauseHasItsOwnMessage() {
        let messages = [
            BrowserRequestError.storeFailed, .storeNotPermitted, .storeFull, .storeReadOnly, .storeNotAnswering,
        ].map(\.message)
        #expect(Set(messages).count == messages.count)
        #expect(BrowserRequestError.storeRefused("Why").message == "Why")
    }

    /// A save into a reaction folder the application may not write in says so.
    @Test(.enabled(if: Self.foldersCanBeClosed))
    func aSaveIntoAFolderThatMayNotBeChangedSaysSo() async throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let folder = temporary.store.rootDirectory.appending(path: like.folderName, directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false)) }
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: HostSettingsStore(file: temporary.directory.appending(path: "settings/settings.json")),
            downloader: MediaDownloader { _ in nil },
            rates: ReactionRateFile(url: temporary.directory.appending(path: "settings/reaction-rates.json")),
            application: nil
        )
        let reply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: like.id.rawValue, kind: .text, url: nil, text: "Kept out", pageURL: nil, pageTitle: nil
        )))
        #expect(!reply.ok)
        #expect(reply.error == BrowserRequestError.storeNotPermitted.message)
    }

    /// A store that cannot be opened says why, as one that refuses a save does.
    @Test func aStoreThatCannotBeOpenedSaysWhy() async throws {
        let temporary = try TemporaryStore()
        let dispatcher = BrowserRequestDispatcher(
            resolveStore: { _ in throw POSIXError(.EROFS) },
            settings: HostSettingsStore(file: temporary.directory.appending(path: "settings/settings.json")),
            downloader: MediaDownloader { _ in nil },
            rates: ReactionRateFile(url: temporary.directory.appending(path: "settings/reaction-rates.json")),
            application: nil,
            itemsDidChange: { _, _ in }
        )
        let reply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: Reaction.standard[0].id.rawValue, kind: .text, url: nil, text: "Kept out", pageURL: nil, pageTitle: nil
        )))
        #expect(!reply.ok)
        #expect(reply.error == BrowserRequestError.storeReadOnly.message)
    }

    /// Whether a folder's mode keeps this process from writing in it, which it does not on
    /// Windows or for the superuser, as a test in a container often is.
    static var foldersCanBeClosed: Bool {
        #if os(Windows)
        false
        #else
        geteuid() != 0
        #endif
    }
}
