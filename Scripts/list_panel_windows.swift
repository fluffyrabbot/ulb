// SPDX-License-Identifier: MIT
// Prints every on-screen window owned by the application, without any privacy permission.
import CoreGraphics
import Foundation

let ownerName = "Universal Like Button"
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let owned = windows.filter { $0[kCGWindowOwnerName as String] as? String == ownerName }
for window in owned {
    let layer = window[kCGWindowLayer as String] ?? "?"
    let bounds = window[kCGWindowBounds as String] ?? "?"
    print("layer=\(layer) bounds=\(bounds)")
}
print("window count: \(owned.count)")
exit(owned.isEmpty ? 1 : 0)
