import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:zomrahub/firebase_options.dart';
import 'package:zomrahub/services/local_notifications_service.dart';

typedef TokenListener = void Function(String token);

class FirebaseMessagingService {
  // Private constructor for singleton pattern
  FirebaseMessagingService._internal();

  // Singleton instance
  static final FirebaseMessagingService _instance = FirebaseMessagingService._internal();

  // Factory constructor to provide singleton instance
  factory FirebaseMessagingService.instance() => _instance;

  // Reference to local notifications service for displaying notifications
  LocalNotificationsService? _localNotificationsService;

  // Cache the current token and keep listeners notified for WebView bridge
  String? _currentToken;
  final List<TokenListener> _tokenListeners = [];

  String? get currentToken => _currentToken;

  void addTokenListener(TokenListener listener) {
    _tokenListeners.add(listener);
    final token = _currentToken;
    if (token != null) {
      listener(token);
    }
  }

  void removeTokenListener(TokenListener listener) {
    _tokenListeners.remove(listener);
  }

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

  /// Retrieves and manages the FCM token for push notifications
  Future<void> _handlePushNotificationsToken() async {
    print('=== FCM Token Debug Start ===');

    // Check APNs token first
    try {
      final apnsToken = await _waitForApnsToken();
      if (apnsToken != null) {
        print('APNs Token: $apnsToken');
      } else {
        print('APNs Token not available yet');
      }
    } catch (e) {
      print('APNs Token Error: $e');
    }

    // Try to get FCM token
    try {
      final fcmToken = await FirebaseMessaging.instance.getToken();
      if (fcmToken != null) {
        _currentToken = fcmToken;
        print('FCM Token: ${fcmToken.substring(0, 20)}...');
        print('FCM Token Full Length: ${fcmToken.length}');
        _notifyTokenListeners(fcmToken);
      } else {
        print('❌ FCM Token is NULL - this is the problem!');
      }
    } catch (e) {
      print('❌ FCM Token Error: $e');
    }

    // Listen for token updates
    FirebaseMessaging.instance.onTokenRefresh.listen((fcmToken) {
      _currentToken = fcmToken;
      print('🔄 Token Refresh: ${fcmToken.substring(0, 20)}...');
      _notifyTokenListeners(fcmToken);
    });

    print('=== FCM Token Debug End ===');
  }

  void _notifyTokenListeners(String token) {
    for (final listener in List.of(_tokenListeners)) {
      try {
        listener(token);
      } catch (e) {
        print('Error notifying token listener: $e');
      }
    }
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
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  print('Background message received: ${message.data.toString()}');
}
