import 'dart:async';
import 'dart:math' as math;


import 'package:flutter/foundation.dart';
// Flutter's current stable SDK marks this compatibility import deprecated.
// Keep Material widgets while the app's UI migration is staged.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

void main() async{
  WidgetsFlutterBinding.ensureInitialized();
  // 移动端强制竖屏，禁止横屏
  if (!kIsWeb) {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp, // 只允许正向竖屏
      // DeviceOrientation.portraitDown, // 如果需要倒立竖屏再打开
    ]);
  }
  MediaKit.ensureInitialized();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: '局域网即时通讯',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
        // iOS 更圆润一点
        cardTheme: CardThemeData(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(isIOS ? 16 : 12),
          ),
        ),
      ),
      home: const ChatPage(),
    );
  }
}
