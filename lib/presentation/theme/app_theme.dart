import 'package:flutter/material.dart';

import 'colors.dart';
import 'spacing.dart';
import 'typography.dart';

/// `ThemeData` construído sobre os tokens do mockup — widgets do app
/// devem preferir `MovvaColors`/`MovvaTypography`/`MovvaSpacing`
/// diretamente (o design é específico demais pro Material genérico), mas
/// o `ThemeData` cobre os poucos widgets Material usados (Scaffold,
/// InkWell, etc.) pra não destoar.
ThemeData buildMovvaTheme() {
  final colorScheme = ColorScheme.fromSeed(
    seedColor: MovvaColors.accent,
    brightness: Brightness.dark,
    surface: MovvaColors.surface,
    error: MovvaColors.critical,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: MovvaColors.bg,
    colorScheme: colorScheme,
    fontFamily: 'IBM Plex Sans',
    textTheme: const TextTheme(
      displayLarge: MovvaTypography.displayHero,
      displayMedium: MovvaTypography.displayGauge,
      headlineSmall: MovvaTypography.titleScreen,
      titleSmall: MovvaTypography.titleSection,
      bodyLarge: MovvaTypography.body,
      labelLarge: MovvaTypography.label,
      labelSmall: MovvaTypography.micro,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: MovvaColors.bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: MovvaTypography.titleScreen,
      iconTheme: IconThemeData(color: MovvaColors.ink),
    ),
    cardTheme: CardThemeData(
      color: MovvaColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(MovvaRadius.card),
        side: const BorderSide(color: MovvaColors.hairline),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: MovvaColors.hairline,
      thickness: 1,
      space: 1,
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: MovvaColors.accent,
        foregroundColor: MovvaColors.accentInk,
        disabledBackgroundColor: MovvaColors.surfaceRaised,
        disabledForegroundColor: MovvaColors.inkMeta,
        minimumSize: const Size.fromHeight(52),
        textStyle: MovvaTypography.label.copyWith(
          fontWeight: FontWeight.w600,
          color: MovvaColors.accentInk,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MovvaRadius.button),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: MovvaColors.ink,
        minimumSize: const Size.fromHeight(52),
        side: const BorderSide(color: MovvaColors.hairlineStrong),
        textStyle: MovvaTypography.label.copyWith(fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MovvaRadius.button),
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: MovvaColors.surfaceRaised,
      contentTextStyle: MovvaTypography.body.copyWith(color: MovvaColors.ink),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(MovvaRadius.card),
      ),
    ),
  );
}
