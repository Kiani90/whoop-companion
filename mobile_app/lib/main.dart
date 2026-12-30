// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'ui/app_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const WhoopCompanionApp());
}

class WhoopCompanionApp extends StatelessWidget {
  const WhoopCompanionApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'WHOOP Companion',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xff9bf26b),
            brightness: Brightness.dark,
          ),
          scaffoldBackgroundColor: const Color(0xff101311),
          cardTheme: const CardThemeData(
            color: Color(0xff1a201c),
            margin: EdgeInsets.zero,
          ),
          useMaterial3: true,
        ),
        home: const AppShell(),
      );
}
