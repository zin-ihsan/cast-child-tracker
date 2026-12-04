import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';

import 'splash_screen.dart';
import 'onboarding_screen.dart';
import 'connect_bluetooth.dart';
import 'live_monitoring.dart';
import 'history_screen.dart';
import 'map_screen.dart';

import 'services/notification_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp();
  await NotificationService.init();

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
    ),
  );

  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Child Safety Tracker',

      debugShowCheckedModeBanner: false,

      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFFF7BAC),
          brightness: Brightness.light,
        ),

        scaffoldBackgroundColor: const Color(0xFFF7F8FC),

        useMaterial3: true,

        fontFamily: 'Roboto',
      ),

      initialRoute: '/',

      routes: {
        '/': (context) => const SplashScreen(),

        '/onboarding': (context) => const OnboardingScreen(),

        '/connect': (context) => const ConnectBluetoothScreen(),

        '/home': (context) => const HomeScreen(),

        '/history': (context) => const HistoryScreen(),

        '/map': (context) {
          final args =
              ModalRoute.of(context)?.settings.arguments
                  as Map<String, dynamic>?;

          return MapScreen(
            latitude: args?['latitude'],
            longitude: args?['longitude'],
          );
        },
      },
    );
  }
}
