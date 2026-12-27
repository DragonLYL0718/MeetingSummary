import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';

/// Keep the same Wasm engines on desktop and mobile. No remote document, HTTP
/// server, web microphone, or credentials are involved in this isolated host.
class ModelHost {
  static Future<WebViewEnvironment>? _windows;
  static Future<WebViewEnvironment> _environment() async {
    final root = await getApplicationSupportDirectory();
    return WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(
        userDataFolder: '${root.path}/local-webview',
      ),
    );
  }

  HeadlessInAppWebView? _view;
  InAppWebViewController? _controller;
  bool _closed = false;

  Future<void> init(String script, void Function(String) onEvent) async {
    final loaded = Completer<void>();
    final environment = Platform.isWindows
        ? await (_windows ??= _environment())
        : null;
    if (_closed) throw StateError('Host closed');
    final view = _view = HeadlessInAppWebView(
      webViewEnvironment: environment,
      initialData: InAppWebViewInitialData(
        data: '''<!doctype html><html><head>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob:; worker-src blob:; connect-src 'none'">
</head><body></body></html>''',
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        allowFileAccess: false,
        allowContentAccess: false,
        javaScriptCanOpenWindowsAutomatically: false,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
        controller.addJavaScriptHandler(
          handlerName: 'modelResult',
          callback: (JavaScriptHandlerFunctionData data) {
            if (!_closed && data.args.isNotEmpty && data.args.first is String) {
              onEvent(data.args.first as String);
            }
            return null;
          },
        );
      },
      onLoadStop: (controller, url) {
        if (!loaded.isCompleted) loaded.complete();
      },
      onWebContentProcessDidTerminate: (controller) {
        if (!_closed) onEvent('{"failed":true}');
      },
    );
    await view.run();
    // A cold WebKit process can take over 15 seconds under memory pressure.
    // Capture continues independently and the controller bounds stop latency.
    await loaded.future.timeout(const Duration(seconds: 45));
    await _eval('''$script
globalThis.resultsDelivered = Promise.resolve();
globalThis.meeting = globalThis.createMeetingModel(function (text) {
  globalThis.resultsDelivered = globalThis.resultsDelivered.then(
    () => window.flutter_inappwebview.callHandler('modelResult', text));
});''');
  }

  Future<void> _eval(String source) async {
    if (_closed) throw StateError('Host closed');
    final result = await _controller!.evaluateJavascript(
      source: '$source; true;',
    );
    if (result != true && result != 1 && result != 'true') {
      throw StateError('Model host unavailable');
    }
  }

  Future<void> supply(String name, bool asset, Uint8List data) async {
    // Bound native message sizes instead of serializing an entire pack as one string.
    const chunk = 384 * 1024;
    for (int i = 0; i < data.length; i += chunk) {
      final bytes = Uint8List.sublistView(data, i, min(i + chunk, data.length));
      await _eval(
        'meeting.chunk(${jsonEncode(name)},$asset,${data.length},$i,"${base64Encode(bytes)}")',
      );
    }
  }

  Future<String> request(String message) async {
    if (_closed) throw StateError('Host closed');
    final result = await _controller!.callAsyncJavaScript(
      functionBody: '''
        const response = await globalThis.meeting.request(message);
        await globalThis.resultsDelivered;
        return response;
      ''',
      arguments: {'message': message},
    );
    if (result == null || result.error != null || result.value is! String) {
      throw StateError('Local inference failed');
    }
    return result.value as String;
  }

  Future<void> feed(Uint8List data) =>
      _eval('meeting.feed("${base64Encode(data)}")');

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    await _view?.dispose();
    _view = null;
    _controller = null;
  }
}
