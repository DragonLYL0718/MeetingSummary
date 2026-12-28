import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

typedef InstalledVersion = ({String version, int build});

const _repository = 'DragonLYL0718/MeetingSummary';
const updatePublicKey = String.fromEnvironment('MEETING_UPDATE_PUBLIC_KEY');

enum UpdateTarget {
  android('MeetingSummary.apk'),
  windows('MeetingSummary-Setup-x64.exe');

  const UpdateTarget(this.filename);
  final String filename;
}

class UpdateRelease {
  const UpdateRelease({
    required this.version,
    required this.build,
    required this.notes,
    required this.bytes,
    required this.sha256,
  });

  final String version, notes, sha256;
  final int build, bytes;

  Uri downloadUrl(UpdateTarget target) => _asset(version, target.filename);
}

Uri _asset(String version, String filename) =>
    Uri.https('github.com', '/$_repository/releases/download/v$version/$filename');

bool _validVersion(String value) =>
    RegExp(r'^(0|[1-9][0-9]{0,4})(\.(0|[1-9][0-9]{0,4})){2}$').hasMatch(value) &&
    value.split('.').every((s) => int.parse(s) <= 65535);

int _compare(String a, String b) {
  final left = a.split('.');
  final right = b.split('.');
  for (var i = 0; i < 3; i++) {
    final order = int.parse(left[i]).compareTo(int.parse(right[i]));
    if (order != 0) return order;
  }
  return 0;
}

Future<Map<String, dynamic>?> _fetch(http.Client client, Uri url, {bool allowMissing = false}) async {
  final response = await client.send(http.Request('GET', url)).timeout(const Duration(seconds: 15));
  if (response.statusCode == 404 && allowMissing) return null;
  if (response.statusCode != 200) throw http.ClientException('Release unavailable', url);
  final data = <int>[];
  await for (final chunk in response.stream.timeout(const Duration(seconds: 15))) {
    if (data.length + chunk.length > 128 * 1024) throw const FormatException();
    data.addAll(chunk);
  }
  return jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
}

/// Only the signed manifest can authorize an installer. The discovery API
/// selects a stable tag, never an arbitrary URL or executable name.
Future<UpdateRelease?> latestRelease(
  http.Client client,
  UpdateTarget target,
  InstalledVersion current, {
  String publicKey = updatePublicKey,
}) async {
  final latest = await _fetch(
    client,
    Uri.https('api.github.com', '/repos/$_repository/releases/latest'),
    allowMissing: true,
  );
  if (latest == null) return null;
  final tag = latest['tag_name'];
  if (latest['prerelease'] != false ||
      latest['draft'] != false ||
      tag is! String ||
      !tag.startsWith('v') ||
      !_validVersion(tag.substring(1)) ||
      !_validVersion(current.version)) {
    throw const FormatException();
  }
  final version = tag.substring(1);
  if (_compare(version, current.version) <= 0) return null;
  final envelope = await _fetch(client, _asset(version, 'updates.json'));
  try {
    final payload = base64Decode(envelope!['payload'] as String);
    final key = base64Decode(publicKey);
    final signature = base64Decode(envelope['signature'] as String);
    if (key.length != 32 ||
        signature.length != 64 ||
        !await Ed25519().verify(
          payload,
          signature: Signature(signature, publicKey: SimplePublicKey(key, type: KeyPairType.ed25519)),
        )) {
      throw const FormatException();
    }
    final data = jsonDecode(utf8.decode(payload));
    final build = data['build'] as int;
    final notes = data['notes'] as String;
    final asset = data['assets'][target.filename];
    final bytes = asset['bytes'] as int;
    final digest = asset['sha256'] as String;
    if (data['repository'] != _repository ||
        data['version'] != version ||
        build <= current.build ||
        build > 65535 ||
        notes.length > 8000 ||
        bytes <= 0 ||
        bytes > 1024 * 1024 * 1024 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
      throw const FormatException();
    }
    return UpdateRelease(version: version, build: build, notes: notes, bytes: bytes, sha256: digest);
  } catch (_) {
    throw const FormatException('Invalid signed release');
  }
}
