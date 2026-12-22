import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import 'firebase_auth.dart';
import 'google_sign_in.dart' show firebaseJsVersion;

const authHost = 'localhost';

void preloadGoogle() {}

/// Serves a one-off page on localhost and opens it in the system browser, where the
/// Firebase pop-up runs; the page posts the result back to the same local server.
Future<Map<String, dynamic>?> googlePopup({required String apiKey, required String projectId, Future<void>? cancel}) async {
  final rnd = Random.secure();
  final token = List.generate(16, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  final result = Completer<Map<String, dynamic>?>();
  final servers = [await HttpServer.bind(InternetAddress.loopbackIPv4, 0)];
  final port = servers.first.port;
  try {
    servers.add(await HttpServer.bind(InternetAddress.loopbackIPv6, port));
  } catch (_) {}

  Future<void> handle(HttpRequest req) async {
    final res = req.response;
    if (req.method == 'GET' && req.uri.path == '/$token') {
      res.headers.contentType = ContentType.html;
      res.write(_page(apiKey, projectId, '/$token/done'));
    } else if (req.method == 'POST' && req.uri.path == '/$token/done') {
      final body = await utf8.decodeStream(req);
      if (!result.isCompleted) result.complete(jsonDecode(body) as Map<String, dynamic>);
      res.statusCode = HttpStatus.noContent;
    } else {
      res.statusCode = HttpStatus.notFound;
    }
    await res.close();
  }

  for (final s in servers) {
    s.listen(handle);
  }
  try {
    final url = Uri.parse('http://localhost:$port/$token');
    // Safari Services keeps the app's one-off localhost callback alive on iOS.
    final mode = Platform.isIOS ? LaunchMode.inAppBrowserView : LaunchMode.externalApplication;
    if (!await launchUrl(url, mode: mode)) {
      throw AuthException(tr('Could not open the browser'));
    }
    unawaited(cancel?.then((_) => result.isCompleted ? null : result.complete(null)));
    final session = await result.future.timeout(const Duration(minutes: 10), onTimeout: () => null);
    if (Platform.isIOS && session != null) await closeInAppWebView();
    return session;
  } finally {
    for (final s in servers) {
      unawaited(s.close(force: true));
    }
  }
}

String _page(String apiKey, String projectId, String done) {
  final cfg = jsonEncode({
    'apiKey': apiKey,
    'projectId': projectId,
    'done': done,
    'busy': tr('Finishing sign-in…'),
    'ok': tr('Signed in. You can close this page and go back to MeetingSummary.'),
  });
  final title = const HtmlEscape().convert(tr('Sign in to MeetingSummary'));
  final prompt = const HtmlEscape().convert(tr('Continue with your Google account. The session goes only to the MeetingSummary app on this device.'));
  final button = const HtmlEscape().convert(tr('Continue with Google'));
  return '''<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>$title</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;font:15px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",system-ui,sans-serif;background:#F3F7F9;color:#0F1C24}
main{max-width:360px;padding:24px;text-align:center}p{color:#4A5B66}button{font:inherit;font-weight:600;border:0;border-radius:999px;padding:12px 24px;background:#0090A9;color:#fff;cursor:pointer}button:disabled{opacity:.5}
@media(prefers-color-scheme:dark){body{background:#0B1216;color:#E6EEF2}p{color:#9FB1BB}}</style></head>
<body><main><h2>$title</h2><p id="m">$prompt</p><button id="b">$button</button></main>
<script type="module">
const cfg = $cfg;
const v = '$firebaseJsVersion';
const mods = Promise.all([import(`https://www.gstatic.com/firebasejs/\${v}/firebase-app.js`), import(`https://www.gstatic.com/firebasejs/\${v}/firebase-auth.js`)]);
const b = document.getElementById('b'), m = document.getElementById('m');
const send = (data) => fetch(cfg.done, {method: 'POST', body: JSON.stringify(data)});
b.onclick = async () => {
  b.disabled = true;
  try {
    const [{initializeApp}, A] = await mods;
    const app = initializeApp({apiKey: cfg.apiKey, authDomain: cfg.projectId + '.firebaseapp.com', projectId: cfg.projectId});
    const auth = A.initializeAuth(app, {persistence: A.inMemoryPersistence, popupRedirectResolver: A.browserPopupRedirectResolver});
    const u = (await A.signInWithPopup(auth, new A.GoogleAuthProvider())).user;
    m.textContent = cfg.busy;
    b.hidden = true;
    await send({uid: u.uid, email: u.email || '', refreshToken: u.refreshToken});
    m.textContent = cfg.ok;
  } catch (e) {
    const code = e.code || String(e);
    if (code === 'auth/popup-closed-by-user' || code === 'auth/cancelled-popup-request') { b.disabled = false; return; }
    m.textContent = code;
    send({error: code});
  }
};
</script></body></html>''';
}
