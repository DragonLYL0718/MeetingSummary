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
| [lib/sync](lib/sync/) · [Firestore rules](../firebase/firestore.rules) | Firebase Auth, device sign-in, and Firestore replication |

The native runners handle platform-specific audio. Start with [iOS](ios/Runner/), [macOS](macos/Runner/), [Windows](windows/runner/), or [Android](android/app/src/main/kotlin/top/rayleighlin/meeting_summary/). The [web shell](web/) loads the browser database worker and Google sign-in helper.

## Summary sharing

Use Node 22.13 or newer for the Dart-to-reader interoperability test and the [Worker tests](../sharing/README.md). Run `node --test ../sharing/test/*.test.mjs` from this directory. The tests use synthetic meetings, an in-memory SQLite database and the browser reader's Web Crypto module.

The [sharing controller](lib/state/summary_sharing.dart) publishes updates for active links. The [language controller](lib/state/summary_languages.dart) reuses saved translations. The [device authorization service](lib/state/share_authority.dart) stores the management key in secure storage scoped to the library. Check link creation, translation, offline retries and revocation using the [local service](../sharing/README.md#local-verification).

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

Pushes and pull requests run analysis, tests, and platform builds. Only pushes to `main` can publish. Once analysis, tests, and the web build pass, CI checks that the commit is still the tip of `main` and publishes the generated site to `web-dist` for Vercel.
