import Foundation
#if os(Windows)
import CWindowsSystem
#endif

extension FileManager {
    /// The entries of a directory that the platform does not hide; none when the
    /// directory cannot be read. `properties` are those the caller reads of each entry
    /// afterwards, which Apple's platforms fetch along with the listing.
    ///
    /// Each entry is listed as it is found when it is looked at, so one that goes while
    /// the directory is read is left out and the others are listed all the same.
    /// Outside Apple's platforms Foundation's listing of a directory with properties
    /// looks at every entry and gives up the whole directory when one has gone. A store
    /// then looked empty to a process that read it at the moment another removed its
    /// preparation lock, and a folder of items did when one of them was trashed.
    func visibleEntries(of directory: URL, properties: Set<URLResourceKey>) -> [URL] {
        #if canImport(Darwin)
        return (try? contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(properties), options: [.skipsHiddenFiles]
        )) ?? []
        #else
        // The names alone are read here, which asks nothing of any entry.
        guard let names = try? contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return [] }
        return names.compactMap { name -> URL? in
            #if os(Windows)
            // Windows hides by a mark on the entry, which also says whether it is a folder.
            let entry = directory.appending(path: name, directoryHint: .notDirectory)
            switch entry.withWindowsPath({ windows_entry_kind($0) }) {
            case WINDOWS_SYSTEM_ENTRY_FILE: return entry
            case WINDOWS_SYSTEM_ENTRY_FOLDER: return directory.appending(path: name, directoryHint: .isDirectory)
            default: return nil
            }
            #else
            // Everywhere else a name that starts with a dot is what hides an entry.
            guard !name.hasPrefix(".") else { return nil }
            return directory.appending(path: name, directoryHint: .checkFileSystem)
            #endif
        }
        #endif
    }
}
