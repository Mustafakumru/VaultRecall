// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Turkish (`tr`).
class AppLocalizationsTr extends AppLocalizations {
  AppLocalizationsTr([String locale = 'tr']) : super(locale);

  @override
  String get appTitle => 'VaultRecall';

  @override
  String homeDueCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kart tekrar bekliyor',
      zero: 'Tekrar edilecek kart yok',
    );
    return '$_temp0';
  }

  @override
  String homePendingChanges(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count değişiklik eşitlenmeyi bekliyor',
      zero: 'Tüm değişiklikler eşitlendi',
    );
    return '$_temp0';
  }

  @override
  String get syncNow => 'Şimdi eşitle';

  @override
  String get syncInProgress => 'Eşitleniyor…';

  @override
  String get syncDone => 'Eşitleme tamamlandı';

  @override
  String get syncOffline =>
      'Çevrimdışısınız. Değişiklikler bu cihazda saklandı.';

  @override
  String get syncSignedOut =>
      'Oturum süresi doldu. Lütfen yeniden giriş yapın.';

  @override
  String syncQuotaBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count değişiklik ücretsiz plan sınırını aşıyor',
    );
    return '$_temp0';
  }

  @override
  String get ratingAgain => 'Unuttum';

  @override
  String get ratingHard => 'Zor';

  @override
  String get ratingGood => 'İyi';

  @override
  String get ratingEasy => 'Kolay';

  @override
  String get deadlineSnooze => '3 gün ertele';

  @override
  String get deadlineMarkDone => 'Tamamlandı';

  @override
  String get homeEmpty => 'Henüz belge yok. İlk sayfanı tara.';

  @override
  String get scanNew => 'Yeni Tarama';

  @override
  String scanDefaultTitle(DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMMMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return 'Tarama $dateString';
  }

  @override
  String get scanFailed => 'Tarama kaydedilemedi. Lütfen tekrar dene.';

  @override
  String docPageCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sayfa',
      one: '1 sayfa',
    );
    return '$_temp0';
  }

  @override
  String get docUntitled => 'Adsız belge';

  @override
  String pageTitle(int number) {
    return 'Sayfa $number';
  }

  @override
  String get pageNoText => 'Bu sayfada metin bulunamadı.';

  @override
  String get pageSendToPc => 'PC\'ye Gönder (QR)';

  @override
  String get bridgeScanTitle => 'PC\'ndeki QR kodunu okut';

  @override
  String get bridgeScanHint =>
      'Bilgisayarında /qr sayfasını aç ve kamerayı koda doğrult.';

  @override
  String get bridgeConnecting => 'PC\'ne bağlanılıyor…';

  @override
  String get bridgeConnected => 'PC\'ne bağlandı';

  @override
  String get bridgeSendText => 'OCR Metnini PC\'ye Gönder';

  @override
  String get bridgeSendFile => 'Görseli PC\'ye Gönder';

  @override
  String get bridgeTextSent => 'Metin PC\'ne gönderildi.';

  @override
  String get bridgeFileSent => 'Görsel PC\'ne gönderildi.';

  @override
  String get bridgeScanAgain => 'Tekrar okut';

  @override
  String get bridgeErrRoomNotFound =>
      'Bu QR kodunun süresi doldu. PC\'deki sayfayı yenileyip tekrar okut.';

  @override
  String get bridgeErrRoomClaimed =>
      'Bu QR kodu zaten başka bir telefonla eşleşmiş.';

  @override
  String get bridgeErrTextEmpty => 'Gönderilecek metin yok.';

  @override
  String get bridgeErrTextTooLarge =>
      'Metin 64 KB\'den büyük. Bunun yerine görseli gönder.';

  @override
  String get bridgeErrBatchCredit =>
      'Ücretsiz planda oturum başına bir dosya gönderilebilir. Daha fazlası için kısa bir reklam izle veya Pro\'ya geç.';

  @override
  String get bridgeErrUploadQuota =>
      'Bu oturumun yükleme sınırına ulaşıldı. Yeni bir QR kodu okut.';

  @override
  String get bridgeErrSignedOut => 'PC köprüsünü kullanmak için oturum aç.';

  @override
  String get bridgeErrUpload =>
      'Yükleme başarısız. Bağlantını kontrol edip tekrar dene.';

  @override
  String get bridgeErrOffline => 'Sunucuya ulaşılamadı. Bağlantını kontrol et.';

  @override
  String get bridgeErrGeneric => 'Bir şeyler ters gitti. Lütfen tekrar dene.';

  @override
  String get devSignIn => 'Geliştirici girişi';

  @override
  String devSignedIn(String userId) {
    return '$userId olarak giriş yapıldı';
  }

  @override
  String get devSignInFailed =>
      'Geliştirici girişi başarısız. API Development modunda mı çalışıyor?';

  @override
  String get tabDocuments => 'Belgeler';

  @override
  String get tabStudy => 'Çalış';

  @override
  String get tabDeadlines => 'Vadeler';

  @override
  String get searchHint => 'Taramalarında metin ara';

  @override
  String get searchClear => 'Aramayı temizle';

  @override
  String get searchNoResults => 'Aramanla eşleşen sayfa yok.';

  @override
  String get pageImageMissing => 'Görsel bu cihazda mevcut değil.';

  @override
  String get occlusionCreate => 'Kart Oluştur (Maskele)';

  @override
  String get occlusionTitle => 'Kart oluştur';

  @override
  String get occlusionHintTap =>
      'Gizlemek için vurgulu bir metne dokun. Kaldırmak için maskeye dokun.';

  @override
  String get occlusionHintDraw =>
      'İstediğin alanı maskelemek için sürükle. Kaldırmak için maskeye dokun.';

  @override
  String get occlusionModeZoom => 'Yakınlaştır ve kaydır';

  @override
  String get occlusionModeDraw => 'Maske çiz';

  @override
  String get occlusionUndo => 'Son maskeyi geri al';

  @override
  String occlusionSave(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kartı kaydet',
      one: '1 kartı kaydet',
      zero: 'Kartları kaydet',
    );
    return '$_temp0';
  }

  @override
  String occlusionSaved(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kart oluşturuldu',
      one: '1 kart oluşturuldu',
    );
    return '$_temp0';
  }

  @override
  String get occlusionSaveFailed =>
      'Kartlar kaydedilemedi. Lütfen tekrar dene.';

  @override
  String get studyShowAnswer => 'Cevabı Göster';

  @override
  String get studyDone => 'Şimdilik hepsi bu kadar!';

  @override
  String studyRemaining(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kart kaldı',
      one: '1 kart kaldı',
    );
    return '$_temp0';
  }

  @override
  String intervalMinutes(int count) {
    return '$count dk';
  }

  @override
  String intervalHours(int count) {
    return '$count sa';
  }

  @override
  String intervalDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count gün',
      one: '1 gün',
    );
    return '$_temp0';
  }

  @override
  String intervalMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ay',
      one: '1 ay',
    );
    return '$_temp0';
  }

  @override
  String intervalYears(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count yıl',
      one: '1 yıl',
    );
    return '$_temp0';
  }

  @override
  String get deadlineScan => 'Vade / Garanti Tara';

  @override
  String get deadlineSuggested => 'Önerilen hatırlatma';

  @override
  String get deadlineManual => 'Hatırlatma kur';

  @override
  String get deadlineTitleLabel => 'Başlık';

  @override
  String get deadlinePickDate => 'Son tarihi seç';

  @override
  String deadlineDateValue(String date) {
    return 'Son tarih: $date';
  }

  @override
  String get deadlineRemindLabel => 'Hatırlat';

  @override
  String deadlineDaysBefore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count gün önce',
      one: '1 gün önce',
      zero: 'Aynı gün',
    );
    return '$_temp0';
  }

  @override
  String get deadlineConfirm => 'Alarm Kur';

  @override
  String get deadlineCreated => 'Hatırlatma kuruldu.';

  @override
  String get deadlineCreateFailed => 'Hatırlatma kaydedilemedi.';

  @override
  String get deadlinesEmpty =>
      'Yaklaşan vade yok. Bir fiş veya sözleşme açıp alarm simgesine dokun.';

  @override
  String deadlineRemindOn(String date) {
    return 'Hatırlatma: $date';
  }

  @override
  String deadlineExpiresOn(String date) {
    return 'Son tarih: $date';
  }

  @override
  String get deadlineSnoozed => '3 gün ertelendi.';

  @override
  String get deadlineDone => 'Tamamlandı olarak işaretlendi.';
}
