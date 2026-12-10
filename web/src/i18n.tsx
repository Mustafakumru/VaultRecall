import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';

const en = {
  'app.title': 'VaultRecall',
  'app.subtitle': 'Phone to PC',
  'lang.switch': 'Türkçe',
  'lang.switchLabel': 'Switch language to Turkish',

  'status.connecting': 'Connecting…',
  'status.ready': 'QR Ready',
  'status.paired': 'Phone Paired',
  'status.expired': 'QR Expired',
  'status.disconnected': 'Disconnected',
  'status.error': 'Error',

  'qr.title': 'Scan with the VaultRecall app',
  'qr.hint': 'Open VaultRecall on your phone and tap “Send to PC”.',
  'qr.alt': 'Pairing QR code',
  'qr.expiresIn': 'Expires in {time}',
  'qr.timeLeft': 'time left',
  'qr.pairedHint': 'Paired. Send text or files from your phone; they appear below.',
  'qr.expired': 'This QR code has expired.',
  'qr.disconnected': 'Connection to the server was lost.',
  'qr.regenerate': 'Generate new QR',

  'error.rateLimited': 'Too many QR codes requested. Try again in {seconds} s.',
  'error.capacity': 'The server is busy. Please try again shortly.',
  'error.network': 'Could not reach the server.',

  'inbox.title': 'Received',
  'inbox.emptyTitle': 'Nothing received yet',
  'inbox.emptyBody': 'Send text or a file from your phone; it appears here instantly.',
  'inbox.count': '{count} items',
  'inbox.keptHint': 'Items stay here until you close this tab.',
  'text.copy': 'Copy OCR Text',
  'text.copied': 'Copied',
  'text.copyFailed': 'Copy failed',
  'file.download': 'Download File',
  'file.expired': 'Link expired',
  'file.blocked': 'Unsafe link blocked',
  'file.linkValidUntil': 'Link valid until {time}',
  'time.receivedAt': 'Received {time}',
  'item.new': 'New',
  'item.text': 'Text',
  'item.file': 'File',
} as const;

export type MessageKey = keyof typeof en;
type Dictionary = Readonly<Record<MessageKey, string>>;

// Typed as Dictionary: a missing or extra key in `tr` is a compile error.
const tr: Dictionary = {
  'app.title': 'VaultRecall',
  'app.subtitle': 'Telefondan PC’ye',
  'lang.switch': 'English',
  'lang.switchLabel': 'Dili İngilizce olarak değiştir',

  'status.connecting': 'Bağlanıyor…',
  'status.ready': 'QR Hazır',
  'status.paired': 'Telefon Eşleşti',
  'status.expired': 'QR Süresi Doldu',
  'status.disconnected': 'Bağlantı Koptu',
  'status.error': 'Hata',

  'qr.title': 'VaultRecall uygulamasıyla tarayın',
  'qr.hint': 'Telefonunuzda VaultRecall’u açın ve “PC’ye Gönder”e dokunun.',
  'qr.alt': 'Eşleştirme QR kodu',
  'qr.expiresIn': '{time} içinde sona erer',
  'qr.timeLeft': 'kalan süre',
  'qr.pairedHint': 'Eşleşti. Telefonunuzdan metin veya dosya gönderin; aşağıda görünecek.',
  'qr.expired': 'Bu QR kodunun süresi doldu.',
  'qr.disconnected': 'Sunucu bağlantısı koptu.',
  'qr.regenerate': 'Yeni QR üret',

  'error.rateLimited': 'Çok fazla QR istendi. {seconds} sn sonra tekrar deneyin.',
  'error.capacity': 'Sunucu şu an meşgul. Lütfen biraz sonra tekrar deneyin.',
  'error.network': 'Sunucuya ulaşılamadı.',

  'inbox.title': 'Gelenler',
  'inbox.emptyTitle': 'Henüz bir şey gelmedi',
  'inbox.emptyBody': 'Telefonunuzdan metin veya dosya gönderin; burada anında görünür.',
  'inbox.count': '{count} öğe',
  'inbox.keptHint': 'Öğeler bu sekmeyi kapatana kadar burada kalır.',
  'text.copy': 'OCR Metnini Kopyala',
  'text.copied': 'Kopyalandı',
  'text.copyFailed': 'Kopyalanamadı',
  'file.download': 'Dosyayı İndir',
  'file.expired': 'Bağlantının süresi doldu',
  'file.blocked': 'Güvensiz bağlantı engellendi',
  'file.linkValidUntil': 'Bağlantı {time} saatine kadar geçerli',
  'time.receivedAt': '{time} alındı',
  'item.new': 'Yeni',
  'item.text': 'Metin',
  'item.file': 'Dosya',
};

export type Lang = 'en' | 'tr';
const dictionaries: Readonly<Record<Lang, Dictionary>> = { en, tr };
const STORAGE_KEY = 'vr.lang';

function detectLang(): Lang {
  try {
    const stored = localStorage.getItem(STORAGE_KEY);
    if (stored === 'en' || stored === 'tr') return stored;
  } catch {
    /* storage disabled: fall through to browser language */
  }
  const preferred = navigator.languages?.length ? navigator.languages : [navigator.language];
  for (const tag of preferred) {
    const base = tag.toLowerCase().split('-')[0];
    if (base === 'tr' || base === 'en') return base;
  }
  return 'en';
}

export type Translate = (key: MessageKey, vars?: Readonly<Record<string, string | number>>) => string;

interface I18nValue {
  lang: Lang;
  t: Translate;
  toggleLang: () => void;
}

const I18nContext = createContext<I18nValue | null>(null);

export function I18nProvider({ children }: { children: ReactNode }) {
  const [lang, setLang] = useState<Lang>(detectLang);

  useEffect(() => {
    document.documentElement.lang = lang;
    try {
      localStorage.setItem(STORAGE_KEY, lang);
    } catch {
      /* ignore */
    }
  }, [lang]);

  const t = useCallback<Translate>(
    (key, vars) => {
      const template = dictionaries[lang][key];
      return vars ? template.replace(/\{(\w+)\}/g, (m, name: string) => String(vars[name] ?? m)) : template;
    },
    [lang],
  );

  const toggleLang = useCallback(() => setLang((l) => (l === 'tr' ? 'en' : 'tr')), []);
  const value = useMemo(() => ({ lang, t, toggleLang }), [lang, t, toggleLang]);

  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
}

export function useI18n(): I18nValue {
  const ctx = useContext(I18nContext);
  if (!ctx) throw new Error('useI18n must be used inside <I18nProvider>');
  return ctx;
}
