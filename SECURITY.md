# Security Policy

## Threat Model

Universal Like Button treats all web content, browser messages, link files, and external archives as untrusted input:

- **Native messaging validation:** Every browser extension message is validated by `ValidatedBrowserRequest` and `BrowserCapturePlanner`. Requests can never specify local filesystem paths; only `http:` and `https:` URLs pass `WebURL`, and external-reaction media copies are further restricted to HTTPS on per-site CDN allowlists.
- **SSRF & DNS-pinning (`SafeFetch`):** Outbound fetches in `SafeWebFetcher` and `MediaDownloader` block loopback, link-local, RFC 1918, CGNAT, multicast, Teredo, documentation, site-local, discard, and local NAT64 ranges (plus embedded IPv4-in-IPv6 equivalents), block `https://` -> `http://` redirect downgrades, verify resolved DNS records before connecting, and verify connected peer endpoints on Darwin via IP-pinned `NWConnection`.
- **Media & SVG sanitization:** Downloaded images and videos verify binary magic bytes rather than trusting `Content-Type` headers or URL extensions. SVG payloads require valid UTF-8, reject `<!DOCTYPE ... [` DTD subsets and `<?xml-stylesheet` processing instructions, and strip/reject active tags, event-handler attributes, encoded scripting URIs, and external network references.
- **Filesystem & lock safety:** Store lock files use non-following opens (`O_NOFOLLOW` on POSIX parents and targets; reparse-point checks on Windows), and item/folder placement uses atomic staging in `.incoming/` plus non-replacing renames (`RENAME_EXCL`, `renameat2`, `MoveFileExW(..., 0)`).
- **Local MCP server (`serve-mcp`):** Read-only JSON-RPC 2.0 over stdio with a hard 10 MB per-line cap, `ItemID` lookup scoped strictly to enumerated store items, cloud-dataless placeholder checks so evicted files are not faulted, and explicit untrusted-content boundaries for saved web text.

## Reporting a Vulnerability

Please report security issues privately rather than opening a public GitHub issue:

- **Email:** [info@memorysynchub.com](mailto:info@memorysynchub.com)
- **GitHub:** [Open a private Security Advisory](https://github.com/fluffyrabbot/ulb/security/advisories/new)

Include reproduction steps, affected component (`LikeButtonCore`, `SafeFetch`, `LikeButtonHost`, `LikeButtonMacOS`, or `BrowserExtension`), and any relevant platform details. We will acknowledge reports and coordinate a fix before public disclosure.
