import 'dart:convert';
import 'dart:math';

import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import 'voice_installation.dart';
import 'voice_recovery_native.dart' if (dart.library.js_interop) 'voice_recovery_web.dart' as platform;

const _channel = MethodChannel('meeting_summary/voice_recovery');

bool get _apple =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS);

Future<String?> voiceBiometricName() async {
  if (!_apple) return null;
  try {
    return await _channel.invokeMethod<String>('biometry');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

Future<bool> voiceBiometricsAvailable() async => await voiceBiometricName() != null;

Future<T?> _biometric<T>(String operation, String scope, {String? code, String? reason}) async {
  if (!_apple) throw UnsupportedError('Biometric recovery unavailable');
  if (scope.isEmpty) throw ArgumentError('Missing recovery scope');
  return _channel.invokeMethod<T>(operation, {
    'scope': scope,
    'installation': await voiceInstallationId(),
    'code': ?code,
    'reason': ?reason,
  });
}

Future<bool> hasBiometricRecovery(String scope) async {
  if (!_apple) return false;
  try {
    return await _biometric<bool>('exists', scope) == true;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<void> saveBiometricRecovery(String scope, String recoveryCode) =>
    _biometric<void>('save', scope, code: recoveryCode, reason: tr('Protect voiceprint recovery on this device.'));

Future<String?> readBiometricRecovery(String scope) =>
    _biometric<String>('read', scope, reason: tr('Recover voiceprints on this device.'));

Future<void> deleteBiometricRecovery(String scope) async {
  if (_apple) await _biometric<void>('delete', scope);
}

Future<bool> voicePasskeyAvailable() => platform.available();

Uint8List _randomBytes() {
  final random = Random.secure();
  return Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
}

// This is a local wrapping key, independent of Firebase sign-in. Never transmit
// the assertion or PRF result. Only the credential ID and wrapped data may sync.
Future<({String credential, List<int> secret})> _passkey(String scope, [String? credential]) async {
  if (scope.isEmpty) throw ArgumentError('Missing recovery scope');
  if (credential != null && !RegExp(r'^[A-Za-z0-9_-]{1,1364}$').hasMatch(credential)) {
    throw const FormatException('Invalid passkey identifier');
  }
  final salt = const DartSha256().hashSync(utf8.encode('MeetingSummary voice recovery v1/$scope')).bytes;
  final response = await platform.request(
    salt: Uint8List.fromList(salt),
    challenge: _randomBytes(),
    user: credential == null ? _randomBytes() : null,
    displayName: tr('Encrypted voiceprint sync'),
    credential: credential == null ? null : base64Url.decode(base64Url.normalize(credential)),
  );
  final id = base64Url.encode(response.id).replaceAll('=', '');
  if (response.id.isEmpty || response.id.length > 1023 || (credential != null && id != credential)) {
    throw const FormatException('Unexpected passkey identifier');
  }
  final secret = response.secret;
  // Some providers only return the PRF output on a subsequent assertion.
  if (credential == null && secret == null) return _passkey(scope, id);
  if (secret == null || secret.length != 32) throw UnsupportedError('Passkey PRF unavailable');
  return (credential: id, secret: secret);
}

Future<({String credential, List<int> secret})> createVoicePasskey(String scope) => _passkey(scope);

Future<List<int>> openVoicePasskey(String scope, String credential) async => (await _passkey(scope, credential)).secret;
