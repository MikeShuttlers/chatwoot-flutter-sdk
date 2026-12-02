import 'dart:convert';
import 'dart:io';

import 'package:chatwoot_flutter_sdk/chatwoot_sdk.dart';
import 'package:chatwoot_flutter_sdk/ui/webview_widget/network_logging.dart';
import 'package:chatwoot_flutter_sdk/ui/webview_widget/utils.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart' as webview_flutter_android;
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

///Chatwoot webview widget
/// {@category FlutterClientSdk}
class Webview extends StatefulWidget {
  /// Url for Chatwoot widget in webview
  late final String widgetUrl;

  /// Base URL for Chatwoot instance
  late final String baseUrl;

  /// Chatwoot user & locale initialisation script
  late final String injectedJavaScript;

  /// See [ChatwootWidget.closeWidget]
  final void Function()? closeWidget;

  /// See [ChatwootWidget.onAttachFile]
  final Future<List<String>> Function()? onAttachFile;

  /// See [ChatwootWidget.onLoadStarted]
  final void Function()? onLoadStarted;

  /// See [ChatwootWidget.onLoadProgress]
  final void Function(int)? onLoadProgress;

  /// See [ChatwootWidget.onLoadCompleted]
  final void Function()? onLoadCompleted;

  /// Whether to show the close button in the chat widget
  final bool showCloseButton;

  /// See [ChatwootWidget.onNetworkEvent]
  final void Function(ChatwootNetworkEvent)? onNetworkEvent;

  Webview(
      {Key? key,
      required String websiteToken,
      required String baseUrl,
      ChatwootUser? user,
      String locale = "en",
      customAttributes,
      this.closeWidget,
      this.onAttachFile,
      this.onLoadStarted,
      this.onLoadProgress,
      this.onLoadCompleted,
      this.onNetworkEvent,
      this.showCloseButton = false})
      : super(key: key) {
    this.baseUrl = baseUrl;
    widgetUrl = "${baseUrl}/widget?website_token=${websiteToken}&locale=${locale}";

    injectedJavaScript = generateScripts(user: user, locale: locale, customAttributes: customAttributes);
  }

  @override
  _WebviewState createState() => _WebviewState();
}

class _WebviewState extends State<Webview> {
  WebViewController? _controller;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      String webviewUrl = widget.widgetUrl;
      final cwCookie = await StoreHelper.getCookie();
      if (cwCookie.isNotEmpty) {
        webviewUrl = "${webviewUrl}&cw_conversation=${cwCookie}";
      }
      setState(() {
        _controller = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.unrestricted)
          ..setBackgroundColor(Colors.white)
          ..setNavigationDelegate(
            NavigationDelegate(
              onProgress: (int progress) {
                // Update loading bar.
                widget.onLoadProgress?.call(progress);
              },
              onPageStarted: (String url) {
                print('onPageStarted Chatwoot Url $url');
                // Wrap fetch/XHR/WebSocket as early as possible. The script is
                // self-guarding, so re-injecting on a later navigation is safe.
                if (widget.onNetworkEvent != null) {
                  _controller?.runJavaScript(kNetworkLoggingScript);
                }
                widget.onLoadStarted?.call();
              },
              onPageFinished: (String url) async {
                print('onPageFinished Chatwoot Url $url');
                widget.onLoadCompleted?.call();
              },
              onWebResourceError: (WebResourceError error) {},
              onNavigationRequest: (NavigationRequest request) {
                // Allow all navigation within the webview to keep everything contained
                return NavigationDecision.navigate;
              },
            ),
          )
          ..addJavaScriptChannel("ReactNativeWebView", onMessageReceived: (JavaScriptMessage jsMessage) {
            debugPrint("Chatwoot message received: ${jsMessage.message}");
            final message = getMessage(jsMessage.message);
            if (isJsonString(message)) {
              final parsedMessage = jsonDecode(message);
              final eventType = parsedMessage["event"];
              final type = parsedMessage["type"];
              if (eventType == 'loaded') {
                final authToken = parsedMessage["config"]["authToken"];
                StoreHelper.storeCookie(authToken);
                _controller?.runJavaScript(widget.injectedJavaScript);
              }
              if (type == 'close-widget' && widget.showCloseButton) {
                widget.closeWidget?.call();
              }
            }
          })
          ..loadRequest(Uri.parse(webviewUrl));

        // Registered after construction but before the first frame paints.
        // Chatwoot's own console output flows through here too, so anything
        // that is not one of our tagged lines is ignored by tryParse.
        final onNetworkEvent = widget.onNetworkEvent;
        if (onNetworkEvent != null) {
          _controller!.setOnConsoleMessage((JavaScriptConsoleMessage consoleMessage) {
            final event = ChatwootNetworkEvent.tryParse(consoleMessage.message);
            if (event != null) onNetworkEvent(event);
          });
        }

        // Platform-specific configurations
        if (Platform.isAndroid && widget.onAttachFile != null) {
          final androidController = _controller!.platform as webview_flutter_android.AndroidWebViewController;
          androidController.setOnShowFileSelector((_) => widget.onAttachFile!.call());
        }

        if (Platform.isIOS) {
          // iOS-specific configuration for better Chatwoot WebView compatibility
          final wkWebViewController = _controller!.platform as WebKitWebViewController;

          // Set user agent to ensure proper Chatwoot rendering
          wkWebViewController.setUserAgent(
              'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1 ChatwootFlutterSDK/0.1.0');
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return _controller != null ? WebViewWidget(controller: _controller!) : SizedBox();
  }
}
