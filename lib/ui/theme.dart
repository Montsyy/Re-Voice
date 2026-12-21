import 'package:material_ui/material_ui.dart';

abstract final class RevoiceColors {
  static const Color seed = Color(0xFF26A69A);
  static const Color record = Color(0xFFE53935);
  static const Color meterGreen = Color(0xFF43A047);
  static const Color meterYellow = Color(0xFFFDD835);
  static const Color meterRed = Color(0xFFE53935);
  static const Color gateOpen = Color(0xFF66BB6A);
  static const Color gateClosed = Color(0xFFEF5350);
}

ThemeData buildRevoiceTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(seedColor: RevoiceColors.seed, brightness: brightness);
  return ThemeData(
    colorScheme: scheme,
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0.5,
      centerTitle: false,
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      elevation: 0,
      backgroundColor: scheme.surfaceContainerLowest,
      indicatorColor: scheme.primaryContainer,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
    ),
    cardTheme: CardThemeData(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating, showCloseIcon: true),
    sliderTheme: const SliderThemeData(trackHeight: 4),
  );
}

const List<FontFeature> kTabularFigures = [FontFeature.tabularFigures()];
