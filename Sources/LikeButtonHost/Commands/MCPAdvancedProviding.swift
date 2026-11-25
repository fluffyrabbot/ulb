import LikeButtonCore

/// Host-side extension point for advanced MCP capabilities (context packs, policy filtering, audit sink).
package protocol MCPAdvancedProviding: Sendable {
    func filterQuery(_ query: inout ItemQuery)
    func recordToolCall(name: String, itemCount: Int)
}

package struct NoOpMCPAdvancedProvider: MCPAdvancedProviding {
    package init() {}
    package func filterQuery(_ query: inout ItemQuery) {}
    package func recordToolCall(name: String, itemCount: Int) {}
}
