import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:zomrahub/firebase_options.dart';
import 'package:zomrahub/services/firebase_messaging_service.dart';
import 'package:zomrahub/services/local_notifications_service.dart';
import 'package:zomrahub/web_screen.dart';


void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  final localNotificationsService = LocalNotificationsService.instance();
  await localNotificationsService.init();

  final firebaseMessagingService = FirebaseMessagingService.instance();
  firebaseMessagingService.init(localNotificationsService: localNotificationsService);

  runApp(const MainApp());
}

class MainApp extends StatelessWidget {
  const MainApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'WebView App',
      theme: ThemeData(colorScheme: ColorScheme.fromSwatch(primarySwatch: Colors.blue).copyWith(background: Colors.white)),
      home: const WebViewScreen(url: 'https://earnest-mochi-890a73.netlify.app/'),
    );
  }
} 