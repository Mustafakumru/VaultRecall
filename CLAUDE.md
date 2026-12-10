# VaultRecall — Core Engineering Constitution

## 1. Product Identity
Unified B2C/Prosumer Mobile + Web platform combining:
1. **Capture & Bridge:** Fast camera scan, on-device offline OCR, 1-sec QR Phone-to-PC file/text transfer, spatial Table-to-Excel export.
2. **Recall & Alert:** Zero-typing Image Occlusion flashcards (FSRS algorithm) + automated receipt/contract warranty & deadline reminders over scanned pages.
Target audiences: Students, Office Workers, Everyday Users. Languages: `en`, `tr` from Day 1.

## 2. Locked Tech Stack & Resource Ceiling
- **Host:** Single Ubuntu 26.04 LTS VPS (2 vCPU, 8 GB RAM, 100 GB SSD, 8 TB BW). Zero extra cloud compute budget.
- **Backend:** C# / .NET 10 Modular Monolith (Minimal APIs, SignalR, BackgroundService, `System.IO.Pipelines`, `System.Threading.Channels`).
- **Database:** PostgreSQL 17 (`UUIDv7` PKs, `PL/pgSQL` functions, `tsvector` + `pg_trgm` GIN indexes, `FOR UPDATE SKIP LOCKED` durable job queue).
- **Cache:** In-process `.NET HybridCache` / `IMemoryCache` (capped at 256 MB). NO Redis.
- **Object Storage:** Cloudflare R2 via short-lived Presigned URLs. API NEVER proxies binary PDFs/images; VPS disk NEVER stores user files.
- **Client (LOCKED):**
  - `mobile/` -> Flutter (Dart), offline-first iOS/Android. Local SQLite (WAL mode) + HLC (Hybrid Logical Clock) delta-sync.
  - `web/` -> React + Vite + TypeScript companion (`/qr` bridge receiver first). Ships as a static `dist/` bundle served directly by Caddy; NO Node.js runtime on the VPS (no SSR, no Next.js). Same-origin with the API (`/api`, `/hubs`) -> no CORS.
- **OCR Engine:** 100% Edge/On-Device (Google ML Kit Text Recognition v2 / Apple Vision). NEVER run Tesseract or Vision LLMs on VPS CPU or for free users.

## 3. Architectural Red Lines (Hard Constraints)
- **NO Over-Engineering:** No microservices, RabbitMQ, Kafka, Elasticsearch, or Redis. Keep everything inside one `.NET` solution + PostgreSQL.
- **NO UUIDv4 / Auto-Increment IDs on Synced Entities:** Always generate client-compatible time-ordered `UUIDv7`.
- **NO Destructive Image Cropping:** Image Occlusion cards store normalized `(x, y, w, h)` masks (`0.0..1.0`) referencing the original `document_page`; never duplicate image blobs.
- **NO Unprotected AI Costs:** Any paid LLM/API feature (auto-summary/quiz generation) MUST verify active `Pro` subscription server-side before execution.
- **SQL First for Heavy Data:** Use parameterized SQL / Dapper or raw EF Core SQL + PostgreSQL stored functions for batch sync, fuzzy OCR search, and FSRS due queries. Avoid EF Core N+1 or tracking overhead (`AsNoTracking` default).

## 4. Progressive Context Routing (READ ONLY WHEN NEEDED)
Do NOT read all docs upfront. Load ONLY the file matching the current task:
- Touching SQL schemas, migrations, HLC delta-sync, fuzzy OCR search, or queues -> Read `@docs/claude/01-db-sync-search.md`
- Touching .NET endpoints, SignalR QR PC bridge, R2 presigned URLs, or Table-to-Excel parser -> Read `@docs/claude/02-backend-bridge-excel.md`
- Touching Mobile/Web UI, local SQLite, ML Kit/Vision OCR coordinates, Image Occlusion canvas, or FSRS math -> Read `@docs/claude/03-client-ocr-fsrs.md`
- Touching Docker, Caddy, VPS RAM limits, backups, AdMob rewarded ads, RevenueCat/Paddle, or phase scope -> Read `@docs/claude/04-infra-monetization.md`

## 5. Token & Output Efficiency Protocol
- Search with `glob`/`grep` for exact symbols before reading full files. Never read generated code, migrations snapshots, or lockfiles.
- Be concise: output minimal explanation + exact code changes. Do not reprint unchanged methods or boilerplate.
- Before coding cross-module tasks, output a max 5-bullet execution plan and confirm assumptions only if ambiguous.
- Default phase boundary is **Phase 1 MVP** unless explicitly asked for Phase 2/3 features.