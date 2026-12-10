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

  @override
  String get homeEmpty => 'No documents yet. Scan your first page.';

  @override
  String get scanNew => 'New scan';

  @override
  String scanDefaultTitle(DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMMMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return 'Scan $dateString';
  }

  @override
  String get scanFailed => 'The scan could not be saved. Please try again.';

  @override
  String docPageCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count pages',
      one: '1 page',
    );
    return '$_temp0';
  }

  @override
  String get docUntitled => 'Untitled document';

  @override
  String pageTitle(int number) {
    return 'Page $number';
  }

  @override
  String get pageNoText => 'No text was found on this page.';

  @override
  String get pageSendToPc => 'Send to PC (QR)';

  @override
  String get bridgeScanTitle => 'Scan the QR code on your PC';

  @override
  String get bridgeScanHint =>
      'Open the /qr page on your computer and point the camera at the code.';

  @override
  String get bridgeConnecting => 'Connecting to your PC…';

  @override
  String get bridgeConnected => 'Connected to your PC';

  @override
  String get bridgeSendText => 'Send OCR text to PC';

  @override
  String get bridgeSendFile => 'Send image to PC';

  @override
  String get bridgeTextSent => 'Text sent to your PC.';

  @override
  String get bridgeFileSent => 'Image sent to your PC.';

  @override
  String get bridgeScanAgain => 'Scan again';

  @override
  String get bridgeErrRoomNotFound =>
      'This QR code has expired. Refresh the page on your PC and scan again.';

  @override
  String get bridgeErrRoomClaimed =>
      'This QR code is already paired with another phone.';

  @override
  String get bridgeErrTextEmpty => 'There is no text to send.';

  @override
  String get bridgeErrTextTooLarge =>
      'The text is larger than 64 KB. Send the image instead.';

  @override
  String get bridgeErrBatchCredit =>
      'The free plan sends one file per session. Watch a short ad or upgrade to Pro to send more.';

  @override
  String get bridgeErrUploadQuota =>
      'This session\'s upload limit is reached. Scan a new QR code.';

  @override
  String get bridgeErrSignedOut => 'Please sign in to use the PC bridge.';

  @override
  String get bridgeErrUpload =>
      'Upload failed. Check your connection and try again.';

  @override
  String get bridgeErrOffline =>
      'Could not reach the server. Check your connection.';

  @override
  String get bridgeErrGeneric => 'Something went wrong. Please try again.';

  @override
  String get devSignIn => 'Developer sign-in';

  @override
  String devSignedIn(String userId) {
    return 'Signed in as $userId';
  }

  @override
  String get devSignInFailed =>
      'Developer sign-in failed. Is the API running in Development mode?';
}
