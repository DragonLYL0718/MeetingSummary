import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/app_updates.dart';
import 'package:meeting_summary/updates/download_io.dart';
import 'package:meeting_summary/updates/release.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _current = (version: '1.9.0', build: 7);
final _release = UpdateRelease(
  version: '1.10.0',
  build: 8,
  notes: 'Synthetic update',
  bytes: 3,
  sha256: sha256.convert(utf8.encode('abc')).toString(),
);

class _Controller extends AppUpdates {
  bool blocked = false;
  int checks = 0, installs = 0, downloads = 0;
  Completer<String>? pending;
  String? result = 'permission';
  Object? problem;

  @override
  bool get busy => blocked;

  @override
  Future<InstalledVersion> installedVersion() async => _current;

  @override
  Future<UpdateRelease?> findRelease(http.Client client, InstalledVersion version) async {
    checks++;
    if (problem != null) throw problem!;
    return _release;
  }

  @override
  Future<String> fetchInstaller(http.Client client, UpdateRelease release, bool Function(int) progress) {
    downloads++;
    progress(3);
    return pending?.future ?? Future.value('verified.apk');
  }

  @override
  Future<String?> launchInstaller(UpdateRelease release, String path) async {
    expect(path, 'verified.apk');
    installs++;
    if (problem != null) throw problem!;
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SimpleKeyPair keyPair;
  late String pin;
  final signer = Ed25519();
  setUpAll(() async {
    keyPair = await signer.newKeyPair();
    pin = base64Encode((await keyPair.extractPublicKey()).bytes);
  });

  Future<UpdateRelease?> lookup({
    UpdateTarget target = UpdateTarget.android,
    String? key,
    String tag = 'v1.10.0',
    int build = 8,
    String version = '1.10.0',
    bool corrupt = false,
    bool missing = false,
  }) async {
    final bytes = utf8.encode(
      jsonEncode({
        'repository': 'DragonLYL0718/MeetingSummary',
        'version': version,
        'build': build,
        'notes': _release.notes,
        'assets': {
          'MeetingSummary.apk': {'bytes': 3, 'sha256': _release.sha256},
          'MeetingSummary-Setup-x64.exe': {'bytes': 5, 'sha256': 'a' * 64},
        },
      }),
    );
    final signature = await signer.sign(bytes, keyPair: keyPair);
    final client = MockClient((request) async {
      if (request.url.host == 'api.github.com') {
        if (missing) return http.Response('', 404);
        return http.Response(jsonEncode({'tag_name': tag, 'draft': false, 'prerelease': false}), 200);
      }
      expect(
        request.url.toString(),
        'https://github.com/DragonLYL0718/MeetingSummary/releases/download/$tag/updates.json',
      );
      return http.Response(
        jsonEncode({
          'payload': base64Encode([...bytes, if (corrupt) 32]),
          'signature': base64Encode(signature.bytes),
        }),
        200,
      );
    });
    return latestRelease(client, target, _current, publicKey: key ?? pin);
  }

  test('compares numeric versions, selects only the native asset and handles the first release', () async {
    expect((await lookup())!.bytes, 3);
    final win = await lookup(target: UpdateTarget.windows);
    expect(win!.bytes, 5);
    expect(
      win.downloadUrl(UpdateTarget.windows).path,
      '/DragonLYL0718/MeetingSummary/releases/download/v1.10.0/MeetingSummary-Setup-x64.exe',
    );
    expect(await lookup(tag: 'v1.8.1'), isNull);
    expect(await lookup(tag: 'v1.9.0'), isNull);
    expect(await lookup(missing: true), isNull);
  });

  test('rejects invalid tags, missing or incorrect keys, edited content and replayed builds', () async {
    await expectLater(lookup(tag: 'v1.10.0-beta'), throwsFormatException);
    await expectLater(lookup(tag: 'v1.10.0/../other'), throwsFormatException);
    await expectLater(lookup(key: ''), throwsFormatException);
    await expectLater(lookup(key: base64Encode(List.filled(32, 1))), throwsFormatException);
    await expectLater(lookup(corrupt: true), throwsFormatException);
    await expectLater(lookup(build: 7), throwsFormatException);
    await expectLater(lookup(version: '1.11.0'), throwsFormatException);
  });

  test('streams to a temporary file and discards cancelled, oversized or corrupted downloads', () async {
    final dir = await Directory.systemTemp.createTemp('ms-download-');
    addTearDown(() => dir.delete(recursive: true));
    Future<String> fetch(String data, {bool cancel = false}) => downloadUpdate(
      MockClient((r) async {
        expect(r.url.path, '/DragonLYL0718/MeetingSummary/releases/download/v1.10.0/MeetingSummary.apk');
        return http.Response(data, 200);
      }),
      _release,
      UpdateTarget.android,
      (_) => !cancel,
      temp: dir,
    );
    await expectLater(fetch('abd'), throwsFormatException);
    await expectLater(fetch('abcd'), throwsFormatException);
    await expectLater(fetch('a'), throwsFormatException);
    await expectLater(fetch('abc', cancel: true), throwsA(isA<http.ClientException>()));
    expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    final apk = File(await fetch('abc'));
    expect(await apk.readAsString(), 'abc');
    await expectLater(fetch('def'), throwsFormatException);
    expect(await apk.readAsString(), 'abc');
  });

  group('device update controller', () {
    late SharedPreferences prefs;
    late ProviderContainer container;
    late _Controller updates;
    AppUpdateState read() => container.read(appUpdatesProvider);
    void start() {
      updates = _Controller();
      container = ProviderContainer(
        overrides: [
          settingsStoreProvider.overrideWithValue(SettingsStore(prefs).forLibrary('test')),
          updatesSupportedProvider.overrideWithValue(true),
          appUpdatesProvider.overrideWith(() => updates),
        ],
      );
      addTearDown(container.dispose);
      read();
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      start();
    });

    test('daily automatic checks never download and respect a persisted opt-out across libraries', () async {
      expect(await updates.remindIfDue(), isTrue);
      expect(updates.downloads, 0);
      updates.later();
      start();
      expect(await updates.remindIfDue(), isFalse);
      await updates.setAutomatic(false);
      expect(prefs.getKeys().every((k) => k.startsWith('updates_')), isTrue);
      start();
      expect(read().automatic, isFalse);
      expect(await updates.remindIfDue(), isFalse);
      await updates.check();
      expect(updates.checks, 1);
      expect(read().phase, UpdatePhase.available);
    });

    test('network errors stay silent on startup and offer retry on demand', () async {
      updates.problem = http.ClientException('offline');
      expect(await updates.remindIfDue(), isFalse);
      expect(read().phase, UpdatePhase.idle);
      await updates.check();
      expect(read().phase, UpdatePhase.failed);
      expect(read().error, isNotEmpty);
      updates.problem = null;
      await updates.check();
      expect(read().phase, UpdatePhase.available);
    });

    test('busy work and Android permission postpone installation without a second download', () async {
      await updates.check();
      updates.blocked = true;
      await updates.download();
      expect(read().phase, UpdatePhase.busy);
      expect(updates.installs, 0);
      updates.blocked = false;
      await updates.install();
      expect(read().phase, UpdatePhase.permission);
      updates.result = 'started';
      await updates.install();
      expect(read().phase, UpdatePhase.started);
      expect(updates.installs, 2);
      expect(updates.downloads, 1);
    });

    test('a cancelled download cannot open the installer even after a delayed completion', () async {
      await updates.check();
      updates.pending = Completer();
      final done = updates.download();
      expect(read().phase, UpdatePhase.downloading);
      updates.cancel();
      updates.pending!.complete('verified.apk');
      await done;
      expect(read().phase, UpdatePhase.available);
      expect(updates.installs, 0);
    });

    test('incompatible Android signatures surface a backup warning', () async {
      await updates.check();
      updates.problem = PlatformException(code: 'signature');
      await updates.download();
      expect(read().phase, UpdatePhase.failed);
      expect(read().error, contains('Back up'));
    });
  });
}
