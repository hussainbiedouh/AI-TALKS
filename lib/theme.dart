import 'package:flutter/material.dart';

/// Amber palette shared by the app theme and the chat surfaces. The bright
/// amber is the brand color (app bar, highlights); [amberInk] is its readable
/// tonal form for text and M3 foregrounds on light surfaces.
abstract final class AppColors {
  static const Color amber = Color(0xFFF5C542);
  static const Color amberDeep = Color(0xFFE8B923);
  static const Color amberInk = Color(0xFF755B06);
  static const Color nearBlack = Color(0xFF1F1B0E);
  static const Color cream = Color(0xFFF5F0E1);
  static const Color lightIncoming = Color(0xFFFFFFFF);
  static const Color lightOutgoing = Color(0xFFFFF4C2);
  static const Color darkBackground = Color(0xFF14110A);
  static const Color darkSurface = Color(0xFF2A2416);
  static const Color darkIncoming = Color(0xFF221E14);
  static const Color darkOutgoing = Color(0xFF4A3D12);
  static const Color textOnDark = Color(0xFFF2ECDD);
  static const Color warmOrange = Color(0xFFE39A3B);
  static const Color terracotta = Color(0xFFC97B4A);
  static const Color ochre = Color(0xFFB5893C);

  /// Incoming (agent) bubble fill.
  static Color incomingBubble(Brightness brightness) =>
      brightness == Brightness.dark ? darkIncoming : lightIncoming;

  /// Outgoing (human steer) bubble fill.
  static Color outgoingBubble(Brightness brightness) =>
      brightness == Brightness.dark ? darkOutgoing : lightOutgoing;

  /// Text on either bubble.
  static Color bubbleText(Brightness brightness) =>
      brightness == Brightness.dark ? textOnDark : nearBlack;

  /// Amber that stays readable as text or an icon on the current surface.
  static Color accentText(Brightness brightness) =>
      brightness == Brightness.dark ? amber : amberInk;
}

final ColorScheme _lightScheme = ColorScheme.fromSeed(
  seedColor: AppColors.amber,
  brightness: Brightness.light,
).copyWith(
  // Tonal amber, not the bright brand color: M3 paints buttons, spinners,
  // cursors and progress with primary, which needs AA contrast on light.
  primary: AppColors.amberInk,
  onPrimary: Colors.white,
  secondary: AppColors.amberDeep,
  onSecondary: AppColors.nearBlack,
  surface: Colors.white,
  onSurface: AppColors.nearBlack,
  surfaceContainerLowest: Colors.white,
  surfaceContainerLow: const Color(0xFFFAF6EC),
  surfaceContainer: Colors.white,
  surfaceContainerHigh: const Color(0xFFF3EDDC),
  surfaceContainerHighest: const Color(0xFFEDE5CF),
  outline: const Color(0xFF8A8065),
  outlineVariant: const Color(0xFFDDD3B8),
);

final ColorScheme _darkScheme = ColorScheme.fromSeed(
  seedColor: AppColors.amber,
  brightness: Brightness.dark,
).copyWith(
  primary: AppColors.amber,
  onPrimary: AppColors.nearBlack,
  secondary: AppColors.amber,
  onSecondary: AppColors.nearBlack,
  surface: AppColors.darkSurface,
  onSurface: AppColors.textOnDark,
  surfaceContainerLowest: AppColors.darkBackground,
  surfaceContainerLow: const Color(0xFF1D190F),
  surfaceContainer: AppColors.darkSurface,
  surfaceContainerHigh: AppColors.darkIncoming,
  surfaceContainerHighest: const Color(0xFF3A3220),
  outline: const Color(0xFF8A8065),
  outlineVariant: const Color(0xFF3A3325),
);

ThemeData appTheme(Brightness brightness) => ThemeData(
      useMaterial3: true,
      colorScheme: brightness == Brightness.dark ? _darkScheme : _lightScheme,
    );
