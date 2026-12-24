import 'package:flutter/services.dart';

const _channel = MethodChannel('meeting_summary/voice_recovery');
// Native builds must be signed for the operator's own webcredentials domain.
const _rp = String.fromEnvironment('VOICE_PASSKEY_RP_ID');

Future<bool> available() async {
  if (_rp.isEmpty) return false;
  try {
    return await _channel.invokeMethod<bool>('passkeys') == true;
  } on PlatformException {
    return false;
  } on MissingPluginException {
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
  if (_rp.isEmpty) throw UnsupportedError('Missing passkey domain');
  final response = await _channel.invokeMapMethod<String, Uint8List>('passkey', {
    'rp': _rp,
    'salt': salt,
    'challenge': challenge,
    'user': ?user,
    'name': displayName,
    'credential': ?credential,
  });
  final id = response?['id'];
  if (id == null) throw UnsupportedError('Passkey PRF unavailable');
  return (id: id, secret: response?['secret']);
}
