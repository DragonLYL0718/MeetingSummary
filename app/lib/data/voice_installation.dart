import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('meeting_summary/audio_decode');

/// Desktop app data can outlive a deleted bundle or extraction directory.
/// Other platforms use the local library and device storage as the boundary.
Future<String> voiceInstallationId() async {
  if (kIsWeb) return '';
  final platform = defaultTargetPlatform;
  if (platform != TargetPlatform.macOS && platform != TargetPlatform.windows) return '';
  final id = await _channel.invokeMethod<String>('installationId');
  if (id == null || id.trim().isEmpty) throw StateError('Missing installation identity');
  return '${platform.name}:$id';
}
