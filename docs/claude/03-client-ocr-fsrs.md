# Specification 03: Offline-First Client, On-Device OCR, Image Occlusion & FSRS v5

## 1. Local-First Storage & Outbox Sync Rules
- **Locked client stack:** `mobile/` = Flutter (Dart) with local SQLite in WAL mode; `web/` = React + Vite + TypeScript, built to static files and served by Caddy (no Node.js runtime in production). Dev: Vite proxies `/api` and `/hubs` (WebSocket) to the local .NET API, so browser traffic is always same-origin.
- Local SQLite (`PRAGMA journal_mode=WAL;`) is the single source of truth for UI rendering. Every screen reads directly from SQLite; network requests NEVER block UI navigation.
- Every local write (new scan, drawn occlusion mask, card review rating, deadline edit) runs inside one atomic SQLite transaction:
  1. Upsert local entity row with client-generated `UUIDv7` and monotonic `HLC.Next()`.
  2. Insert delta event into local `outbox_mutations (mutation_id, entity_type, entity_id, hlc_ts, payload_json, created_at)`.
- Sync Worker Rules:
  - Triggers on app foreground, network reconnect, or 3-second debounce after local mutation.
  - Binary Upload First: For new `document_pages` (Pro cloud sync enabled), upload compressed WebP directly to Cloudflare R2 via Presigned PUT URL before pushing metadata batch to `POST /api/v1/sync/push`.
  - Free-tier users keep binaries locally on device; only Pro users sync binaries + full delta archive to cloud.

## 2. Edge-First Camera Scanner & On-Device OCR Pipeline
1. **Capture & Image Processing:**
   - Real-time document quadrilateral detection -> perspective homography warp.
   - Two enhancement presets: `Document/Receipt` (adaptive contrast + clean background) and `Textbook/Diagram` (color-preserved clarity).
   - Encode output as WebP (`quality: 82`, max long edge `2200px`, target size `180-350 KB` per page).
2. **100% On-Device OCR (Zero Server Cost):**
   - Android: `Google ML Kit Text Recognition v2` (Latin script; supports Turkish characters `ğ, ü, ş, ı, ö, ç` offline).
   - iOS: `Apple Vision (VNRecognizeTextRequest, recognitionLevel = .accurate, usesLanguageCorrection = true)`.
3. **Strict Coordinate Normalization (CRITICAL):**
   - Normalize every detected line/word bounding box against post-crop image dimensions:
     `nx = x / imgWidth`, `ny = y / imgHeight`, `nw = w / imgWidth`, `nh = h / imgHeight`.
   - All stored coordinates MUST stay within `[0.0000 .. 1.0000]` (rounded to 4 decimals) so search highlights and Image Occlusion masks align identically across phones, tablets, and desktop web.

## 3. Zero-Typing Image Occlusion Canvas UX
- User opens any scanned page and taps **Create Cards (Maskele)**.
- Two mask creation modes on top of the page canvas:
  1. **1-Tap OCR Snap:** Tapping any detected OCR text/formula block snaps a mask rectangle directly to its normalized bounding box.
  2. **Freehand Drag Box:** Dragging over anatomy diagrams, charts, or handwritten notes draws custom `[nx, ny, nw, nh]` rectangles.
- Storage Efficiency Rule: Drawing `N` masks on a single diagram creates `N` rows in `knowledge_items` (`item_type = 'occlusion_card'`) referencing the SAME `page_id`. NEVER duplicate or slice image files.
- Review Modes: Support **Hide All, Guess One** (default: sibling masks shaded neutral, active `target_mask` highlighted with `?`) and **Hide One, Guess One**. Tap anywhere or press `Space` on Web to reveal `target_mask`.

## 4. Deterministic FSRS v5 Engine & Fixed-Date Alerts
Do NOT use legacy SM-2. Implement deterministic FSRS v5 identically on client (offline reviews) and C# backend:
- **Ratings:** `1 = Again (Unuttum)`, `2 = Hard (Zor)`, `3 = Good (İyi)`, `4 = Easy (Kolay)`.
- **Card State:** `Difficulty D` clamped to `[1.0 .. 10.0]`, `Stability S` (days where recall probability `R = 0.90`), `State in {0:New, 1:Learning, 2:Review, 3:Relearning}`.
- **Default FSRS v5 Weights (`w[0..18]`):**
  `[0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046, 1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315, 2.9898, 0.51655, 0.6621]`
- **Forgetting Curve & Interval Formula:**
  - Retrievability after `t` elapsed days: `R(t, S) = (1 + (19.0 / 81.0) * (t / S)) ^ (-0.5)`.
  - Desired retention `R_target = 0.90` -> next review interval in days `I = max(1, round(S'))`.
  - Intraday steps for `Learning` / `Relearning`: `Again = +5 min`, `Hard = +10 min`, `Good = graduate to Review (day interval)`.
- **Deadline / Warranty Alerts (`schedule_mode = 'fixed_date'`):**
  - Bypasses FSRS math. Uses `next_due_at` directly with two user actions: `Snooze (+3 days)` or `Mark Done (Archive)`.

## 5. Localization & Web Companion Standards
- Web companion lives in `web/` (React + Vite + TS). Keep dependencies minimal (no UI kits, no router for single screens); QR codes are rendered in-browser as SVG — `room_token` must NEVER be sent to an external QR/image API.
- Hard requirement: All UI strings localized via resource dictionaries (`tr`, `en`) from Day 1; zero hardcoded UI text.
- Desktop Web `/qr` screen must load in under 1 second without login, display live SignalR connection badge, and offer 1-click `Copy OCR Text` and `Download File` actions upon mobile scan.