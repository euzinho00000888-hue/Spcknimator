import 'package:flutter/material.dart';

import 'screens/home.dart';
import 'settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppSettings.instance.load();
  runApp(const SpcknimatorApp());
}

class SpcknimatorApp extends StatelessWidget {
  const SpcknimatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Spcknimator',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFFFF4D8D),
      ),
      home: const HomeScreen(),
    );
  }
}
