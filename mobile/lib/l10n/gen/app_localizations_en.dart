// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'VaultRecall';

  @override
  String homeDueCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count cards due',
      one: '1 card due',
      zero: 'Nothing due',
    );
    return '$_temp0';
  }

  @override
  String homePendingChanges(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes waiting to sync',
      one: '1 change waiting to sync',
      zero: 'All changes synced',
    );
    return '$_temp0';
  }

  @override
  String get syncNow => 'Sync now';

  @override
  String get syncInProgress => 'Syncing…';

  @override
  String get syncDone => 'Sync complete';

  @override
  String get syncOffline =>
      'You are offline. Changes are saved on this device.';

  @override
  String get syncSignedOut => 'Session expired. Please sign in again.';

  @override
  String syncQuotaBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes exceed the free plan limit',
      one: '1 change exceeds the free plan limit',
    );
    return '$_temp0';
  }

  @override
  String get ratingAgain => 'Again';

  @override
  String get ratingHard => 'Hard';

  @override
  String get ratingGood => 'Good';

  @override
  String get ratingEasy => 'Easy';

  @override
  String get deadlineSnooze => 'Snooze 3 days';

  @override
  String get deadlineMarkDone => 'Mark done';
}
