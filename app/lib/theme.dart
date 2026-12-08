import 'package:flutter/material.dart';

/// Οπτική ταυτότητα εμπνευσμένη από instrument panels / παλμογράφους —
/// σκούρο φόντο, monospace για τις αριθμητικές τιμές, και συγκεκριμένα
/// χρώματα κατάστασης (Normal/Warning/Critical) που χρησιμοποιούνται με
/// συνέπεια σε όλη την εφαρμογή.
///
/// Σκόπιμα ΔΕΝ χρησιμοποιεί custom font package (π.χ. google_fonts) και
/// ΔΕΝ βασίζεται σε λιγότερο σταθερά theme sub-classes — μένει κοντά σε
/// βασικά, μακροχρόνια σταθερά Flutter APIs ώστε να μη ρισκάρουμε νέα
/// SDK-compatibility προβλήματα πάνω στο ήδη παλιό pinned setup.
class AppColors {
  AppColors._();

  static const background = Color(0xFF0B1220);
  static const surface = Color(0xFF141C2E);
  static const surfaceVariant = Color(0xFF1B2540);
  static const outline = Color(0xFF2A3652);

  static const textPrimary = Color(0xFFE7ECF5);
  static const textSecondary = Color(0xFF8C97AF);

  static const brand = Color(0xFF2DD4BF);

  static const statusNormal = Color(0xFF34D399);
  static const statusWarning = Color(0xFFF5A524);
  static const statusCritical = Color(0xFFF0576B);

  static const chartX = Color(0xFFF472B6);
  static const chartY = Color(0xFF818CF8);
  static const chartZ = Color(0xFF38BDF8);
}

ThemeData buildAppTheme() {
  final colorScheme = ColorScheme.fromSeed(
    seedColor: AppColors.brand,
    brightness: Brightness.dark,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: AppColors.background,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      foregroundColor: AppColors.textPrimary,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: AppColors.textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
      ),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: AppColors.textPrimary),
      bodyMedium: TextStyle(color: AppColors.textPrimary),
      bodySmall: TextStyle(color: AppColors.textSecondary),
      titleMedium: TextStyle(
        color: AppColors.textPrimary,
        fontWeight: FontWeight.w600,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.brand,
        foregroundColor: AppColors.background,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    dividerTheme: const DividerThemeData(color: AppColors.outline, space: 1),
  );
}
