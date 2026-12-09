# Specification 04: 8GB VPS Infrastructure, Security, Monetization & Phase Gates

## 1. Ubuntu 26.04 VPS Memory Budget (8 GB RAM / 2 vCPU)
Enforce hard `mem_limit` in `docker-compose.prod.yml` to prevent OOM kills:
- `postgres:17-alpine`: `mem_limit: 2560m` (`shared_buffers=1536MB`, `effective_cache_size=4500MB`, `work_mem=16MB`, `maintenance_work_mem=256MB`, `max_connections=100`).
- `vaultrecall-api` (.NET 10): `mem_limit: 1280m` (`DOTNET_GCHeapHardLimit=0x40000000` ~1 GB, Server GC disabled or conserved for 2 vCPU).
- `caddy:2-alpine` (Auto TLS, HTTP/3, Zstd/Gzip, reverse proxy to API & SignalR WebSockets): `mem_limit: 160m`.
- `uptime-kuma` or `beszel-agent`: `mem_limit: 180m`.
- Remaining ~3.8 GB RAM stays free for Linux OS Page Cache (accelerates PostgreSQL GIN index reads).

## 2. Hard Security & Zero-Cost Backup Rules
- **Docker + UFW Firewall Trap:** NEVER publish PostgreSQL as `-p 5432:5432` (Docker bypasses UFW `iptables`). Bind strictly to loopback: `127.0.0.1:5432:5432` and access remotely ONLY via SSH tunnel.
- SSH key-only auth, `PermitRootLogin no`, `fail2ban` active.
- Nightly `03:30 UTC` cron runs `pg_dump -Fc`, encrypts with `age`, uploads via `rclone` to a dedicated Cloudflare R2 backup bucket (keep 14 daily + 4 weekly snapshots).
- `/health` endpoint verifies PostgreSQL `SELECT 1`, free VPS disk > 15%, and pending job lag < 5 min.

## 3. Unit-Economics Safe Monetization Matrix
Protect unit economics: free tier must cost `$0.00` in external APIs and minimal VPS bytes.
- **Free Tier:** Unlimited local scans & on-device OCR, local search, up to 50 active Image Occlusion/FSRS cards & 5 deadline alerts, single-page QR-to-PC text/image drop.
- **Rewarded Video Ads (AdMob — High eCPM Gate, NEVER spam cheap banners during study/scanning):**
  - Watch 1 Rewarded Ad to unlock: Multi-page clean PDF merge/compression, Bulk QR-to-PC batch transfer, or Table-to-Excel `.xlsx` single export.
  - Server issues/validates short-lived action quota or AdMob SSV (Server-Side Verification) callback for server-side Table-to-Excel exports.
- **Pro Subscription ($3.99/mo or $24.99/yr + 14-Day Exam/Tax Pass via RevenueCat on Mobile & Paddle on Web):**
  - Zero ads, Automatic Multi-Device Cloud Backup & Delta-Sync (R2 storage quota 10 GB/user), Unlimited FSRS cards & fuzzy cloud archive search, Unlimited Table-to-Excel exports, Pro-only AI summary/quiz generation (Phase 3).

## 4. Strict Phase Scope Gates (Prevent Scope Creep)
- **Phase 1 (Months 1–3 — ACTIVE TARGET):** Camera scan + crop, On-device OCR, SignalR QR Phone-to-PC drop, Image Occlusion card creator + FSRS scheduler + Receipt/Warranty date reminder, AdMob Rewarded Video + RevenueCat Pro paywall, TR/EN localization.
- **Phase 2 (Months 4–5 — LOCKED UNTIL PHASE 1 LIVE):** Full Web workspace app, Cloud fuzzy OCR archive UI, Public shareable student deck/note links (viral loop), Public SEO free web micro-tools.
- **Phase 3 (Months 6–8 — LOCKED):** Server C# Spatial Table-to-Excel engine, Pro-only LLM summary/flashcard generator.