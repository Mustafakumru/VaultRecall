# Specification 02: .NET Modular Monolith, SignalR QR Bridge & Table-to-Excel Engine

## 1. Solution Structure (Single Deployable Process)
- src/VaultRecall.Api/              -> Program.cs, Minimal API endpoints, RateLimiting, Auth, SignalR Hubs
- src/VaultRecall.Modules.Capture/  -> Documents, Pages, R2 Presigned URLs, Table-to-Excel, Date Parser
- src/VaultRecall.Modules.Bridge/   -> Ephemeral QR Phone-to-PC rooms & real-time payload handoff
- src/VaultRecall.Modules.Recall/   -> Occlusion/Flashcards, FSRS v5 service, Deadline alerts, FCM worker
- src/VaultRecall.Modules.Billing/  -> RevenueCat & Paddle webhooks, Tier entitlements, Rewarded-Ad tokens
- src/VaultRecall.Shared/           -> HLC generator, UUIDv7, Dapper/Npgsql factory, Result<T>, Error codes

## 2. SignalR QR Phone-to-PC Bridge (Modules.Bridge)
Zero-login instant desktop drop (solves the "emailing/WhatsApping files to myself" pain):
1. Desktop Web opens `/qr`: Connects to `BridgeHub`. Server generates cryptographically random 128-bit `room_token` (Base64Url), stores `{ room_token -> desktop_connection_id, created_at, ip_hash }` in `IMemoryCache` with strict 5-minute TTL, renders QR containing `vr://bridge/{room_token}`.
2. Mobile scans QR: Calls `POST /api/v1/bridge/claim` (authenticated mobile user + `room_token`).
3. Transfer Path (Zero Server RAM Bloat):
   - Plain Text / Extracted OCR: Sent directly over SignalR message payload (max 64 KB) -> instant clipboard copy on PC.
   - PDF / High-Res Scans / Excel: Mobile uploads directly to Cloudflare R2 temporary prefix `bridge-ephemeral/{uuid}` (24h lifecycle auto-delete rule on R2 bucket) via Presigned PUT URL, then notifies `BridgeHub.NotifyFileReady(room_token, fileMetadata)`. Server pushes a 15-minute Presigned GET URL to the desktop browser -> instant download/preview without bytes touching VPS bandwidth.
4. Security: Rate-limit `/qr` room creation to 10/min per IP (`System.Threading.RateLimiting`). Single-claim lock: once paired to one mobile `user_id`, reject other claimants.

## 3. Spatial OCR Coordinate-to-Excel Engine (Modules.Capture)
Converts camera photos of printed tables/invoices/schedules into `.xlsx` with zero AI API cost:
- Input: `ocr_blocks_json` list of word/line boxes `{ Text, X, Y, W, H }` (already perspective-corrected on mobile).
- Step 1 — Deskew Normalization: Estimate median baseline angle from wide text lines; apply 2D rotation matrix `(cos θ, sin θ)` to box centers if skew exceeds `0.5°`.
- Step 2 — Row Clustering (Y-Axis Sweep): Sort boxes by vertical center `Cy = Y + H/2`. Group boxes into the same `Row` when vertical overlap ratio exceeds `0.45` of median box height.
- Step 3 — Column Detection (X-Axis Projection Histogram): Project horizontal intervals `[X, X+W]` across all multi-cell rows to identify vertical whitespace valleys (column gutters). Assign each box to nearest column index `ColIdx`; merge multi-word cells sharing `(RowIdx, ColIdx)` ordered by `X`.
- Step 4 — Value Typing & Streaming `.xlsx` Export: Parse Turkish/International numbers (`1.250,50` vs `1,250.50`) and dates (`dd.MM.yyyy`) into typed Excel cells so formulas (`SUM`) work immediately. Write directly to `MemoryStream` / R2 stream using `DocumentFormat.OpenXml.OpenXmlWriter` (SAX-style forward-only writer — never load full DOM in RAM).

## 4. Receipt / Contract Date & Warranty Parser (Modules.Capture)
- Runs deterministic regex + culture-aware date heuristics (`tr-TR`, `en-US`, `ISO`) over `ocr_raw_text`.
- Detects keywords: `Garanti`, `Warranty`, `Fatura Tarihi`, `Son Ödeme`, `Sözleşme Bitiş`, `Expiry`, plus currency totals (`TL`, `₺`, `$`, `€`).
- Returns suggested `deadline_alert` candidate to mobile UI (e.g., purchase date + 24 months warranty minus 15 days reminder lead time) for 1-tap user confirmation.