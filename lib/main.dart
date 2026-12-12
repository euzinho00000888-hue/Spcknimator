import 'package:flutter/material.dart';

import 'screens/home.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
