import 'dart:async';
import 'dart:ui' show AppExitType, AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../updates/download_stub.dart' if (dart.library.io) '../updates/download_io.dart';
import '../updates/release.dart';
import 'recording.dart';
import 'services.dart';
import 'summary_languages.dart';
import 'sync.dart';
import 'ui_language.dart';

export '../updates/release.dart' show UpdateRelease;

final updatesSupportedProvider = Provider<bool>((ref) => supportsAppUpdates);
final appUpdatesProvider = NotifierProvider<AppUpdates, AppUpdateState>(AppUpdates.new);

enum UpdatePhase {
  idle,
  checking,
  current,
  available,
  downloading,
  ready,
  installing,
  permission,
  started,
  busy,
  failed,
}

class AppUpdateState {
  const AppUpdateState({
    this.version = '',
    this.automatic = true,
    this.phase = UpdatePhase.idle,
    this.release,
    this.received = 0,
    this.error = '',
  });

  final String version, error;
  final bool automatic;
  final UpdatePhase phase;
  final UpdateRelease? release;
  final int received;

  AppUpdateState withPreference(bool enabled, [String? problem]) => AppUpdateState(
    version: version,
    automatic: enabled,
    phase: phase,
    release: release,
    received: received,
    error: problem ?? error,
  );
}

class AppUpdates extends Notifier<AppUpdateState> {
  static const _channel = MethodChannel('meeting_summary/updates');
  static const _enabled = 'updates_auto_check';
  static const _lastCheck = 'updates_last_check';
  http.Client? _client;
  InstalledVersion? _current;
  String? _path;

  UpdateTarget get _target =>
      defaultTargetPlatform == TargetPlatform.android ? UpdateTarget.android : UpdateTarget.windows;

  @override
  AppUpdateState build() {
    if (!ref.watch(updatesSupportedProvider)) return const AppUpdateState(automatic: false);
    ref.onDispose(() => _client?.close());
    unawaited(_loadVersion());
    return AppUpdateState(automatic: ref.read(settingsStoreProvider).prefs.getBool(_enabled) ?? true);
  }

  Future<void> _loadVersion() async {
    try {
      final version = await installedVersion();
      if (!ref.mounted) return;
      _current = version;
      if (state.phase == UpdatePhase.idle) _show(UpdatePhase.idle);
    } catch (_) {
      // A manual check retries the native lookup and surfaces errors.
    }
  }

  @protected
  Future<InstalledVersion> installedVersion() async {
    final data = await _channel.invokeMapMethod<String, dynamic>('currentVersion');
    return (version: data!['version'] as String, build: data['build'] as int);
  }

  void _show(UpdatePhase phase, {UpdateRelease? release, int received = 0, String error = ''}) {
    state = AppUpdateState(
      phase: phase,
      automatic: state.automatic,
      version: _current?.version ?? state.version,
      release: release,
      received: received,
      error: error,
    );
  }

  Future<void> setAutomatic(bool value) async {
    final old = state.automatic;
    state = state.withPreference(value);
    try {
      if (await ref.read(settingsStoreProvider).prefs.setBool(_enabled, value)) return;
    } catch (_) {
      // Report a failed persistence attempt without interrupting a download.
    }
    if (ref.mounted && state.automatic == value) {
      state = state.withPreference(old, tr('Could not save the update preference.'));
    }
  }

  @protected
  bool get busy =>
      ref.read(recordingControllerProvider).active ||
      ref.read(jobsProvider).busy ||
      ref.read(summaryLanguagesProvider).busy ||
      ref.read(syncProvider).syncing ||
      ref.read(uiLangProvider).busy;

  /// Startup checks are silent on failure, and never start a download.
  Future<bool> remindIfDue() async {
    if (!state.automatic || state.phase != UpdatePhase.idle) return false;
    final prefs = ref.read(settingsStoreProvider).prefs;
    final elapsed = DateTime.now().millisecondsSinceEpoch - (prefs.getInt(_lastCheck) ?? 0);
    if (elapsed >= 0 && elapsed < const Duration(days: 1).inMilliseconds) return false;
    await _check(automatic: true);
    return ref.mounted && state.automatic && state.phase == UpdatePhase.available && !busy;
  }

  Future<void> check() => _check(automatic: false);

  @protected
  Future<UpdateRelease?> findRelease(http.Client client, InstalledVersion version) =>
      latestRelease(client, _target, version);

  Future<void> _check({required bool automatic}) async {
    if (_client != null || state.phase == UpdatePhase.installing || !ref.read(updatesSupportedProvider)) return;
    final client = _client = http.Client();
    _path = null;
    _show(UpdatePhase.checking);
    try {
      final current = _current ??= await installedVersion();
      if (!ref.mounted) return;
      final release = await findRelease(client, current);
      if (!ref.mounted) return;
      try {
        await ref.read(settingsStoreProvider).prefs.setInt(_lastCheck, DateTime.now().millisecondsSinceEpoch);
      } catch (_) {
        // A retry on next launch is harmless.
      }
      if (!ref.mounted) return;
      if (automatic && !state.automatic) {
        _show(UpdatePhase.idle);
        return;
      }
      _show(release == null ? UpdatePhase.current : UpdatePhase.available, release: release);
    } catch (e) {
      if (ref.mounted) {
        if (automatic) {
          _show(UpdatePhase.idle);
        } else {
          _show(
            UpdatePhase.failed,
            error: e is FormatException ? _verificationError : tr('Could not check for updates. Try again later.'),
          );
        }
      }
    } finally {
      client.close();
      if (_client == client) _client = null;
    }
  }

  String get _verificationError => tr('The update could not be verified. Installation was stopped.');

  @protected
  Future<String> fetchInstaller(http.Client client, UpdateRelease release, bool Function(int) progress) =>
      downloadUpdate(client, release, _target, progress);

  Future<void> download() async {
    final release = state.release;
    if (state.phase != UpdatePhase.available || release == null || _client != null) return;
    final client = _client = http.Client();
    bool active() => ref.mounted && _client == client;
    _show(UpdatePhase.downloading, release: release);
    try {
      final path = await fetchInstaller(client, release, (received) {
        if (!active()) return false;
        if (received == release.bytes || received - state.received >= 256 * 1024) {
          _show(UpdatePhase.downloading, release: release, received: received);
        }
        return true;
      });
      if (!active()) return;
      _path = path;
      _show(UpdatePhase.ready, release: release);
    } catch (e) {
      if (active()) {
        _show(
          UpdatePhase.failed,
          error: e is FormatException
              ? _verificationError
              : tr('Could not download the update. Check your connection and try again.'),
        );
      }
      return;
    } finally {
      client.close();
      if (_client == client) _client = null;
    }
    await install();
  }

  void cancel() {
    if (state.phase != UpdatePhase.downloading) return;
    final client = _client;
    _client = null;
    client?.close();
    _show(UpdatePhase.available, release: state.release);
  }

  void later() {
    if (state.phase == UpdatePhase.installing || _client != null) return;
    _path = null;
    _show(UpdatePhase.idle);
  }

  @protected
  Future<String?> launchInstaller(UpdateRelease release, String path) => _channel.invokeMethod<String>('install', {
    'path': path,
    'sha256': release.sha256,
    'version': release.version,
    'build': release.build,
  });

  Future<void> install() async {
    final release = state.release;
    final path = _path;
    if (release == null || path == null || state.phase == UpdatePhase.installing) return;
    if (busy || ServicesBinding.instance.lifecycleState == AppLifecycleState.paused) {
      _show(UpdatePhase.busy, release: release);
      return;
    }
    _show(UpdatePhase.installing, release: release);
    try {
      final result = await launchInstaller(release, path);
      if (!ref.mounted) return;
      if (result == 'permission') {
        _show(UpdatePhase.permission, release: release);
      } else if (result == 'started') {
        if (_target == UpdateTarget.windows) await ServicesBinding.instance.exitApplication(AppExitType.required);
        if (ref.mounted) _show(UpdatePhase.started, release: release);
      } else {
        throw StateError('Unexpected installer response');
      }
    } catch (e) {
      if (!ref.mounted) return;
      _show(
        UpdatePhase.failed,
        error: e is PlatformException && e.code == 'signature'
            ? tr(
                'This installation uses a different signing key. Back up local recordings before switching to the official app.',
              )
            : tr('Could not start the installer. Try again.'),
      );
    }
  }
}
