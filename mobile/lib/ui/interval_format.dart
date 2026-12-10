import '../l10n/gen/app_localizations.dart';

/// Compact review interval for the rating buttons: 5 min, 3 h, 4 days, 2 months, 1 year.
String formatInterval(AppLocalizations l, Duration d) {
  final minutes = (d.inSeconds / 60).ceil();
  if (minutes < 60) {
    return l.intervalMinutes(minutes < 1 ? 1 : minutes);
  }
  final hours = (d.inMinutes / 60).round();
  if (hours < 24) {
    return l.intervalHours(hours);
  }
  final days = (d.inHours / 24).round();
  if (days < 30) {
    return l.intervalDays(days);
  }
  if (days < 365) {
    return l.intervalMonths((days / 30).round());
  }
  return l.intervalYears((days / 365).round());
}
