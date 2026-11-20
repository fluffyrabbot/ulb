import Foundation
#if os(Windows)
import CWindowsSystem
#endif

/// The place the platform keeps what a person deleted, from where it can be put back:
/// the Trash, which Windows calls the Recycle Bin.
public enum Trash {
    /// Moves a file or folder to the Trash.
    public static func move(_ file: URL) throws {
        #if canImport(Darwin)
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        #elseif os(Windows)
        let status = file.standardizedFileURL.withWindowsPath { windows_move_to_recycle_bin($0) }
        if status != 0 { throw CocoaError(.fileWriteUnknown) }
        #else
        try FreedesktopTrash.home().move(file)
        #endif
    }
}

/// A trash directory as the freedesktop.org Trash specification lays it out, which is
/// what Linux file managers show as the Trash: the deleted file under `files`, and
/// under `info` a record of the same name saying where it was and when it was deleted,
/// from which a file manager puts it back.
///
/// Everything goes to the person's home trash, which the specification allows for a
/// file on any volume; a file on another volume is copied there.
struct FreedesktopTrash {
    let directory: URL

    /// The person's home trash: `Trash` where programs keep their data (see `XDGDirectories`).
    static func home(environment: [String: String] = ProcessInfo.processInfo.environment) -> FreedesktopTrash {
        FreedesktopTrash(
            directory: XDGDirectories.data(environment: environment).appending(path: "Trash", directoryHint: .isDirectory)
        )
    }

    var filesDirectory: URL { directory.appending(path: "files", directoryHint: .isDirectory) }
    var infoDirectory: URL { directory.appending(path: "info", directoryHint: .isDirectory) }

    /// Moves a file or folder into the trash under the first free name, and returns
    /// where it now is. The record is written first, in a step that fails when one of
    /// that name exists: that is what reserves the name.
    @discardableResult
    func move(_ file: URL, date: Date = Date()) throws -> URL {
        let fileManager = FileManager.default
        let onlyOwner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for directory in [filesDirectory, infoDirectory] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: onlyOwner)
        }
        let original = file.standardizedFileURL
        let record = Data("[Trash Info]\nPath=\(original.path(percentEncoded: true))\nDeletionDate=\(Self.deletionDate(date))\n".utf8)
        let name = original.lastPathComponent as NSString
        for number in 1...1000 {
            let stem = number == 1 ? name.deletingPathExtension : "\(name.deletingPathExtension) \(number)"
            let trashedName = name.pathExtension.isEmpty ? stem : "\(stem).\(name.pathExtension)"
            let information = infoDirectory.appending(path: "\(trashedName).trashinfo")
            do {
                try record.write(to: information, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                continue
            }
            let trashed = filesDirectory.appending(path: trashedName)
            do {
                try fileManager.moveItem(at: original, to: trashed)
            } catch {
                try? fileManager.removeItem(at: information)
                throw error
            }
            return trashed
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// The time of deletion as the specification writes it: local time, to the second.
    static func deletionDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: date)
    }
}
