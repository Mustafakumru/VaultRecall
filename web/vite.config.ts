import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// Must match the "http" profile in src/VaultRecall.Api/Properties/launchSettings.json.
const API_TARGET = 'http://localhost:5080';

// Dev only: the browser talks to Vite's origin and Vite forwards to the API, so no CORS exists in dev either.
// In production Caddy serves dist/ and reverse-proxies /api + /hubs on the same origin (no Node.js runtime).
export default defineConfig({
  plugins: [react()],
  server: {
    port: 5173,
    strictPort: true,
    proxy: {
      // xfwd: the API trusts X-Forwarded-For from loopback, so the per-IP room rate limit sees the real client.
      '/api': { target: API_TARGET, xfwd: true },
      '/hubs': { target: API_TARGET, ws: true, xfwd: true },
    },
  },
  build: {
    target: 'es2022',
    sourcemap: false,
  },
});
