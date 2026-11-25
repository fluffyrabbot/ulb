# Stage 5B: Level 3 Roadmap — Local-First Personal Taste & Context Engine for AI Agents

**North Star:** Become the default private, local-first personal memory and taste layer for Claude, Cursor, Codex, ChatGPT, and local LLMs—turning everything a user passively likes, stars, bookmarks, and saves on disk into high-signal, model-agnostic context.

**Prerequisites:** Stages 1–3 complete ([SHARED_BACKBONE.md](SHARED_BACKBONE.md)) and Decision Gate favors Level 3 or Hybrid ([DECISION_GATE.md](DECISION_GATE.md)).

---

## Phase L3.1: Deep Content & Multimodal Extraction (All Local)
*An AI agent is only as good as the substance inside `content_enrichments`. Move from "URL + filename + OCR" to full semantic comprehension of every saved artifact.*

### Link & Repository Substance Extraction
- [ ] **Opt-In Readable Link & GitHub README Extractor:** Asynchronously fetch and cache clean Markdown/text for saved links (GitHub repo READMEs/topics, blog posts, documentation pages, Reddit post threads) into `content_enrichments` (`stage = "link_markdown"`) so MCP returns real substance instead of bare `.webloc` URLs.
- [ ] Keep remote link-text hydration strictly opt-in, throttled, and stored in `Application Support` (never mutating Finder files).

### Local Audio & Video Transcription
- [ ] **On-Device Speech-to-Text Pipeline:** Transcribe saved X MP4 videos and audio clips locally on Apple Silicon (using Apple Speech / bundled `whisper.cpp` / CoreML Whisper) into timestamped text segments in `content_enrichments` (`stage = "transcript"`).
- [ ] **YouTube Caption / Metadata Hydration (opt-in):** Cache video descriptions and available transcripts for `▶️ Liked on YouTube` items so agents can search spoken content across liked talks and tutorials.

### Hybrid Semantic Retrieval
- [ ] **On-Device Vector Embeddings:** Generate compact local text embeddings (CoreML / `NLContextualEmbedding` / lightweight bundled embedding model) inside `content_enrichments` (`stage = "embedding"`) alongside FTS5.
- [ ] **Hybrid Reranking in `QueryService`:** Combine BM25/FTS5 exact keyword matches + cosine vector similarity + recency/reaction boosts, returning ranked chunks with exact file paths, `matchedFields`, and provenance citations.

---

## Phase L3.2: First-Class MCP & Agent Interface (`ModelContextServer`)
*Turn `serve-mcp` from a basic read-only file searcher into a token-efficient, privacy-bounded personal context engine.*

### Scoped Context Packs & Privacy Boundaries
- [ ] **Named Context Packs / Profiles (`AgentAccessPolicy` in `mcp-policy.json`, read dynamically per request):**
  - Let users define scoped MCP profiles (e.g., `serve-mcp --pack engineering` exposing only `🌟 Starred on GitHub` + `🧠 Dev Notes`, vs. `--pack design` exposing `🎨 Inspo` + `📍 Saved on Pinterest`) and position `HistoryReview` (`Command-R`) as the fastest keyboard flow for filing items into packs.
- [ ] **Granular Redaction & Exclusion Controls:** Per-reaction and per-site "Expose to AI" switches in `Settings → AI & MCP` (default-safe, instant effect without restarting Claude/Cursor).
- [ ] **Local Audit Log of Agent Reads:** Append-only local log in `Application Support` surfaced in `Settings → AI & MCP` showing which MCP client queried what and when—reinforcing total user control and trust.

### Rich, Token-Budgeted MCP Tools, Resources & Prompts
- [ ] `search_memory` — Hybrid semantic + keyword + OCR + transcript + extracted-link search over `QueryService`, with filters (`reactions`, `group`, `site`, `application`, `kind`, `dateRange`), `maxChars` token budget, match-centered snippets, `matchedFields`, and stable keyset cursor pagination (`cursor`, `hasMore`).
- [ ] `get_item_detail` — Full payload (full text, full OCR, full transcript, extracted link content, provenance metadata) with opt-in `includeImage: Bool`, automatic HEIC/AVIF/TIFF → JPEG transcode & downscale to fit within `maximumPictureSize`, and explicit `imageOmittedReason` whenever omitted.
- [ ] `list_collections` — Reactions, `Given Elsewhere` groups, top source domains, and item counts (without forcing full disk scans).
- [ ] `get_activity_window` — Powered by shared `SessionClustering` + `ReactionRateFile` (30-minute sitting boundaries, day/week/month digests, and selectivity metrics like *"likes 1.4% of seen X posts"*) so agents understand *how* and *when* interests cluster.
- [ ] **MCP Resources (`ulb://...`):** Advertise `capabilities.resources` for direct URI addressing of items, reaction folders, and recent-activity feeds.
- [ ] **Curated MCP Prompts:** Advertise `capabilities.prompts` with reusable workflows (*"Weekly taste & research digest"*, *"Find prior art / repos I've starred for [problem]"*, *"Synthesize everything I saved about [topic] with source links"*).
- [ ] Add golden schema/behavior fixtures in `TestSupport/` locking `QueryService` + `ModelContextServer` tool contracts across macOS, Linux, and Windows.

---

## Phase L3.3: Broader Knowledge-Worker Capture & Cross-Agent Ecosystem
*Capture the highest-signal inputs that AI-native engineers, founders, and researchers actually want their agents to remember.*

### High-Signal Capture Expansion
- [ ] **Scheduled / One-Click Incremental API Backfill:** Periodic or one-click refresh for **GitHub Stars** and **Bluesky Likes/Saved** (solving the mobile-like gap for developers without needing an iOS app first).
- [ ] **Modular Site Adapters + Knowledge-Worker Sites:** Refactor site adapters into pure unit-testable descriptors backed by anonymized real-DOM fixtures, then add adapters where AI-native users live (**Hacker News** favorites/upvotes, **Substack** likes/saves, **arXiv** paper PDFs with automatic title/abstract extraction), plus Safari/Firefox support based on user browser mix.
- [ ] **Clipboard & PDF Passage Polish:** Make `Note Where Copies Come From` + `PassageAddress` deep-links effortless for capturing quotes from PDFs, terminal docs, and web articles straight into AI-searchable context.

### Multi-Agent & Local-LLM Ergonomics
- [ ] **One-Click Connectors** in `Settings → AI & MCP` for Claude Desktop, Claude Code, Cursor, Windsurf, ChatGPT Desktop (where supported), and generic stdio/local-HTTP MCP clients.
- [ ] **Local Streamable HTTP / Unix-Socket MCP Transport (localhost-only, token-gated)** hosted inside `LikeButtonMacOS` alongside stdio so multiple always-on agents, Ollama/LM Studio frontends, and custom scripts share one warm `QueryService` cache, live privacy switches, and unified audit log without spawning redundant processes.
- [ ] **CLI Query & Export Ergonomics:** Fast `like-button-host search --json` / `--markdown` commands for shell pipelines, Claude Code hooks, and custom agent tools.
- [ ] **Optional Local / BYO-Key Weekly Digest:** Generate a clean local Markdown synthesis of the week's likes/stars/saves dropped directly into a chosen folder (zero cloud middleman, zero token COGS for you).

---

## Phase L3.4: `v2.0` Pricing & Ecosystem Positioning
- [ ] Graduate from `v1.x` one-time (`$19–$25`) to **`v2.0` Pro Context**: **`$59–$79/yr` (or `$9/mo` billed annually)** with perpetual fallback on the core local archive; renewal funds ongoing site-adapter maintenance, new agent integrations, and local model pipeline updates.
- [ ] Offer a clear **Open-Core Free Tier** (basic keyword `serve-mcp` + core local archive) so developers can audit and adopt with zero friction, while **Pro Context** unlocks Vision OCR + local hybrid vector search + local Whisper transcription + link/README hydration + scoped context packs.
- [ ] Publish official listings in major MCP server directories, Claude/Cursor plugin ecosystems, and developer newsletters. *(External gate: directory/marketplace review.)*
