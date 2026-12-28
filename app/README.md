# MeetingSummary development

See the [project README](../README.md) for installation, recording, and optional Firebase setup. Run Flutter and Dart commands from this directory.

## Local checks

Use Flutter 3.50.3 to match [CI](../.github/workflows/build.yml). The tests use in-memory and temporary SQLite databases, fake credentials, and simulated HTTP responses. They require no Gemini key or Firebase project.

Linux test runners use the system SQLite library (`libsqlite3-dev` on Ubuntu). Release builds keep their platform defaults.

```sh
flutter pub get
flutter analyze
flutter test
flutter devices
```

Use `flutter run -d <device-id>` to launch the app. For macOS window changes, check the recording detail page in a wide window, in full screen, and after returning to a window. Check the sidebar recording button, back button, and traffic lights. Resize below 860 logical pixels to check the compact layout.

## Source map

| Area | Responsibility |
| --- | --- |
| [lib/main.dart](lib/main.dart) | Startup, library switching, and recovery of interrupted recordings |
| [lib/ui](lib/ui/) · [lib/l10n](lib/l10n/) | Responsive shells, pages, shared widgets, and translated strings |
| [lib/state](lib/state/) · [lib/settings](lib/settings/) | Riverpod controllers, background jobs, preferences, and secure storage |
| [lib/core](lib/core/) · [lib/data](lib/data/) | Models, project memory, Drift schema, and repository operations |
| [lib/audio](lib/audio/) | Capture, mixing, import, WAV files, and browser audio chunks |
| [lib/ai](lib/ai/) | Gemini clients, model selection, transcription, translation, and summaries |
| [lib/local](lib/local/) · [assets/local](assets/local/) | Offline live recognition, translation, verified pack storage and bundled worker runtimes |
| [lib/sync](lib/sync/) · [Firestore rules](../firebase/firestore.rules) | Firebase Auth, device sign-in, and Firestore replication |

The native runners handle platform-specific audio. Start with [iOS](ios/Runner/), [macOS](macos/Runner/), [Windows](windows/runner/), or [Android](android/app/src/main/kotlin/top/rayleighlin/meeting_summary/). The [web shell](web/) loads the browser database worker and Google sign-in helper.

## Local caption checks

The [speech engine](assets/local/speech/NOTICE.txt) accepts original Vosk ZIPs from a pinned mirror. The [translation engine](assets/local/translation/NOTICE.txt) loads Mozilla's compressed Firefox models. Executable code ships with the app. Only data files are installed on demand. Each installation is checked against the bundled byte counts and SHA-256 values. Model loading checks the bytes again. A worker decompresses into memory and releases its state when the session ends. On devices with limited memory, test larger packs and two-step translations separately.

The five targets share a Dart controller, 16 kHz mono PCM input, and WebAssembly workers. The browser uses workers directly. Native apps use private, headless web views with no remote document or microphone access. Windows requires WebView2 and Android needs a current system WebView. The browser needs HTTPS or localhost, Cache Storage, WebAssembly and blob workers. Opening the web app itself from a cold start can still require network access.

Run the offline unit tests and catalog checks from this directory.

```sh
flutter test
node --test tool/speech_test.mjs tool/translation_test.mjs
```

For an opt-in end-to-end check on a native target, run `flutter run --release -d macos -t tool/local_runtime_check.dart --dart-define=TEST_VOSK_DIGITS=true` or use a different device ID. This downloads the English speech model, two translation packs and the [Vosk number sample](https://github.com/alphacep/vosk-api/blob/master/python/example/test.wav) into a temporary test session. Omit the define for four seconds of silence. No saved recordings or credentials are read.

For the browser integration test, set `VOSK_TEST_MODEL` to the English ZIP, `BERGAMOT_MODELS` to a directory containing `moz-en-zh/` and `moz-ja-en/` with their catalog filenames, and optionally `VOSK_TEST_WAV` to the number sample. Run `node tool/local_browser_test.mjs` with Chrome, Node 22+ and the Flutter SDK available. The loopback server checks hashes before serving these fixtures and closes before inference.

| Target | Checks performed | Remaining checks |
| --- | --- | --- |
| macOS | Apple silicon release build, model downloads, Vosk number sample, English to Chinese and Japanese via English to Chinese | Long recordings and mixed live audio |
| Web | Release build, Chrome offline integration with the number sample and both translations, WebKit workers | Long meetings, eviction under pressure and additional browsers |
| iOS and iPadOS | Unsigned device build, iPhone 17 simulator on iOS 27.3 with the number sample and both translations | Physical devices, locking, interruptions and memory pressure |
| Android | Shared logic and mobile layouts | APK, foreground service with screen locked and device performance |
| Windows | Shared logic and desktop layouts | Windows build, WebView2, microphone and loopback capture |

On macOS and the iPhone simulator, the 8.3-second English number sample produced 13 partial updates and three final segments. Both runs returned the trailing words on stop. In Chrome and WebKit the middle digit string contained recognition errors. The Japanese and Mandarin speech packs were checked with silence, which tests loading and decoding only. The Japanese translation test uses a text sentence. Results on this small sample do not predict accuracy or latency during a meeting.

For catalog updates see [the Vosk bundling instructions](tool/vendor_vosk.mjs) and [the Mozilla release catalog generator](tool/translation_catalog.mjs). Review compatibility, sizes, licenses and exact hashes before changing a release. Run `node tool/pin_local_assets.mjs` after changing a catalog or runtime. Recheck the tables and counts in the user guide. Tests exercise selected directions and cannot establish recognition accuracy for every pack.

## Recording notes and summary edits

Schema 7 adds per-recording notes and summary revisions. [Note drafts](lib/data/recording_notes.dart) stay in local key-value storage until the user confirms the save. Only saved notes enter summary prompts and sync. The [update preview](lib/ai/summary_update.dart) compares note fingerprints and applies proposed changes to the latest saved text after review.

The [editor](lib/data/summary_editor.dart) converts a structured summary to Markdown when editing begins. The saved summary holds the current source and an ordered list of task IDs. Keep both in the same transaction as linked to-do changes. Independent revisions preserve concurrent edits for review. Test task mapping with [editor tests](test/summary_editor_test.dart) and delayed sync with [Firestore tests](test/firestore_sync_test.dart).

## Summary sharing

Use Node 22.13 or newer for the Dart-to-reader interoperability test and the [Worker tests](../sharing/README.md). Run `node --test ../sharing/test/*.test.mjs` from this directory. The tests use synthetic meetings, an in-memory SQLite database and the browser reader's Web Crypto module.

The [sharing controller](lib/state/summary_sharing.dart) publishes updates for active links. The [language controller](lib/state/summary_languages.dart) reuses saved translations. A translated link keeps its last published text until the user syncs that language. Release the [reader](web/share/reader.js) with the editor so existing links can display Markdown blocks. The [device authorization service](lib/state/share_authority.dart) stores the management key in secure storage scoped to the library. Check link creation, translation, offline retries and revocation using the [local service](../sharing/README.md#local-verification).

The web build includes the standalone reader in `build/web/share/`. On Vercel, run `node tool/configure_share_proxy.mjs` after building with `SHARE_WORKER_ORIGIN` set to the HTTPS Worker origin. CI reads this from the corresponding repository variable. The generated `vercel.json` contains no rewrite when the variable is unset.

## iOS development

Use Xcode 26 or later with the iOS SDK and Swift Package Manager. The app and [share extension](ios/ShareExtension/) target iOS 15. The [recording widget](ios/RecordingWidget/) targets iOS 16.2. Both Apple runners compile [SystemLive.swift](macos/Runner/SystemLive.swift) and [SystemTranscriber.swift](macos/Runner/SystemTranscriber.swift) for on-device services on supported OS versions.

1. Run `flutter pub get` and `flutter build ios --simulator` from this directory. Open `ios/Runner.xcworkspace` and select **Runner**. Run on an iPhone or iPad simulator. Use **Product → Test** to exercise inbox isolation and AVFoundation decoding with synthetic audio.
2. For a physical device, select the same development team for **Runner**, **RecordingWidget** and **ShareExtension**. Use unique bundle IDs with the app ID as the prefix for both extensions. Set the project build setting `SHARED_AUDIO_GROUP` to an App Group provisioned for both Runner and ShareExtension. Only Runner uses its Keychain access group. Keep signing identities and provisioning profiles out of the repository.
3. On a test device, check microphone and QR camera permissions, background capture with the screen locked, call interruption, Bluetooth disconnect and resume. Check the recording timer on the Lock Screen and Dynamic Island, then stop and verify the activity disappears. Try a shortcut from a cold launch and during an active recording.
4. Share a synthetic audio file from Files. Check that a cancelled import stays in **Shared files**, a successful import can play and seek after relaunch, and discarding a copy leaves the source untouched. Test on-device speech and translation with installed languages and with a missing language. Translation requires a physical device.

## Storage and sync checks

- [Libraries](lib/data/libraries.dart) records the original database owner in local metadata. Keep legacy file references and browser audio in place. Open a fresh provider container and navigation stack when switching libraries. Test upgrades with [synthetic libraries](test/libraries_test.dart) and [mock sessions](test/firebase_auth_test.dart).
- [Recording jobs](lib/state/services.dart) handle retention after saving or refining. Test missing, empty, and failed transcripts with [audio retention tests](test/audio_retention_test.dart).
- [Firestore sync](lib/sync/firestore_sync.dart) checks document versions before writing. Pulls order each page by timestamp and document name. The local v2 cursors track client edits and server uploads separately. [Sync tests](test/firestore_sync_test.dart) exercise contention, delayed uploads, and timestamps spanning several pages.

### Firestore setup

[The access check](lib/sync/firestore_rules.dart) makes four masked `batchGet` requests on opening a signed-in library and on explicit recheck. It uses random document IDs under account settings and voice transfers for both the account and a synthetic unrelated ID. It expects two exact missing-document results for the account and two access denials for the other ID. There are no test writes. This check is independent of periodic sync and cannot replace rules review or emulator tests.

Keep [the bundled template](assets/firestore.rules) identical to [the deployment file](../firebase/firestore.rules). After editing the deployment file, run `cp ../firebase/firestore.rules assets/firestore.rules` from this directory. For new capabilities, update `firestoreRulesVersion` and the corresponding checks. [The regression tests](test/firestore_rules_test.dart) verify the template and cover legacy, locked, open and unavailable databases.

### Voiceprint authorization

[VoiceAuthority](lib/state/voice_authority.dart) scopes the key registry to the Firebase project and UID. Publish [firestore.rules](../firebase/firestore.rules) before setup. The signed-in account can read the encrypted registry and submit conditional updates. Each installation needs separate authorization to open it. The registry lives outside ordinary library replication at `voiceVaults/{uid}`. Its public fields expose key identifiers, the number of devices and changes, and pending ticket expiry times. Device names and data keys are encrypted. Audio never enters these documents.

The client generates independent AES-256-GCM keys for the registry and samples. It wraps the registry key separately for each device using X25519 and HKDF-SHA256, and for a random 160-bit recovery code. The private device seed stays in the [local encrypted bundle](lib/data/voice_unlock.dart). QR approval sends a short-lived, single-use ticket through the encrypted login or [voice transfer](lib/sync/voice_transfer.dart). Rotation replaces both current keys and drops outstanding tickets. Historical keys remain available to read delayed offline samples. Old passphrases can still open samples sealed under their original keys. If a device or recovery secret may have leaked, revoke the device and rotate keys. Replacing just the recovery code cannot invalidate copies of a previous registry and its keys.

Treat deployed clients and the web origin as trusted. A modified client with authorized local access can read unlocked data. Firestore rules enforce account ownership and reject new managed samples under retired keys. They cannot prevent a malicious account owner or database administrator from deleting or replacing data. Consider enabling Firestore TTL on the `exp` field of the `transfers` and `qrLogin` collection groups to clean up abandoned handshakes. Rules block expired reads regardless of cleanup.

Web passkey recovery requires a secure origin and a WebAuthn provider with PRF support. Native passkey recovery is opt-in on iOS 18+ and macOS 15+. Build with `--dart-define=VOICE_PASSKEY_RP_ID=your-host.example`, enable the `webcredentials:your-host.example` Associated Domains entitlement for each signed app and list those app IDs in the host's `/.well-known/apple-app-site-association` file. Use the same host as the web app to share credentials. No domain or developer identity is bundled. Touch ID and Face ID protect an optional local copy of the code with the Secure Enclave. Changing enrolled biometrics can invalidate that copy.

Run `flutter test test/voice_authority_test.dart` for synthetic account, recovery, revocation and migration tests. To exercise the real REST requests and rules, start a local Firestore emulator for project `demo-voice-recovery` with the repository rules and run `flutter test --dart-define=VOICE_FIRESTORE_EMULATOR_PORT=8080 test/voice_authority_test.dart` using its port. The integration test connects only to loopback and uses a fresh synthetic account.

## Generated files

After changing Drift tables in [database.dart](lib/data/database.dart), update the schema version and migration as needed, then regenerate [database.g.dart](lib/data/database.g.dart).

```sh
dart run build_runner build
```

The browser uses the checked-in [SQLite WASM binary](web/sqlite3.wasm) from sqlite3.dart 3.9.3 and a [Drift worker](tool/drift_worker.dart). When updating the worker or its dependencies, check the SQLite version against [pubspec.lock](pubspec.lock) and rebuild the worker.

```sh
dart compile js -O4 tool/drift_worker.dart -o web/drift_worker.js
```

## Release builds

| Target | Command | Output under `build/` |
| --- | --- | --- |
| macOS | `flutter build macos --release` | `macos/Build/Products/Release/MeetingSummary.app` |
| iOS (unsigned CI check) | `flutter build ios --release --no-codesign` | `ios/iphoneos/Runner.app` |
| Windows | `flutter build windows --release` | `windows/x64/runner/Release/` |
| Android (JDK 21 in CI) | `flutter build apk --release` | `app/outputs/flutter-apk/app-release.apk` |
| Web | `flutter build web --release` | `web/` |

Pushes and pull requests run analysis, tests, and platform builds. Only pushes to `main` publish the generated site to `web-dist` for Vercel, after tests and the web build pass and CI verifies the current head. The macOS CI build sets `XCODE_XCCONFIG_FILE="$PWD/tool/macos-ci.xcconfig"` so Swift packages use the same minimum macOS version as Runner.

### Android and Windows releases

Use **Actions → Build → Run workflow** on `main` and enable **Publish the Android and Windows installers from main** only for an intentional release. Supply 1–8000 characters of plain-text release notes. Update both the three-part version and build number in `pubspec.yaml` first. Each part must fit in 16 bits. The workflow checks the previous release, signs both file hashes in one manifest, and publishes the tested commit as `vX.Y.Z`. It refuses a stale main revision. Normal pushes, pull requests and manual checks with publishing disabled never publish installers.

Configure signing once, outside the checkout, and keep independent backups of both private keys. Restrict changes to `main` and release workflows to trusted maintainers.

| GitHub setting | Value |
| --- | --- |
| Secret `ANDROID_KEYSTORE_BASE64` | Base64 of the Android release keystore as a single line |
| Secrets `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` | Store password, signing alias and key password |
| Variable `ANDROID_CERT_SHA256` | Lowercase SHA-256 certificate fingerprint without colons, verified against `apksigner verify --print-certs` |
| Secret `MEETING_UPDATE_PRIVATE_KEY` | Base64 of a separate Ed25519 PKCS#8 DER private key |
| Variable `MEETING_UPDATE_PUBLIC_KEY` | Base64 of the corresponding raw 32-byte public key |

For local distribution builds set `MEETING_REQUIRE_RELEASE_SIGNING=true`, set `ANDROID_KEYSTORE_PATH` to the absolute path of the keystore and provide the three Android credentials above. Pass the same `--dart-define=MEETING_UPDATE_PUBLIC_KEY=...` to both Flutter build commands. An unconfigured build cannot authorize an update. Never ship a debug keystore or a private key with the app. This APK workflow is for direct distribution and uses Android's system package installer.

On a Windows x64 builder with Visual Studio C++ tools and Inno Setup 6.3 or newer in the 6.x series, run `./tool/windows/build-installer.ps1` after the Flutter build. The output is `build/windows/installer/MeetingSummary-Setup-x64.exe`. The script includes the local CRT and verifies Microsoft's WebView2 bootstrapper. The installer has no Authenticode certificate by default. The CI-only [smoke test](tool/windows/test-installer.ps1) exercises the installer in a fresh Windows profile, including rejection cases, directory identity, relaunch and uninstall.

The [release signer](tool/release.mjs) emits `updates.json` and `SHA256SUMS`. The [client](lib/updates/release.dart) looks up the latest stable GitHub release, verifies its signed metadata and fetches only a fixed asset for that tag. It checks the size and digest before [requesting installation](lib/state/app_updates.dart). Keep the same Android certificate, update key and Windows AppId across releases. Test a real upgrade with synthetic data on both platforms before broad distribution.

Run `node --test tool/release.test.mjs` and `flutter test test/app_updates_test.dart test/app_updates_ui_test.dart` for local checks. They use temporary keys, simulated downloads, fake installer responses and in-memory data. They require no release credentials.
