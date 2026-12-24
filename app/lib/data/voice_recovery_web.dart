import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

Future<bool> available() async {
  if (!web.window.isSecureContext) return false;
  final api = web.window.getProperty<JSObject?>('PublicKeyCredential'.toJS);
  if (api == null || !web.window.navigator.has('credentials')) return false;
  // Older browsers can support PRF without advertising client capabilities.
  if (!api.has('getClientCapabilities')) return true;
  try {
    final caps = await api.callMethod<JSPromise<JSObject>>('getClientCapabilities'.toJS).toDart;
    return caps.getProperty<JSBoolean?>('extension:prf'.toJS)?.toDart ?? true;
  } catch (_) {
    return false;
  }
}

Future<({Uint8List id, Uint8List? secret})> request({
  required Uint8List salt,
  required Uint8List challenge,
  required Uint8List? user,
  required String displayName,
  required Uint8List? credential,
}) async {
  final api = web.window.navigator.credentials;
  final extensions = web.AuthenticationExtensionsClientInputs(
    prf: web.AuthenticationExtensionsPRFInputs(eval: web.AuthenticationExtensionsPRFValues(first: salt.toJS)),
  );
  // Omit rpId so the browser binds every deployment to its exact host.
  final web.Credential? result;
  if (credential == null) {
    result = await api
        .create(
          web.CredentialCreationOptions(
            publicKey: web.PublicKeyCredentialCreationOptions(
              rp: web.PublicKeyCredentialRpEntity(name: 'MeetingSummary'),
              user: web.PublicKeyCredentialUserEntity(name: displayName, displayName: displayName, id: user!.toJS),
              challenge: challenge.toJS,
              pubKeyCredParams: [
                for (final alg in [-7, -257]) web.PublicKeyCredentialParameters(type: 'public-key', alg: alg),
              ].toJS,
              authenticatorSelection: web.AuthenticatorSelectionCriteria(
                residentKey: 'required',
                userVerification: 'required',
              ),
              extensions: extensions,
              timeout: 60000,
            ),
          ),
        )
        .toDart;
  } else {
    result = await api
        .get(
          web.CredentialRequestOptions(
            publicKey: web.PublicKeyCredentialRequestOptions(
              challenge: challenge.toJS,
              allowCredentials: [web.PublicKeyCredentialDescriptor(type: 'public-key', id: credential.toJS)].toJS,
              userVerification: 'required',
              extensions: extensions,
              timeout: 60000,
            ),
          ),
        )
        .toDart;
  }
  if (result == null || result.type != 'public-key') throw UnsupportedError('Passkey unavailable');
  final key = result as web.PublicKeyCredential;
  final prf = key.getClientExtensionResults().getProperty<JSObject?>('prf'.toJS);
  final values = prf?.getProperty<JSObject?>('results'.toJS);
  final first = values?.getProperty<JSArrayBuffer?>('first'.toJS);
  if (first == null && (credential != null || prf?.getProperty<JSBoolean?>('enabled'.toJS)?.toDart != true)) {
    throw UnsupportedError('Passkey PRF unavailable');
  }
  return (id: key.rawId.toDart.asUint8List(), secret: first?.toDart.asUint8List());
}
