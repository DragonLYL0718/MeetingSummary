import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/data/voice_recovery.dart';

void main() {
  const channel = MethodChannel('meeting_summary/voice_recovery');
  const installation = MethodChannel('meeting_summary/audio_decode');

  testWidgets('checking biometric recovery never reads a code and each installation stays isolated', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var bundle = 'first';
    final backups = <String, String>{};
    var reads = 0;
    messenger.setMockMethodCallHandler(installation, (call) async {
      expect(call.method, 'installationId');
      return bundle;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'biometry') return 'Touch ID';
      final args = call.arguments as Map;
      final key = '${args["scope"]}/${args["installation"]}';
      switch (call.method) {
        case 'exists':
          expect(args.containsKey('reason'), isFalse);
          return backups.containsKey(key);
        case 'save':
          expect(args['reason'], isNotEmpty);
          backups[key] = args['code'] as String;
          return null;
        case 'read':
          expect(args['reason'], isNotEmpty);
          reads++;
          return backups[key];
        case 'delete':
          backups.remove(key);
          return null;
        default:
          fail('Unknown operation');
      }
    });
    expect(await voiceBiometricsAvailable(), isTrue);
    expect(await voiceBiometricName(), 'Touch ID');
    await saveBiometricRecovery('account-a', 'synthetic');
    expect(await hasBiometricRecovery('account-a'), isTrue);
    expect(await hasBiometricRecovery('account-b'), isFalse);
    bundle = 'replacement';
    expect(await hasBiometricRecovery('account-a'), isFalse);
    expect(reads, 0);
    bundle = 'first';
    expect(await readBiometricRecovery('account-a'), 'synthetic');
    expect(reads, 1);
    await deleteBiometricRecovery('account-a');
    expect(await hasBiometricRecovery('account-a'), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('biometric cancellation cannot fall back to silent retrieval', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'biometry') return 'Face ID';
      expect(call.method, 'read');
      throw PlatformException(code: 'biometric_recovery');
    });
    expect(await voiceBiometricName(), 'Face ID');
    await expectLater(readBiometricRecovery('account'), throwsA(isA<PlatformException>()));
    await expectLater(saveBiometricRecovery('', 'synthetic'), throwsArgumentError);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  test('reject malformed passkey identifiers before requesting any credential', () async {
    for (final invalid in ['', '../invalid', 'x' * 1365]) {
      await expectLater(openVoicePasskey('account', invalid), throwsFormatException);
    }
  });

  if (!kIsWeb && const String.fromEnvironment('VOICE_PASSKEY_RP_ID').isNotEmpty) {
    testWidgets('a provider can defer PRF to an assertion and the salt belongs to the account', (tester) async {
      final id = Uint8List.fromList([1, 2, 3, 4]);
      final challenges = <String>{};
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'passkey');
        final args = call.arguments as Map;
        expect(challenges.add(args['challenge'].toString()), isTrue);
        if (args.containsKey('user')) return {'id': id};
        expect(args['credential'], isNotEmpty);
        return {'id': id, 'secret': args['salt']};
      });
      final key = await createVoicePasskey('account-a');
      expect(challenges, hasLength(2));
      expect(await openVoicePasskey('account-a', key.credential), key.secret);
      expect(await openVoicePasskey('account-b', key.credential), isNot(key.secret));
      await expectLater(openVoicePasskey('account-a', 'ABCD'), throwsFormatException);
    });
  }
}
