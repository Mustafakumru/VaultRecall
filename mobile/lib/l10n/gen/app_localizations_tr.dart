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
}
