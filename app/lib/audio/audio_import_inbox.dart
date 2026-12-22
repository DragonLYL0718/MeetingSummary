import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _channel = MethodChannel('meeting_summary/audio_decode');

/// The extension deposits a private file copy, never an import instruction or a library ID.
class SharedAudio {
  SharedAudio(this.id, this.file);

  final String id;
  final XFile file;

  Future<void> remove() => _channel.invokeMethod<void>('removeShared', id);
}

final sharedAudioProvider = FutureProvider.autoDispose<List<SharedAudio>>((ref) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return const [];
  final listener = AppLifecycleListener(onResume: ref.invalidateSelf);
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'sharedChanged' && ref.mounted) ref.invalidateSelf();
  });
  ref.onDispose(() {
    listener.dispose();
    _channel.setMethodCallHandler(null);
  });
  try {
    final items = await _channel.invokeListMethod<Object?>('listShared');
    return [
      for (final item in items ?? const [])
        if (item case {'id': String id, 'path': String path}) SharedAudio(id, XFile(path)),
    ];
  } on MissingPluginException {
    return const [];
  }
});
