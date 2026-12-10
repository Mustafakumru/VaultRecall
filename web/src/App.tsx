import { useCallback, useEffect, useRef, useState } from 'react';
import { useI18n, type MessageKey, type Translate } from './i18n';
import { ROOM_TTL_MS, safeDownloadUrl, useBridge, type BridgeState, type FileReadyEvent, type TextReceivedEvent } from './bridge';
import { QrCode } from './QrCode';

/** Bounds tab memory: 100 x 64 KB texts worst case. */
const MAX_ITEMS = 100;

type InboxItem =
  | { kind: 'text'; id: number; receivedAt: number; text: string }
  | {
      kind: 'file';
      id: number;
      receivedAt: number;
      fileName: string;
      sizeBytes: number;
      url: string | null; // null = blocked (non-https scheme)
      linkExpiresAt: number;
    };

const STATUS: Record<BridgeState['phase'], { key: MessageKey; tone: string }> = {
  connecting: { key: 'status.connecting', tone: 'neutral' },
  ready: { key: 'status.ready', tone: 'info' },
  paired: { key: 'status.paired', tone: 'ok' },
  expired: { key: 'status.expired', tone: 'warn' },
  disconnected: { key: 'status.disconnected', tone: 'warn' },
  error: { key: 'status.error', tone: 'bad' },
};

function useNow(intervalMs: number): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const id = window.setInterval(() => setNow(Date.now()), intervalMs);
    return () => window.clearInterval(id);
  }, [intervalMs]);
  return now;
}

function formatCountdown(ms: number): string {
  const total = Math.max(0, Math.ceil(ms / 1000));
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, '0')}`;
}

export function App() {
  const { lang, t, toggleLang } = useI18n();
  const now = useNow(1000);
  const [items, setItems] = useState<InboxItem[]>([]);
  const nextId = useRef(1);

  useEffect(() => {
    document.title = `${t('app.title')} · ${t('app.subtitle')}`;
  }, [t]);

  // Items live outside the bridge session: expiry/disconnect/regenerate never clears them.
  const push = useCallback((item: InboxItem) => setItems((prev) => [item, ...prev].slice(0, MAX_ITEMS)), []);
  const onText = useCallback(
    (e: TextReceivedEvent) => push({ kind: 'text', id: nextId.current++, receivedAt: Date.now(), text: e.text }),
    [push],
  );
  const onFile = useCallback(
    (e: FileReadyEvent) => {
      const expires = Date.parse(e.expires_at);
      push({
        kind: 'file',
        id: nextId.current++,
        receivedAt: Date.now(),
        fileName: e.file_name,
        sizeBytes: e.size_bytes,
        url: safeDownloadUrl(e.download_url),
        linkExpiresAt: Number.isNaN(expires) ? 0 : expires,
      });
    },
    [push],
  );

  const { state, regenerate } = useBridge({ onText, onFile });
  const status = STATUS[state.phase];

  return (
    <div className="app">
      <header className="topbar">
        <div className="brand">
          <strong>{t('app.title')}</strong>
          <span>{t('app.subtitle')}</span>
        </div>
        <span className={`badge badge-${status.tone}`} role="status" aria-live="polite">
          <span className="dot" aria-hidden="true" />
          {t(status.key)}
        </span>
        <button type="button" className="lang" onClick={toggleLang} aria-label={t('lang.switchLabel')}>
          {t('lang.switch')}
        </button>
      </header>

      <main className="layout">
        <QrPanel state={state} now={now} t={t} onRegenerate={regenerate} />
        <Inbox items={items} now={now} t={t} lang={lang} />
      </main>
    </div>
  );
}

function QrPanel(props: { state: BridgeState; now: number; t: Translate; onRegenerate: () => void }) {
  const { state, now, t, onRegenerate } = props;

  if (state.phase === 'connecting') {
    return (
      <section className="panel qr-panel" aria-busy="true">
        <div className="qr-placeholder" />
        <p className="muted">{t('status.connecting')}</p>
      </section>
    );
  }

  if (state.phase === 'ready' || state.phase === 'paired') {
    const remaining = state.deadline - now;
    return (
      <section className="panel qr-panel">
        {state.phase === 'ready' ? (
          <>
            <h1>{t('qr.title')}</h1>
            <QrCode value={state.qrPayload} label={t('qr.alt')} />
            <p className="muted">{t('qr.hint')}</p>
          </>
        ) : (
          <>
            <div className="paired-mark" aria-hidden="true">✓</div>
            <p>{t('qr.pairedHint')}</p>
          </>
        )}
        <p className="countdown">{t('qr.expiresIn', { time: formatCountdown(remaining) })}</p>
        <div className="progress" aria-hidden="true">
          <div style={{ width: `${Math.max(0, Math.min(100, (remaining / ROOM_TTL_MS) * 100))}%` }} />
        </div>
      </section>
    );
  }

  let message = t(state.phase === 'expired' ? 'qr.expired' : 'qr.disconnected');
  let waitMs = 0;
  if (state.phase === 'error') {
    if (state.error === 'rate_limited') {
      waitMs = Math.max(0, (state.retryAt ?? 0) - now);
      message = t('error.rateLimited', { seconds: Math.ceil(waitMs / 1000) });
    } else {
      message = t(state.error === 'capacity' ? 'error.capacity' : 'error.network');
    }
  }

  return (
    <section className="panel qr-panel">
      <div className="qr-placeholder ended" />
      <p role="alert">{message}</p>
      <button type="button" className="primary" onClick={onRegenerate} disabled={waitMs > 0}>
        {t('qr.regenerate')}
      </button>
    </section>
  );
}

function Inbox(props: { items: InboxItem[]; now: number; t: Translate; lang: string }) {
  const { items, now, t, lang } = props;
  const [copy, setCopy] = useState<{ id: number; ok: boolean } | null>(null);

  useEffect(() => {
    if (!copy) return;
    const id = window.setTimeout(() => setCopy(null), 2000);
    return () => window.clearTimeout(id);
  }, [copy]);

  const timeFmt = new Intl.DateTimeFormat(lang, { hour: '2-digit', minute: '2-digit' });
  const sizeFmt = (bytes: number) =>
    bytes >= 1024 * 1024
      ? new Intl.NumberFormat(lang, { style: 'unit', unit: 'megabyte', maximumFractionDigits: 1 }).format(bytes / 1024 / 1024)
      : new Intl.NumberFormat(lang, { style: 'unit', unit: 'kilobyte', maximumFractionDigits: 0 }).format(Math.max(1, bytes / 1024));

  const copyText = async (id: number, text: string) => {
    try {
      await navigator.clipboard.writeText(text);
      setCopy({ id, ok: true });
    } catch {
      setCopy({ id, ok: false });
    }
  };

  return (
    <section className="panel inbox">
      <h2>{t('inbox.title')}</h2>
      {items.length === 0 ? (
        <p className="muted">{t('inbox.empty')}</p>
      ) : (
        <>
          <p className="muted small">{t('inbox.keptHint')}</p>
          <ul>
            {items.map((item) => (
              <li key={item.id} className="card">
                <div className="meta">{t('time.receivedAt', { time: timeFmt.format(item.receivedAt) })}</div>
                {item.kind === 'text' ? (
                  <>
                    <pre className="ocr">{item.text}</pre>
                    <button type="button" onClick={() => void copyText(item.id, item.text)}>
                      {copy?.id === item.id ? t(copy.ok ? 'text.copied' : 'text.copyFailed') : t('text.copy')}
                    </button>
                  </>
                ) : (
                  <div className="file">
                    <div>
                      <strong className="filename">{item.fileName}</strong>
                      <span className="muted small"> · {sizeFmt(item.sizeBytes)}</span>
                    </div>
                    {item.url === null ? (
                      <span className="warn-text">{t('file.blocked')}</span>
                    ) : item.linkExpiresAt <= now ? (
                      <span className="muted">{t('file.expired')}</span>
                    ) : (
                      <>
                        <a className="button primary" href={item.url} download={item.fileName} target="_blank" rel="noopener noreferrer">
                          {t('file.download')}
                        </a>
                        <span className="muted small">{t('file.linkValidUntil', { time: timeFmt.format(item.linkExpiresAt) })}</span>
                      </>
                    )}
                  </div>
                )}
              </li>
            ))}
          </ul>
        </>
      )}
    </section>
  );
}
