import { useCallback, useEffect, useRef, useState } from 'react';
import { HubConnectionBuilder, LogLevel, type HubConnection } from '@microsoft/signalr';

const HUB_PATH = '/hubs/bridge';
const ROOMS_PATH = '/api/v1/bridge/rooms';
const QR_PREFIX = 'vr://bridge/';
/** Mirrors BridgeLimits.RoomTtl on the server (spec 02 §2.1). */
export const ROOM_TTL_MS = 5 * 60 * 1000;

// Server payloads are snake_case (API + hub JSON protocol use SnakeCaseLower).
export interface TextReceivedEvent {
  text: string;
  sent_at: string;
}

export interface FileReadyEvent {
  object_key: string;
  file_name: string;
  content_type: string;
  size_bytes: number;
  download_url: string;
  expires_at: string;
}

interface RoomResponse {
  room_token: string;
  qr_payload: string;
  expires_at: string;
}

export type BridgeErrorCode = 'rate_limited' | 'capacity' | 'network';

export type BridgeState =
  | { phase: 'connecting' }
  | { phase: 'ready' | 'paired'; qrPayload: string; deadline: number }
  | { phase: 'expired' | 'disconnected' }
  | { phase: 'error'; error: BridgeErrorCode; retryAt?: number };

export interface BridgeHandlers {
  onText: (evt: TextReceivedEvent) => void;
  onFile: (evt: FileReadyEvent) => void;
}

class BridgeFailure extends Error {
  readonly code: BridgeErrorCode;
  readonly retryAfterSec: number | undefined;

  constructor(code: BridgeErrorCode, retryAfterSec?: number) {
    super(code);
    this.code = code;
    this.retryAfterSec = retryAfterSec;
  }
}

async function createRoom(connectionId: string | null): Promise<{ qrPayload: string; deadline: number }> {
  if (!connectionId) throw new BridgeFailure('network');

  const res = await fetch(ROOMS_PATH, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ connection_id: connectionId }),
    credentials: 'omit',
    cache: 'no-store',
  });

  if (res.status === 429) {
    const retryAfter = Number.parseInt(res.headers.get('Retry-After') ?? '', 10);
    throw new BridgeFailure('rate_limited', Number.isFinite(retryAfter) && retryAfter > 0 ? retryAfter : 60);
  }
  if (res.status === 503) throw new BridgeFailure('capacity');
  if (!res.ok) throw new BridgeFailure('network');

  const room = (await res.json()) as RoomResponse;
  if (typeof room.qr_payload !== 'string' || !room.qr_payload.startsWith(QR_PREFIX)) {
    throw new BridgeFailure('network');
  }

  // Countdown from the server-relative TTL, so a skewed client clock cannot distort it.
  const serverNow = Date.parse(res.headers.get('Date') ?? '');
  const ttl = Date.parse(room.expires_at) - (Number.isNaN(serverNow) ? Date.now() : serverNow);
  const safeTtl = Number.isNaN(ttl) ? ROOM_TTL_MS : Math.min(Math.max(ttl, 0), ROOM_TTL_MS);
  return { qrPayload: room.qr_payload, deadline: Date.now() + safeTtl };
}

/**
 * One hub connection + one room per "generation". A room is bound to the desktop connection id, so there is no
 * automatic reconnect: a lost connection or an expired room ends the session and the user regenerates.
 *
 * StrictMode-safe: the session starts on a 0 ms timer that the synchronous StrictMode unmount clears, so the
 * discarded first mount makes no network call at all (no extra negotiate, no extra rate-limited POST /rooms).
 * Any later teardown (regenerate/unmount) during start() is swallowed via the `disposed` flag.
 */
export function useBridge(handlers: BridgeHandlers): { state: BridgeState; regenerate: () => void } {
  const handlersRef = useRef(handlers);
  useEffect(() => {
    handlersRef.current = handlers;
  });

  const [generation, setGeneration] = useState(0);
  const [state, setState] = useState<BridgeState>({ phase: 'connecting' });

  useEffect(() => {
    let disposed = false;
    let connection: HubConnection | null = null;
    let expiryTimer: number | undefined;

    const run = async () => {
      const conn = new HubConnectionBuilder().withUrl(HUB_PATH).configureLogging(LogLevel.Warning).build();
      connection = conn;

      conn.on('Paired', () => {
        if (!disposed) setState((s) => (s.phase === 'ready' ? { ...s, phase: 'paired' } : s));
      });
      conn.on('TextReceived', (evt: TextReceivedEvent) => {
        if (!disposed) handlersRef.current.onText(evt);
      });
      conn.on('FileReady', (evt: FileReadyEvent) => {
        if (!disposed) handlersRef.current.onFile(evt);
      });
      conn.onclose(() => {
        window.clearTimeout(expiryTimer);
        if (!disposed) {
          setState((s) => (s.phase === 'expired' || s.phase === 'error' ? s : { phase: 'disconnected' }));
        }
      });

      try {
        await conn.start();
        if (disposed) return;
        const room = await createRoom(conn.connectionId);
        if (disposed) return;

        setState({ phase: 'ready', qrPayload: room.qrPayload, deadline: room.deadline });
        expiryTimer = window.setTimeout(() => {
          setState({ phase: 'expired' });
          void conn.stop();
        }, room.deadline - Date.now());
      } catch (err) {
        if (disposed) return;
        const failure = err instanceof BridgeFailure ? err : new BridgeFailure('network');
        setState({
          phase: 'error',
          error: failure.code,
          retryAt: failure.retryAfterSec ? Date.now() + failure.retryAfterSec * 1000 : undefined,
        });
        void conn.stop();
      }
    };

    const startTimer = window.setTimeout(() => void run(), 0);

    return () => {
      disposed = true;
      window.clearTimeout(startTimer);
      window.clearTimeout(expiryTimer);
      void connection?.stop();
    };
  }, [generation]);

  const regenerate = useCallback(() => {
    setState({ phase: 'connecting' });
    setGeneration((g) => g + 1);
  }, []);

  return { state, regenerate };
}

/** Only https: links (plus http: in the Vite dev server) may become clickable download links. */
export function safeDownloadUrl(raw: string): string | null {
  try {
    const url = new URL(raw);
    if (url.protocol === 'https:' || (import.meta.env.DEV && url.protocol === 'http:')) return url.href;
  } catch {
    /* malformed */
  }
  return null;
}
