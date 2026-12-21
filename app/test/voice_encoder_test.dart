import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/voice_encoder.dart';
import 'package:meeting_summary/audio/voice_encoder_io.dart';

/// Flutter's test shell has no plugin dylibs. Use the platform package that
/// pub verified against the lockfile, without relying on a global installation.
String _libraryDirectory() {
  final config = File('.dart_tool/package_config.json').absolute;
  final packages = jsonDecode(config.readAsStringSync())['packages'] as List;
  final platform = Platform.operatingSystem;
  final package = packages.singleWhere((p) => p['name'] == 'sherpa_onnx_$platform');
  final root = config.uri.resolve(package['rootUri'] as String).toFilePath();
  if (Platform.isMacOS) return '$root/macos';
  final arm = Platform.version.contains('arm64') || Platform.version.contains('aarch64');
  return '$root/linux/${arm ? 'aarch64' : 'x64'}';
}

Uint8List _syntheticClip() {
  final data = ByteData(48000 * 2);
  for (int i = 0; i < 48000; i++) {
    final value = 3000 * sin(i * 0.12) + 4000 * sin(i * 0.035) + 2000 * sin(i * 0.08) + ((i * 557) % 753);
    data.setInt16(i * 2, value.round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('invalid PCM and use after disposal fail before model initialization', () async {
    final encoder = VoiceEncoder();
    await expectLater(encoder.encode(Uint8List(64001)), throwsArgumentError);
    await expectLater(encoder.encode(Uint8List(63998)), throwsArgumentError);
    await expectLater(encoder.encode(Uint8List(384002)), throwsArgumentError);
    final queued = encoder.encode(_syntheticClip());
    encoder.dispose();
    encoder.dispose();
    await expectLater(queued, throwsStateError);
    await expectLater(encoder.encode(_syntheticClip()), throwsStateError);
  });

  test('packaged CAM++ and native worker agree with the browser on synthetic PCM', () async {
    final worker = await VoiceBackend.open('assets/voice/campplus.onnx', libraryPath: _libraryDirectory());
    addTearDown(worker.dispose);
    final clip = _syntheticClip();
    final vector = await worker.encode(clip);
    final repeated = await worker.encode(clip);
    expect(vector, hasLength(192));
    expect(vector.every((value) => value.isFinite), isTrue);
    // Reference values from the ONNX Runtime Web worker with the same input.
    expect(vector[0], closeTo(-1.000090, 0.002));
    expect(vector[1], closeTo(-0.095758, 0.002));
    expect(vector[2], closeTo(-0.219141, 0.002));
    expect(repeated, orderedEquals(vector));
  }, skip: !Platform.isLinux && !Platform.isMacOS);
}
