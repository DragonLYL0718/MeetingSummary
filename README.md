# MeetingSummary

Record or import a meeting, follow the transcript as people speak, and turn one or more recordings into a summary with decisions, timestamps, and to-dos. Each project can keep its own vocabulary, speaker names, and notes for the next meeting.

[Open the web app](https://meeting.rayleigh-lin.top) · [Download builds](https://github.com/DragonLYL0718/MeetingSummary/actions/workflows/build.yml?query=branch%3Amain) · [Developer guide](app/README.md) · [MIT license](LICENSE)

## Record your first meeting

1. Open the web app or install a build below. You can record audio without an account or API key. Leave **Default audio retention** set to **Keep on the recording device** if you want to transcribe it later.
2. For Gemini, create an API key in [Google AI Studio](https://aistudio.google.com/). Open **Settings → Models and API key**, paste the key, and choose **Save and verify**. On supported Macs you can also [use macOS for live captions](#on-device-captions-on-mac) without a key.
3. Choose **Start recording** or **Import audio file**. On desktop, select the microphone, system audio, or both on the Home page. During a recording, you can pause, add markers, and turn on translation.
4. Save the recording to a project or leave it in **Unfiled**. Open the recording to review the transcript, jump to a sentence in the audio, or choose **Summarize**.

The [default models](app/lib/settings/settings.dart) are `gemini-transcribe-live-1` for live transcription, `gemini-transcribe-1` for refinement, `gemini-3.5-flash-lite` for translation, and `gemini-3.8-flash` for summaries.

## Platforms and downloads

Open a successful [Build run on main](https://github.com/DragonLYL0718/MeetingSummary/actions/workflows/build.yml?query=branch%3Amain) and download the artifact for your platform. These are development builds.

| Platform | Artifact | Installation and audio capture |
| --- | --- | --- |
| macOS | `MeetingSummary-macos` | Extract `MeetingSummary.app` from the included ZIP. The build is not notarized. System audio requires macOS 13 or later. Grant **Screen & System Audio Recording** access and restart the app. |
| Windows | `MeetingSummary-windows` | Extract the entire folder and run `meeting_summary.exe`. System audio follows the default playback device. |
| Android | `MeetingSummary-android` | Install `app-release.apk`. It uses a debug signing key. Android captures microphone audio only and shows a notification while recording with the screen locked. |
| Web | `MeetingSummary-web` | Use the [hosted app](https://meeting.rayleigh-lin.top) or serve the extracted files over HTTPS. The browser captures microphone audio only. |

## On-device captions on Mac

On a supported Mac running macOS 26 or later, open **Settings → Live services**. Choose **Gemini** or **macOS** separately for **Live transcript** and **Live translation**. Both default to Gemini. Changes apply to the next recording in this library.

- **Transcription** uses the first speech language set for the project or, if the project has no preference, the first language in Settings. With neither set, it uses the Mac's language. The first use may download a speech model. The app buffers up to one minute of audio for live transcription while the model loads.
- **Translation** uses Apple's installed language models. [Download both languages](https://support.apple.com/guide/mac-help/mchldd8b3c15/mac) under **System Settings → General → Language & Region → Translation Languages**. Choose a translation target on the Home page or in project settings, then turn on live translation.
- **Recording** continues if a system service fails. The app shows a warning and keeps the selected service. Automatic refinement still uploads the saved audio to Gemini when enabled with an API key and an audio retention policy that allows refinement. To keep audio on this Mac, turn off **Settings → Transcription and audio → Refine automatically after saving** and use macOS for live transcription.

## Working with projects

- **Review a transcript.** The live transcript can show the original text alongside a translation. After saving, refinement adds speaker labels and timestamps. Long recordings are processed in 14-minute chunks on native apps and 5-minute chunks on the web. Speaker numbers can change between chunks.
- **Retry refinement.** Open the recording to see the current time range, completed chunks, retry counts, and countdown. While the app is running, temporary service and network errors retry the current chunk until it succeeds or you choose **Stop refinement**. Delays grow from 2 seconds to 1 minute, or longer if Gemini requests it. Invalid credentials and requests fail immediately. An empty response gets two retries because a chunk may be silent.
- **Resume refinement.** Completed chunks stay on this device. After stopping or reopening the app, choose **Resume refinement** to continue from the unfinished chunk. Changing the model, transcription languages, or vocabulary starts a new pass. The previous transcript stays available until the full pass succeeds. Deleting the audio also clears saved progress.
- **Combine recordings.** Select the parts of an interrupted meeting and summarize them together. Choose a template for a meeting, interview, or lecture, or supply your own instructions.
- **Keep project context.** Set the project's languages, custom terms, speakers, and summary instructions. Review suggested changes to project memory, accept or dismiss each change, and restore earlier versions.
- **Choose a language.** English and Simplified Chinese are built in. Gemini can translate the interface into other languages and the app caches the result. You can enter speech and translation languages by name.

## Data and privacy

MeetingSummary stores your library locally. Native apps save audio as WAV files. The web app stores audio in the browser, so clearing site data removes local recordings. Budget about 115 MB per hour of audio.

- **Gemini** receives audio for transcription and the relevant text for translation and summaries. Summary requests can include project memory, instructions, and transcripts. Review your provider's data settings before processing sensitive meetings.
- **Audio retention** can be set globally or per project. Keep audio, delete it after successful refinement, or keep only text. In text-only mode, saving a nonempty live transcript removes the audio. If there is no text, choose **Keep audio for retry** or **Discard**. Imports and retries keep the audio if transcription fails or returns no text. A successful retry applies the current project’s retention setting.
- **Firebase sync** is optional. It copies projects, recording metadata, transcripts, summaries, project memory, to-dos, and account settings. Routine sync excludes audio files, the Gemini API key, Firebase configuration, the audio source, macOS live service choices, and cached interface translations. Device sign-in can transfer the Gemini key separately.

## Optional sync across devices

1. Create a project in the [Firebase console](https://console.firebase.google.com/). Enable **Email/Password** or **Google** in Authentication. For Google sign-in, authorize the web app's hostname or `localhost` for native apps.
2. Create the default Firestore database and publish [the Firestore rules](firebase/firestore.rules).
3. Copy the **Web API Key** and **Project ID** from your project's general settings into **Settings → Account and sync**. Create an account or sign in.
4. On another device, use the same account or choose **Sign in with QR code**. On the signed-in device, choose **Add a device**, verify the request, and approve it. You can paste the code if a camera is unavailable. **Also send the Gemini API key** is selected by default when a key is available.

### Settings across devices

Once you sign in, settings sync automatically with your meetings. **Sync now** also includes settings. Devices on the same account share all four model choices, your languages for the interface, transcription, and translation, your theme, and your preferences for live translation and bilingual display.

**Automatic refinement and default audio retention also sync.** Changing these on one device can affect whether other devices send future recordings to Gemini for refinement or delete the audio after saving or refining. Projects can override the default retention policy.

On the first sync after upgrading, existing cloud settings take priority. This device fills in missing settings only where its saved preferences differ from the defaults. After that, sync compares edit times for each setting separately, so changing the theme on one device and the summary model on another keeps both edits.

### Firestore storage

After sync, **Settings → Account and sync** estimates the space used by this account's documents and [default indexes](https://firebase.google.com/docs/firestore/query-data/index-overview). It applies the [Firestore storage rules](https://firebase.google.com/docs/firestore/storage-size) to the synced local copy without extra Firestore reads. The estimate includes soft-deleted records and excludes audio. Custom indexes and other accounts can change the project total. If you have console access, choose **View project usage in Firebase** to check the whole project.

### Local and signed-in libraries

Each Firebase project and user ID has a separate library, including local audio, pending edits, the Gemini key, and recording preferences. Sign out to return to the local library. Sign back in to resume that account’s pending changes. Signing out leaves its files on this device. Finish recordings and wait for background jobs before switching accounts. Use one open app window or tab per library when recording.

**Upgrading from a shared library.** If the saved account matches all previous sync records, the app asks whether to connect the existing library. Choose **Connect and sync** only if all meetings belong to that account. After verification, pending edits can upload. Choose **Keep separate** to leave those meetings and their audio in the local library. The app also keeps the library local if the account or sync history is missing or ambiguous. This is a one-time choice. It does not remove copies already uploaded by earlier versions.

### Concurrent edits

Sync compares each record’s edit time. The newer version wins, and the cloud version wins a tie. Changes to different fields on the same record are not merged. Keep device clocks accurate. If another device changes the cloud version during an upload, the app rereads it before retrying.

The first sync after upgrading checks the full history. Later syncs use both edit time and server upload time to find delayed offline changes. This adds Firestore reads, including a check before uploading pending changes. Update all devices to benefit from these checks.

## Run from source

CI uses Flutter 3.50.3 with Dart 3.14.3. Start in the repository root.

```sh
cd app
flutter pub get
flutter run -d macos
```

Replace `macos` with `windows`, `chrome`, or an Android device ID from `flutter devices`.

The [developer guide](app/README.md) covers the source layout, checks, and release builds. The [original architecture proposal](docs/architecture.html) is in Chinese. [Design mockups](docs/design/) and the [Figma file](https://www.figma.com/design/La19hlUs0buRazCRTcA2qX) show the initial layouts.
