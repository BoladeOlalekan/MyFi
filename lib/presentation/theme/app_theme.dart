import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../core/constants/carrier_constants.dart';

/// Precision hardware-utility design system tokens built on `shadcn_ui`.
///
/// Strictly adheres to Section 8:
/// - Zinc foundation (`#09090B` dark canvas / `#FAFAFA` light canvas)
/// - Depth via subtle surface stepping + crisp 1px borders (no heavy shadows, no gradients)
/// - `Inter` for UI copy + `JetBrains Mono` with tabular figures for all live telemetry
class AppTokens {
  const AppTokens._();

  // Spacing grid: 4 / 8 / 12 / 16 / 24
  static const double space4 = 4;
  static const double space8 = 8;
  static const double space12 = 12;
  static const double space16 = 16;
  static const double space24 = 24;

  static const double screenPaddingH = 16;
  static const double radiusMd = 10;
  static const double radiusLg = 12;

  // Dark surface tokens
  static const Color darkCanvas = Color(0xFF09090B);
  static const Color darkCard = Color(0xFF111114);
  static const Color darkMutedSurface = Color(0xFF18181B);
  static const Color darkBorder = Color(0xFF27272A);
  static const Color darkPrimaryText = Color(0xFFFAFAFA);
  static const Color darkMutedText = Color(0xFFA1A1AA);

  // Light surface tokens
  static const Color lightCanvas = Color(0xFFFAFAFA);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightMutedSurface = Color(0xFFF4F4F5);
  static const Color lightBorder = Color(0xFFE4E4E7);
  static const Color lightPrimaryText = Color(0xFF09090B);
  static const Color lightMutedText = Color(0xFF71717A);

  // Semantic status tokens (used sparingly for dots, gauges, and badges)
  static const Color batteryHealthy = Color(0xFF10B981); // Emerald (> 40%)
  static const Color batteryWarning = Color(0xFFF59E0B); // Amber (20-40%)
  static const Color batteryCritical = Color(0xFFEF4444); // Rose (< 20%)

  // Carrier identity dot colors
  static const Color mtnDot = Color(0xFFFACC15);
  static const Color airtelDot = Color(0xFFEF4444);
  static const Color gloDot = Color(0xFF22C55E);
  static const Color nineMobileDot = Color(0xFF16A34A);
  static const Color spectranetDot = Color(0xFF3B82F6);
  static const Color smileDot = Color(0xFF84CC16);
  static const Color unknownCarrierDot = Color(0xFF71717A);

  static Color batteryColor(int percentage) {
    if (percentage > 40) return batteryHealthy;
    if (percentage >= 20) return batteryWarning;
    return batteryCritical;
  }

  static Color carrierDotColor(CarrierType carrier) => switch (carrier) {
        CarrierType.mtn => mtnDot,
        CarrierType.airtel => airtelDot,
        CarrierType.glo => gloDot,
        CarrierType.nineMobile => nineMobileDot,
        CarrierType.spectranet => spectranetDot,
        CarrierType.smile => smileDot,
        CarrierType.unknown => unknownCarrierDot,
      };
}

/// Telemetry & UI typography helpers with tabular monospace figures.
class AppTypography {
  const AppTypography._();

  static TextStyle mono({
    required double size,
    FontWeight weight = FontWeight.w500,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return GoogleFonts.jetBrainsMono(
      fontSize: size,
      fontWeight: weight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  static TextStyle ui({
    required double size,
    FontWeight weight = FontWeight.w400,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return GoogleFonts.inter(
      fontSize: size,
      fontWeight: weight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
    );
  }

  static TextStyle screenTitle(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return ui(
      size: 19,
      weight: FontWeight.w600,
      color: cs.foreground,
      letterSpacing: -0.38,
    );
  }

  static TextStyle sectionLabel(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return ui(
      size: 12,
      weight: FontWeight.w500,
      color: cs.mutedForeground,
      letterSpacing: 0.3,
    );
  }

  static TextStyle body(BuildContext context, {Color? color}) {
    final cs = ShadTheme.of(context).colorScheme;
    return ui(
      size: 14,
      weight: FontWeight.w400,
      color: color ?? cs.foreground,
    );
  }

  static TextStyle muted(BuildContext context, {double size = 12}) {
    final cs = ShadTheme.of(context).colorScheme;
    return ui(
      size: size,
      weight: FontWeight.w400,
      color: cs.mutedForeground,
    );
  }
}

class AppTheme {
  const AppTheme._();

  static ShadThemeData dark() {
    const scheme = ShadZincColorScheme.dark(
      background: AppTokens.darkCanvas,
      foreground: AppTokens.darkPrimaryText,
      card: AppTokens.darkCard,
      cardForeground: AppTokens.darkPrimaryText,
      popover: AppTokens.darkCard,
      popoverForeground: AppTokens.darkPrimaryText,
      primary: AppTokens.darkPrimaryText,
      primaryForeground: AppTokens.darkCanvas,
      secondary: AppTokens.darkMutedSurface,
      secondaryForeground: AppTokens.darkPrimaryText,
      muted: AppTokens.darkMutedSurface,
      mutedForeground: AppTokens.darkMutedText,
      accent: AppTokens.darkMutedSurface,
      accentForeground: AppTokens.darkPrimaryText,
      destructive: AppTokens.batteryCritical,
      destructiveForeground: AppTokens.darkPrimaryText,
      border: AppTokens.darkBorder,
      input: AppTokens.darkBorder,
      ring: AppTokens.darkMutedText,
    );

    return ShadThemeData(
      brightness: Brightness.dark,
      colorScheme: scheme,
      radius: BorderRadius.circular(AppTokens.radiusMd),
      textTheme: ShadTextTheme.fromGoogleFont(GoogleFonts.inter),
      cardTheme: ShadCardTheme(
        backgroundColor: AppTokens.darkCard,
        radius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(color: AppTokens.darkBorder, width: 1),
        shadows: const [],
        padding: const EdgeInsets.all(AppTokens.space16),
      ),
      selectTheme: ShadSelectTheme(
        decoration: ShadDecoration(
          disableSecondaryBorder: true,
          border: ShadBorder.all(
            color: AppTokens.darkBorder,
            width: 1,
            radius: BorderRadius.circular(AppTokens.radiusMd),
          ),
          focusedBorder: ShadBorder.all(
            color: AppTokens.darkBorder,
            width: 1,
            radius: BorderRadius.circular(AppTokens.radiusMd),
          ),
          secondaryBorder: ShadBorder.none,
          secondaryFocusedBorder: ShadBorder.none,
        ),
      ),
    );
  }

  static ShadThemeData light() {
    const scheme = ShadZincColorScheme.light(
      background: AppTokens.lightCanvas,
      foreground: AppTokens.lightPrimaryText,
      card: AppTokens.lightCard,
      cardForeground: AppTokens.lightPrimaryText,
      popover: AppTokens.lightCard,
      popoverForeground: AppTokens.lightPrimaryText,
      primary: AppTokens.lightPrimaryText,
      primaryForeground: AppTokens.lightCanvas,
      secondary: AppTokens.lightMutedSurface,
      secondaryForeground: AppTokens.lightPrimaryText,
      muted: AppTokens.lightMutedSurface,
      mutedForeground: AppTokens.lightMutedText,
      accent: AppTokens.lightMutedSurface,
      accentForeground: AppTokens.lightPrimaryText,
      destructive: AppTokens.batteryCritical,
      destructiveForeground: AppTokens.lightCanvas,
      border: AppTokens.lightBorder,
      input: AppTokens.lightBorder,
      ring: AppTokens.lightPrimaryText,
    );

    return ShadThemeData(
      brightness: Brightness.light,
      colorScheme: scheme,
      radius: BorderRadius.circular(AppTokens.radiusMd),
      textTheme: ShadTextTheme.fromGoogleFont(GoogleFonts.inter),
      cardTheme: ShadCardTheme(
        backgroundColor: AppTokens.lightCard,
        radius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(color: AppTokens.lightBorder, width: 1),
        shadows: const [],
        padding: const EdgeInsets.all(AppTokens.space16),
      ),
      selectTheme: ShadSelectTheme(
        decoration: ShadDecoration(
          disableSecondaryBorder: true,
          border: ShadBorder.all(
            color: AppTokens.lightBorder,
            width: 1,
            radius: BorderRadius.circular(AppTokens.radiusMd),
          ),
          focusedBorder: ShadBorder.all(
            color: AppTokens.lightBorder,
            width: 1,
            radius: BorderRadius.circular(AppTokens.radiusMd),
          ),
          secondaryBorder: ShadBorder.none,
          secondaryFocusedBorder: ShadBorder.none,
        ),
      ),
    );
  }
}
