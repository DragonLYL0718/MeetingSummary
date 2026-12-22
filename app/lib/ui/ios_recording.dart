import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../state/recording.dart';

/// A shortcut needs both an unlocked, foreground app and a mounted library navigator.
class IosRecording extends ConsumerStatefulWidget {
  const IosRecording({super.key, required this.child, required this.onStart});

  final Widget child;
  final void Function(BuildContext, WidgetRef) onStart;

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  ConsumerState<IosRecording> createState() => _IosRecordingState();
}

class _IosRecordingState extends ConsumerState<IosRecording> with WidgetsBindingObserver {
  static const _channel = MethodChannel('meeting_summary/recording_activity');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The previous library's handler is removed in dispose during the same frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'shortcut') await _takeShortcut();
      });
      unawaited(_takeShortcut());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_takeShortcut());
  }

  Future<void> _takeShortcut() async {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    final requested = await _call<bool>('takeShortcut');
    if (requested != true || !mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    if (!ref.read(recordingControllerProvider).active) widget.onStart(context, ref);
  }

  Future<T?> _call<T>(String method, [Map<String, Object>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (e) {
      // Live Activities are optional and must never interrupt capture.
      debugPrint('Recording activity: $e');
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Send transitions only. SwiftUI advances the timer without per-frame traffic.
    ref.listen(recordingControllerProvider.select((s) => s.status), (previous, status) {
      final visible = previous == RecStatus.recording || previous == RecStatus.paused;
      if (status == RecStatus.recording || status == RecStatus.paused) {
        final paused = status == RecStatus.paused;
        unawaited(_call<void>(visible ? 'update' : 'start', {
          'label': paused ? tr('Paused') : tr('Recording'),
          'elapsedMs': ref.read(recordingControllerProvider).elapsedMs,
          'paused': paused,
        }));
      } else if (visible) {
        unawaited(_call<void>('end'));
      }
    });
    return widget.child;
  }
}
