import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'models/user_profile.dart';
import 'screens/home_shell.dart';
import 'screens/login_screen.dart';
import 'services/agenda_reminder_service.dart';
import 'services/api_service.dart';
import 'services/storage_service.dart';
import 'services/telephony_service.dart';
import 'services/theme_service.dart';

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize theme mode from preferences
  final themeService = ThemeService();
  await themeService.init();

  // Dark status bar and navigation bar styling as default fallback
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0F172A),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  // Check persistent session
  final storage = StorageService();
  final token = await storage.getToken();
  final user = await storage.getUserProfile();

  ApiService().onSessionExpired = () async {
    AgendaReminderService().stopListening();
    TelephonyService().stopPushToDialListener();
    TelephonyService().clearCaches();
    await TelephonyService().clearCallState();
    appNavigatorKey.currentState?.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  };

  runApp(TextoraDialerApp(initialUser: token != null ? user : null));
}

class TextoraDialerApp extends StatelessWidget {
  final UserProfile? initialUser;

  const TextoraDialerApp({super.key, this.initialUser});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService().themeModeNotifier,
      builder: (context, currentMode, _) {
        return MaterialApp(
          navigatorKey: appNavigatorKey,
          title: 'Textora Dialer',
          debugShowCheckedModeBanner: false,
          themeMode: currentMode,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          home: initialUser != null
              ? HomeShell(user: initialUser!)
              : const LoginScreen(),
        );
      },
    );
  }
}
