# MeetingSummary

- Communicate with the user in Chinese. Write code comments and public README files in English.
- Keep changes focused. Follow the surrounding code and avoid reformatting unrelated files.
- Run Flutter commands from `app/`. Use the SDK version in `.github/workflows/build.yml`. See `app/README.md` for the source map, generation commands, and platform checks.

## Implementation

- Whenever you change the UI, update the affected screens, states and shared components in the [MeetingSummary Figma design](https://www.figma.com/design/La19hlUs0buRazCRTcA2qX/MeetingSummary-App-Design?node-id=75-170) in the same task. Maintain the screen index, keep layers editable, use synthetic data, and separate proposals from the implemented UI. Check the rendered design against the app and link the updated frames in your report. If access is blocked, report which screens still need syncing.
- Keep shared behavior in Dart. Use the existing platform channels and conditional imports for native and browser differences.
- Write UI strings in English with `tr(...)` and add matching keys to `app/lib/l10n/zh.dart`. Preserve numbered placeholders. The keys also feed machine translation.
- Route local data changes through `Repo`. Synced edits must update `updatedAt` and set `dirty`. Keep audio bytes, paths, and local errors out of sync payloads.
- For schema changes, include the Drift migration and regenerate `database.g.dart`. Edit the worker source in `app/tool/` and recompile it for the web.
- Use synthetic meetings and test credentials. Never commit recordings, transcripts, keys, sign-in codes, or local settings.

## Verification

- Run `flutter pub get`, `flutter analyze`, and `flutter test` in `app/`. Add a regression test for changes to storage or sync behavior.
- Build affected platforms where available. For macOS window changes, test entering and leaving full screen and resizing across the desktop breakpoint. Report any untested platforms or interactions.
- CI publishes only from `main` and replaces `web-dist` with generated files. Keep manual changes out of `web-dist`.
