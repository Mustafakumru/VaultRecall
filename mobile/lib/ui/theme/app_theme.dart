import 'package:flutter/material.dart';

/// VaultRecall design tokens (mirror of the design system and `web/src/styles.css`).
/// Raw values live here only; widgets read them via [Theme.of] / [VrColors.of].
abstract final class VrTokens {
  // Spacing (4px grid).
  static const double space1 = 4;
  static const double space2 = 8;
  static const double space3 = 12;
  static const double space4 = 16;
  static const double space5 = 20;
  static const double space6 = 24;
  static const double space8 = 32;
  static const double space12 = 48;

  // Radius.
  static const double radiusSm = 6;
  static const double radiusMd = 10;
  static const double radiusLg = 14;
  static const double radiusFull = 999;

  /// Minimum thumb target; FSRS rating buttons use [ratingButtonHeight].
  static const double minTouchTarget = 48;
  static const double ratingButtonHeight = 56;

  // Motion.
  static const Duration durationFast = Duration(milliseconds: 120);
  static const Duration durationBase = Duration(milliseconds: 200);
  static const Duration durationSlow = Duration(milliseconds: 320);
  static const Curve curve = Curves.easeOut;
}

/// Semantic colours Material's [ColorScheme] has no slot for:
/// soft signal backgrounds, the dark occlusion canvas, mask colours and FSRS rating colours.
@immutable
class VrColors extends ThemeExtension<VrColors> {
  const VrColors({
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
    required this.danger,
    required this.dangerSoft,
    required this.accentSoft,
    required this.onSignal,
    required this.canvas,
    required this.canvasChrome,
    required this.canvasInk,
    required this.maskTarget,
    required this.onMaskTarget,
    required this.maskContext,
    required this.maskContextEdge,
  });

  final Color success;
  final Color successSoft;
  final Color warning;
  final Color warningSoft;
  final Color danger;
  final Color dangerSoft;
  final Color accentSoft;

  /// Text/icon on filled success/warning/danger (rating buttons).
  final Color onSignal;

  /// Image Occlusion editor & study canvas: dark in both themes so the photo leads.
  final Color canvas;
  final Color canvasChrome;
  final Color canvasInk;

  /// Target mask (the asked region): bright amber, told apart from context masks by lightness.
  final Color maskTarget;
  final Color onMaskTarget;

  /// Context masks (other hidden regions): dark slate fill + light 1.5px edge.
  final Color maskContext;
  final Color maskContextEdge;

  // FSRS rating fills (Again / Hard / Good / Easy). Easy uses ColorScheme.primary.
  Color get ratingAgain => danger;
  Color get ratingHard => warning;
  Color get ratingGood => success;

  static VrColors of(BuildContext context) => Theme.of(context).extension<VrColors>()!;

  static const light = VrColors(
    success: Color(0xFF13703F),
    successSoft: Color(0xFFE6F4EC),
    warning: Color(0xFF8F5300),
    warningSoft: Color(0xFFFDF1DE),
    danger: Color(0xFFB42D2D),
    dangerSoft: Color(0xFFFBEAEA),
    accentSoft: Color(0xFFEBEFFC),
    onSignal: Color(0xFFFFFFFF),
    canvas: _canvas,
    canvasChrome: _canvasChrome,
    canvasInk: _canvasInk,
    maskTarget: _maskTarget,
    onMaskTarget: _onMaskTarget,
    maskContext: _maskContext,
    maskContextEdge: _maskContextEdge,
  );

  static const dark = VrColors(
    success: Color(0xFF4CC38A),
    successSoft: Color(0xFF15291F),
    warning: Color(0xFFE8A33D),
    warningSoft: Color(0xFF2E2414),
    danger: Color(0xFFF07171),
    dangerSoft: Color(0xFF331A1C),
    accentSoft: Color(0xFF1E2741),
    onSignal: Color(0xFF0F1115),
    canvas: _canvas,
    canvasChrome: _canvasChrome,
    canvasInk: _canvasInk,
    maskTarget: _maskTarget,
    onMaskTarget: _onMaskTarget,
    maskContext: _maskContext,
    maskContextEdge: _maskContextEdge,
  );

  static const _canvas = Color(0xFF0E0F12);
  static const _canvasChrome = Color(0xFF1A1C21);
  static const _canvasInk = Color(0xFFE8EAEF);
  static const _maskTarget = Color(0xFFFFA41F);
  static const _onMaskTarget = Color(0xFF1A1200);
  static const _maskContext = Color(0xFF4A5263);
  static const _maskContextEdge = Color(0xFFA7AEBB);

  @override
  VrColors copyWith({
    Color? success,
    Color? successSoft,
    Color? warning,
    Color? warningSoft,
    Color? danger,
    Color? dangerSoft,
    Color? accentSoft,
    Color? onSignal,
    Color? canvas,
    Color? canvasChrome,
    Color? canvasInk,
    Color? maskTarget,
    Color? onMaskTarget,
    Color? maskContext,
    Color? maskContextEdge,
  }) =>
      VrColors(
        success: success ?? this.success,
        successSoft: successSoft ?? this.successSoft,
        warning: warning ?? this.warning,
        warningSoft: warningSoft ?? this.warningSoft,
        danger: danger ?? this.danger,
        dangerSoft: dangerSoft ?? this.dangerSoft,
        accentSoft: accentSoft ?? this.accentSoft,
        onSignal: onSignal ?? this.onSignal,
        canvas: canvas ?? this.canvas,
        canvasChrome: canvasChrome ?? this.canvasChrome,
        canvasInk: canvasInk ?? this.canvasInk,
        maskTarget: maskTarget ?? this.maskTarget,
        onMaskTarget: onMaskTarget ?? this.onMaskTarget,
        maskContext: maskContext ?? this.maskContext,
        maskContextEdge: maskContextEdge ?? this.maskContextEdge,
      );

  @override
  VrColors lerp(VrColors? other, double t) {
    if (other == null) {
      return this;
    }
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return VrColors(
      success: l(success, other.success),
      successSoft: l(successSoft, other.successSoft),
      warning: l(warning, other.warning),
      warningSoft: l(warningSoft, other.warningSoft),
      danger: l(danger, other.danger),
      dangerSoft: l(dangerSoft, other.dangerSoft),
      accentSoft: l(accentSoft, other.accentSoft),
      onSignal: l(onSignal, other.onSignal),
      canvas: l(canvas, other.canvas),
      canvasChrome: l(canvasChrome, other.canvasChrome),
      canvasInk: l(canvasInk, other.canvasInk),
      maskTarget: l(maskTarget, other.maskTarget),
      onMaskTarget: l(onMaskTarget, other.onMaskTarget),
      maskContext: l(maskContext, other.maskContext),
      maskContextEdge: l(maskContextEdge, other.maskContextEdge),
    );
  }
}

abstract final class AppTheme {
  static const ColorScheme lightScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF3358D4),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFEBEFFC),
    onPrimaryContainer: Color(0xFF2847B3),
    secondary: Color(0xFF5C6370),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFF1F2F4),
    onSecondaryContainer: Color(0xFF16181D),
    error: Color(0xFFB42D2D),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFBEAEA),
    onErrorContainer: Color(0xFFB42D2D),
    surface: Color(0xFFF7F7F8),
    onSurface: Color(0xFF16181D),
    onSurfaceVariant: Color(0xFF5C6370),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFFFFFFF),
    surfaceContainer: Color(0xFFFFFFFF),
    surfaceContainerHigh: Color(0xFFF1F2F4),
    surfaceContainerHighest: Color(0xFFE9EAED),
    outline: Color(0xFF9AA0AA),
    outlineVariant: Color(0xFFE4E5E9),
    inverseSurface: Color(0xFF16181D),
    onInverseSurface: Color(0xFFE9EBF0),
    inversePrimary: Color(0xFF7C9BFF),
    shadow: Color(0xFF101828),
    scrim: Color(0xFF000000),
    surfaceTint: Colors.transparent,
  );

  static const ColorScheme darkScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF7C9BFF),
    onPrimary: Color(0xFF0F1115),
    primaryContainer: Color(0xFF1E2741),
    onPrimaryContainer: Color(0xFF9BB2FF),
    secondary: Color(0xFF9AA2AF),
    onSecondary: Color(0xFF0F1115),
    secondaryContainer: Color(0xFF1E222A),
    onSecondaryContainer: Color(0xFFE9EBF0),
    error: Color(0xFFF07171),
    onError: Color(0xFF0F1115),
    errorContainer: Color(0xFF331A1C),
    onErrorContainer: Color(0xFFF07171),
    surface: Color(0xFF0F1115),
    onSurface: Color(0xFFE9EBF0),
    onSurfaceVariant: Color(0xFF9AA2AF),
    surfaceContainerLowest: Color(0xFF171A20),
    surfaceContainerLow: Color(0xFF171A20),
    surfaceContainer: Color(0xFF171A20),
    surfaceContainerHigh: Color(0xFF1E222A),
    surfaceContainerHighest: Color(0xFF252A33),
    outline: Color(0xFF5A616D),
    outlineVariant: Color(0xFF2A2F38),
    inverseSurface: Color(0xFFE9EBF0),
    onInverseSurface: Color(0xFF16181D),
    inversePrimary: Color(0xFF3358D4),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
    surfaceTint: Colors.transparent,
  );

  static ThemeData get light => _build(lightScheme, VrColors.light);
  static ThemeData get dark => _build(darkScheme, VrColors.dark);

  /// Type scale from the design system; family stays the platform default (SF Pro / Roboto).
  static TextTheme _textTheme(ColorScheme c) => TextTheme(
        // display: 28/34 w700
        headlineMedium: TextStyle(fontSize: 28, height: 34 / 28, fontWeight: FontWeight.w700, letterSpacing: -0.56, color: c.onSurface),
        // title: 20/26 w600
        titleLarge: TextStyle(fontSize: 20, height: 26 / 20, fontWeight: FontWeight.w600, letterSpacing: -0.2, color: c.onSurface),
        // headline: 16/22 w600
        titleMedium: TextStyle(fontSize: 16, height: 22 / 16, fontWeight: FontWeight.w600, color: c.onSurface),
        titleSmall: TextStyle(fontSize: 15, height: 22 / 15, fontWeight: FontWeight.w600, color: c.onSurface),
        // body: 15/22
        bodyLarge: TextStyle(fontSize: 15, height: 22 / 15, fontWeight: FontWeight.w400, color: c.onSurface),
        // body-sm: 13/18
        bodyMedium: TextStyle(fontSize: 13, height: 18 / 13, fontWeight: FontWeight.w400, color: c.onSurfaceVariant),
        bodySmall: TextStyle(fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w400, color: c.onSurfaceVariant),
        // label: 13/16 w600
        labelLarge: TextStyle(fontSize: 13, height: 16 / 13, fontWeight: FontWeight.w600, color: c.onSurface),
        labelMedium: TextStyle(fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w600, color: c.onSurface),
        // caption: 12/16 w500, tabular figures for times/sizes/counts
        labelSmall: TextStyle(
          fontSize: 12,
          height: 16 / 12,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.12,
          color: c.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );

  static ThemeData _build(ColorScheme c, VrColors vr) {
    final text = _textTheme(c);
    final rMd = BorderRadius.circular(VrTokens.radiusMd);
    final rLg = BorderRadius.circular(VrTokens.radiusLg);
    const buttonSize = Size(64, VrTokens.minTouchTarget);
    final buttonText = text.labelLarge!.copyWith(fontSize: 15);

    return ThemeData(
      useMaterial3: true,
      colorScheme: c,
      brightness: c.brightness,
      scaffoldBackgroundColor: c.surface,
      textTheme: text,
      extensions: [vr],
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.standard,
      appBarTheme: AppBarTheme(
        backgroundColor: c.surface,
        foregroundColor: c.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: text.titleLarge,
      ),
      cardTheme: CardThemeData(
        color: c.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: rLg, side: BorderSide(color: c.outlineVariant)),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: c.onSurfaceVariant,
        titleTextStyle: text.titleMedium,
        subtitleTextStyle: text.labelSmall,
        shape: RoundedRectangleBorder(borderRadius: rMd),
        contentPadding: const EdgeInsets.symmetric(horizontal: VrTokens.space4),
      ),
      dividerTheme: DividerThemeData(color: c.outlineVariant, thickness: 1, space: 1),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: buttonSize,
          shape: RoundedRectangleBorder(borderRadius: rMd),
          textStyle: buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: buttonSize,
          foregroundColor: c.onSurface,
          side: BorderSide(color: c.outline),
          shape: RoundedRectangleBorder(borderRadius: rMd),
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: buttonSize,
          shape: RoundedRectangleBorder(borderRadius: rMd),
          textStyle: buttonText,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          shape: const StadiumBorder(),
          textStyle: text.labelLarge,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: c.primary,
        foregroundColor: c.onPrimary,
        elevation: 3,
        focusElevation: 3,
        hoverElevation: 4,
        highlightElevation: 2,
        shape: const StadiumBorder(),
        extendedTextStyle: buttonText,
        extendedPadding: const EdgeInsets.symmetric(horizontal: VrTokens.space5),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 76,
        elevation: 0,
        backgroundColor: c.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        indicatorColor: c.primaryContainer,
        indicatorShape: const StadiumBorder(),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(size: 22, color: s.contains(WidgetState.selected) ? c.primary : c.onSurfaceVariant),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => text.labelMedium!.copyWith(color: s.contains(WidgetState.selected) ? c.onSurface : c.onSurfaceVariant),
        ),
      ),
      searchBarTheme: SearchBarThemeData(
        elevation: const WidgetStatePropertyAll(0),
        backgroundColor: WidgetStatePropertyAll(c.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        constraints: const BoxConstraints(minHeight: 44),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: rMd)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: VrTokens.space3)),
        textStyle: WidgetStatePropertyAll(text.bodyLarge),
        hintStyle: WidgetStatePropertyAll(text.bodyLarge!.copyWith(color: c.onSurfaceVariant)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surfaceContainerHigh,
        border: OutlineInputBorder(borderRadius: rMd, borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(borderRadius: rMd, borderSide: BorderSide(color: c.primary, width: 2)),
        hintStyle: text.bodyLarge!.copyWith(color: c.onSurfaceVariant),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: c.surfaceContainerHigh,
        side: BorderSide.none,
        labelStyle: text.labelMedium,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(VrTokens.radiusSm)),
        padding: const EdgeInsets.symmetric(horizontal: VrTokens.space2),
      ),
      badgeTheme: BadgeThemeData(backgroundColor: vr.danger, textColor: vr.onSignal, smallSize: 8),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: c.inverseSurface,
        contentTextStyle: text.bodyLarge!.copyWith(color: c.onInverseSurface),
        actionTextColor: c.inversePrimary,
        shape: RoundedRectangleBorder(borderRadius: rMd),
        elevation: 4,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VrTokens.radiusLg))),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: rLg),
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyLarge,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: c.primary,
        linearTrackColor: c.surfaceContainerHigh,
        refreshBackgroundColor: c.surfaceContainerLowest,
      ),
    );
  }
}
