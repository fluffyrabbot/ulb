// SPDX-License-Identifier: MIT

import Foundation

/// Coarse aspect-ratio bucket derived from an image's pixel dimensions.
public enum AspectRatioCategory: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case portrait
    case square
    case landscape

    public var title: String {
        switch self {
        case .portrait: "Portrait"
        case .square: "Square"
        case .landscape: "Landscape"
        }
    }

    public static func classify(width: Int, height: Int) -> AspectRatioCategory? {
        guard width > 0, height > 0 else { return nil }
        let ratio = Double(width) / Double(height)
        if ratio < 0.85 { return .portrait }
        if ratio > 1.18 { return .landscape }
        return .square
    }
}

/// A dominant color swatch represented in both display sRGB hex and perceptual OKLab space.
public struct ColorSwatch: Codable, Sendable, Equatable, Hashable {
    public var hex: String
    public var oklabL: Double
    public var oklabA: Double
    public var oklabB: Double
    public var coverage: Double

    public init(
        hex: String,
        oklabL: Double,
        oklabA: Double,
        oklabB: Double,
        coverage: Double = 1.0
    ) {
        self.hex = Self.normalizeHex(hex) ?? hex.uppercased()
        self.oklabL = oklabL
        self.oklabA = oklabA
        self.oklabB = oklabB
        self.coverage = min(1.0, max(0.0, coverage))
    }

    /// Creates a swatch from sRGB channel values in `0...1`.
    public static func fromSRGB(red: Double, green: Double, blue: Double, coverage: Double = 1.0) -> ColorSwatch {
        let r = min(1.0, max(0.0, red))
        let g = min(1.0, max(0.0, green))
        let b = min(1.0, max(0.0, blue))
        let lab = oklab(red: r, green: g, blue: b)
        let ri = Int((r * 255.0).rounded())
        let gi = Int((g * 255.0).rounded())
        let bi = Int((b * 255.0).rounded())
        let hex = String(format: "#%02X%02X%02X", ri, gi, bi)
        return ColorSwatch(hex: hex, oklabL: lab.l, oklabA: lab.a, oklabB: lab.b, coverage: coverage)
    }

    /// Creates a swatch from perceptual OKLab coordinates.
    public static func fromOKLab(l: Double, a: Double, b: Double, coverage: Double = 1.0) -> ColorSwatch {
        let rgb = srgb(oklabL: l, oklabA: a, oklabB: b)
        let ri = Int((min(1.0, max(0.0, rgb.red)) * 255.0).rounded())
        let gi = Int((min(1.0, max(0.0, rgb.green)) * 255.0).rounded())
        let bi = Int((min(1.0, max(0.0, rgb.blue)) * 255.0).rounded())
        let hex = String(format: "#%02X%02X%02X", ri, gi, bi)
        return ColorSwatch(hex: hex, oklabL: l, oklabA: a, oklabB: b, coverage: coverage)
    }

    /// Parses `#RRGGBB` or `RRGGBB` into an OKLab-backed color swatch.
    public static func fromHex(_ raw: String, coverage: Double = 1.0) -> ColorSwatch? {
        guard let normalized = normalizeHex(raw) else { return nil }
        let digits = normalized.dropFirst()
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return fromSRGB(red: red, green: green, blue: blue, coverage: coverage)
    }

    public static func normalizeHex(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            trimmed.removeFirst()
        }
        guard trimmed.count == 6,
              trimmed.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57) ||
                      ($0.value >= 65 && $0.value <= 70) ||
                      ($0.value >= 97 && $0.value <= 102)
              })
        else { return nil }
        return "#" + trimmed.uppercased()
    }

    /// Björn Ottosson sRGB (`0...1`) → perceptual OKLab conversion.
    public static func oklab(red: Double, green: Double, blue: Double) -> (l: Double, a: Double, b: Double) {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let r = linearize(min(1.0, max(0.0, red)))
        let g = linearize(min(1.0, max(0.0, green)))
        let b = linearize(min(1.0, max(0.0, blue)))

        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

        let lCube = cbrt(max(0.0, l))
        let mCube = cbrt(max(0.0, m))
        let sCube = cbrt(max(0.0, s))

        return (
            l: 0.2104542553 * lCube + 0.7936177850 * mCube - 0.0040720468 * sCube,
            a: 1.9779984951 * lCube - 2.4285922050 * mCube + 0.4505937099 * sCube,
            b: 0.0259040371 * lCube + 0.7827717662 * mCube - 0.8086757660 * sCube
        )
    }

    /// Björn Ottosson OKLab → sRGB (`0...1`, clamped) conversion.
    public static func srgb(oklabL: Double, oklabA: Double, oklabB: Double) -> (red: Double, green: Double, blue: Double) {
        let lCube = oklabL + 0.3963377774 * oklabA + 0.2158037573 * oklabB
        let mCube = oklabL - 0.1055613458 * oklabA - 0.0638541728 * oklabB
        let sCube = oklabL - 0.0894841775 * oklabA - 1.2914855480 * oklabB

        let l = lCube * lCube * lCube
        let m = mCube * mCube * mCube
        let s = sCube * sCube * sCube

        let rLin = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let gLin = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bLin = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        func delinearize(_ linear: Double) -> Double {
            let clamped = min(1.0, max(0.0, linear))
            return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
        }
        return (delinearize(rLin), delinearize(gLin), delinearize(bLin))
    }

    /// Euclidean perceptual distance in OKLab space (`0` = identical, `~0.18` = visually close).
    public func oklabDistance(to other: ColorSwatch) -> Double {
        let dl = oklabL - other.oklabL
        let da = oklabA - other.oklabA
        let db = oklabB - other.oklabB
        return (dl * dl + da * da + db * db).squareRoot()
    }

    /// sRGB display components (`0...1`) parsed from `hex` (falling back to OKLab conversion).
    public var srgbComponents: (red: Double, green: Double, blue: Double) {
        if let normalized = Self.normalizeHex(hex) {
            let digits = normalized.dropFirst()
            if digits.count == 6, let value = UInt32(digits, radix: 16) {
                return (
                    red: Double((value >> 16) & 0xFF) / 255.0,
                    green: Double((value >> 8) & 0xFF) / 255.0,
                    blue: Double(value & 0xFF) / 255.0
                )
            }
        }
        return Self.srgb(oklabL: oklabL, oklabA: oklabA, oklabB: oklabB)
    }

    /// Curated perceptual filter preset for History color filtering.
    public struct FilterPreset: Identifiable, Sendable, Equatable, Hashable {
        public let name: String
        public let hex: String

        public var id: String { hex }

        public init(name: String, hex: String) {
            self.name = name
            self.hex = hex
        }
    }

    /// Curated perceptual filter presets for History color filtering.
    public static let filterPresets: [FilterPreset] = [
        FilterPreset(name: "Red", hex: "#DC2626"),
        FilterPreset(name: "Orange", hex: "#EA580C"),
        FilterPreset(name: "Yellow", hex: "#EAB308"),
        FilterPreset(name: "Green", hex: "#16A34A"),
        FilterPreset(name: "Teal", hex: "#0D9488"),
        FilterPreset(name: "Blue", hex: "#2563EB"),
        FilterPreset(name: "Purple", hex: "#7C3AED"),
        FilterPreset(name: "Pink", hex: "#DB2777"),
        FilterPreset(name: "Light", hex: "#F3F4F6"),
        FilterPreset(name: "Dark", hex: "#1F2937"),
    ]
}

/// Derived visual attributes extracted locally for an image item (stored strictly in rebuildable cache).
public struct VisualMetadata: Codable, Sendable, Equatable, Hashable {
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var aspectRatioCategory: AspectRatioCategory
    public var dominantColors: [ColorSwatch]
    public var sceneLabels: [String]

    public init(
        pixelWidth: Int,
        pixelHeight: Int,
        aspectRatioCategory: AspectRatioCategory? = nil,
        dominantColors: [ColorSwatch] = [],
        sceneLabels: [String] = []
    ) {
        self.pixelWidth = max(0, pixelWidth)
        self.pixelHeight = max(0, pixelHeight)
        self.aspectRatioCategory = aspectRatioCategory
            ?? AspectRatioCategory.classify(width: pixelWidth, height: pixelHeight)
            ?? .square
        self.dominantColors = Array(dominantColors.prefix(5))
        self.sceneLabels = sceneLabels
    }
}

/// Visual, color, resolution, and scene filter applied to image items when `v2` visual intelligence is unlocked.
public struct VisualFilter: Codable, Sendable, Equatable, Hashable {
    public static let defaultMaximumColorDistance = 0.18

    public var targetColorHex: String?
    public var maximumColorDistance: Double
    public var sceneLabel: String?
    public var aspectRatio: AspectRatioCategory?
    public var minimumPixelWidth: Int?
    public var minimumPixelHeight: Int?

    public init(
        targetColorHex: String? = nil,
        maximumColorDistance: Double = VisualFilter.defaultMaximumColorDistance,
        sceneLabel: String? = nil,
        aspectRatio: AspectRatioCategory? = nil,
        minimumPixelWidth: Int? = nil,
        minimumPixelHeight: Int? = nil
    ) {
        self.targetColorHex = targetColorHex.flatMap(ColorSwatch.normalizeHex)
        self.maximumColorDistance = maximumColorDistance.isFinite && maximumColorDistance > 0
            ? min(1.0, maximumColorDistance)
            : Self.defaultMaximumColorDistance
        let trimmedScene = sceneLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sceneLabel = (trimmedScene?.isEmpty == false) ? trimmedScene : nil
        self.aspectRatio = aspectRatio
        self.minimumPixelWidth = minimumPixelWidth.flatMap { $0 > 0 ? $0 : nil }
        self.minimumPixelHeight = minimumPixelHeight.flatMap { $0 > 0 ? $0 : nil }
    }

    public var isEmpty: Bool {
        targetColorHex == nil
            && sceneLabel == nil
            && aspectRatio == nil
            && minimumPixelWidth == nil
            && minimumPixelHeight == nil
    }

    /// Evaluates whether `metadata` satisfies every active constraint in this filter.
    public func matches(_ metadata: VisualMetadata) -> Bool {
        if let aspectRatio, metadata.aspectRatioCategory != aspectRatio {
            return false
        }
        if let minimumPixelWidth, metadata.pixelWidth < minimumPixelWidth {
            return false
        }
        if let minimumPixelHeight, metadata.pixelHeight < minimumPixelHeight {
            return false
        }
        if let sceneLabel {
            let foldedTarget = SearchTextFolding.fold(sceneLabel)
            let matchesScene = metadata.sceneLabels.contains { label in
                SearchTextFolding.fold(label).contains(foldedTarget)
            }
            if !matchesScene { return false }
        }
        if let targetColorHex, let targetSwatch = ColorSwatch.fromHex(targetColorHex) {
            let matchesColor = metadata.dominantColors.contains { swatch in
                swatch.coverage >= 0.05 && swatch.oklabDistance(to: targetSwatch) <= maximumColorDistance
            }
            if !matchesColor { return false }
        }
        return true
    }
}

/// Modality supported by an optional user-downloaded local embedding model pack.
public enum EmbeddingModelModality: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case text
    case clipImage = "clip_image"
}

/// Verified metadata for a user-installed local embedding model pack stored outside the Finder vault.
public struct EmbeddingModelPackDescriptor: Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var displayName: String
    public var modality: EmbeddingModelModality
    public var modelVersion: Int
    public var dimensions: Int
    public var sha256: String

    public init(
        id: String,
        displayName: String,
        modality: EmbeddingModelModality,
        modelVersion: Int,
        dimensions: Int,
        sha256: String
    ) {
        self.id = id
        self.displayName = displayName
        self.modality = modality
        self.modelVersion = modelVersion
        self.dimensions = dimensions
        self.sha256 = sha256
    }
}

/// Status of active vs. migrating embedding model versions during zero-recall-drop re-embedding.
public struct EmbeddingModelPackStatus: Sendable, Equatable {
    public static let builtInOnly = EmbeddingModelPackStatus(
        activeModelVersion: 0,
        targetModelVersion: 0,
        installedPacks: [],
        migratedItemCount: 0,
        totalEmbeddableCount: 0
    )

    public var activeModelVersion: Int
    public var targetModelVersion: Int
    public var installedPacks: [EmbeddingModelPackDescriptor]
    public var migratedItemCount: Int
    public var totalEmbeddableCount: Int

    public var isMigrating: Bool {
        targetModelVersion != 0 && targetModelVersion != activeModelVersion
    }

    public init(
        activeModelVersion: Int,
        targetModelVersion: Int,
        installedPacks: [EmbeddingModelPackDescriptor] = [],
        migratedItemCount: Int = 0,
        totalEmbeddableCount: Int = 0
    ) {
        self.activeModelVersion = activeModelVersion
        self.targetModelVersion = targetModelVersion
        self.installedPacks = installedPacks
        self.migratedItemCount = migratedItemCount
        self.totalEmbeddableCount = totalEmbeddableCount
    }
}
