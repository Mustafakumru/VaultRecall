import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_tr.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'gen/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('tr'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'VaultRecall'**
  String get appTitle;

  /// No description provided for @homeDueCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{Nothing due} =1{1 card due} other{{count} cards due}}'**
  String homeDueCount(int count);

  /// No description provided for @homePendingChanges.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{All changes synced} =1{1 change waiting to sync} other{{count} changes waiting to sync}}'**
  String homePendingChanges(int count);

  /// No description provided for @syncNow.
  ///
  /// In en, this message translates to:
  /// **'Sync now'**
  String get syncNow;

  /// No description provided for @syncInProgress.
  ///
  /// In en, this message translates to:
  /// **'Syncing…'**
  String get syncInProgress;

  /// No description provided for @syncDone.
  ///
  /// In en, this message translates to:
  /// **'Sync complete'**
  String get syncDone;

  /// No description provided for @syncOffline.
  ///
  /// In en, this message translates to:
  /// **'You are offline. Changes are saved on this device.'**
  String get syncOffline;

  /// No description provided for @syncSignedOut.
  ///
  /// In en, this message translates to:
  /// **'Session expired. Please sign in again.'**
  String get syncSignedOut;

  /// No description provided for @syncQuotaBlocked.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change exceeds the free plan limit} other{{count} changes exceed the free plan limit}}'**
  String syncQuotaBlocked(int count);

  /// No description provided for @ratingAgain.
  ///
  /// In en, this message translates to:
  /// **'Again'**
  String get ratingAgain;

  /// No description provided for @ratingHard.
  ///
  /// In en, this message translates to:
  /// **'Hard'**
  String get ratingHard;

  /// No description provided for @ratingGood.
  ///
  /// In en, this message translates to:
  /// **'Good'**
  String get ratingGood;

  /// No description provided for @ratingEasy.
  ///
  /// In en, this message translates to:
  /// **'Easy'**
  String get ratingEasy;

  /// No description provided for @deadlineSnooze.
  ///
  /// In en, this message translates to:
  /// **'Snooze 3 days'**
  String get deadlineSnooze;

  /// No description provided for @deadlineMarkDone.
  ///
  /// In en, this message translates to:
  /// **'Mark done'**
  String get deadlineMarkDone;

  /// No description provided for @homeEmpty.
  ///
  /// In en, this message translates to:
  /// **'No documents yet. Scan your first page.'**
  String get homeEmpty;

  /// No description provided for @scanNew.
  ///
  /// In en, this message translates to:
  /// **'New scan'**
  String get scanNew;

  /// No description provided for @scanDefaultTitle.
  ///
  /// In en, this message translates to:
  /// **'Scan {date}'**
  String scanDefaultTitle(DateTime date);

  /// No description provided for @scanFailed.
  ///
  /// In en, this message translates to:
  /// **'The scan could not be saved. Please try again.'**
  String get scanFailed;

  /// No description provided for @docPageCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 page} other{{count} pages}}'**
  String docPageCount(int count);

  /// No description provided for @docUntitled.
  ///
  /// In en, this message translates to:
  /// **'Untitled document'**
  String get docUntitled;

  /// No description provided for @pageTitle.
  ///
  /// In en, this message translates to:
  /// **'Page {number}'**
  String pageTitle(int number);

  /// No description provided for @pageNoText.
  ///
  /// In en, this message translates to:
  /// **'No text was found on this page.'**
  String get pageNoText;

  /// No description provided for @pageSendToPc.
  ///
  /// In en, this message translates to:
  /// **'Send to PC (QR)'**
  String get pageSendToPc;

  /// No description provided for @bridgeScanTitle.
  ///
  /// In en, this message translates to:
  /// **'Scan the QR code on your PC'**
  String get bridgeScanTitle;

  /// No description provided for @bridgeScanHint.
  ///
  /// In en, this message translates to:
  /// **'Open the /qr page on your computer and point the camera at the code.'**
  String get bridgeScanHint;

  /// No description provided for @bridgeConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to your PC…'**
  String get bridgeConnecting;

  /// No description provided for @bridgeConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected to your PC'**
  String get bridgeConnected;

  /// No description provided for @bridgeSendText.
  ///
  /// In en, this message translates to:
  /// **'Send OCR text to PC'**
  String get bridgeSendText;

  /// No description provided for @bridgeSendFile.
  ///
  /// In en, this message translates to:
  /// **'Send image to PC'**
  String get bridgeSendFile;

  /// No description provided for @bridgeTextSent.
  ///
  /// In en, this message translates to:
  /// **'Text sent to your PC.'**
  String get bridgeTextSent;

  /// No description provided for @bridgeFileSent.
  ///
  /// In en, this message translates to:
  /// **'Image sent to your PC.'**
  String get bridgeFileSent;

  /// No description provided for @bridgeScanAgain.
  ///
  /// In en, this message translates to:
  /// **'Scan again'**
  String get bridgeScanAgain;

  /// No description provided for @bridgeErrRoomNotFound.
  ///
  /// In en, this message translates to:
  /// **'This QR code has expired. Refresh the page on your PC and scan again.'**
  String get bridgeErrRoomNotFound;

  /// No description provided for @bridgeErrRoomClaimed.
  ///
  /// In en, this message translates to:
  /// **'This QR code is already paired with another phone.'**
  String get bridgeErrRoomClaimed;

  /// No description provided for @bridgeErrTextEmpty.
  ///
  /// In en, this message translates to:
  /// **'There is no text to send.'**
  String get bridgeErrTextEmpty;

  /// No description provided for @bridgeErrTextTooLarge.
  ///
  /// In en, this message translates to:
  /// **'The text is larger than 64 KB. Send the image instead.'**
  String get bridgeErrTextTooLarge;

  /// No description provided for @bridgeErrBatchCredit.
  ///
  /// In en, this message translates to:
  /// **'The free plan sends one file per session. Watch a short ad or upgrade to Pro to send more.'**
  String get bridgeErrBatchCredit;

  /// No description provided for @bridgeErrUploadQuota.
  ///
  /// In en, this message translates to:
  /// **'This session\'s upload limit is reached. Scan a new QR code.'**
  String get bridgeErrUploadQuota;

  /// No description provided for @bridgeErrSignedOut.
  ///
  /// In en, this message translates to:
  /// **'Please sign in to use the PC bridge.'**
  String get bridgeErrSignedOut;

  /// No description provided for @bridgeErrUpload.
  ///
  /// In en, this message translates to:
  /// **'Upload failed. Check your connection and try again.'**
  String get bridgeErrUpload;

  /// No description provided for @bridgeErrOffline.
  ///
  /// In en, this message translates to:
  /// **'Could not reach the server. Check your connection.'**
  String get bridgeErrOffline;

  /// No description provided for @bridgeErrGeneric.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Please try again.'**
  String get bridgeErrGeneric;

  /// No description provided for @devSignIn.
  ///
  /// In en, this message translates to:
  /// **'Developer sign-in'**
  String get devSignIn;

  /// No description provided for @devSignedIn.
  ///
  /// In en, this message translates to:
  /// **'Signed in as {userId}'**
  String devSignedIn(String userId);

  /// No description provided for @devSignInFailed.
  ///
  /// In en, this message translates to:
  /// **'Developer sign-in failed. Is the API running in Development mode?'**
  String get devSignInFailed;

  /// No description provided for @tabDocuments.
  ///
  /// In en, this message translates to:
  /// **'Documents'**
  String get tabDocuments;

  /// No description provided for @tabStudy.
  ///
  /// In en, this message translates to:
  /// **'Study'**
  String get tabStudy;

  /// No description provided for @tabDeadlines.
  ///
  /// In en, this message translates to:
  /// **'Deadlines'**
  String get tabDeadlines;

  /// No description provided for @searchHint.
  ///
  /// In en, this message translates to:
  /// **'Search text in your scans'**
  String get searchHint;

  /// No description provided for @searchClear.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get searchClear;

  /// No description provided for @searchNoResults.
  ///
  /// In en, this message translates to:
  /// **'No pages match your search.'**
  String get searchNoResults;

  /// No description provided for @pageImageMissing.
  ///
  /// In en, this message translates to:
  /// **'Image is not available on this device.'**
  String get pageImageMissing;

  /// No description provided for @occlusionCreate.
  ///
  /// In en, this message translates to:
  /// **'Create cards (mask)'**
  String get occlusionCreate;

  /// No description provided for @occlusionTitle.
  ///
  /// In en, this message translates to:
  /// **'Create cards'**
  String get occlusionTitle;

  /// No description provided for @occlusionHintTap.
  ///
  /// In en, this message translates to:
  /// **'Tap a highlighted text to hide it. Tap a mask to remove it.'**
  String get occlusionHintTap;

  /// No description provided for @occlusionHintDraw.
  ///
  /// In en, this message translates to:
  /// **'Drag to draw a mask over any area. Tap a mask to remove it.'**
  String get occlusionHintDraw;

  /// No description provided for @occlusionModeZoom.
  ///
  /// In en, this message translates to:
  /// **'Zoom and pan'**
  String get occlusionModeZoom;

  /// No description provided for @occlusionModeDraw.
  ///
  /// In en, this message translates to:
  /// **'Draw masks'**
  String get occlusionModeDraw;

  /// No description provided for @occlusionUndo.
  ///
  /// In en, this message translates to:
  /// **'Undo last mask'**
  String get occlusionUndo;

  /// No description provided for @occlusionSave.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{Save cards} =1{Save 1 card} other{Save {count} cards}}'**
  String occlusionSave(int count);

  /// No description provided for @occlusionSaved.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 card created} other{{count} cards created}}'**
  String occlusionSaved(int count);

  /// No description provided for @occlusionSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Cards could not be saved. Please try again.'**
  String get occlusionSaveFailed;

  /// No description provided for @studyShowAnswer.
  ///
  /// In en, this message translates to:
  /// **'Show answer'**
  String get studyShowAnswer;

  /// No description provided for @studyDone.
  ///
  /// In en, this message translates to:
  /// **'All done for now!'**
  String get studyDone;

  /// No description provided for @studyRemaining.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 card left} other{{count} cards left}}'**
  String studyRemaining(int count);

  /// No description provided for @intervalMinutes.
  ///
  /// In en, this message translates to:
  /// **'{count} min'**
  String intervalMinutes(int count);

  /// No description provided for @intervalHours.
  ///
  /// In en, this message translates to:
  /// **'{count} h'**
  String intervalHours(int count);

  /// No description provided for @intervalDays.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day} other{{count} days}}'**
  String intervalDays(int count);

  /// No description provided for @intervalMonths.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 month} other{{count} months}}'**
  String intervalMonths(int count);

  /// No description provided for @intervalYears.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 year} other{{count} years}}'**
  String intervalYears(int count);

  /// No description provided for @deadlineScan.
  ///
  /// In en, this message translates to:
  /// **'Scan due date / warranty'**
  String get deadlineScan;

  /// No description provided for @deadlineSuggested.
  ///
  /// In en, this message translates to:
  /// **'Suggested reminder'**
  String get deadlineSuggested;

  /// No description provided for @deadlineManual.
  ///
  /// In en, this message translates to:
  /// **'Set a reminder'**
  String get deadlineManual;

  /// No description provided for @deadlineTitleLabel.
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get deadlineTitleLabel;

  /// No description provided for @deadlinePickDate.
  ///
  /// In en, this message translates to:
  /// **'Pick due date'**
  String get deadlinePickDate;

  /// No description provided for @deadlineDateValue.
  ///
  /// In en, this message translates to:
  /// **'Due: {date}'**
  String deadlineDateValue(String date);

  /// No description provided for @deadlineRemindLabel.
  ///
  /// In en, this message translates to:
  /// **'Remind me'**
  String get deadlineRemindLabel;

  /// No description provided for @deadlineDaysBefore.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{On the day} =1{1 day before} other{{count} days before}}'**
  String deadlineDaysBefore(int count);

  /// No description provided for @deadlineConfirm.
  ///
  /// In en, this message translates to:
  /// **'Set reminder'**
  String get deadlineConfirm;

  /// No description provided for @deadlineCreated.
  ///
  /// In en, this message translates to:
  /// **'Reminder set.'**
  String get deadlineCreated;

  /// No description provided for @deadlineCreateFailed.
  ///
  /// In en, this message translates to:
  /// **'Reminder could not be saved.'**
  String get deadlineCreateFailed;

  /// No description provided for @deadlinesEmpty.
  ///
  /// In en, this message translates to:
  /// **'No upcoming deadlines. Open a receipt or contract and tap the alarm icon.'**
  String get deadlinesEmpty;

  /// No description provided for @deadlineRemindOn.
  ///
  /// In en, this message translates to:
  /// **'Reminder: {date}'**
  String deadlineRemindOn(String date);

  /// No description provided for @deadlineExpiresOn.
  ///
  /// In en, this message translates to:
  /// **'Due date: {date}'**
  String deadlineExpiresOn(String date);

  /// No description provided for @deadlineSnoozed.
  ///
  /// In en, this message translates to:
  /// **'Snoozed for 3 days.'**
  String get deadlineSnoozed;

  /// No description provided for @deadlineDone.
  ///
  /// In en, this message translates to:
  /// **'Marked as done.'**
  String get deadlineDone;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'tr'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'tr':
      return AppLocalizationsTr();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
