Aşağıdaki görevi minimum token tüketimi ve maksimum mühendislik kalitesiyle uygula:

Görev: $ARGUMENTS

Adımlar:
1. Önce `CLAUDE.md` içindeki yönlendirme tablosuna bak ve `docs/claude/` altından SADECE bu görevle doğrudan ilgili olan tek spesifikasyon dosyasını oku (ilgisiz dokümanları okuma).
2. Mevcut kod tabanında sadece ilgili modülü `glob` veya `grep` ile nokta atışı bul.
3. Kod yazmadan önce en fazla 5 maddelik net uygulama planını (değişecek/eklenecek dosyalar ve uç durumlar) yaz.
4. Plan onaylandıysa veya görev tamamen netse; `CLAUDE.md` kırmızı çizgilerine (`UUIDv7`, `AsNoTracking`, sıfır gereksiz bağımlılık, 8 GB VPS bellek disiplini) %100 uyarak doğrudan üretim kalitesinde kodu yaz. Değişmeyen kod bloklarını tekrar ekrana basma.