# Stage 4: Fork Decision Gate (Level 2 vs. Level 3 vs. Unified Hybrid)

Do not commit to heavy multi-platform UI (iOS/Safari/Firefox for Level 2) or heavy on-device ML pipelines (local Whisper + vector embeddings + context packs for Level 3) until you evaluate real market evidence from Stages 1–3.

> **External Bottleneck:** Market signal cannot be accelerated by writing more code. Allow enough organic launch and community cycles after Stage 3 ships to gather meaningful paid conversions, survey responses, and repeat-usage feedback.

---

## 1. Signal Collection (Zero App Telemetry)

Because `LikeButtonMacOS` makes **zero outbound analytics calls**, collect decision evidence strictly through transparent, opt-in channels:
- **Post-checkout thank-you survey** (1 multiple-choice question + optional 1-line "what would make this 2× more valuable to you?" text box).
- **Direct customer email replies** (plain-text welcome email with the license key asking *"What's the first thing you're archiving or connecting ULB to?"*).
- **GitHub Issues / Discussions** (tag feature requests cleanly as `track:vault-l2`, `track:ai-l3`, `track:capture`, `track:mobile`).
- **Landing page / waitlist interest** (Safari extension & iOS Share Sheet interest vs. Claude/Cursor/MCP setup docs traffic via first-party server logs).
- **Conversion source attribution** (simple first-party referrer/UTM on checkout: Show HN vs. `r/macapps` vs. Obsidian/PKM vs. Claude/Cursor/MCP).

---

## 2. Decision Rubric

Score each dimension honestly once you have real buyer data:

| Dimension | Signals **Level 2 (Prosumer Vault)** | Signals **Level 3 (AI Context Engine)** |
|---|---|---|
| **Primary reason buyers paid** | Vision OCR in History, Archive Import into Finder, Obsidian export, replacing Raindrop/MyMind | One-click Claude/Cursor MCP setup, OCR search via MCP, feeding starred repos/liked posts to agents |
| **Top #1 missing feature requested** | *"I need Safari"*, *"I need iOS Share Sheet"*, *"Save full webpage/article text"*, *"Visual search"* | *"Semantic/vector search in MCP"*, *"Transcribe saved X/YouTube videos"*, *"Scope folders per agent"* |
| **Buyer persona** | Designers, writers, PKM/Obsidian users, indie Mac enthusiasts | Software engineers, founders, AI power users, researchers |
| **Daily usage pattern** | Opens History window, uses `Command-R` Review, browses Finder folders | Leaves Mac app running in background as a collector; interacts primarily through Claude/Cursor |
| **Price elasticity** | Prefers one-time or annual-updates with perpetual fallback (`$39–$59`) | Comfortable with recurring annual Pro (`$59–$79/yr` or `$9/mo`) if it measurably improves AI output |

---

## 3. Three Possible Outcomes & Next Moves

### Outcome A: Level 2 Pulls Clearly Ahead
- **Commit to:** [LEVEL_2_VAULT.md](LEVEL_2_VAULT.md).
- **Immediate priority:** Safari Web Extension → Full-page offline snapshots → Setapp submission → iOS Share Sheet companion over iCloud Drive.
- **Keep from L3:** Maintain `serve-mcp` + Vision OCR + one-click setup as a polished differentiator (zero extra maintenance drag because it rides `QueryService`).
- **Pricing evolution (`v2.0`):** Graduate to **`$39–$49` with 1 year of updates included + perpetual fallback** (optional `$25/yr` renewal covering ongoing site-adapter fixes and new features).

### Outcome B: Level 3 Pulls Clearly Ahead
- **Commit to:** [LEVEL_3_AI_CONTEXT.md](LEVEL_3_AI_CONTEXT.md).
- **Immediate priority:** Local hybrid vector search → Link/README content extraction → Local Whisper video/audio transcription → Scoped MCP Context Packs.
- **Keep from L2:** Preserve Finder-folder ownership, Quick Look, and `Command-R` Review as your unassailable privacy & trust moat against cloud AI memory startups.
- **Pricing evolution (`v2.0`):** Graduate to **`$59–$79/yr` Pro Context** (with perpetual fallback on core local archive; renewal covers agent integrations, local model pipelines, and site adapters).

### Outcome C: Both Pull Strongly (Unified Hybrid)
- **Positioning:** *"The Local-First Personal Archive Built for Humans and AI."*
- **Sequencing rule:** Build the next **shared** retrieval upgrades first (**link/README content extraction + local hybrid semantic search**—which power both human search and MCP), then **Safari Web Extension** (expands capture for *both* human vault users and AI users on macOS), and defer the heavier **iOS companion app** until revenue clearly justifies supporting a second UI platform.
- **Pricing evolution (`v2.0`):** Single clean **`$49/yr` Pro (perpetual fallback)** covering both human vault features and AI context engine features—no confusing split SKUs.

---

## 4. Hard Stop / Pivot Guardrails
Before investing heavily in Stage 5, check for red flags:
- [ ] **Site-adapter churn check:** Are the 6 social site scripts breaking faster than community PRs + light maintenance can absorb? If yes, prioritize **API/backfill & universal browser capture** over fragile DOM listeners before scaling marketing.
- [ ] **Mobile objection check:** If >50% of churned evaluators say *"I only like things on my phone,"* prioritize either **iOS Share Sheet** (L2) or **automated/scheduled API backfill for GitHub/Bluesky/YouTube/Reddit** (works for both L2 and L3 without needing an iOS app first).
- [ ] **Pricing floor check:** If conversion at `$19–$25` is healthy (>3% of active installers), do **not** drop prices—expand value into `v2.0` pricing tiers instead.
