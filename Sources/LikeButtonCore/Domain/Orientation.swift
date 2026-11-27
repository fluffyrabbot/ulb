// SPDX-License-Identifier: MIT
/// The line a set of reaction cells lies along: a row or a column. The button on the
/// desktop and the reaction bar in the browser each have one, chosen apart.
public enum Orientation: String, CaseIterable, Codable, Sendable {
    case horizontal
    case vertical
}
