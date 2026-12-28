// Creativeklux for Windows, Mac, iPhone/iPad and Android.
//
// The app runs app.creativeklux.com, so every feature and fix on the web is
// in the apps the moment it ships. Native extras: push notifications on
// phones, saving creatives to Photos/Downloads and the share sheet, camera
// and file upload, and on desktop a tray icon, a global shortcut
// (Ctrl/Cmd+Shift+K) and desktop notifications.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'native.dart';
import 'web_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (Ck.isMobile) {
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.white,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
    ));
  }

  await Notifier.init();
  await DesktopShell.init();
  await Push.init();

  runApp(const CreativekluxApp());
}

class CreativekluxApp extends StatelessWidget {
  const CreativekluxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Creativeklux',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1447E6), primary: const Color(0xFF1447E6)),
        useMaterial3: true,
      ),
      home: const WebShell(),
    );
  }
}
