// SPDX-License-Identifier: MIT

import Foundation

/// Minimal case-insensitive INI parser shared by `.url` Internet shortcuts and Windows `Zone.Identifier` streams.
package enum INIParser {
    package static func value(forKey key: String, inSection section: String? = nil, of text: String) -> String? {
        let targetSection = section.map { "[\($0)]" }
        var isInTargetSection = targetSection == nil

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                if let targetSection {
                    isInTargetSection = line.caseInsensitiveCompare(targetSection) == .orderedSame
                }
                continue
            }
            // A name and its value are parted at the first `=`, with or without spaces around it.
            guard isInTargetSection, let separator = line.firstIndex(of: "=") else { continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces)
            guard name.caseInsensitiveCompare(key) == .orderedSame else { continue }
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }
}
