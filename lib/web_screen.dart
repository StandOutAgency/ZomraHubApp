import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:zomrahub/services/firebase_messaging_service.dart';

class WebViewScreen extends StatefulWidget {
  final String url;

  const WebViewScreen({super.key, required this.url});

  @override
  State<WebViewScreen> createState() => _WebViewScreenState();
}

class _WebViewScreenState extends State<WebViewScreen> {
  static const String _authChannelName = 'AuthChannel';
  static const String _loginTriggerMessage = 'LOGIN_SUBMIT';

  // ✅ نفس الاسم الذي سنستعمله في React
  static const String _externalLinkChannelName = 'ExternalLinkChannel';

  late final WebViewController controller;
  final FirebaseMessagingService _messagingService = FirebaseMessagingService.instance();

  late final ValueListenable<String?> _tokenListenable;
  late final VoidCallback _tokenListener;

  bool _pageLoaded = false;
  bool _loginTriggered = false;
  String? _lastSentToken;

  @override
  void initState() {
    super.initState();

    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)

      ..addJavaScriptChannel(
        _authChannelName,
        onMessageReceived: (message) {
          if (message.message != _loginTriggerMessage) return;
          _loginTriggered = true;
          unawaited(_sendPendingTokenIfReady());
        },
      )

      // ✅ استقبل رابط واتساب وافتحه خارجيًا
      ..addJavaScriptChannel(
        _externalLinkChannelName,
        onMessageReceived: (message) async {
          final url = message.message.trim();
          debugPrint('ExternalLinkChannel received: $url');
          await _openExternal(url);
        },
      )

      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) async {
            final uri = Uri.tryParse(request.url);
            if (uri != null && _isWhatsAppLink(uri)) {
              await _openExternal(uri.toString());
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onPageFinished: (_) {
            _pageLoaded = true;
            unawaited(_injectLoginListener());
            unawaited(_sendPendingTokenIfReady());
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.url));

    _tokenListenable = _messagingService.tokenListenable;
    _tokenListener = () {
      final token = _tokenListenable.value;
      if (token == null || token.isEmpty) return;
      unawaited(_sendPendingTokenIfReady(token));
    };
    _tokenListenable.addListener(_tokenListener);
  }

  @override
  void dispose() {
    _tokenListenable.removeListener(_tokenListener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: WebViewWidget(controller: controller),
      ),
    );
  }

  Future<void> _openExternal(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      debugPrint('Invalid URL: $url');
      return;
    }

    // ✅ افتح خارج التطبيق (متصفح/تطبيق خارجي)
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);

    if (!ok) {
      // fallback بسيط للمحاولة
      debugPrint('launchUrl failed for: $url');
      await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
  }

  bool _isWhatsAppLink(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'whatsapp') {
      return true;
    }

    if (scheme != 'http' && scheme != 'https') {
      return false;
    }

    final host = uri.host.toLowerCase();
    if (host == 'wa.me' ||
        host == 'api.whatsapp.com' ||
        host == 'chat.whatsapp.com' ||
        host == 'whatsapp.com' ||
        host.endsWith('.whatsapp.com')) {
      return true;
    }

    return false;
  }

  Future<void> _sendPendingTokenIfReady([String? token]) async {
    if (!mounted || !_pageLoaded) return;
    if (!_loginTriggered) return;

    final resolvedToken = token ??
        _messagingService.currentToken ??
        await _messagingService.readPendingToken();
    if (resolvedToken == null || resolvedToken.isEmpty) return;
    if (resolvedToken == _lastSentToken) return;

    _lastSentToken = resolvedToken;
    await _sendTokenToWebView(resolvedToken);
  }

  Future<void> _sendTokenToWebView(String token) async {
    final payload = await _messagingService.buildWebViewTokenPayload(token);
    final jsonPayload = jsonEncode(payload);
    final jsPayload = jsonEncode(jsonPayload);
    await controller.runJavaScript('window.postMessage($jsPayload, "*");');
  }

  Future<void> _injectLoginListener() async {
    const script = r'''
(function() {
  if (window.__fcmLoginListenerInstalled) return;
  window.__fcmLoginListenerInstalled = true;

  function notifyLogin() {
    if (window.AuthChannel && window.AuthChannel.postMessage) {
      window.AuthChannel.postMessage('LOGIN_SUBMIT');
    }
  }

  document.addEventListener('submit', function(event) {
    try {
      var form = event.target;
      if (!form || !form.querySelector) return;
      var hasEmail = form.querySelector('input[type="email"], input[name*="email" i], input[id*="email" i]');
      var hasPassword = form.querySelector('input[type="password"], input[name*="password" i], input[id*="password" i]');
      if (hasEmail && hasPassword) {
        notifyLogin();
      }
    } catch (e) {}
  }, true);
})();
''';
    await controller.runJavaScript(script);
  }
}
