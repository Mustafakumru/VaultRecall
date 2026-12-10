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
}
