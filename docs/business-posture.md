---
posture_version: 1
orientation: desktop-direct
surfaces: ["macos-direct"]
monetization: free
cost_class: zero-local
entitlement_authority: none
distribution_channel: ["free"]
ca_direct_sales_active: false
tax_engine_or_mor: ["none"]
legal_urls: ["https://memorysynchub.com/privacy", "https://memorysynchub.com/terms", "https://memorysynchub.com/support", "https://memorysynchub.com/refund-policy"]
extends: ["RELEASE.md", "ARCHITECTURE.md"]
exceptions: []
---

## Commercial boundary and value split

Open-core repository (`MIT` core, CLI/MCP host, and Chrome Web Store extension plus `GPL-3.0-only` macOS UI shell) exposes `ProCapabilities` decoupling hooks while keeping core reaction saving, Finder folders, JSONL `export`, and local `serve-mcp` free forever. The official signed Mac download (built from sibling `ulb-pro` against `LikeButtonApplicationInterface`) ships one unified binary where all free features work without a key and an optional `$19` one-time offline Ed25519 key unlocks the 11 Pro tools; contributors building directly from this repository get the complete open-source edition with zero license UI or proprietary modules.

## Cost envelope and custody

All captured reactions, files, and metadata reside strictly as ordinary user-owned files in Finder (`~/Universal Like Button`) with zero backend accounts, zero analytics, and cross-platform verification via `Scripts/verify-macos.sh`, `verify-linux.sh`, and `verify-windows.ps1`.

## Tracked commercial gaps

- Keep Chrome Web Store `storeExtensionIdentifier`, `BrowserExtension/manifest.json` permission disclosures, and `docs/index.html` privacy copy synchronized on every extension release.
