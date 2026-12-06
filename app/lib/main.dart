import 'package:material_ui/material_ui.dart';

import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Cam2WzdxApp());
}

class Cam2WzdxApp extends StatelessWidget {
  const Cam2WzdxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cam2WZDx',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F4C5C)),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}
