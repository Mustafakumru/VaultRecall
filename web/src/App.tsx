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
          <span className="brand-mark" aria-hidden="true">
            <Icon name="scan" />
          </span>
          <span className="brand-text">
            <strong>{t('app.title')}</strong>
            <span>{t('app.subtitle')}</span>
          </span>
        </div>
        <span className={`badge badge-${status.tone}`} role="status" aria-live="polite">
          <span className="dot" aria-hidden="true" />
          {t(status.key)}
        </span>
        <button type="button" className="btn btn-ghost" onClick={toggleLang} aria-label={t('lang.switchLabel')}>
          <Icon name="globe" />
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

const ICONS = {
  scan: 'M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2M8 12h8',
  globe: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM3 12h18M12 3c2.5 2.5 3.5 5.5 3.5 9s-1 6.5-3.5 9c-2.5-2.5-3.5-5.5-3.5-9s1-6.5 3.5-9z',
  check: 'M5 12.5l4.5 4.5L19 7.5',
  copy: 'M9 9h10a1 1 0 0 1 1 1v10a1 1 0 0 1-1 1H9a1 1 0 0 1-1-1V10a1 1 0 0 1 1-1zM5 15H4a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v1',
  x: 'M6 6l12 12M18 6L6 18',
  download: 'M12 4v11M7 10l5 5 5-5M5 20h14',
  file: 'M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5',
  text: 'M5 6h14M5 10h14M5 14h9M5 18h6',
  clock: 'M12 21a8 8 0 1 0 0-16 8 8 0 0 0 0 16zM12 9v4l2.5 2.5M9 2h6',
  alert: 'M12 3l9.5 17h-19zM12 10v4M12 17.5v.5',
  unlink: 'M9 15l-1.5 1.5a3.5 3.5 0 0 1-5-5L5 9M15 9l1.5-1.5a3.5 3.5 0 0 1 5 5L19 15M4 4l16 16',
  refresh: 'M20 11a8 8 0 1 0-2.3 5.7M20 4v7h-7',
  inbox: 'M3 13h5l2 3h4l2-3h5M5 13l2.5-8h9l2.5 8v6H5z',
} as const;

function Icon({ name }: { name: keyof typeof ICONS }) {
  return (
    <svg className="icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
      <path d={ICONS[name]} />
    </svg>
  );
}

/** Seconds below which the countdown switches to the warning tone. */
const LOW_TIME_MS = 60_000;
/** How long a freshly received item carries the "New" chip. */
const NEW_ITEM_MS = 5_000;

function Countdown({ remaining, t }: { remaining: number; t: Translate }) {
  const time = formatCountdown(remaining);
  const ratio = Math.max(0, Math.min(1, remaining / ROOM_TTL_MS));
  return (
    <div className={`countdown${remaining <= LOW_TIME_MS ? ' is-low' : ''}`} aria-label={t('qr.expiresIn', { time })}>
      <div className="countdown-row" aria-hidden="true">
        <span className="countdown-time">{time}</span>
        <span className="countdown-label">{t('qr.timeLeft')}</span>
      </div>
      <div className="track" aria-hidden="true">
        <div className="track-fill" style={{ transform: `scaleX(${ratio})` }} />
      </div>
    </div>
  );
}

function QrPanel(props: { state: BridgeState; now: number; t: Translate; onRegenerate: () => void }) {
  const { state, now, t, onRegenerate } = props;

  if (state.phase === 'connecting') {
    return (
      <section className="panel qr-panel" aria-busy="true">
        <div className="qr-placeholder" />
        <p className="qr-hint">{t('status.connecting')}</p>
      </section>
    );
  }

  if (state.phase === 'ready' || state.phase === 'paired') {
    const remaining = state.deadline - now;
    return (
      <section className="panel qr-panel" key={state.phase}>
        {state.phase === 'ready' ? (
          <>
            <h1 className="qr-title">{t('qr.title')}</h1>
            <div className="qr-frame">
              <QrCode value={state.qrPayload} label={t('qr.alt')} />
            </div>
            <p className="qr-hint">{t('qr.hint')}</p>
          </>
        ) : (
          <>
            <div className="paired-mark" aria-hidden="true">
              <Icon name="check" />
            </div>
            <h1 className="paired-title">{t('status.paired')}</h1>
            <p className="qr-hint">{t('qr.pairedHint')}</p>
          </>
        )}
        <Countdown remaining={remaining} t={t} />
      </section>
    );
  }

  let message = t(state.phase === 'expired' ? 'qr.expired' : 'qr.disconnected');
  let icon: keyof typeof ICONS = state.phase === 'expired' ? 'clock' : 'unlink';
  let waitMs = 0;
  if (state.phase === 'error') {
    icon = 'alert';
    if (state.error === 'rate_limited') {
      waitMs = Math.max(0, (state.retryAt ?? 0) - now);
      message = t('error.rateLimited', { seconds: Math.ceil(waitMs / 1000) });
    } else {
      message = t(state.error === 'capacity' ? 'error.capacity' : 'error.network');
    }
  }

  return (
    <section className="panel qr-panel" key={state.phase}>
      <div className="qr-placeholder ended" aria-hidden="true">
        <Icon name={icon} />
      </div>
      <p className="alert-text" role="alert">
        {message}
      </p>
      <button type="button" className="btn btn-primary btn-lg" onClick={onRegenerate} disabled={waitMs > 0}>
        <Icon name="refresh" />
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
    <section className="panel inbox" aria-labelledby="inbox-title">
      <div className="inbox-head">
        <h2 id="inbox-title">{t('inbox.title')}</h2>
        {items.length > 0 && (
          <span className="count" aria-label={t('inbox.count', { count: items.length })}>
            {items.length}
          </span>
        )}
      </div>
      {items.length === 0 ? (
        <div className="empty">
          <div className="empty-icon" aria-hidden="true">
            <Icon name="inbox" />
          </div>
          <h3>{t('inbox.emptyTitle')}</h3>
          <p>{t('inbox.emptyBody')}</p>
        </div>
      ) : (
        <>
          <p className="inbox-hint">{t('inbox.keptHint')}</p>
          <ul className="inbox-list">
            {items.map((item) => {
              const isNew = now - item.receivedAt < NEW_ITEM_MS;
              const copied = copy?.id === item.id ? copy : null;
              return (
                <li key={item.id} className={`card${isNew ? ' is-new' : ''}`}>
                  <div className="meta">
                    {isNew && <span className="chip chip-new">{t('item.new')}</span>}
                    <span className="chip">
                      <Icon name={item.kind === 'text' ? 'text' : 'file'} />
                      {t(item.kind === 'text' ? 'item.text' : 'item.file')}
                    </span>
                    <span>{t('time.receivedAt', { time: timeFmt.format(item.receivedAt) })}</span>
                  </div>
                  {item.kind === 'text' ? (
                    <>
                      <pre className="ocr">{item.text}</pre>
                      <button
                        type="button"
                        className={`btn btn-copy${copied ? (copied.ok ? ' is-done' : ' is-failed') : ''}`}
                        onClick={() => void copyText(item.id, item.text)}
                      >
                        <Icon name={copied ? (copied.ok ? 'check' : 'x') : 'copy'} />
                        <span aria-live="polite">{copied ? t(copied.ok ? 'text.copied' : 'text.copyFailed') : t('text.copy')}</span>
                      </button>
                    </>
                  ) : (
                    <div className="file">
                      <div className="file-icon" aria-hidden="true">
                        <Icon name="file" />
                      </div>
                      <div className="file-body">
                        <strong className="filename" title={item.fileName}>
                          {item.fileName}
                        </strong>
                        <span className="file-sub">
                          {sizeFmt(item.sizeBytes)}
                          {item.url !== null && item.linkExpiresAt > now &&
                            ` · ${t('file.linkValidUntil', { time: timeFmt.format(item.linkExpiresAt) })}`}
                        </span>
                      </div>
                      {item.url === null ? (
                        <span className="chip chip-bad">
                          <Icon name="alert" />
                          {t('file.blocked')}
                        </span>
                      ) : item.linkExpiresAt <= now ? (
                        <span className="chip chip-warn">
                          <Icon name="clock" />
                          {t('file.expired')}
                        </span>
                      ) : (
                        <a
                          className="btn btn-primary"
                          href={item.url}
                          download={item.fileName}
                          target="_blank"
                          rel="noopener noreferrer"
                        >
                          <Icon name="download" />
                          {t('file.download')}
                        </a>
                      )}
                    </div>
                  )}
                </li>
              );
            })}
          </ul>
        </>
      )}
    </section>
  );
}
