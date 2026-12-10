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

  @override
  String get tabDocuments => 'Documents';

  @override
  String get tabStudy => 'Study';

  @override
  String get tabDeadlines => 'Deadlines';

  @override
  String get searchHint => 'Search text in your scans';

  @override
  String get searchClear => 'Clear search';

  @override
  String get searchNoResults => 'No pages match your search.';

  @override
  String get pageImageMissing => 'Image is not available on this device.';

  @override
  String get occlusionCreate => 'Create cards (mask)';

  @override
  String get occlusionTitle => 'Create cards';

  @override
  String get occlusionHintTap =>
      'Tap a highlighted text to hide it. Tap a mask to remove it.';

  @override
  String get occlusionHintDraw =>
      'Drag to draw a mask over any area. Tap a mask to remove it.';

  @override
  String get occlusionModeZoom => 'Zoom and pan';

  @override
  String get occlusionModeDraw => 'Draw masks';

  @override
  String get occlusionUndo => 'Undo last mask';

  @override
  String occlusionSave(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Save $count cards',
      one: 'Save 1 card',
      zero: 'Save cards',
    );
    return '$_temp0';
  }

  @override
  String occlusionSaved(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count cards created',
      one: '1 card created',
    );
    return '$_temp0';
  }

  @override
  String get occlusionSaveFailed =>
      'Cards could not be saved. Please try again.';

  @override
  String get studyShowAnswer => 'Show answer';

  @override
  String get studyDone => 'All done for now!';

  @override
  String studyRemaining(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count cards left',
      one: '1 card left',
    );
    return '$_temp0';
  }

  @override
  String intervalMinutes(int count) {
    return '$count min';
  }

  @override
  String intervalHours(int count) {
    return '$count h';
  }

  @override
  String intervalDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days',
      one: '1 day',
    );
    return '$_temp0';
  }

  @override
  String intervalMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count months',
      one: '1 month',
    );
    return '$_temp0';
  }

  @override
  String intervalYears(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count years',
      one: '1 year',
    );
    return '$_temp0';
  }

  @override
  String get deadlineScan => 'Scan due date / warranty';

  @override
  String get deadlineSuggested => 'Suggested reminder';

  @override
  String get deadlineManual => 'Set a reminder';

  @override
  String get deadlineTitleLabel => 'Title';

  @override
  String get deadlinePickDate => 'Pick due date';

  @override
  String deadlineDateValue(String date) {
    return 'Due: $date';
  }

  @override
  String get deadlineRemindLabel => 'Remind me';

  @override
  String deadlineDaysBefore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days before',
      one: '1 day before',
      zero: 'On the day',
    );
    return '$_temp0';
  }

  @override
  String get deadlineConfirm => 'Set reminder';

  @override
  String get deadlineCreated => 'Reminder set.';

  @override
  String get deadlineCreateFailed => 'Reminder could not be saved.';

  @override
  String get deadlinesEmpty =>
      'No upcoming deadlines. Open a receipt or contract and tap the alarm icon.';

  @override
  String deadlineRemindOn(String date) {
    return 'Reminder: $date';
  }

  @override
  String deadlineExpiresOn(String date) {
    return 'Due date: $date';
  }

  @override
  String get deadlineSnoozed => 'Snoozed for 3 days.';

  @override
  String get deadlineDone => 'Marked as done.';
}
