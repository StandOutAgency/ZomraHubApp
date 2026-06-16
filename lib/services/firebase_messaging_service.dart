import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zomrahub/services/local_notifications_service.dart';

class FirebaseMessagingService {
  // Private constructor for singleton pattern
  FirebaseMessagingService._internal();

  // Singleton instance
  static final FirebaseMessagingService _instance = FirebaseMessagingService._internal();

  // Factory constructor to provide singleton instance
  factory FirebaseMessagingService.instance() => _instance;

  // Reference to local notifications service for displaying notifications
  LocalNotificationsService? _localNotificationsService;

  // Supabase Edge Function endpoints
  static final Uri _registerEndpoint =
      Uri.parse('https://bjnoxltzuzigqalovrmk.supabase.co/functions/v1/fcm-token/register');
  static final Uri _removeEndpoint =
      Uri.parse('https://bjnoxltzuzigqalovrmk.supabase.co/functions/v1/fcm-token/remove');

  static const String _pendingFcmTokenStorageKey = 'pending_fcm_token';

  // Cached tokens
  String? _fcmToken;
  String? _accessToken;
  final ValueNotifier<String?> _tokenNotifier = ValueNotifier<String?>(null);

  ValueListenable<String?> get tokenListenable => _tokenNotifier;
  String? get currentToken => _fcmToken;

  /// Initialize Firebase Messaging and sets up all message listeners
  Future<void> init({required LocalNotificationsService localNotificationsService}) async {
    // Init local notifications service
    _localNotificationsService = localNotificationsService;

    // Request user permission for notifications FIRST (required on iOS/macOS)
    await _requestPermission();

    // Handle FCM token after permissions/registration
    await _handlePushNotificationsToken();

    // Register handler for background messages (app terminated)
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

    // Listen for messages when the app is in foreground
    FirebaseMessaging.onMessage.listen(_onForegroundMessage);

    // Listen for notification taps when the app is in background but not terminated
    FirebaseMessaging.onMessageOpenedApp.listen(_onMessageOpenedApp);

    // Check for initial message that opened the app from terminated state
    final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage != null) {
      _onMessageOpenedApp(initialMessage);
    }
  }

  /// Called when the Supabase access token changes (login/logout/refresh)
  Future<void> updateUserAccessToken(String? accessToken) async {
    _accessToken = accessToken;
  }

  /// Retrieves and manages the FCM token for push notifications
  Future<void> _handlePushNotificationsToken() async {
    print('=== FCM Token Debug Start ===');

    // Check APNs token first
    try {
      final apnsToken = await FirebaseMessaging.instance.getAPNSToken();
      print('APNs Token: $apnsToken');
    } catch (e) {
      print('APNs Token Error: $e');
    }

    // Try to get FCM token
    try {
      final fcmToken = await FirebaseMessaging.instance.getToken();
      _fcmToken = fcmToken;
      _tokenNotifier.value = fcmToken;
      final preview = _tokenPreview(fcmToken);
      print('FCM Token: $preview');
      print('FCM Token Full Length: ${fcmToken?.length}');

      if (fcmToken == null) {
        print('❌ FCM Token is NULL - this is the problem!');
      } else {
        await _cachePendingToken(fcmToken);
      }
    } catch (e) {
      print('❌ FCM Token Error: $e');
    }

    // Listen for token updates
    FirebaseMessaging.instance.onTokenRefresh.listen((fcmToken) async {
      _fcmToken = fcmToken;
      _tokenNotifier.value = fcmToken;
      print('🔄 Token Refresh: ${_tokenPreview(fcmToken)}');
      await _cachePendingToken(fcmToken);
    });

    print('=== FCM Token Debug End ===');
  }

  /// Polls for the APNs token (iOS/macOS) for a limited time.
  Future<String?> _waitForApnsToken({int timeoutMs = 8000, int intervalMs = 300}) async {
    final start = DateTime.now();
    while (DateTime.now().difference(start).inMilliseconds < timeoutMs) {
      try {
        final apns = await FirebaseMessaging.instance.getAPNSToken();
        if (apns != null && apns.isNotEmpty) {
          return apns;
        }
      } catch (_) {
        // Ignore and retry; may throw on platforms without APNs.
      }
      await Future.delayed(Duration(milliseconds: intervalMs));
    }
    return null;
  }

  String _tokenPreview(String? token) {
    if (token == null || token.isEmpty) {
      return 'null';
    }
    final end = token.length > 20 ? 20 : token.length;
    return '${token.substring(0, end)}...';
  }

  Future<void> _registerTokenWithBackend({required String authToken}) async {
    final token = _fcmToken;
    if (token == null) {
      print('Skipping backend registration: FCM token not ready');
      return;
    }

    try {
      final payload = await _buildRegisterPayload(token);
      final response = await http.post(
        _registerEndpoint,
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer $authToken',
          HttpHeaders.contentTypeHeader: 'application/json',
        },
        body: jsonEncode(payload),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        print('✅ FCM token registered successfully');
      } else {
        print(
            '❌ Failed to register FCM token (${response.statusCode}): ${response.body}');
      }
    } catch (e) {
      print('❌ Error registering FCM token: $e');
    }
  }

  Future<void> _removeTokenFromBackend({required String authToken}) async {
    final token = _fcmToken;
    if (token == null) {
      return;
    }

    try {
      final response = await http.post(
        _removeEndpoint,
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer $authToken',
          HttpHeaders.contentTypeHeader: 'application/json',
        },
        body: jsonEncode({'token': token}),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        print('✅ FCM token removed successfully');
      } else {
        print('❌ Failed to remove FCM token (${response.statusCode}): ${response.body}');
      }
    } catch (e) {
      print('❌ Error removing FCM token: $e');
    }
  }

  Future<Map<String, dynamic>> _buildRegisterPayload(String token) async {
    final deviceInfo = await _deviceInfo();
    String appVersion = 'unknown';
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      appVersion = packageInfo.version;
    } catch (e) {
      print('Failed to read app version: $e');
    }

    String deviceType = 'android';
    if (!kIsWeb && Platform.isIOS) {
      deviceType = 'ios';
    }

    return {
      'token': token,
      'device_type': deviceType,
      'device_info': {
        'model': deviceInfo['model'],
        'device_id': deviceInfo['device_id'],
        'osVersion': deviceInfo['osVersion'],
        'appVersion': appVersion,
      }
    };
  }

  Future<Map<String, dynamic>> buildWebViewTokenPayload(String token) async {
    final deviceInfo = await _deviceInfo();
    String appVersion = 'unknown';
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      appVersion = packageInfo.version;
    } catch (e) {
      print('Failed to read app version: $e');
    }

    String deviceType = 'android';
    if (!kIsWeb && Platform.isIOS) {
      deviceType = 'ios';
    }

    return {
      'type': 'FCM_TOKEN',
      'token': token,
      'deviceType': deviceType,
      'deviceInfo': {
        'model': deviceInfo['model'],
        'device_id': deviceInfo['device_id'],
        'osVersion': deviceInfo['osVersion'],
        'appVersion': appVersion,
      }
    };
  }

  Future<String?> readPendingToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_pendingFcmTokenStorageKey);
  }

  Future<void> _cachePendingToken(String token) async {
    if (token.isEmpty) {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pendingFcmTokenStorageKey, token);
  }

  Future<Map<String, dynamic>> _deviceInfo() async {
    final result = <String, dynamic>{
      'model': 'Unknown',
      'device_id': 'Unknown',
      'osVersion': kIsWeb ? 'Web' : Platform.operatingSystemVersion,
    };

    if (kIsWeb) {
      return result;
    }

    final plugin = DeviceInfoPlugin();

    try {
      if (Platform.isAndroid) {
        final android = await plugin.androidInfo;
        result['model'] = android.model ?? 'Android';
        result['device_id'] = android ?? 'Unknown';
      } else if (Platform.isIOS) {
        final ios = await plugin.iosInfo;
        result['model'] = ios.utsname.machine ?? ios.name ?? 'iPhone';
        result['device_id'] = ios.identifierForVendor ?? 'Unknown';
      }
    } catch (e) {
      print('Failed to collect device info: $e');
    }

    return result;
  }

  /// Requests notification permission from the user
  Future<void> _requestPermission() async {
    // Request permission for alerts, badges, and sounds
    final result = await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    // Log the user's permission decision
    print('User granted permission: ${result.authorizationStatus}');
  }

  /// Handles messages received while the app is in the foreground
  void _onForegroundMessage(RemoteMessage message) {
    print('Foreground message received: ${message.data.toString()}');
    final notificationData = message.notification;
    if (notificationData != null) {
      // Display a local notification using the service
      _localNotificationsService?.showNotification(
          notificationData.title, notificationData.body, message.data.toString());
    }
  }

  /// Handles notification taps when app is opened from the background or terminated state
  void _onMessageOpenedApp(RemoteMessage message) {
    print('Notification caused the app to open: ${message.data.toString()}');
    // TODO: Add navigation or specific handling based on message data
  }
}

/// Background message handler (must be top-level function or static)
/// Handles messages when the app is fully terminated
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  print('Background message received: ${message.data.toString()}');
}
