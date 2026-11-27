import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'auth_screens.dart';
import 'github_service.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: C.bg,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  appLang.value = await NativeBridge.getLang();
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: kAppTitle,
        theme: ThemeData(
          fontFamily: 'Tajawal',
          brightness: Brightness.dark,
          scaffoldBackgroundColor: C.bg,
          canvasColor: C.surface,
          colorScheme: const ColorScheme.dark(
            primary: C.accent,
            onPrimary: C.onAccent,
            surface: C.surface,
          ),
          snackBarTheme: SnackBarThemeData(
            backgroundColor: C.surface,
            contentTextStyle: const TextStyle(color: C.text),
            actionTextColor: C.accent,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: C.border),
            ),
          ),
        ),
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: child!,
        ),
        home: const AuthGate(),
      );
}
