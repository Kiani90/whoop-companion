// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'ui/app_shell.dart';
import 'ui/theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const WhoopCompanionApp());
}

class WhoopCompanionApp extends StatelessWidget {
  const WhoopCompanionApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'OpenStrap Pulse Companion',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark,
        home: const AppShell(),
      );
}
