# Universal Like Button (`ulb`) — Dual-Track Productization Roadmap

This corpus defines the concrete engineering, distribution, and productization sequence to keep **Universal Like Button** robust to **both** high-upside trajectories without betting prematurely on either:

- **Level 2 — Prosumer Local-First Knowledge & Media Vault** ([LEVEL_2_VAULT.md](LEVEL_2_VAULT.md)): Human-first browsing, visual recall, Safari + iOS Share Sheet + iCloud Drive sync, Obsidian/Markdown bridge, and offline page snapshots.
- **Level 3 — Local-First Personal Taste & Context Engine for AI Agents** ([LEVEL_3_AI_CONTEXT.md](LEVEL_3_AI_CONTEXT.md)): Agent-first memory and retrieval over `serve-mcp`, one-click Claude/Cursor/local-LLM setup, local hybrid vector search, local video/audio transcription, and scoped context packs.

> **Why there are no software build timelines here:** Software velocity estimates in solo/agent-assisted projects are routinely misleading. Every engineering phase is expressed as an **ambitious, verifiable checklist**. Time is referenced **only** for external, non-engineering bottlenecks (Apple Developer verification, store review queues, and real-world post-launch signal accumulation).

---

## Corpus Map

| Document | Purpose |
|---|---|
| **[SHARED_BACKBONE.md](SHARED_BACKBONE.md)** | Stages 1–3: The common launch gate, the shared enrichment/query keystone, and the two parallel dual-signal probes. |
| **[ARCHITECTURE_SEAMS.md](ARCHITECTURE_SEAMS.md)** | The six non-negotiable technical invariants and Swift/JS seams that keep Level 2 and Level 3 sharing ~70% of the same engine. |
| **[DECISION_GATE.md](DECISION_GATE.md)** | Stage 4: The evidence rubric, instrumentation, and pricing-graduation rules for deciding whether to commit to Level 2, Level 3, or a unified hybrid. |
| **[LEVEL_2_VAULT.md](LEVEL_2_VAULT.md)** | Stage 5A: Full ambitious checklist for the Prosumer Local-First Knowledge & Media Vault track. |
| **[LEVEL_3_AI_CONTEXT.md](LEVEL_3_AI_CONTEXT.md)** | Stage 5B: Full ambitious checklist for the Local-First AI Personal Context Engine track. |
| **[MOBILE_PACKAGING_AND_SYNC_SPEC.md](MOBILE_PACKAGING_AND_SYNC_SPEC.md)** | Technical spec for `.ulbpack` pocket capsules, asymmetric CQRS `Inbox/` drops, xattr-immune `.ulb/ledger.cbor`, and Memory Sync Hub `mesh-cbor` replication. |

Related root documents:
- [../RELEASE.md](../RELEASE.md) — Signing, notarization, Sparkle, Chrome Web Store submission, and pre-launch release gates.
- [../MONETIZATION_STRATEGY.md](../MONETIZATION_STRATEGY.md) — Open-core (`MIT` + `GPL-3.0-only`) licensing, Ed25519 offline keys, and `v1` baseline positioning.

---

## Recommended Sequence (Order of Operations)

```mermaid
flowchart TD
    S1["Stage 1: Common Launch Gate<br/>Notarized DMG, CWS, Dual-Angle Demo, Pricing"]
    S2["Stage 2: Shared Keystone<br/>EnrichmentStore + QueryService + Archive Import"]
    S3A["Stage 3A: L3 Probe<br/>One-Click MCP Setup + OCR/Filtered MCP Tools"]
    S3B["Stage 3B: L2 Probe<br/>Obsidian Bridge + iCloud Hardening + Safari/iOS Signal"]
    S4{"Stage 4: Decision Gate<br/>Real Buyer & Usage Evidence"}
    S5A["Stage 5A: Level 2 Track<br/>Safari, iOS Companion, Snapshots, Visual Search, Setapp"]
    S5B["Stage 5B: Level 3 Track<br/>Hybrid Vectors, Local Whisper, Scoped Context Packs"]
    S5C["Stage 5C: Unified Hybrid<br/>Human Vault + AI Memory ($49/yr perpetual fallback)"]

    S1 --> S2
    S2 --> S3A
    S2 --> S3B
    S3A --> S4
    S3B --> S4
    S4 -->|"Vault / PKM / Mobile pull"| S5A
    S4 -->|"AI / MCP / Dev pull"| S5B
    S4 -->|"Strong pull on both"| S5C
```

### Why this exact order
1. **Shared leverage first (Stages 1–2):** Notarization, Chrome Web Store, `EnrichmentStore` (Apple Vision OCR + FTS5), unified `QueryService`, and Personal Archive Import are 100% required for *both* tracks. Nothing built in Stages 1–2 is ever thrown away.
2. **Cheap, parallel signal probes second (Stage 3):** Before investing in heavy platform or ML commitments (an iOS app for L2, or local Whisper + vector pipelines for L3), ship the highest-leverage lightweight probe for each track and measure which audience actually pulls and pays.
3. **Irreversible divergence last (Stages 4–5):** Only commit to multi-platform UI (iOS/Safari/Firefox) or deep agent infrastructure (local multimodal pipelines/context packs) once real checkout surveys, feature usage, and community pull confirm where willingness-to-pay concentrates.

---

## External Bottlenecks & Non-Engineering Gates

These are the **only** places where calendar wait time actually governs the schedule. Start every long-lead external gate as early as possible so it never blocks a finished build:

- [ ] **Apple Developer Entity / Tax Verification & `Developer ID Application` Certificate** — Required for Hardened Runtime signing, `notarytool` notarization, and stopping macOS TCC folder re-prompts. *(External wait: days to several weeks depending on entity verification.)*
- [ ] **Merchant of Record Account & Payout Approval (Polar / Paddle)** — Required before live Pro checkout and Ed25519 key issuance. *(External wait: several business days for store/product review.)*
- [ ] **Chrome Web Store Initial Review & Permanent Extension ID** — Must upload draft zip first to capture the 32-character `storeExtensionIdentifier` before finalizing the notarized `.dmg`, then wait for review approval. *(External wait: days to ~2 weeks for extensions requesting host permissions on 6 sites + `nativeMessaging`.)*
- [ ] **Post-Launch Market Signal Window** — Real-world buyer/user feedback cannot be compressed by coding faster. Allow enough organic launch cycles (Show HN, `r/macapps`, `r/DataHoarder`, Obsidian/PKM, Claude/Cursor/MCP communities) to collect statistically meaningful survey and conversion evidence before crossing Stage 4.
- [ ] **Downstream Store / Ecosystem Gates (Stage 5 only):**
  - **Setapp application & curation review** (Level 2).
  - **Apple App Store / TestFlight / Safari Web Extension review** (Level 2).
  - **MCP directory / Claude & Cursor ecosystem listings** (Level 3).
