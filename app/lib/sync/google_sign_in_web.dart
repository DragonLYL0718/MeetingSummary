import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'google_sign_in.dart' show firebaseJsVersion;

@JS('msGoogleSignIn')
external JSPromise<JSString> _signIn(JSString version, JSString apiKey, JSString projectId);

@JS('msGooglePreload')
external void _preload(JSString version);

String get authHost => web.window.location.hostname;

/// Loads the Firebase scripts early so the pop-up opens straight from the click.
void preloadGoogle() => _preload(firebaseJsVersion.toJS);

Future<Map<String, dynamic>?> googlePopup({required String apiKey, required String projectId, Future<void>? cancel}) async {
  final r = await _signIn(firebaseJsVersion.toJS, apiKey.toJS, projectId.toJS).toDart;
  return jsonDecode(r.toDart) as Map<String, dynamic>;
}
