import Foundation
import Testing
@testable import LikeButtonCore
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// A fresh temporary directory, removed when the test ends.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func names(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }
}

@Suite struct ImageFormatTests {
    @Test func theFormatsOfTheWebAreKnownByIdentifierExtensionAndMediaType() {
        #expect(ImageFormat.isImage(typeIdentifier: "public.png"))
        #expect(ImageFormat.isImage(typeIdentifier: "org.webmproject.webp"))
        #expect(!ImageFormat.isImage(typeIdentifier: "public.utf8-plain-text"))
        #expect(!ImageFormat.isImage(typeIdentifier: "public.mpeg-4"))
        #expect(ImageFormat.isImage(filenameExtension: "JPG"))
        #expect(ImageFormat.isImage(filenameExtension: "avif"))
        #expect(!ImageFormat.isImage(filenameExtension: "pdf"))
        #expect(!ImageFormat.isImage(filenameExtension: "mp4"))
        #expect(!ImageFormat.isImage(filenameExtension: ""))
        #expect(ImageFormat.filenameExtension(ofTypeIdentifier: "public.jpeg") == "jpeg")
        #expect(ImageFormat.filenameExtension(ofTypeIdentifier: "public.svg-image") == "svg")
        #expect(ImageFormat.filenameExtension(ofTypeIdentifier: "not.a.type") == nil)
        #expect(ImageFormat.typeIdentifier(ofMediaType: "IMAGE/PNG") == "public.png")
        #expect(ImageFormat.typeIdentifier(ofMediaType: "image/svg+xml") == "public.svg-image")
        #expect(ImageFormat.typeIdentifier(ofMediaType: "text/html") == nil)
        #expect(ImageFormat.typeIdentifier(ofMediaType: "video/mp4") == nil)
    }

    @Test func aFormatIsRecognisedFromTheBytesAFileStartsWith() {
        func identifier(_ bytes: [UInt8]) -> String? { ImageFormat.typeIdentifier(ofFileStartingWith: Data(bytes)) }
        #expect(identifier([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]) == "public.png")
        #expect(identifier([0xFF, 0xD8, 0xFF, 0xE0, 0, 16]) == "public.jpeg")
        #expect(identifier(Array("GIF89a".utf8) + [1, 0, 1, 0]) == "com.compuserve.gif")
        #expect(identifier(Array("RIFF".utf8) + [36, 0, 0, 0] + Array("WEBPVP8 ".utf8)) == "org.webmproject.webp")
        #expect(identifier(Array("RIFF".utf8) + [36, 0, 0, 0] + Array("WAVEfmt ".utf8)) == nil)
        #expect(identifier([0x49, 0x49, 0x2A, 0x00, 8, 0, 0, 0]) == "public.tiff")
        #expect(identifier([0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8]) == "public.tiff")
        #expect(identifier(Array("BM".utf8) + [UInt8](repeating: 0, count: 12)) == "com.microsoft.bmp")
        #expect(identifier([0, 0, 1, 0, 1, 0, 16, 16]) == "com.microsoft.ico")
        #expect(identifier([0, 0, 0, 28] + Array("ftypavif".utf8)) == "public.avif")
        #expect(identifier([0, 0, 0, 24] + Array("ftypheic".utf8)) == "public.heic")
        #expect(identifier([0, 0, 0, 24] + Array("ftypmif1".utf8)) == "public.heif")
        // A video is no image, though it starts with the same kind of box.
        #expect(identifier([0, 0, 0, 24] + Array("ftypisom".utf8)) == nil)
        #expect(identifier(Array("<html>not an image</html>".utf8)) == nil)
        #expect(identifier(Array("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)) == nil)
        #expect(identifier([0x89, 0x50]) == nil)
        #expect(identifier([]) == nil)
    }

    #if canImport(UniformTypeIdentifiers)
    /// Every platform answers from the list, so the list must say what Apple's registry says.
    @Test(arguments: ImageFormat.known)
    func theListAgreesWithTheSystemsRegistry(format: ImageFormat) throws {
        let type = try #require(UTType(format.typeIdentifier))
        #expect(type.conforms(to: .image))
        #expect(type.preferredFilenameExtension == format.filenameExtensions.first)
        for filenameExtension in format.filenameExtensions {
            #expect(UTType(filenameExtension: filenameExtension)?.identifier == format.typeIdentifier, "\(filenameExtension)")
        }
        for mediaType in format.mediaTypes {
            #expect(UTType(mimeType: mediaType)?.identifier == format.typeIdentifier, "\(mediaType)")
        }
    }

    @Test func aFormatTheListLacksIsLookedUpInTheSystemsRegistry() {
        #expect(ImageFormat.isImage(typeIdentifier: "com.adobe.photoshop-image"))
        #expect(ImageFormat.isImage(filenameExtension: "psd"))
        #expect(ImageFormat.filenameExtension(ofTypeIdentifier: "com.adobe.photoshop-image") == "psd")
    }
    #endif
}

@Suite struct FileSystemTests {
    @Test func anAttributeIsReadBackAndFollowsItsFileWhenRenamed() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.url.appending(path: "a.txt")
        try Data("contents".utf8).write(to: file)
        #expect(ExtendedAttribute.value("io.example.note", of: file) == nil)
        try ExtendedAttribute.set("io.example.note", to: Data("first".utf8), on: file)
        try ExtendedAttribute.set("io.example.note", to: Data("second, and longer".utf8), on: file)
        #expect(ExtendedAttribute.value("io.example.note", of: file) == Data("second, and longer".utf8))
        let renamed = temporary.url.appending(path: "b.txt")
        try FileManager.default.moveItem(at: file, to: renamed)
        #expect(ExtendedAttribute.value("io.example.note", of: renamed) == Data("second, and longer".utf8))
        // A folder holds attributes as a file does, and an empty value is a value.
        try ExtendedAttribute.set("io.example.empty", to: Data(), on: temporary.url)
        #expect(ExtendedAttribute.value("io.example.empty", of: temporary.url) == Data())
        // A file that is not there gets no attribute, and is not made by the asking.
        let missing = temporary.url.appending(path: "missing")
        #expect(throws: ExtendedAttribute.Failure.self) {
            try ExtendedAttribute.set("io.example.note", to: Data([1]), on: missing)
        }
        #expect(!FileManager.default.fileExists(atPath: missing.path(percentEncoded: false)))
    }

    @Test func whatWindowsKeepsOnAFileFromTheInternetHoldsItsAddresses() {
        // The form is Windows' own, and is the same text on every platform.
        let both = WhereFrom.zoneIdentifier(["https://example.com/a.png", "https://example.com/page"])
        #expect(both == "[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=https://example.com/page\r\nHostUrl=https://example.com/a.png\r\n")
        #expect(WhereFrom.addresses(inZoneIdentifier: both) == ["https://example.com/a.png", "https://example.com/page"])
        let one = WhereFrom.zoneIdentifier(["https://example.com/only"])
        #expect(one == "[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.com/only\r\n")
        #expect(WhereFrom.addresses(inZoneIdentifier: one) == ["https://example.com/only"])
        // As a browser writes it: other keys, keys in another case, and no addresses at all.
        let browser = "[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=https://example.com/page\r\nHostUrl=https://example.com/a.pdf\r\nLastWriterPackageFamilyName=x\r\n"
        #expect(WhereFrom.addresses(inZoneIdentifier: browser) == ["https://example.com/a.pdf", "https://example.com/page"])
        #expect(WhereFrom.addresses(inZoneIdentifier: "[ZoneTransfer]\nzoneid=3\nhosturl=https://example.com/x\n") == ["https://example.com/x"])
        #expect(WhereFrom.addresses(inZoneIdentifier: "[ZoneTransfer]\r\nZoneId=3\r\n").isEmpty)
    }

    @Test func aPathIsWrittenAsThePlatformsOwnProgramsWriteIt() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.url.appending(path: "a folder/a file.txt")
        #if os(Windows)
        // From its drive, with backslashes, and no slash before the drive.
        #expect(file.nativePath.wholeMatch(of: /[A-Za-z]:\\.*\\a folder\\a file\.txt/) != nil)
        #else
        #expect(file.nativePath == file.path(percentEncoded: false))
        #endif
    }

    @Test func whereAFileCameFromIsReadBackInOrder() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.url.appending(path: "a.png")
        try Data([1]).write(to: file)
        #expect(WhereFrom.addresses(of: file).isEmpty)
        try WhereFrom.write(["https://example.com/a.png", "https://example.com/page"], on: file)
        #expect(WhereFrom.addresses(of: file) == ["https://example.com/a.png", "https://example.com/page"])
        let other = temporary.url.appending(path: "b.png")
        try Data([1]).write(to: other)
        try WhereFrom.write(["https://example.com/only"], on: other)
        #expect(WhereFrom.addresses(of: other) == ["https://example.com/only"])
    }

    @Test func aRenameWithoutReplacingMovesFilesAndFoldersButNeverOverAnything() throws {
        let temporary = try TemporaryDirectory()
        let fileManager = FileManager.default
        let file = temporary.url.appending(path: "file")
        let folder = temporary.url.appending(path: "folder", directoryHint: .isDirectory)
        try Data("file".utf8).write(to: file)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("inside".utf8).write(to: folder.appending(path: "inside"))

        try fileManager.renameWithoutReplacing(file, to: temporary.url.appending(path: "moved file"))
        try fileManager.renameWithoutReplacing(folder, to: temporary.url.appending(path: "moved folder", directoryHint: .isDirectory))
        #expect(temporary.names(in: temporary.url) == ["moved file", "moved folder"])
        #expect(temporary.names(in: temporary.url.appending(path: "moved folder")) == ["inside"])

        // Taken by a file, by a folder, and by an empty folder, which a plain rename would replace.
        let empty = temporary.url.appending(path: "empty", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: empty, withIntermediateDirectories: false)
        for (source, destination) in [("moved file", "moved folder"), ("moved folder", "moved file"), ("moved folder", "empty")] {
            #expect {
                try fileManager.renameWithoutReplacing(temporary.url.appending(path: source), to: temporary.url.appending(path: destination))
            } throws: { error in
                (error as? POSIXError)?.code == .EEXIST
            }
        }
        #expect(temporary.names(in: temporary.url) == ["empty", "moved file", "moved folder"])
        #expect(try String(contentsOf: temporary.url.appending(path: "moved file"), encoding: .utf8) == "file")
        #expect(temporary.names(in: temporary.url.appending(path: "moved folder")) == ["inside"])
    }

    @Test func twoLocationsAreTheSameFileOnlyWhenTheyNameOne() throws {
        let temporary = try TemporaryDirectory()
        let first = temporary.url.appending(path: "first")
        let second = temporary.url.appending(path: "second")
        try Data([1]).write(to: first)
        try Data([1]).write(to: second)
        #expect(FileManager.default.isSameFile(first, first))
        #expect(!FileManager.default.isSameFile(first, second))
        #expect(!FileManager.default.isSameFile(first, temporary.url.appending(path: "missing")))
    }

    @Test func fileLockSerializesConcurrentWritersAndAllowsSameThreadReEntrancy() async throws {
        let temporary = try TemporaryDirectory()
        let lockFile = temporary.url.appending(path: ".test.lock")
        let counterFile = temporary.url.appending(path: "counter.txt")
        try Data("0".utf8).write(to: counterFile)

        // Same-thread synchronous re-entrancy succeeds without deadlocking.
        let nestedValue = try FileLock.withLock(at: lockFile) {
            try FileLock.withLock(at: lockFile) { 42 }
        }
        #expect(nestedValue == 42)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<25 {
                        try FileLock.withLock(at: lockFile) {
                            let current = Int(try String(contentsOf: counterFile, encoding: .utf8)) ?? 0
                            try Data("\(current + 1)".utf8).write(to: counterFile, options: .atomic)
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(try String(contentsOf: counterFile, encoding: .utf8) == "200")
    }

    @Test func platformFileIdentityMatchesSameFileAndDistinguishesOthers() throws {
        let temporary = try TemporaryDirectory()
        let first = temporary.url.appending(path: "first")
        let second = temporary.url.appending(path: "second")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)

        let firstIdentity = try #require(PlatformFileIdentity.of(first))
        let secondIdentity = try #require(PlatformFileIdentity.of(second))
        #expect(firstIdentity == PlatformFileIdentity.of(first))
        #expect(firstIdentity != secondIdentity)
        #expect(firstIdentity.volume == secondIdentity.volume)
        #expect(PlatformFileIdentity.of(temporary.url.appending(path: "missing")) == nil)
    }

    @Test func extendedAttributeHandlesValuesBelowAndAboveFastBufferSize() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.url.appending(path: "payload.bin")
        try Data([0]).write(to: file)

        let small = Data(repeating: 0x2A, count: 512)
        try ExtendedAttribute.set("io.example.small", to: small, on: file)
        #expect(ExtendedAttribute.value("io.example.small", of: file) == small)

        let large = Data(repeating: 0x5A, count: 16_384)
        do {
            try ExtendedAttribute.set("io.example.large", to: large, on: file)
            #expect(ExtendedAttribute.value("io.example.large", of: file) == large)
        } catch ExtendedAttribute.Failure.lackOfRoom {
            #if !os(Linux)
            Issue.record("Expected large extended attribute to fit on non-Linux filesystem")
            #endif
        }
    }
}

// Windows has its own Recycle Bin and its own folders, and writes a path another way.
#if !os(Windows)
@Suite struct FreedesktopTrashTests {
    @Test func aTrashedFileIsKeptWithARecordOfWhereItWasAndWhen() throws {
        let temporary = try TemporaryDirectory()
        let trash = FreedesktopTrash(directory: temporary.url.appending(path: "Trash", directoryHint: .isDirectory))
        let folder = temporary.url.appending(path: "❤️ Love", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appending(path: "A note.txt")
        try Data("first".utf8).write(to: file)
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let trashed = try trash.move(file, date: date)
        #expect(trashed == trash.filesDirectory.appending(path: "A note.txt"))
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        #expect(try String(contentsOf: trashed, encoding: .utf8) == "first")
        let record = try String(contentsOf: trash.infoDirectory.appending(path: "A note.txt.trashinfo"), encoding: .utf8)
        let lines = record.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0] == "[Trash Info]")
        // The path is escaped as in an address, so it is one line whatever the name holds.
        #expect(lines[1].hasPrefix("Path=/"))
        #expect(lines[1].hasSuffix("/%E2%9D%A4%EF%B8%8F%20Love/A%20note.txt"))
        #expect(lines[2] == "DeletionDate=\(FreedesktopTrash.deletionDate(date))")
        #expect(lines[2].wholeMatch(of: /DeletionDate=\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/) != nil)

        // A second file of the same name is kept beside the first, under a name of its own.
        try Data("second".utf8).write(to: file)
        let again = try trash.move(file, date: date)
        #expect(again == trash.filesDirectory.appending(path: "A note 2.txt"))
        #expect(temporary.names(in: trash.filesDirectory) == ["A note 2.txt", "A note.txt"])
        #expect(temporary.names(in: trash.infoDirectory) == ["A note 2.txt.trashinfo", "A note.txt.trashinfo"])
        #expect(try String(contentsOf: trashed, encoding: .utf8) == "first")
    }

    @Test func aTrashedFolderGoesWithWhatItHoldsAndAMissingFileLeavesNoRecord() throws {
        let temporary = try TemporaryDirectory()
        let trash = FreedesktopTrash(directory: temporary.url.appending(path: "Trash", directoryHint: .isDirectory))
        let folder = temporary.url.appending(path: "Funny", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: folder.appending(path: "cat.png"))
        let trashed = try trash.move(folder)
        #expect(temporary.names(in: trashed) == ["cat.png"])
        #expect(temporary.names(in: trash.infoDirectory) == ["Funny.trashinfo"])

        #expect(throws: (any Error).self) { try trash.move(temporary.url.appending(path: "missing.txt")) }
        #expect(temporary.names(in: trash.infoDirectory) == ["Funny.trashinfo"])
    }

    @Test func aFileMovedBackOutLeavesNoRecordAndAFileStillInTheTrashKeepsIts() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let trash = FreedesktopTrash(directory: directory.appending(path: "Trash", directoryHint: .isDirectory))
        func names(_ url: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []).sorted()
        }
        let kept = directory.appending(path: "kept.txt"), back = directory.appending(path: "back.txt")
        try Data([1]).write(to: kept)
        try Data([2]).write(to: back)
        let keptTrashed = try trash.move(kept)
        let backTrashed = try trash.move(back)
        #expect(names(trash.infoDirectory) == ["back.txt.trashinfo", "kept.txt.trashinfo"])

        try FileManager.default.moveItem(at: backTrashed, to: back)
        trash.discardRecord(of: backTrashed)
        // Still in the Trash, and somewhere that is not this trash at all: both left alone.
        trash.discardRecord(of: keptTrashed)
        trash.discardRecord(of: directory.appending(path: "kept.txt"))
        #expect(names(trash.infoDirectory) == ["kept.txt.trashinfo"])
        #expect(names(trash.filesDirectory) == ["kept.txt"])
    }

    @Test func theHomeTrashIsInTheDataDirectoryTheEnvironmentNames() {
        #expect(FreedesktopTrash.home(environment: ["XDG_DATA_HOME": "/data"]).directory.path(percentEncoded: false) == "/data/Trash/")
        #expect(FreedesktopTrash.home(environment: ["HOME": "/home/ada"]).directory.path(percentEncoded: false) == "/home/ada/.local/share/Trash/")
    }
}

@Suite struct XDGDirectoriesTests {
    private func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    @Test func theEnvironmentNamesTheFoldersAndTheHomeFolderHoldsTheRest() {
        let environment = ["HOME": "/home/ada"]
        #expect(path(XDGDirectories.home(environment: environment)) == "/home/ada/")
        #expect(path(XDGDirectories.configuration(environment: environment)) == "/home/ada/.config/")
        #expect(path(XDGDirectories.data(environment: environment)) == "/home/ada/.local/share/")
        let named = ["HOME": "/home/ada", "XDG_CONFIG_HOME": "/settings", "XDG_DATA_HOME": "/data"]
        #expect(path(XDGDirectories.configuration(environment: named)) == "/settings/")
        #expect(path(XDGDirectories.data(environment: named)) == "/data/")
        // A relative path is not a location, so it is ignored, as the specification says.
        let relative = ["HOME": "/home/ada", "XDG_CONFIG_HOME": "settings", "XDG_DATA_HOME": "data"]
        #expect(path(XDGDirectories.configuration(environment: relative)) == "/home/ada/.config/")
        #expect(path(XDGDirectories.data(environment: relative)) == "/home/ada/.local/share/")
        // With no home folder named, it is the account's own.
        #expect(XDGDirectories.home(environment: [:]) == FileManager.default.homeDirectoryForCurrentUser)
        #expect(XDGDirectories.home(environment: ["HOME": "relative"]) == FileManager.default.homeDirectoryForCurrentUser)
    }

    @Test func theDownloadsFolderIsTheOneTheDesktopNames() throws {
        let home = URL(fileURLWithPath: "/home/ada", isDirectory: true)
        func downloads(_ text: String) -> String? {
            XDGDirectories.userDirectory("XDG_DOWNLOAD_DIR", in: text, home: home).map(path)
        }
        #expect(downloads("# comment\nXDG_DESKTOP_DIR=\"$HOME/Bureau\"\nXDG_DOWNLOAD_DIR=\"$HOME/Téléchargements\"\n") == "/home/ada/Téléchargements/")
        #expect(downloads("XDG_DOWNLOAD_DIR=\"/mnt/big disk/Downloads\"") == "/mnt/big disk/Downloads/")
        #expect(downloads("  XDG_DOWNLOAD_DIR=\"$HOME/a \\\"quoted\\\" name\"  ") == "/home/ada/a \"quoted\" name/")
        // No line for it, the home folder itself, a relative path, and a value not in quotes.
        #expect(downloads("XDG_MUSIC_DIR=\"$HOME/Music\"") == nil)
        #expect(downloads("XDG_DOWNLOAD_DIR=\"$HOME/\"") == nil)
        #expect(downloads("XDG_DOWNLOAD_DIR=\"$HOME\"") == nil)
        #expect(downloads("XDG_DOWNLOAD_DIR=\"relative\"") == nil)
        #expect(downloads("XDG_DOWNLOAD_DIR=$HOME/Downloads") == nil)

        // Read from the file under the configuration folder; without one, `Downloads` at home.
        let temporary = try TemporaryDirectory()
        let environment = ["HOME": path(temporary.url)]
        #expect(path(XDGDirectories.downloads(environment: environment)) == path(temporary.url) + "Downloads/")
        let configuration = temporary.url.appending(path: ".config", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
        try Data("XDG_DOWNLOAD_DIR=\"$HOME/Descargas\"\n".utf8).write(to: configuration.appending(path: "user-dirs.dirs"))
        #expect(path(XDGDirectories.downloads(environment: environment)) == path(temporary.url) + "Descargas/")
    }
}
#endif

@Suite struct PlatformDirectoriesTests {
    @Test func storeIdentifierIsDeterministicAndIsolatesPaths() {
        let one = URL(fileURLWithPath: "/tmp/store-one/", isDirectory: true)
        let oneCanonical = URL(fileURLWithPath: "/tmp/a/../store-one", isDirectory: true)
        let two = URL(fileURLWithPath: "/tmp/store-two", isDirectory: true)

        let idOne = PlatformDirectories.storeIdentifier(for: one)
        #expect(idOne.count == 16)
        #expect(idOne == PlatformDirectories.storeIdentifier(for: oneCanonical))
        #expect(idOne != PlatformDirectories.storeIdentifier(for: two))

        let base = URL(fileURLWithPath: "/tmp/cache-root", isDirectory: true)
        #expect(PlatformDirectories.lockFile(for: one, base: base).path(percentEncoded: false) == "/tmp/cache-root/locks/\(idOne).lock")
        #expect(PlatformDirectories.storeCacheDirectory(for: one, base: base).path(percentEncoded: false) == "/tmp/cache-root/stores/\(idOne)/")
    }

    @Test func metadataTracksAttributeModificationDate() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.url.appending(path: "sample.txt")
        try Data("hello".utf8).write(to: file)
        let metadata = try PlatformFileMetadata.of(file)
        #if canImport(Darwin)
        #expect(metadata.attributeModificationDate != nil)
        #else
        _ = metadata.attributeModificationDate
        #endif
    }
}
