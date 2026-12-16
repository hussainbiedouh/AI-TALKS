import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'theme.dart';

void main() {
  final themeMode = ValueNotifier<ThemeMode>(ThemeMode.dark);
  runApp(AiTalksApp(themeMode: themeMode));
}

class AiTalksApp extends StatelessWidget {
  const AiTalksApp({super.key, this.themeMode});

  /// Optional: hot reload does not re-run field initializers, so an instance
  /// built by an older version of this class can arrive with a null field.
  final ValueNotifier<ThemeMode>? themeMode;

  /// Dark keeps the app's original look when nothing was passed or saved.
  static final ValueNotifier<ThemeMode> _fallbackThemeMode =
      ValueNotifier<ThemeMode>(ThemeMode.dark);

  @override
  Widget build(BuildContext context) {
    final mode = themeMode ?? _fallbackThemeMode;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: mode,
      builder: (context, current, _) => MaterialApp(
        title: 'AI TALKS',
        debugShowCheckedModeBanner: false,
        theme: appTheme(Brightness.light),
        darkTheme: appTheme(Brightness.dark),
        themeMode: current,
        home: HomeScreen(themeMode: mode),
      ),
    );
  }
}
